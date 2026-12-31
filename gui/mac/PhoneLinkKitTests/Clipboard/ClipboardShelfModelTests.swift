import Foundation
import PhoneLinkEngine
import Testing
@testable import PhoneLinkKit

@MainActor
@Suite struct ClipboardShelfModelTests {
    private let api = ClipboardApiFake()

    private func makeModel(pageSize: Int = 50) -> (ClipboardShelfModel, EngineEventHub) {
        let hub = EngineEventHub()
        return (ClipboardShelfModel(api: api, hub: hub, pageSize: pageSize), hub)
    }

    private func item(
        _ id: Int64,
        kind: ClipboardHistoryKind = .text,
        text: String? = nil,
        pinned: Bool = false
    ) -> ClipboardHistoryItem {
        ClipboardHistoryItem(
            id: id,
            createdAtMs: 1_000 * id,
            origin: .local,
            phoneId: nil,
            kind: kind,
            contentHash: "hash-\(id)",
            textContent: text ?? "text \(id)",
            htmlContent: nil,
            imagePath: nil,
            sourceAppBundleId: "com.apple.TextEdit",
            sourceAppName: "TextEdit",
            isPinned: pinned
        )
    }

    @Test func startLoadsSettingsFirstPageAndSelection() {
        api.update {
            $0.items = [item(3), item(2), item(1)]
        }
        let (model, hub) = makeModel()
        hub.postStarted()

        #expect(model.isAvailable)
        #expect(model.items.map(\.id) == [3, 2, 1])
        #expect(model.selectionID == 3)
        #expect(!model.hasMore)
        #expect(model.settings == ClipboardHistorySettings(enabled: true, excludeOtpCodes: true, unpinnedLimit: 100))
        #expect(api.calls.contains(.historySettings))
        #expect(api.calls.contains(.list(filter: .all, query: "", limit: 50, offset: 0)))
    }

    @Test func beforeTheEngineStartsNothingIsShownAndNoFailure() {
        api.update {
            $0.listError = .NotStarted
            $0.error = .NotStarted
        }
        let (model, hub) = makeModel()
        hub.postStarted()
        #expect(!model.isAvailable)
        #expect(model.items.isEmpty)
        #expect(model.failure == nil)
        #expect(model.settings == nil)

        model.setQuery("x")
        #expect(model.failure == nil)
    }

