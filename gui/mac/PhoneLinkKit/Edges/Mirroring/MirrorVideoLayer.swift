import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore

/// Where a mirroring session's decoded pictures go: its window.
public protocol MirrorVideoSink: AnyObject, Sendable {
    /// Shows `picture`; `true` when it was handed to the screen.
    func present(_ picture: CVPixelBuffer) -> Bool
}

/// Weak target proxy so `CADisplayLink` does not retain `MirrorVideoLayer`.
@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var owner: MirrorVideoLayer?

    init(_ owner: MirrorVideoLayer) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        owner?.displayLinkTick()
    }
}

/// A window's video surface: a sample-buffer display layer scaled to fit the layer and centred in
/// it. When attached to a window view via `attachDisplayLink(to:)`, decoded pictures enter a 1-slot
/// mailbox and present on the display's vsync (`CADisplayLink`) so Wi-Fi bursts never overwrite each
/// other mid-frame; otherwise `present` enqueues immediately.
public final class MirrorVideoLayer: MirrorVideoSink, @unchecked Sendable {
    private struct FormatKey: Equatable {
        let width: Int
        let height: Int
        let pixelFormat: OSType
    }

    public let layer: AVSampleBufferDisplayLayer
    private let renderer: AVSampleBufferVideoRenderer
    private let formatLock = NSLock()
    private var cachedFormatKey: FormatKey?
    private var cachedFormat: CMVideoFormatDescription?

    private let frameLock = NSLock()
    private var pendingPicture: CVPixelBuffer?
    private var displayLinkAttached = false
    private var displayLinkRunning = false
    @MainActor private var displayLink: CADisplayLink?

    @MainActor
    public init() {
        layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        renderer = layer.sampleBufferRenderer
    }

    /// Binds presentation pacing to `view`'s display refresh rate (including ProMotion 120 Hz).
    @MainActor
    public func attachDisplayLink(to view: NSView) {
        detachDisplayLink()
        let link = view.displayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)

        let hasPending = frameLock.withLock {
            displayLinkAttached = true
            let pending = pendingPicture != nil
            displayLinkRunning = pending
            return pending
        }
        link.isPaused = !hasPending
        displayLink = link
    }

    /// Stops display-synced pacing and reverts to immediate enqueue until re-attached.
    @MainActor
    public func detachDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        frameLock.withLock {
            displayLinkAttached = false
            displayLinkRunning = false
            pendingPicture = nil
        }
    }

    public func present(_ picture: CVPixelBuffer) -> Bool {
        let (useDisplayLink, shouldWake) = frameLock.withLock { () -> (Bool, Bool) in
            guard displayLinkAttached else { return (false, false) }
            pendingPicture = picture
            let wake = !displayLinkRunning
            if wake { displayLinkRunning = true }
            return (true, wake)
        }
        if useDisplayLink {
            if shouldWake {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.wakeDisplayLink() }
                }
            }
            return true
        }
        return enqueueNow(picture)
    }

    @MainActor
    private func wakeDisplayLink() {
        let shouldRun = frameLock.withLock { () -> Bool in
            guard displayLinkAttached, pendingPicture != nil else {
                displayLinkRunning = false
                return false
            }
            return true
        }
        if shouldRun {
            displayLink?.isPaused = false
        }
    }

    @MainActor
    fileprivate func displayLinkTick() {
        let picture = frameLock.withLock { () -> CVPixelBuffer? in
            guard let next = pendingPicture else {
                displayLinkRunning = false
                return nil
            }
            pendingPicture = nil
            return next
        }
        guard let picture else {
            displayLink?.isPaused = true
            return
        }
        _ = enqueueNow(picture)
    }

    private func enqueueNow(_ picture: CVPixelBuffer) -> Bool {
        let format = formatDescription(for: picture)
        guard let format, let sample = Self.immediateSample(picture, format: format) else { return false }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sample)
        return renderer.status != .failed
    }

    private func formatDescription(for picture: CVPixelBuffer) -> CMVideoFormatDescription? {
        let key = FormatKey(
            width: CVPixelBufferGetWidth(picture),
            height: CVPixelBufferGetHeight(picture),
            pixelFormat: CVPixelBufferGetPixelFormatType(picture)
        )
        if let existing = formatLock.withLock({ cachedFormatKey == key ? cachedFormat : nil }) {
            return existing
        }
        var created: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: picture,
            formatDescriptionOut: &created
        ) == noErr, let created else {
            return nil
        }
        formatLock.withLock {
            cachedFormatKey = key
            cachedFormat = created
        }
        return created
    }

    /// `picture` as a sample the layer shows as soon as it gets it.
    static func immediateSample(_ picture: CVPixelBuffer, format: CMVideoFormatDescription? = nil) -> CMSampleBuffer? {
        let resolved: CMVideoFormatDescription
        if let format {
            resolved = format
        } else {
            var created: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: picture,
                formatDescriptionOut: &created
            ) == noErr, let created else {
                return nil
            }
            resolved = created
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: picture,
            formatDescription: resolved,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
