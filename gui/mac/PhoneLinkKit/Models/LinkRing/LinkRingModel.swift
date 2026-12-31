import Foundation
import Observation
import PhoneLinkEngine

private let log = AppLog(category: "link-ring")

/// The five fixed segments of the Link Ring, clockwise from the top.
public enum LinkRingZone: String, CaseIterable, Identifiable, Sendable {
    case sendNow
    case collectTray
    case favorites
    case notifications
    case quickActions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sendNow: String(localized: "Send Now")
        case .collectTray: String(localized: "Collect Tray")
        case .favorites: String(localized: "Favorites")
        case .notifications: String(localized: "Notifications")
        case .quickActions: String(localized: "Quick Actions")
        }
    }

    public var symbol: String {
        switch self {
        case .sendNow: "arrow.up.doc.fill"
        case .collectTray: "tray.and.arrow.down.fill"
        case .favorites: "pin.fill"
        case .notifications: "bell.fill"
        case .quickActions: "bolt.fill"
        }
    }
}

/// What the card beside the ring shows.
public enum LinkRingDetail: Equatable, Sendable {
    case collectionTray
    case favorites
    case notifications
    case quickActions
}

/// What asked the ring to close.
public enum LinkRingDismissCause: Equatable, Sendable {
    case escape
    case clickOutside
    case hotkey
}

/// The pinned clipboard items the Link Ring's Clipboard Favorites shows and restores.
@MainActor
public protocol LinkRingClipboardProviding: AnyObject {
    var pinnedItems: [ClipboardHistoryItem] { get }
    var failure: String? { get }
    func refreshPinnedItems()
    @discardableResult func restore(_ item: ClipboardHistoryItem) -> Bool
}

/// What the Link Ring needs from file transfer: sending files and the progress of a send.
@MainActor
public protocol LinkRingFileSending: AnyObject {
    var canSend: Bool { get }
    var sendUnavailableReason: String? { get }
    var isSending: Bool { get }
    var sendFraction: Double? { get }
    @discardableResult func sendFromOutside(_ files: [URL]) -> Task<Void, Never>
}

extension ClipboardShelfModel: LinkRingClipboardProviding {}
extension FileTransferModel: LinkRingFileSending {}

/// The Link Ring's state: the temporary collection tray, the pinned clipboard favorites, the open
/// card, drag-hover and dismissal rules, and dropped image files. The tray is never persisted and is
/// cleared on quit.
@MainActor
@Observable
public final class LinkRingModel {
    /// Whether the ring is showing.
    public private(set) var isPresented = false
    /// The card beside the ring, if one is open.
    public private(set) var detail: LinkRingDetail?
    /// Files collected in the temporary tray, in the order they were dropped; unique by path.
    public private(set) var stagedFiles: [URL] = []
    /// The pinned clipboard items shown by Clipboard Favorites.
    public private(set) var favoriteItems: [ClipboardHistoryItem] = []
    /// Why the last action failed, for the ring and its cards.
    public private(set) var failure: String?
    /// The zones a file drag is hovering over.
    public private(set) var hoveredZones: Set<LinkRingZone> = []

    /// Shows the ring (set by the app).
    @ObservationIgnored public var presentPanel: () -> Void = {}
    /// Hides the ring (set by the app).
    @ObservationIgnored public var dismissPanel: () -> Void = {}

    @ObservationIgnored private let clipboard: any LinkRingClipboardProviding
    @ObservationIgnored private let sender: any LinkRingFileSending
    @ObservationIgnored private let temporaryDirectory: URL?
    @ObservationIgnored private var temporaryFiles: Set<URL> = []
    @ObservationIgnored private var temporaryOrder: [URL] = []

    /// The most temporary dropped-image files kept at once.
    private static let temporaryFileLimit = 100

    public init(
        clipboard: any LinkRingClipboardProviding,
        fileTransfer: any LinkRingFileSending,
        hub: EngineEventHub? = nil,
        temporaryDirectory: URL? = nil
    ) {
        self.clipboard = clipboard
        sender = fileTransfer
        self.temporaryDirectory = temporaryDirectory ?? Self.defaultTemporaryDirectory()
        cleanupStaleTemporaryFiles()

        hub?.onEvent { [weak self] event in
            switch event {
            case .clipboard(.historyUpdated), .resync(feature: .clipboard), .phoneSession, .phoneChanged,
                 .accountRemoved, .phoneUnlinked:
                guard let self, self.isPresented else { return }
                self.refreshFavorites()
            default:
                break
            }
        }
    }

