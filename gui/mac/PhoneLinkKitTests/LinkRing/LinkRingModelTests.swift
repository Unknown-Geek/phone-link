import Foundation
import PhoneLinkEngine
import Testing
@testable import PhoneLinkKit

@MainActor
@Suite struct LinkRingModelTests {
    private let clipboard = LinkRingClipboardFake()
    private let sender = LinkRingSenderFake()

    private func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LinkRingTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeModel(directory: URL? = nil, hub: EngineEventHub? = nil) -> LinkRingModel {
        LinkRingModel(
            clipboard: clipboard,
            fileTransfer: sender,
            hub: hub,
            temporaryDirectory: directory ?? makeTemporaryDirectory()
        )
    }

    private func clipboardItem(_ id: Int64, pinned: Bool = true) -> ClipboardHistoryItem {
        ClipboardHistoryItem(
            id: id,
            createdAtMs: 1_000 * id,
            origin: .local,
            phoneId: nil,
            kind: .text,
            contentHash: "hash-\(id)",
            textContent: "pinned \(id)",
            htmlContent: nil,
            imagePath: nil,
            sourceAppBundleId: "com.apple.TextEdit",
            sourceAppName: "TextEdit",
            isPinned: pinned
        )
    }

    @Test func stagingAppendsUniqueFilesFromDifferentFolders() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(directory: directory)
        let a = URL(fileURLWithPath: "/tmp/folder-a/a.txt")
        let b = URL(fileURLWithPath: "/tmp/folder-b/b.txt")
        let c = URL(fileURLWithPath: "/tmp/folder-c/c.txt")

        #expect(model.stage([a]) == 1)
        #expect(model.stage([b]) == 1)
        #expect(model.stage([c]) == 1)
        #expect(model.stagedFiles == [a, b, c])

        #expect(model.stage([a, b]) == 0)
        let equivalent = URL(fileURLWithPath: "/tmp/folder-a/./a.txt")
        #expect(model.stage([equivalent, URL(string: "https://example.com/image.png")!]) == 0)
        #expect(model.stagedFiles == [a, b, c])

