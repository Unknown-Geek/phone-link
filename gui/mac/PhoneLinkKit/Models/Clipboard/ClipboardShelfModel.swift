import Foundation
import Observation
import PhoneLinkEngine

/// The clipboard shelf's filters, in the order the picker shows them.
public enum ClipboardShelfFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case pinned
    case text
    case links
    case images
    case files

    public var id: String { rawValue }

    var apiFilter: ClipboardHistoryFilter {
        switch self {
        case .all: .all
        case .pinned: .pinned
        case .text: .text
        case .links: .links
        case .images: .images
        case .files: .files
        }
    }

    public var title: String {
        switch self {
        case .all: String(localized: "All")
        case .pinned: String(localized: "Pinned")
        case .text: String(localized: "Text")
        case .links: String(localized: "Links")
        case .images: String(localized: "Images")
        case .files: String(localized: "Files")
        }
    }
}

/// The clipboard shelf's state: the persisted clipboard history paged from the engine, the current
/// search and filter, the selected card, and the history settings.
///
/// Every change the user makes goes through the engine's clipboard API; the engine's
/// `historyUpdated` event makes the shelf reread after another device or this Mac changes the
/// history. Before the engine starts there is nothing to show and that is not a failure.
@MainActor
@Observable
public final class ClipboardShelfModel {
    public private(set) var items: [ClipboardHistoryItem] = []
    public private(set) var filter: ClipboardShelfFilter = .all
    public private(set) var query = ""
    public private(set) var selectionID: Int64?
    public private(set) var hasMore = false
    public private(set) var isLoading = false
    public private(set) var settings: ClipboardHistorySettings?
    /// The engine has answered at least one history read, so the shelf can show its list.
    public private(set) var isAvailable = false
    /// Why the last action failed, for the shelf's error line or Settings.
    public var failure: String?
    /// The pinned items, for the Link Ring's Clipboard Favorites.
    public private(set) var pinnedItems: [ClipboardHistoryItem] = []
    /// Incremented when the panel opens, so the search field focuses again.
    public private(set) var focusRequest = 0
    /// Shows or hides the panel (set by the app).
    @ObservationIgnored public var presentPanel: () -> Void = {}

    @ObservationIgnored private let api: any ClipboardApiProtocol
    @ObservationIgnored private let pageSize: Int
    private static let log = AppLog(category: "clipboard")

    public init(api: any ClipboardApiProtocol, hub: EngineEventHub, pageSize: Int = 50) {
        self.api = api
        self.pageSize = max(1, pageSize)
        hub.onEvent { [weak self] event in
            self?.handle(event)
        }
        hub.onStart { [weak self] in
            self?.reloadSettings()
            self?.reload()
        }
    }

    // MARK: - What the shelf shows

    public var selectedItem: ClipboardHistoryItem? {
        guard let selectionID else { return nil }
        return items.first { $0.id == selectionID }
    }

    public var settingsAvailable: Bool { settings != nil }

    // MARK: - Loading

    /// Asks the app to show or hide the shelf.
    public func showPanel() {
        presentPanel()
    }

    /// Refreshes the list and settings and asks the view to focus the search field.
    public func panelOpened() {
        focusRequest += 1
        reloadSettings()
        reload()
    }

    /// Reads the first page for the current filter and query, keeping the selection when its item
    /// is still listed.
    public func reload() {
        do {
            let page = try api.listHistory(
                filter: filter.apiFilter,
                query: query,
                limit: UInt32(clamping: pageSize),
                offset: 0
            )
            items = page
            hasMore = page.count == pageSize
            isAvailable = true
            failure = nil
            validateSelection()
        } catch {
            readFailed(error)
        }
    }

    /// Reads the next page when the given card is the last one listed.
    public func loadMoreIfNeeded(current: ClipboardHistoryItem) {
        guard current.id == items.last?.id else { return }
        loadMore()
    }

