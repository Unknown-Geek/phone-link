import Foundation
import Testing
@testable import PhoneLinkKit

private func makeShareTestDirectory() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("PhoneShareTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func batchName(_ url: URL) -> String {
    url.lastPathComponent
}

private func fileNames(_ batches: [[URL]]) -> [[String]] {
    batches.map { $0.map(\.lastPathComponent) }
}

@Suite struct PhoneShareQueueTests {
    @Test func stagingCopiesFilesCommitsAndRemovesBatches() throws {
        let root = try makeShareTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PhoneShareQueue(baseDirectory: root.appendingPathComponent("queue", isDirectory: true))

        let sourceFolder = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        let source = sourceFolder.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: source)

        let staging = try queue.makeStagingDirectory()
        #expect(staging.lastPathComponent.hasPrefix(".staging-"))
        #expect(queue.pendingBatches().isEmpty)

        let first = try queue.copyFile(from: source, to: staging)
        let second = try queue.copyFile(from: source, to: staging)
        #expect(first.lastPathComponent == "note.txt")
        #expect(second.lastPathComponent == "note-2.txt")
        #expect(try Data(contentsOf: first) == Data("hello".utf8))

        let written = try queue.writeFile(data: Data("shared".utf8), to: staging, named: "clip.txt")
        #expect(try Data(contentsOf: written) == Data("shared".utf8))

        let directorySource = sourceFolder.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directorySource, withIntermediateDirectories: true)
        #expect(throws: PhoneShareQueueError.notAFile) {
            try queue.copyFile(from: directorySource, to: staging)
        }

        let committed = try queue.commit(staging)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        let batches = queue.pendingBatches()
        #expect(batches.count == 1)
        #expect(batches.first.map { batchName($0.directory) } == batchName(committed))
        #expect(batches.first?.files.map(\.lastPathComponent) == ["clip.txt", "note-2.txt", "note.txt"])

        queue.discardStagingDirectory(try queue.makeStagingDirectory())
        if let batch = batches.first {
            queue.remove(batch)
        }
        #expect(!FileManager.default.fileExists(atPath: committed.path))
        #expect(queue.pendingBatches().isEmpty)
        #expect(PhoneShareQueue.maxItems == 20)
        #expect(PhoneShareQueue.didEnqueueNotification.rawValue.contains(PhoneLinkIdentity.bundleID))
    }

    @Test func batchNamesAreMadeSafeAndUnique() throws {
        let root = try makeShareTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PhoneShareQueue(baseDirectory: root)
        let staging = try queue.makeStagingDirectory()

        #expect(try queue.writeFile(data: Data(), to: staging, named: "..").lastPathComponent == "File")
        #expect(try queue.writeFile(data: Data(), to: staging, named: ".hidden").lastPathComponent == "File.hidden")
        #expect(try queue.writeFile(data: Data(), to: staging, named: "../escape.txt").lastPathComponent == "escape.txt")
        #expect(try queue.writeFile(data: Data(), to: staging, named: "escape.txt").lastPathComponent == "escape-2.txt")
    }

    @Test func batchesListOldestFirstAndStaleCleanupKeepsFreshOnes() throws {
        let root = try makeShareTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PhoneShareQueue(baseDirectory: root)
        let now = Date()

        let newerStaging = try queue.makeStagingDirectory()
        try queue.writeFile(data: Data(), to: newerStaging, named: "new.txt")
        let newer = try queue.commit(newerStaging)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-10)],
            ofItemAtPath: newer.path
        )

        let olderStaging = try queue.makeStagingDirectory()
        try queue.writeFile(data: Data(), to: olderStaging, named: "old.txt")
        let older = try queue.commit(olderStaging)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-120)],
            ofItemAtPath: older.path
        )

        let abandoned = root.appendingPathComponent(".staging-abandoned", isDirectory: true)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-120)],
            ofItemAtPath: abandoned.path
        )

        #expect(queue.pendingBatches().map { batchName($0.directory) } == [batchName(older), batchName(newer)])
        #expect(queue.removeStale(olderThan: 60, now: now) == 2)
        #expect(!FileManager.default.fileExists(atPath: older.path))
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(queue.pendingBatches().map { batchName($0.directory) } == [batchName(newer)])
    }
}

@MainActor
private final class ShareSenderFake: PhoneShareSending {
    var canSend = true
    private(set) var sent: [[URL]] = []
    var waitsForFinish = true
    private var continuations: [CheckedContinuation<Void, Never>] = []