    // MARK: - Presentation

    /// A file drag is hanging over a drop zone; dismissal waits until it leaves.
    public var isDragHovering: Bool { !hoveredZones.isEmpty }

    /// A card is open beside the ring; an outside click leaves the ring up.
    public var hasOpenDetail: Bool { detail != nil }

    public var canSend: Bool { sender.canSend }
    public var sendUnavailableReason: String? { sender.sendUnavailableReason }
    public var isSending: Bool { sender.isSending }
    public var sendFraction: Double? { sender.sendFraction }

    /// Opens the ring at the pointer with no card open.
    public func show() {
        refreshFavorites()
        failure = nil
        detail = nil
        hoveredZones = []
        isPresented = true
        presentPanel()
    }

    /// The hotkey toggles the ring: it closes even while a card is open or a drag is hovering.
    public func toggleFromHotKey() {
        if isPresented {
            requestDismiss(.hotkey)
        } else {
            show()
        }
    }

    /// Handles Escape, an outside click or the hotkey; returns whether the ring itself closed.
    @discardableResult
    public func requestDismiss(_ cause: LinkRingDismissCause) -> Bool {
        guard isPresented else { return false }
        switch cause {
        case .hotkey:
            dismiss()
            return true
        case .escape:
            if detail != nil {
                detail = nil
                return false
            }
            guard !isDragHovering else { return false }
            dismiss()
            return true
        case .clickOutside:
            guard detail == nil, !isDragHovering else { return false }
            dismiss()
            return true
        }
    }

    private func dismiss() {
        isPresented = false
        detail = nil
        hoveredZones = []
        failure = nil
        dismissPanel()
    }

    /// Closes the ring without going through the dismissal rules (the panel was closed externally).
    public func panelClosed() {
        isPresented = false
        detail = nil
        hoveredZones = []
    }

    /// A segment was clicked: the card segments toggle their card; Send Now is a drop zone.
    public func activate(_ zone: LinkRingZone) {
        switch zone {
        case .sendNow:
            break
        case .collectTray:
            toggleDetail(.collectionTray)
        case .favorites:
            toggleDetail(.favorites)
            if detail == .favorites {
                refreshFavorites()
            }
        case .notifications:
            toggleDetail(.notifications)
        case .quickActions:
            toggleDetail(.quickActions)
        }
    }

    /// Opens or closes a card.
    public func toggleDetail(_ target: LinkRingDetail) {
        detail = detail == target ? nil : target
    }

    public func clearFailure() {
        failure = nil
    }

    // MARK: - Drag hover

    public func setDragHovering(_ zone: LinkRingZone, _ hovering: Bool) {
        if hovering {
            hoveredZones.insert(zone)
        } else {
            hoveredZones.remove(zone)
        }
    }

    // MARK: - Drops and the collection tray

    /// Drops files on a zone: Send Now sends at once; Collect Tray stages them; the others ignore.
    public func handleDrop(_ urls: [URL], to zone: LinkRingZone) {
        switch zone {
        case .sendNow:
            sendNow(urls)
        case .collectTray:
            stage(urls)
        case .favorites, .notifications, .quickActions:
            removeTemporaryFiles(urls.filter(\.isFileURL))
        }
    }