    @Test func paginationAppendsPagesAndStopsAtTheEnd() {
        api.update {
            $0.items = (1...5).reversed().map { item(Int64($0)) }
        }
        let (model, hub) = makeModel(pageSize: 2)
        hub.postStarted()

        #expect(model.items.map(\.id) == [5, 4])
        #expect(model.hasMore)
        #expect(model.selectionID == 5)

        model.loadMoreIfNeeded(current: model.items[0])
        #expect(model.items.map(\.id) == [5, 4], "only the last card requests more")

        model.loadMoreIfNeeded(current: model.items[1])
        #expect(model.items.map(\.id) == [5, 4, 3, 2])
        #expect(model.hasMore)

        model.loadMoreIfNeeded(current: model.items.last!)
        #expect(model.items.map(\.id) == [5, 4, 3, 2, 1])
        #expect(!model.hasMore)
        #expect(model.selectionID == 5, "pagination keeps the selection")

        model.loadMore()
        #expect(api.calls.filter { call in
            if case .list = call { return true }
            return false
        }.count == 3, "no more reads once hasMore is false")
        #expect(api.calls.contains(.list(filter: .all, query: "", limit: 2, offset: 0)))
        #expect(api.calls.contains(.list(filter: .all, query: "", limit: 2, offset: 2)))
        #expect(api.calls.contains(.list(filter: .all, query: "", limit: 2, offset: 4)))
    }

    @Test func filterAndSearchReloadFromTheStart() {
        api.update {
            $0.items = [item(2, kind: .link, text: "https://example.com"), item(1, text: "hello")]
        }
        let (model, hub) = makeModel(pageSize: 2)
        hub.postStarted()
        model.select(1)

        model.setFilter(.links)
        #expect(model.filter == .links)
        #expect(model.selectionID == 2, "a new filter selects its first item")
        #expect(api.calls.contains(.list(filter: .links, query: "", limit: 2, offset: 0)))

        model.setQuery("hello")
        #expect(model.query == "hello")
        #expect(model.selectionID == 2)
        #expect(api.calls.contains(.list(filter: .links, query: "hello", limit: 2, offset: 0)))

        let callsBefore = api.calls.count
        model.setFilter(.links)
        model.setQuery("hello")
        #expect(api.calls.count == callsBefore, "unchanged filter or query does not reload")
    }

    @Test func eventsReloadSettingsAndHistory() {
        api.update {
            $0.items = [item(1)]
        }
        let (model, hub) = makeModel()
        hub.postStarted()
        #expect(model.items.map(\.id) == [1])

        api.update {
            $0.items = [item(2), item(1)]
            $0.settings = ClipboardHistorySettings(enabled: false, excludeOtpCodes: false, unpinnedLimit: 20)
        }
        hub.post(.clipboard(change: .historyUpdated))
        #expect(model.items.map(\.id) == [2, 1])
        #expect(model.settings?.enabled == false)
        #expect(model.selectionID == 1, "the selection survives when its item remains")

        api.update {
            $0.items = [item(3)]
        }
        hub.post(.resync(feature: .clipboard))
        #expect(model.items.map(\.id) == [3])
        #expect(model.selectionID == 3)

        api.update {
            $0.items = [item(4)]
        }
        hub.post(.phoneSession(connected: true, failure: nil))
        #expect(model.items.map(\.id) == [4])

        api.update {
            $0.items = [item(5)]
        }
        hub.post(.phoneChanged)
        #expect(model.items.map(\.id) == [5])

        api.update {
            $0.listError = .NotStarted
            $0.error = .NotStarted
        }
        hub.post(.accountRemoved)
        #expect(!model.isAvailable)
        #expect(model.items.isEmpty)

        let callsBefore = api.calls.count
        hub.post(.clipboard(change: .announced(content: .text)))
        #expect(api.calls.count == callsBefore)
    }

    @Test func pinDeleteClearAndRestoreCallTheApiAndReload() {
        api.update {
            $0.items = [item(3), item(2), item(1)]
        }
        let (model, hub) = makeModel()
        hub.postStarted()

        #expect(model.togglePin(model.items[1]))
        #expect(api.calls.contains(.togglePin(2)))
        #expect(model.items[1].isPinned)

        model.select(3)
        model.delete(model.items[0])
        #expect(api.calls.contains(.delete(3)))
        #expect(model.items.map(\.id) == [2, 1])
        #expect(model.selectionID == 2, "deleting the selected item selects the first remaining one")

        model.clearUnpinned()
        #expect(api.calls.contains(.clearUnpinned))
        #expect(model.items.map(\.id) == [2])

        #expect(model.restore(model.items[0]))
        #expect(api.calls.contains(.restore(2)))

        api.update {
            $0.error = .Internal(message: "boom")
        }
        #expect(!model.restore(model.items[0]))
        #expect(model.failure != nil)
        model.clearFailure()
        #expect(model.failure == nil)

        model.select(2)
        #expect(!model.copySelected(), "a failed restore does not close the shelf")
        #expect(model.failure != nil)
    }

    @Test func keyboardNavigationAndSelectedActions() {
        api.update {
            $0.items = [item(3), item(2), item(1)]
        }
        let (model, hub) = makeModel()
        hub.postStarted()

        #expect(model.selectedItem?.id == 3)
        model.selectNext()
        #expect(model.selectionID == 2)
        model.selectNext()
        #expect(model.selectionID == 1)
        model.selectNext()
        #expect(model.selectionID == 1, "the selection stops at the last card")
        model.selectPrevious()
        #expect(model.selectionID == 2)

        #expect(model.copySelected())
        #expect(api.calls.contains(.restore(2)))

        #expect(model.togglePinSelected())
        #expect(api.calls.contains(.togglePin(2)))
        #expect(model.selectedItem?.isPinned == true)

        model.deleteSelected()
        #expect(api.calls.contains(.delete(2)))
        #expect(model.items.map(\.id) == [3, 1])
        #expect(model.selectionID == 3)

        #expect(model.togglePinSelected(), "pins the newly selected card")
        model.clearUnpinned()
        #expect(model.items.map(\.id) == [3], "clear removes the unpinned cards but never a pinned one")
    }

    @Test func settingsChangesAreClampedAndFailuresAreReported() {
        let (model, hub) = makeModel()
        hub.postStarted()
        #expect(model.settingsAvailable)

        model.setHistoryEnabled(false)
        #expect(model.settings?.enabled == false)
        #expect(api.calls.contains(.setHistorySettings(enabled: false, excludeOtpCodes: true, unpinnedLimit: 100)))

        model.setExcludeOtpCodes(false)
        #expect(model.settings?.excludeOtpCodes == false)
        #expect(api.calls.contains(.setHistorySettings(enabled: false, excludeOtpCodes: false, unpinnedLimit: 100)))

        model.setUnpinnedLimit(5)
        #expect(model.settings?.unpinnedLimit == 20, "the engine clamps the limit")

        let before = model.settings
        api.update {
            $0.error = .Internal(message: "boom")
        }
        model.setHistoryEnabled(true)
        #expect(model.settings == before)
        #expect(model.failure != nil)
    }

    @Test func openingThePanelRefreshesAndFocusesSearch() {
        api.update {
            $0.items = [item(1)]
        }
        let (model, hub) = makeModel()
        hub.postStarted()
        var shown = 0
        model.presentPanel = { shown += 1 }
        model.showPanel()
        #expect(shown == 1)

        api.update {
            $0.items = [item(2), item(1)]
        }
        let focus = model.focusRequest
        model.panelOpened()
        #expect(model.focusRequest == focus + 1)
        #expect(model.items.map(\.id) == [2, 1])
    }
}

