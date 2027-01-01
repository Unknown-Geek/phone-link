import Foundation
import Testing
import PhoneLinkEngine
@testable import PhoneLinkKit

@MainActor
@Suite struct FileTransferModelTests {
    private let api = FileTransferApiFake()
    private let hub = EngineEventHub()
    private let opened = OpenedURLs()
    private let model: FileTransferModel

    init() {
        let opened = opened
        model = FileTransferModel(
            api: api,
            hub: hub,
            open: { opened.opened.append($0) },
            reveal: { opened.revealed.append($0) }
        )
    }

    private static func settings(
        capable: Bool = true,
        offered: Bool = true,
        share: Bool = true,
        folderShown: Bool = false
    ) -> FileTransferSettings {
        FileTransferSettings(
            shareCapable: capable,
            shareToggleShown: capable,
            shareEnabled: share,
            offeredAsSendTarget: offered,
            folderSettingShown: folderShown,
            receivedFilesFolder: "/Users/u/Downloads/Mobile Devices"
        )
    }

    @Test func theSettingsLoadOnStartAndOnEveryChange() {
        hub.postStarted()
        #expect(model.settings == nil)
        #expect(!model.canSend)
        #expect(model.sendUnavailableReason != nil)

        api.update { $0.settings = .success(Self.settings()) }
        hub.postStarted()
        #expect(model.canSend && model.showsShareToggle && model.shareEnabled && !model.showsFolderSetting)
        #expect(model.sendUnavailableReason == nil)

        api.update { $0.settings = .success(Self.settings(capable: false, offered: false)) }
        hub.post(.fileTransfer(change: .changed))
        #expect(!model.canSend && !model.showsShareToggle)
        #expect(model.sendUnavailableReason?.contains("can't receive") == true)

        api.update { $0.settings = .success(Self.settings(offered: false, share: false, folderShown: true)) }
        hub.post(.resync(feature: .fileTransfer))
        #expect(model.sendUnavailableReason?.contains("turned off") == true)
        #expect(model.showsFolderSetting)
        #expect(model.receivedFilesFolder?.path == "/Users/u/Downloads/Mobile Devices")

        hub.post(.accountRemoved)
        #expect(model.settings == nil)
    }

    @Test func theToggleAndTheFolderWriteAndReadBack() {
        api.update { $0.settings = .success(Self.settings()) }
        hub.postStarted()

        model.shareEnabled = false
        model.changeReceivedFilesFolder(to: URL(fileURLWithPath: "/tmp/received", isDirectory: true))
        #expect(api.shareWrites == [false])
        #expect(api.folderWrites == ["/tmp/received"])

        api.update { $0.setError = .Store(message: "disk") }
        model.shareEnabled = true
        #expect(model.failure?.title == "Couldn't Change the Setting")
    }

