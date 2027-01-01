import Foundation

/// One complete share staged by the extension: a directory holding copies of the shared files.
public struct PhoneShareBatch: Equatable, Sendable {
    public let directory: URL
    public let files: [URL]

    public init(directory: URL, files: [URL]) {
        self.directory = directory
        self.files = files
    }
}

/// Why a file could not be staged for sharing.
public enum PhoneShareQueueError: Error, Equatable {
    case notAFile
}

/// The handoff between the Share extension and the app: every share is staged in a hidden directory
/// under the shared App Group container, then renamed into place once complete. The app drains the
/// complete batches and removes each once its send ends. The extension never links the engine.
public struct PhoneShareQueue: Sendable {
    /// Launch argument the extension passes when it starts the app to drain a queued share.
    public static let launchArgument = "--drain-share-queue"
    /// How long a batch the app never drained stays before cleanup.
    public static let staleInterval: TimeInterval = 24 * 60 * 60
    /// At most this many items are staged from one share.
    public static let maxItems = 20

    public static var didEnqueueNotification: Notification.Name {
        Notification.Name("\(PhoneLinkIdentity.bundleID).share.did-enqueue")
    }

    public let baseDirectory: URL

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    /// The queue inside the app group shared by the app and its Share extension; `nil` when the bundle
    /// has no group identifier or macOS provides no container for it.
    public static func defaultQueue() -> PhoneShareQueue? {
        guard
            let group = Bundle.main.object(forInfoDictionaryKey: "PhoneLinkAppGroup") as? String,
            !group.isEmpty,
            let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else {
            return nil
        }
        return PhoneShareQueue(
            baseDirectory: container.appendingPathComponent("Library/Application Support/PhoneShareQueue", isDirectory: true)
        )
    }

    public func makeStagingDirectory() throws -> URL {
        try ensureBaseDirectory()
        let directory = baseDirectory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    public func discardStagingDirectory(_ staging: URL) {
        try? FileManager.default.removeItem(at: staging)
    }

    /// Moves a completed staging directory into place as a batch.
    @discardableResult
    public func commit(_ staging: URL) throws -> URL {
        let prefix = ".staging-"
        let name = staging.lastPathComponent.hasPrefix(prefix)
            ? String(staging.lastPathComponent.dropFirst(prefix.count))
            : UUID().uuidString
        let destination = baseDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }

    /// Copies a regular file into `staging`, keeping its name where possible.
    @discardableResult
    public func copyFile(from source: URL, to staging: URL, named preferredName: String? = nil) throws -> URL {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else {
            throw PhoneShareQueueError.notAFile
        }
        let destination = uniqueURL(named: preferredName ?? source.lastPathComponent, in: staging)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    /// Writes bytes staged in `staging` under `name`.
    @discardableResult
    public func writeFile(data: Data, to staging: URL, named name: String) throws -> URL {
        let destination = uniqueURL(named: name, in: staging)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    /// Complete batches, oldest first; hidden staging directories are ignored.
    public func pendingBatches() -> [PhoneShareBatch] {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var batches: [(date: Date, batch: PhoneShareBatch)] = []
        for directory in entries {
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let files = (try? manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ))?
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
            let date = (try? directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            batches.append((date, PhoneShareBatch(directory: directory, files: files)))
        }

        return batches
            .sorted { ($0.date, $0.batch.directory.lastPathComponent) < ($1.date, $1.batch.directory.lastPathComponent) }
            .map(\.batch)
    }

    public func remove(_ batch: PhoneShareBatch) {
        try? FileManager.default.removeItem(at: batch.directory)
    }

    /// Deletes batches (and abandoned staging directories) older than `interval`.
    @discardableResult
    public func removeStale(olderThan interval: TimeInterval = PhoneShareQueue.staleInterval, now: Date = Date()) -> Int {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return 0
        }

        let cutoff = now.addingTimeInterval(-interval)
        var removed = 0
        for url in entries {
            let name = url.lastPathComponent
            let isStaging = name.hasPrefix(".staging-")
            if !isStaging {
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                guard isDirectory else { continue }
            }
            guard
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
                date < cutoff
            else {
                continue
            }
            if (try? manager.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    private func ensureBaseDirectory() throws {
        try FileManager.default.createDirectory(
            at: baseDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func uniqueURL(named rawName: String, in directory: URL) -> URL {
        var name = rawName
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""
        if name.isEmpty || name == "." || name == ".." {
            name = "File"
        }
        if name.hasPrefix(".") {
            name = "File\(name)"
        }

        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = directory.appendingPathComponent(name, isDirectory: false)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(next, isDirectory: false)
            index += 1
        }
        return candidate
    }
}
