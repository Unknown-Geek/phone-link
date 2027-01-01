import Foundation
import os

private let log = AppLog(category: "share")

/// What the Share queue drains into: sending files from outside the app's windows.
@MainActor
public protocol PhoneShareSending: AnyObject {
    var canSend: Bool { get }
    @discardableResult
    func sendFromOutside(_ files: [URL]) -> Task<Void, Never>
}

extension FileTransferModel: PhoneShareSending {}

/// The app's side of the Share extension handoff: drains complete batches the extension staged in the
/// shared App Group queue through `FileTransferModel.sendFromOutside`, deletes each batch once its
/// send finishes or fails, and reacts to the extension's distributed notification, launch and engine
/// availability changes. Batches wait while no phone is available to send to.
@MainActor
public final class PhoneShareXPC: NSObject {
    public let queue: PhoneShareQueue
    private let sender: any PhoneShareSending
    private let hub: EngineEventHub?
    private var started = false
    private var drainTask: Task<Void, Never>?
    private var needsDrain = false

    public init(queue: PhoneShareQueue, sender: any PhoneShareSending, hub: EngineEventHub? = nil) {
        self.queue = queue
        self.sender = sender
        self.hub = hub
        super.init()
    }

    public func start() {
        guard !started else { return }
        started = true
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(shareQueueDidChange(_:)),
            name: PhoneShareQueue.didEnqueueNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        hub?.onStart { [weak self] in self?.drainPending() }
        hub?.onEvent { [weak self] event in
            switch event {
            case .fileTransfer(.changed), .resync(feature: .fileTransfer), .phoneChanged:
                self?.drainPending()
            default:
                break
            }
        }
        drainPending()
    }

    public func stop() {
        guard started else { return }
        started = false
        DistributedNotificationCenter.default().removeObserver(
            self,
            name: PhoneShareQueue.didEnqueueNotification,
            object: nil
        )
    }

    @objc nonisolated private func shareQueueDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.drainPending()
        }
    }

    /// Sends queued batches oldest first, one at a time; returns the running task for tests.
    @discardableResult
    public func drainPending() -> Task<Void, Never> {
        if let drainTask {
            needsDrain = true
            return drainTask
        }
        needsDrain = false
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.drainLoop()
        }
        drainTask = task
        return task
    }

    private func drainLoop() async {
        repeat {
            needsDrain = false
            await drainOnce()
        } while needsDrain
        drainTask = nil
    }

    private func drainOnce() async {
        queue.removeStale()
        while !Task.isCancelled {
            guard let batch = queue.pendingBatches().first else { return }
            guard sender.canSend else {
                log.debug("shared files waiting; this phone is not available to send to yet")
                return
            }
            if batch.files.isEmpty {
                queue.remove(batch)
                continue
            }
            let send = sender.sendFromOutside(batch.files)
            await send.value
            queue.remove(batch)
        }
    }
}