        model.handleDrop([b], to: .collectTray)
        #expect(model.stagedFiles == [a, b, c], "a drop on Collect Tray stages without sending")
        #expect(sender.sent.isEmpty)
    }

    @Test func removeAndClearStagedFiles() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(directory: directory)
        let a = URL(fileURLWithPath: "/tmp/a.txt")
        let b = URL(fileURLWithPath: "/tmp/b.txt")
        let c = URL(fileURLWithPath: "/tmp/c.txt")
        model.stage([a, b, c])

        model.removeStagedFile(b)
        #expect(model.stagedFiles == [a, c])
        model.removeStagedFile(URL(fileURLWithPath: "/tmp/missing.txt"))
        #expect(model.stagedFiles == [a, c])

        model.clearStagedFiles()
        #expect(model.stagedFiles.isEmpty)
    }

    @Test func sendNowDispatchesFilesAndReportsUnavailable() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(directory: directory)
        let a = URL(fileURLWithPath: "/tmp/a.txt")
        let b = URL(fileURLWithPath: "/tmp/b.txt")

        #expect(model.sendNow([a]))
        #expect(sender.sent == [[a]])
        #expect(model.failure == nil)

        sender.canSend = false
        sender.sendUnavailableReason = "Sending files to this phone is turned off in Phone Link Settings."
        #expect(!model.sendNow([b]))
        #expect(sender.sent == [[a]])
        #expect(model.failure == "Sending files to this phone is turned off in Phone Link Settings.")

        sender.canSend = true
        #expect(!model.sendNow([URL(string: "https://example.com")!]))
        #expect(!model.sendNow([]))
        #expect(sender.sent == [[a]])

        model.handleDrop([b], to: .sendNow)
        #expect(sender.sent == [[a], [b]])
        #expect(model.failure == nil)
    }

    @Test func sendAllStagedSendsOneBatchAndEmptiesTheTray() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(directory: directory)
        let a = URL(fileURLWithPath: "/tmp/a.txt")
        let b = URL(fileURLWithPath: "/tmp/b.txt")
        let c = URL(fileURLWithPath: "/tmp/c.txt")
        model.stage([a, b, c])

        sender.canSend = false
        sender.sendUnavailableReason = "Phone Link isn't connected to your phone yet."
        #expect(!model.sendAllStaged())
        #expect(sender.sent.isEmpty)
        #expect(model.stagedFiles == [a, b, c], "a failed send leaves the tray intact")
        #expect(model.failure == "Phone Link isn't connected to your phone yet.")

        sender.canSend = true
        #expect(model.sendAllStaged())
        #expect(sender.sent == [[a, b, c]])
        #expect(model.stagedFiles.isEmpty)
        #expect(model.failure == nil)
        #expect(!model.sendAllStaged(), "an empty tray has nothing to send")
    }

    @Test func temporaryImageFilesAreWrittenAndDeleted() async {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(directory: directory)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])

        let temp = model.makeTemporaryImageFile(data: png, suggestedName: nil)
        #expect(temp?.pathExtension == "png")
        #expect(temp.map { FileManager.default.fileExists(atPath: $0.path) } == true)

        let jpg = model.makeTemporaryImageFile(data: Data([0xFF, 0xD8, 0xFF, 0xE0]), suggestedName: "photo.jpg")
        #expect(jpg?.pathExtension == "jpg")
        #expect(model.makeTemporaryImageFile(data: Data()) == nil)

        model.stage([temp!, jpg!])
        model.removeStagedFile(temp!)
        #expect(!FileManager.default.fileExists(atPath: temp!.path))
        #expect(model.stagedFiles == [jpg!])

        model.cleanupTemporaryFiles()
        #expect(model.stagedFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: jpg!.path))

        let sent = model.makeTemporaryImageFile(data: png)!
        model.stage([sent])
        #expect(model.sendAllStaged())
        #expect(sender.sent.last == [sent])
        #expect(model.stagedFiles.isEmpty)
        await sender.tasks.last?.value
        for _ in 0..<20 where FileManager.default.fileExists(atPath: sent.path) {
            await Task.yield()
        }
        #expect(!FileManager.default.fileExists(atPath: sent.path), "a sent temporary copy is cleaned up")

        sender.canSend = false
        let failed = model.makeTemporaryImageFile(data: png)!
        #expect(!model.sendNow([failed]))
        #expect(!FileManager.default.fileExists(atPath: failed.path), "a rejected drop leaves no temporary copy")

        sender.canSend = true
        let ignored = model.makeTemporaryImageFile(data: png)!
        model.handleDrop([ignored], to: .favorites)
        #expect(!FileManager.default.fileExists(atPath: ignored.path), "a drop on a non-drop zone is deleted")
    }

    @Test func staleTemporaryFilesAreRemovedAtStartup() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stale = directory.appendingPathComponent("link-ring-old.png")
        let kept = directory.appendingPathComponent("unrelated.png")
        try Data([1]).write(to: stale)
        try Data([2]).write(to: kept)

        _ = makeModel(directory: directory)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func favoritesRefreshAndCopyRestoresThenCloses() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = EngineEventHub()
        let model = makeModel(directory: directory, hub: hub)
        var presented = 0
        var dismissed = 0
        model.presentPanel = { presented += 1 }
        model.dismissPanel = { dismissed += 1 }

        let first = clipboardItem(1)
        clipboard.pinnedItems = [first]
        hub.post(.clipboard(change: .historyUpdated))
        #expect(clipboard.refreshCount == 0, "events do not query pinned items while the ring is hidden")
        model.show()
        #expect(presented == 1)
        #expect(clipboard.refreshCount == 1)
        #expect(model.favoriteItems == [first])

        let second = clipboardItem(2)
        clipboard.pinnedItems = [second, first]
        hub.post(.clipboard(change: .historyUpdated))
        #expect(model.favoriteItems == [second, first])

        model.activate(.favorites)
        #expect(model.detail == .favorites)
        #expect(clipboard.refreshCount == 3, "opening Favorites refreshes the pinned list")

        #expect(model.copyFavorite(second))
        #expect(clipboard.restored == [second])
        #expect(!model.isPresented)
        #expect(model.detail == nil)
        #expect(dismissed == 1)

        model.show()
        clipboard.restoreSucceeds = false
        clipboard.failure = "Phone Link couldn't read its saved data."
        #expect(!model.copyFavorite(first))
        #expect(model.isPresented, "a failed copy leaves the ring open")
        #expect(model.failure == "Phone Link couldn't read its saved data.")
        model.clearFailure()
        #expect(model.failure == nil)
    }

    @Test func dismissalRulesRespectDetailsDragHoverAndHotkey() {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(directory: directory)
        var presented = 0
        var dismissed = 0
        model.presentPanel = { presented += 1 }
        model.dismissPanel = { dismissed += 1 }

        #expect(!model.requestDismiss(.escape))
        #expect(!model.requestDismiss(.clickOutside))

        model.show()
        #expect(model.isPresented)
        #expect(presented == 1)

        model.activate(.collectTray)
        #expect(model.detail == .collectionTray)
        #expect(!model.requestDismiss(.clickOutside), "an outside click leaves an open card up")
        #expect(model.isPresented)

        #expect(!model.requestDismiss(.escape), "Escape closes the card first")
        #expect(model.detail == nil)
        #expect(model.isPresented)
        model.activate(.quickActions)
        model.activate(.quickActions)
        #expect(model.detail == nil, "clicking the active segment closes its card")

        model.setDragHovering(.sendNow, true)
        #expect(model.isDragHovering)
        #expect(!model.requestDismiss(.clickOutside), "a drag over a drop zone keeps the ring up")
        #expect(!model.requestDismiss(.escape))
        model.setDragHovering(.sendNow, false)
        #expect(!model.isDragHovering)

        #expect(model.requestDismiss(.clickOutside))
        #expect(!model.isPresented)
        #expect(dismissed == 1)

        model.show()
        model.activate(.notifications)
        model.setDragHovering(.collectTray, true)
        #expect(model.requestDismiss(.hotkey), "the hotkey closes the ring even with a card open or a drag hovering")
        #expect(!model.isPresented)
        #expect(model.detail == nil)
        #expect(dismissed == 2)

        model.toggleFromHotKey()
        #expect(model.isPresented)
        #expect(presented == 3)
        model.toggleFromHotKey()
        #expect(!model.isPresented)
        #expect(dismissed == 3)

        model.show()
        model.activate(.favorites)
        model.panelClosed()
        #expect(!model.isPresented)
        #expect(model.detail == nil)
    }
}

@MainActor
private final class LinkRingClipboardFake: LinkRingClipboardProviding {
    var pinnedItems: [ClipboardHistoryItem] = []
    var failure: String?
    var refreshCount = 0
    var restored: [ClipboardHistoryItem] = []
    var restoreSucceeds = true

    func refreshPinnedItems() {
        refreshCount += 1
    }

    func restore(_ item: ClipboardHistoryItem) -> Bool {
        restored.append(item)
        if !restoreSucceeds {
            return false
        }
        failure = nil
        return true
    }
}

@MainActor
private final class LinkRingSenderFake: LinkRingFileSending {
    var canSend = true
    var sendUnavailableReason: String?
    var isSending = false
    var sendFraction: Double?
    var sent: [[URL]] = []
    var tasks: [Task<Void, Never>] = []

    func sendFromOutside(_ files: [URL]) -> Task<Void, Never> {
        sent.append(files)
        let task = Task {}
        tasks.append(task)
        return task
    }
}
