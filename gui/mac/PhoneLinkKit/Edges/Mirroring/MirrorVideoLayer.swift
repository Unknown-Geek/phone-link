import AVFoundation
import CoreMedia
import CoreVideo

/// Where a mirroring session's decoded pictures go: its window.
public protocol MirrorVideoSink: AnyObject, Sendable {
    /// Shows `picture`; `true` when it was handed to the screen.
    func present(_ picture: CVPixelBuffer) -> Bool
}

/// A window's video surface: a sample-buffer display layer that shows each decoded picture at once,
/// scaled the same way both ways to fit the layer and centred in it. `present` is called on the
/// decoding thread; the layer's renderer takes buffers from any thread.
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

    @MainActor
    public init() {
        layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        renderer = layer.sampleBufferRenderer
    }

    public func present(_ picture: CVPixelBuffer) -> Bool {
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