    /// Appends the next page while the current filter and query have more items.
    public func loadMore() {
        guard hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try api.listHistory(
                filter: filter.apiFilter,
                query: query,
                limit: UInt32(clamping: pageSize),
                offset: UInt32(clamping: items.count)
            )
            items.append(contentsOf: page)
            hasMore = page.count == pageSize
            failure = nil
        } catch {
            readFailed(error)
        }
    }

    public func setQuery(_ value: String) {
        guard value != query else { return }
        query = value
        selectionID = nil
        reload()
    }

    public func setFilter(_ value: ClipboardShelfFilter) {
        guard value != filter else { return }
        filter = value
        selectionID = nil
        reload()
    }

    public func clearFailure() {
        failure = nil
    }

    // MARK: - Selection and keyboard actions

    public func select(_ id: Int64) {
        guard items.contains(where: { $0.id == id }) else { return }
        selectionID = id
    }

    public func selectNext() {
        guard let id = selectionID, let index = items.firstIndex(where: { $0.id == id }) else {
            selectionID = items.first?.id
            return
        }
        selectionID = items[min(index + 1, items.count - 1)].id
    }

    public func selectPrevious() {
        guard let id = selectionID, let index = items.firstIndex(where: { $0.id == id }) else {
            selectionID = items.first?.id
            return
        }
        selectionID = items[max(index - 1, 0)].id
    }

    @discardableResult
    public func togglePin(_ item: ClipboardHistoryItem) -> Bool {
        do {
            let pinned = try api.togglePin(id: item.id)
            failure = nil
            reload()
            return pinned
        } catch {
            mutationFailed(error)
            return item.isPinned
        }
    }

    @discardableResult
    public func togglePinSelected() -> Bool {
        guard let item = selectedItem else { return false }
        return togglePin(item)
    }

    public func delete(_ item: ClipboardHistoryItem) {
        do {
            try api.deleteHistoryItem(id: item.id)
            failure = nil
            reload()
        } catch {
            mutationFailed(error)
        }
    }

    public func deleteSelected() {
        guard let item = selectedItem else { return }
        delete(item)
    }

    public func clearUnpinned() {
        do {
            _ = try api.clearUnpinnedHistory()
            failure = nil
            reload()
        } catch {
            mutationFailed(error)
        }
    }

    /// Writes the item to this Mac's clipboard (and syncs it while clipboard sharing allows).
    @discardableResult
    public func restore(_ item: ClipboardHistoryItem) -> Bool {
        do {
            try api.restoreHistoryItem(id: item.id)
            failure = nil
            return true
        } catch {
            mutationFailed(error)
            return false
        }
    }

    /// Reads the pinned items for the Link Ring's Clipboard Favorites without changing the shelf's
    /// own list.
    public func refreshPinnedItems() {
        do {
            pinnedItems = try api.listHistory(filter: .pinned, query: "", limit: 50, offset: 0)
        } catch {
            if Self.notStarted(error) {
                pinnedItems = []
            } else {
                Self.log.error("pinned clipboard items not read: \(error: error)")
            }
        }
    }

    /// Restores the selected item; the panel closes when it succeeds.
    @discardableResult
    public func copySelected() -> Bool {
        guard let item = selectedItem else { return false }
        return restore(item)
    }

    // MARK: - Settings

    public func reloadSettings() {
        do {
            settings = try api.historySettings()
            failure = nil
        } catch {
            readFailed(error)
        }
    }

    public func setHistoryEnabled(_ enabled: Bool) {
        applySettings(
            enabled: enabled,
            excludeOtpCodes: settings?.excludeOtpCodes ?? true,
            limit: settings?.unpinnedLimit ?? 100
        )
    }

    public func setExcludeOtpCodes(_ exclude: Bool) {
        applySettings(
            enabled: settings?.enabled ?? true,
            excludeOtpCodes: exclude,
            limit: settings?.unpinnedLimit ?? 100
        )
    }

    public func setUnpinnedLimit(_ limit: UInt32) {
        applySettings(
            enabled: settings?.enabled ?? true,
            excludeOtpCodes: settings?.excludeOtpCodes ?? true,
            limit: limit
        )
    }

    private func applySettings(enabled: Bool, excludeOtpCodes: Bool, limit: UInt32) {
        do {
            settings = try api.setHistorySettings(
                enabled: enabled,
                excludeOtpCodes: excludeOtpCodes,
                unpinnedLimit: limit
            )
            failure = nil
            reload()
        } catch {
            mutationFailed(error)
        }
    }

    // MARK: - Events and failures

    private func handle(_ event: EngineEvent) {
        switch event {
        case .clipboard(.historyUpdated), .resync(feature: .clipboard), .phoneSession, .phoneChanged,
             .accountRemoved, .phoneUnlinked:
            reloadSettings()
            reload()
        default:
            break
        }
    }

    private func validateSelection() {
        if let selectionID, items.contains(where: { $0.id == selectionID }) { return }
        selectionID = items.first?.id
    }

    private func readFailed(_ error: Error) {
        if Self.notStarted(error) {
            isAvailable = false
            items = []
            hasMore = false
            return
        }
        Self.log.error("clipboard history not read: \(error: error)")
        failure = UserText.describe(error)
    }

    private func mutationFailed(_ error: Error) {
        Self.log.error("clipboard history action failed: \(error: error)")
        failure = UserText.describe(error)
    }

    private static func notStarted(_ error: Error) -> Bool {
        switch error as? FeatureApiError {
        case .NotStarted?: true
        default: false
        }
    }
}