    var waitingSends: Int { continuations.count }

    func sendFromOutside(_ files: [URL]) -> Task<Void, Never> {
        sent.append(files)
        guard waitsForFinish else { return Task {} }
        return Task { @MainActor in
            await withCheckedContinuation { continuation in
                self.continuations.append(continuation)
            }
        }
    }

    func finishWaitingSends() {
        let waiting = continuations
        continuations.removeAll()
        for continuation in waiting {
            continuation.resume()
        }
    }
}

@MainActor
@Suite struct PhoneShareXPCTests {
    private func makeBatch(_ queue: PhoneShareQueue, names: [String], age: TimeInterval) throws -> PhoneShareBatch {
        let staging = try queue.makeStagingDirectory()
        for name in names {
            try queue.writeFile(data: Data(name.utf8), to: staging, named: name)
        }
        let committed = try queue.commit(staging)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(age)],
            ofItemAtPath: committed.path
        )
        let files = names.map { committed.appendingPathComponent($0) }
        return PhoneShareBatch(directory: committed, files: files)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2_000 {
            if condition() { return }
            await Task.yield()
        }
    }

    private func sentBatchNames(_ batches: [[URL]]) -> [String] {
        batches.map { $0.first.map { batchName($0.deletingLastPathComponent()) } ?? "" }
    }

    @Test func batchesWaitUntilSendableAndAreDeletedAfterEachSend() async throws {
        let root = try makeShareTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PhoneShareQueue(baseDirectory: root)
        let first = try makeBatch(queue, names: ["first.txt"], age: -100)
        let second = try makeBatch(queue, names: ["second.txt"], age: -50)
        let sender = ShareSenderFake()
        sender.canSend = false
        let xpc = PhoneShareXPC(queue: queue, sender: sender)

        await xpc.drainPending().value
        #expect(sender.sent.isEmpty)
        #expect(queue.pendingBatches().count == 2)

        sender.canSend = true
        let drain = xpc.drainPending()
        await waitUntil { sender.waitingSends == 1 }
        #expect(fileNames(sender.sent) == [["first.txt"]])
        #expect(sentBatchNames(sender.sent) == [batchName(first.directory)])
        #expect(queue.pendingBatches().count == 2)

        sender.finishWaitingSends()
        await waitUntil { sender.sent.count == 2 }
        #expect(fileNames(sender.sent) == [["first.txt"], ["second.txt"]])
        #expect(sentBatchNames(sender.sent) == [batchName(first.directory), batchName(second.directory)])
        #expect(!FileManager.default.fileExists(atPath: first.directory.path))
        #expect(queue.pendingBatches().map { batchName($0.directory) } == [batchName(second.directory)])

        await waitUntil { sender.waitingSends == 1 }
        sender.finishWaitingSends()
        await drain.value
        #expect(queue.pendingBatches().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: second.directory.path))
    }

    @Test func emptyBatchesAreRemovedWithoutSending() async throws {
        let root = try makeShareTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PhoneShareQueue(baseDirectory: root)
        let empty = try makeBatch(queue, names: [], age: -10)
        let sender = ShareSenderFake()
        let xpc = PhoneShareXPC(queue: queue, sender: sender)

        await xpc.drainPending().value
        #expect(sender.sent.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: empty.directory.path))
        #expect(queue.pendingBatches().isEmpty)
    }

    @Test func engineEventsStartDrainingWaitingBatches() async throws {
        let root = try makeShareTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = PhoneShareQueue(baseDirectory: root)
        let batch = try makeBatch(queue, names: ["waiting.txt"], age: -10)
        let sender = ShareSenderFake()
        sender.canSend = false
        sender.waitsForFinish = false
        let hub = EngineEventHub()
        let xpc = PhoneShareXPC(queue: queue, sender: sender, hub: hub)
        xpc.start()
        defer { xpc.stop() }

        await xpc.drainPending().value
        #expect(sender.sent.isEmpty)

        sender.canSend = true
        hub.post(.resync(feature: .fileTransfer))
        await xpc.drainPending().value
        #expect(fileNames(sender.sent) == [["waiting.txt"]])
        #expect(sentBatchNames(sender.sent) == [batchName(batch.directory)])
        #expect(queue.pendingBatches().isEmpty)
    }
}