private final class ClipboardApiFake: ClipboardApiProtocol, @unchecked Sendable {
    enum Call: Equatable {
        case list(filter: ClipboardHistoryFilter, query: String, limit: UInt32, offset: UInt32)
        case togglePin(Int64)
        case delete(Int64)
        case clearUnpinned
        case restore(Int64)
        case historySettings
        case setHistorySettings(enabled: Bool, excludeOtpCodes: Bool, unpinnedLimit: UInt32)
    }

    struct Store {
        var items: [ClipboardHistoryItem] = []
        var settings = ClipboardHistorySettings(enabled: true, excludeOtpCodes: true, unpinnedLimit: 100)
        var error: FeatureApiError?
        var listError: FeatureApiError?
        var calls: [Call] = []
    }

    private let lock = NSLock()
    private var store = Store()

    func update(_ change: (inout Store) -> Void) {
        lock.withLock { change(&store) }
    }

    var calls: [Call] {
        lock.withLock { store.calls }
    }

    private func record(_ call: Call) throws {
        let error: FeatureApiError? = lock.withLock {
            store.calls.append(call)
            return store.error
        }
        if let error { throw error }
    }

    func globalSwitch() throws -> Bool {
        try record(.historySettings)
        return true
    }

    func phoneState() throws -> ClipboardPhoneState? {
        nil
    }

    func setGlobalSwitch(enabled: Bool) throws {}

    func setPhoneToggle(enabled: Bool) throws {}

    func listHistory(
        filter: ClipboardHistoryFilter,
        query: String,
        limit: UInt32,
        offset: UInt32
    ) throws -> [ClipboardHistoryItem] {
        let result: Result<[ClipboardHistoryItem], FeatureApiError> = lock.withLock {
            store.calls.append(.list(filter: filter, query: query, limit: limit, offset: offset))
            if let error = store.listError ?? store.error {
                return .failure(error)
            }
            let start = min(Int(offset), store.items.count)
            let end = min(store.items.count, start + Int(limit))
            return .success(Array(store.items[start..<end]))
        }
        return try result.get()
    }

    func togglePin(id: Int64) throws -> Bool {
        try record(.togglePin(id))
        return try lock.withLock {
            guard let index = store.items.firstIndex(where: { $0.id == id }) else {
                throw FeatureApiError.UnknownItem(what: "clipboard history item")
            }
            store.items[index].isPinned.toggle()
            return store.items[index].isPinned
        }
    }

    func deleteHistoryItem(id: Int64) throws {
        try record(.delete(id))
        try lock.withLock {
            guard store.items.contains(where: { $0.id == id }) else {
                throw FeatureApiError.UnknownItem(what: "clipboard history item")
            }
            store.items.removeAll { $0.id == id }
        }
    }

    func clearUnpinnedHistory() throws -> UInt32 {
        try record(.clearUnpinned)
        let cleared = lock.withLock { () -> UInt32 in
            let count = store.items.filter { !$0.isPinned }.count
            store.items.removeAll { !$0.isPinned }
            return UInt32(count)
        }
        return cleared
    }

    func restoreHistoryItem(id: Int64) throws {
        try record(.restore(id))
        try lock.withLock {
            guard store.items.contains(where: { $0.id == id }) else {
                throw FeatureApiError.UnknownItem(what: "clipboard history item")
            }
        }
    }

    func historySettings() throws -> ClipboardHistorySettings {
        try record(.historySettings)
        return lock.withLock { store.settings }
    }

    func setHistorySettings(
        enabled: Bool,
        excludeOtpCodes: Bool,
        unpinnedLimit: UInt32
    ) throws -> ClipboardHistorySettings {
        try record(.setHistorySettings(enabled: enabled, excludeOtpCodes: excludeOtpCodes, unpinnedLimit: unpinnedLimit))
        let clamped = min(max(unpinnedLimit, 20), 500)
        let settings = ClipboardHistorySettings(
            enabled: enabled,
            excludeOtpCodes: excludeOtpCodes,
            unpinnedLimit: clamped
        )
        lock.withLock { store.settings = settings }
        return settings
    }
}