    /// Sends files dropped on Send Now, reporting why when the phone cannot take them.
    @discardableResult
    public func sendNow(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return false }
        guard sender.canSend else {
            failure = sender.sendUnavailableReason ?? String(localized: "Phone Link isn't connected to your phone yet.")
            removeTemporaryFiles(files)
            return false
        }
        failure = nil
        dispatch(files)
        return true
    }

    /// Appends files not already staged, unique by standardized path; returns how many were added.
    @discardableResult
    public func stage(_ urls: [URL]) -> Int {
        var added = 0
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL.path
            guard !stagedFiles.contains(where: { $0.standardizedFileURL.path == path }) else { continue }
            stagedFiles.append(url)
            added += 1
        }
        return added
    }

    /// Removes one staged file and deletes its temporary copy, if the ring made one.
    public func removeStagedFile(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard let index = stagedFiles.firstIndex(where: { $0.standardizedFileURL.path == path }) else { return }
        let removed = stagedFiles.remove(at: index)
        removeTemporaryFiles([removed])
    }

    /// Empties the tray, deleting any temporary copies the ring staged.
    public func clearStagedFiles() {
        let removed = stagedFiles
        stagedFiles = []
        removeTemporaryFiles(removed)
    }

    /// Sends every staged file in one batch and empties the tray once the send is under way.
    @discardableResult
    public func sendAllStaged() -> Bool {
        guard !stagedFiles.isEmpty else { return false }
        guard sender.canSend else {
            failure = sender.sendUnavailableReason ?? String(localized: "Phone Link isn't connected to your phone yet.")
            return false
        }
        let files = stagedFiles
        failure = nil
        stagedFiles = []
        dispatch(files)
        return true
    }

    private func dispatch(_ files: [URL]) {
        let task = sender.sendFromOutside(files)
        let temporary = files.filter { temporaryFiles.contains($0) }
        guard !temporary.isEmpty else { return }
        Task { [weak self] in
            _ = await task.value
            self?.removeTemporaryFiles(temporary)
        }
    }

    // MARK: - Favorites

    /// Rereads the pinned clipboard items.
    public func refreshFavorites() {
        clipboard.refreshPinnedItems()
        favoriteItems = clipboard.pinnedItems
    }

    /// Copies a pinned item back to this Mac's clipboard and closes the ring.
    @discardableResult
    public func copyFavorite(_ item: ClipboardHistoryItem) -> Bool {
        guard clipboard.restore(item) else {
            failure = clipboard.failure ?? String(localized: "Couldn't Copy the Item")
            return false
        }
        requestDismiss(.hotkey)
        return true
    }

    // MARK: - Temporary dropped images

    /// Writes image data dragged from a browser to a temporary file the send can read; `nil` when
    /// the file could not be written.
    public func makeTemporaryImageFile(data: Data, suggestedName: String? = nil) -> URL? {
        guard let directory = temporaryDirectory, !data.isEmpty else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let ext = Self.imageExtension(for: data, suggestedName: suggestedName)
            let url = directory.appendingPathComponent("link-ring-\(UUID().uuidString).\(ext)")
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            trackTemporaryFile(url)
            return url
        } catch {
            log.error("dropped image not written: \(error: error)")
            return nil
        }
    }

    /// Deletes every temporary dropped-image file and empties the tray; called when the app quits.
    public func cleanupTemporaryFiles() {
        clearStagedFiles()
        let remaining = temporaryOrder
        temporaryFiles.removeAll()
        temporaryOrder.removeAll()
        for url in remaining {
            deleteFile(url)
        }
    }

    private func trackTemporaryFile(_ url: URL) {
        temporaryFiles.insert(url)
        temporaryOrder.append(url)
        while temporaryOrder.count > Self.temporaryFileLimit {
            guard let index = temporaryOrder.firstIndex(where: { !stagedFiles.contains($0) }) else { break }
            let oldest = temporaryOrder.remove(at: index)
            if temporaryFiles.remove(oldest) != nil {
                deleteFile(oldest)
            }
        }
    }

    private func removeTemporaryFiles(_ urls: [URL]) {
        for url in urls where temporaryFiles.remove(url) != nil {
            temporaryOrder.removeAll { $0 == url }
            deleteFile(url)
        }
    }

    private func deleteFile(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            // Already gone.
        } catch {
            log.error("temporary dropped file not deleted: \(error: error)")
        }
    }

    /// Removes any temporary files left by an earlier run.
    private func cleanupStaleTemporaryFiles() {
        guard let directory = temporaryDirectory else { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix("link-ring-") {
            deleteFile(directory.appendingPathComponent(name))
        }
    }

    private static func defaultTemporaryDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LinkRing", isDirectory: true)
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "tiff", "tif", "heic", "heif", "webp", "bmp",
    ]

    private static func imageExtension(for data: Data, suggestedName: String?) -> String {
        if let suggestedName {
            let ext = (suggestedName as NSString).pathExtension.lowercased()
            if imageExtensions.contains(ext) {
                return ext
            }
        }
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if bytes.count >= 12, String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" { return "webp" }
        if bytes.count >= 12, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" { return "heic" }
        return "png"
    }
}