    @Test func aWindowSendReportsItsOutcome() async {
        api.update {
            $0.settings = .success(Self.settings())
            $0.sendResult = .success(.sent(count: 2))
        }
        hub.postStarted()
        model.sendFromWindow([URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")])
        await model.sending?.value
        #expect(api.sends.map(\.paths) == [["/tmp/a", "/tmp/b"]])
        #expect(api.sends.map(\.origin) == [.window])
        #expect(model.outcome == FileTransferModel.Outcome(title: "Sent", message: "2 files sent to your phone.", succeeded: true, needsPermission: false))

        api.update { $0.sendResult = .success(.failed(failure: .permissionRequired, message: "x")) }
        model.sendFromWindow([URL(fileURLWithPath: "/tmp/a")])
        await model.sending?.value
        #expect(model.outcome?.needsPermission == true)

        api.update { $0.sendResult = .success(.failed(failure: .failed, message: "the transfer channel closed")) }
        model.sendFromWindow([URL(fileURLWithPath: "/tmp/a")])
        await model.sending?.value
        #expect(model.outcome?.message == "The transfer channel closed.")
    }

    @Test func theProgressAndTheStatusFollowTheTransfers() {
        api.update {
            $0.settings = .success(Self.settings())
            $0.transfers = FileTransfers(
                send: FileSendProgress(phase: .sending, fileNames: ["a"], bytesDone: 25, bytesTotal: 100),
                receive: FileReceiveProgress(starting: false, fileNames: ["x.jpg", "y.jpg"], bytesDone: 0, bytesTotal: 10)
            )
        }
        hub.postStarted()
        #expect(model.isSending)
        #expect(model.sendFraction == 0.25)
        #expect(model.receiveStatus == "Receiving 2 files")

        api.update {
            $0.transfers = FileTransfers(
                send: FileSendProgress(phase: .preparing, fileNames: ["a"], bytesDone: 0, bytesTotal: 100),
                receive: nil
            )
        }
        hub.post(.fileTransfer(change: .changed))
        #expect(model.sendFraction == nil)
        #expect(model.sendStatus == "Waiting for your phone…")
        #expect(model.receiveStatus == nil)
    }

    @Test func aReceivedNotificationOpensTheFileOrTheFolder() {
        hub.post(.fileTransfer(change: .openFile(path: "/d/a.jpg")))
        hub.post(.fileTransfer(change: .revealInFinder(path: "/d")))
        #expect(opened.opened.map(\.path) == ["/d/a.jpg", "/d"])
    }

    // MARK: - Inbound card

    @Test func aFinishedReceiveShowsExistingFilesAndDismissesAfterSixSeconds() throws {
        let rig = try InboundRig()
        defer { rig.cleanUp() }
        try rig.writeFile("photo.jpg")
        try rig.writeFile("notes.txt")

        rig.beginReceive(["photo.jpg", "notes.txt"])
        #expect(!rig.model.showsInboundBanner)

        rig.finishReceive()
        #expect(rig.model.inboundFiles.map(\.lastPathComponent) == ["photo.jpg", "notes.txt"])
        #expect(rig.model.inboundFile?.lastPathComponent == "photo.jpg")
        #expect(rig.timers.waiting == 1)
        #expect(FileTransferModel.inboundBannerDuration == .seconds(6))

        rig.timers.advance(by: .seconds(5))
        #expect(rig.model.showsInboundBanner)
        rig.timers.advance(by: .seconds(1))
        #expect(!rig.model.showsInboundBanner)
        #expect(rig.model.inboundFiles.isEmpty)
    }

    @Test func hoveringPausesDismissalAndLeavingRestartsIt() throws {
        let rig = try InboundRig()
        defer { rig.cleanUp() }
        try rig.writeFile("a.txt")
        rig.beginReceive(["a.txt"])
        rig.finishReceive()
        #expect(rig.timers.waiting == 1)

        rig.model.setInboundBannerHovered(true)
        rig.model.setInboundBannerHovered(true)
        #expect(rig.model.isInboundBannerHovered)
        #expect(rig.timers.waiting == 0)
        rig.timers.advance(by: .seconds(30))
        #expect(rig.model.showsInboundBanner)

        rig.model.setInboundBannerHovered(false)
        #expect(!rig.model.isInboundBannerHovered)
        #expect(rig.timers.waiting == 1)
        rig.timers.advance(by: .seconds(5))
        #expect(rig.model.showsInboundBanner)
        rig.timers.advance(by: .seconds(1))
        #expect(!rig.model.showsInboundBanner)
    }

    @Test func onlyRegularFilesOnDiskShowInTheCard() throws {
        let rig = try InboundRig()
        defer { rig.cleanUp() }
        try rig.writeFile("keep.txt")
        try FileManager.default.createDirectory(
            at: rig.folder.appendingPathComponent("folder.txt"),
            withIntermediateDirectories: true
        )

        rig.beginReceive(["missing.txt", "folder.txt", "keep.txt", "keep.txt"])
        rig.finishReceive()
        #expect(rig.model.inboundFiles.map(\.lastPathComponent) == ["keep.txt"])

        rig.model.dismissInboundBanner()
        rig.beginReceive(["missing.txt"])
        rig.finishReceive()
        #expect(!rig.model.showsInboundBanner)
        #expect(rig.timers.waiting == 0)
    }

    @Test func actionsCallTheirHandlersAndDismiss() throws {
        let rig = try InboundRig()
        defer { rig.cleanUp() }
        try rig.writeFile("a.txt")

        rig.model.copyInboundFile()
        rig.model.revealInboundFile()
        rig.model.openInboundFile()
        #expect(rig.recorder.copied.isEmpty && rig.recorder.revealed.isEmpty && rig.recorder.opened.isEmpty)

        rig.beginReceive(["a.txt"])
        rig.finishReceive()
        rig.model.copyInboundFile()
        #expect(rig.recorder.copied.map(\.lastPathComponent) == ["a.txt"])
        #expect(!rig.model.showsInboundBanner)
        #expect(rig.timers.waiting == 0)

        rig.beginReceive(["a.txt"])
        rig.finishReceive()
        rig.model.revealInboundFile()
        #expect(rig.recorder.revealed.map(\.lastPathComponent) == ["a.txt"])
        #expect(!rig.model.showsInboundBanner)

        rig.beginReceive(["a.txt"])
        rig.finishReceive()
        rig.model.openInboundFile()
        #expect(rig.recorder.opened.map(\.lastPathComponent) == ["a.txt"])
        #expect(!rig.model.showsInboundBanner)

        rig.beginReceive(["a.txt"])
        rig.finishReceive()
        rig.model.dismissInboundBanner()
        #expect(!rig.model.showsInboundBanner)
        #expect(rig.timers.waiting == 0)
    }

    @Test func aNewReceiveReplacesTheCardAndRestartsItsCountdown() throws {
        let rig = try InboundRig()
        defer { rig.cleanUp() }
        try rig.writeFile("a.txt")
        try rig.writeFile("b.txt")
        rig.beginReceive(["a.txt"])
        rig.finishReceive()
        rig.timers.advance(by: .seconds(4))
        #expect(rig.timers.waiting == 1)

        rig.beginReceive(["b.txt"])
        rig.finishReceive()
        #expect(rig.model.inboundFiles.map(\.lastPathComponent) == ["b.txt"])
        #expect(rig.timers.waiting == 1)
        rig.timers.advance(by: .seconds(3))
        #expect(rig.model.showsInboundBanner)
        rig.timers.advance(by: .seconds(3))
        #expect(!rig.model.showsInboundBanner)
    }

    @Test func unlinkingResetsTheTrackedReceiveWithoutShowingTheCard() throws {
        let rig = try InboundRig()
        defer { rig.cleanUp() }
        try rig.writeFile("a.txt")
        rig.beginReceive(["a.txt"])
        rig.api.update {
            $0.settings = .failure(.NoPhone)
            $0.transfers = FileTransfers(send: nil, receive: nil)
        }
        rig.hub.post(.phoneUnlinked)
        #expect(!rig.model.showsInboundBanner)

        rig.finishReceive()
        #expect(!rig.model.showsInboundBanner)
    }
}

@MainActor
private final class InboundRecorder {
    var opened: [URL] = []
    var revealed: [URL] = []
    var copied: [URL] = []
}

@MainActor
private final class InboundRig {
    let folder: URL
    let api: FileTransferApiFake
    let hub: EngineEventHub
    let timers: ManualTimers
    let recorder: InboundRecorder
    let model: FileTransferModel

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("InboundFileBannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let api = FileTransferApiFake()
        let hub = EngineEventHub()
        let timers = ManualTimers()
        let recorder = InboundRecorder()

        self.folder = folder
        self.api = api
        self.hub = hub
        self.timers = timers
        self.recorder = recorder

        api.update {
            $0.settings = .success(FileTransferSettings(
                shareCapable: true,
                shareToggleShown: true,
                shareEnabled: true,
                offeredAsSendTarget: true,
                folderSettingShown: false,
                receivedFilesFolder: folder.path
            ))
        }
        model = FileTransferModel(
            api: api,
            hub: hub,
            open: { recorder.opened.append($0) },
            reveal: { recorder.revealed.append($0) },
            timers: timers,
            copyFile: { recorder.copied.append($0) }
        )
        hub.postStarted()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    func writeFile(_ name: String) throws {
        try Data("file".utf8).write(to: folder.appendingPathComponent(name))
    }

    func beginReceive(_ names: [String]) {
        api.update {
            $0.transfers = FileTransfers(
                send: nil,
                receive: FileReceiveProgress(starting: false, fileNames: names, bytesDone: 0, bytesTotal: 100)
            )
        }
        hub.post(.fileTransfer(change: .changed))
    }

    func finishReceive() {
        api.update { $0.transfers = FileTransfers(send: nil, receive: nil) }
        hub.post(.fileTransfer(change: .changed))
    }
}

@MainActor
private final class OpenedURLs {
    var opened: [URL] = []
    var revealed: [URL] = []
}

private final class FileTransferApiFake: FileTransferApiProtocol, @unchecked Sendable {
    struct Store {
        var settings: Result<FileTransferSettings, FeatureApiError> = .failure(.NotStarted)
        var transfers = FileTransfers(send: nil, receive: nil)
        var setError: FeatureApiError?
        var shareWrites: [Bool] = []
        var folderWrites: [String] = []
        var sendResult: Result<FileSendResult, FeatureApiError> = .success(.sent(count: 1))
        var sends: [(paths: [String], origin: FileSendOrigin)] = []
        var cancels = 0
        var permission: Result<FilePermissionResult, FeatureApiError> = .success(.granted)
    }

    private let lock = NSLock()
    private var store = Store()

    func update(_ change: (inout Store) -> Void) {
        lock.withLock { change(&store) }
    }

    var shareWrites: [Bool] { lock.withLock { store.shareWrites } }
    var folderWrites: [String] { lock.withLock { store.folderWrites } }
    var sends: [(paths: [String], origin: FileSendOrigin)] { lock.withLock { store.sends } }

    func settings() throws -> FileTransferSettings {
        try lock.withLock { store.settings }.get()
    }

    func transfers() throws -> FileTransfers {
        lock.withLock { store.transfers }
    }

    func setShareEnabled(on: Bool) throws {
        let error: FeatureApiError? = lock.withLock {
            if store.setError == nil { store.shareWrites.append(on) }
            return store.setError
        }
        if let error { throw error }
    }

    func setReceivedFilesFolder(path: String) throws {
        let error: FeatureApiError? = lock.withLock {
            if store.setError == nil { store.folderWrites.append(path) }
            return store.setError
        }
        if let error { throw error }
    }

    func send(paths: [String], origin: FileSendOrigin) async throws -> FileSendResult {
        try lock.withLock {
            store.sends.append((paths, origin))
            return store.sendResult
        }.get()
    }

    func cancelSend() throws {
        lock.withLock { store.cancels += 1 }
    }

    func requestPermission() async throws -> FilePermissionResult {
        try lock.withLock { store.permission }.get()
    }
}
