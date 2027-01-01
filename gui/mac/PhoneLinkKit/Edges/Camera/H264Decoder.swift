import CoreMedia
import Foundation
import VideoToolbox

/// Decodes the phone's H.264 or H.265 (HEVC) stream, one Annex-B access unit at a time: a unit
/// carrying parameter sets (re)configures the decoder; a unit with slices decodes to an NV12 picture.
final class H264Decoder {
    private enum Codec {
        case h264
        case hevc
    }

    private var codec: Codec = .h264
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?

    /// Requests hardware-accelerated VideoToolbox decoding while permitting software fallback.
    static var hardwareDecoderSpecification: CFDictionary {
        [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: kCFBooleanTrue as Any,
        ] as CFDictionary
    }

    /// The picture `unit` decodes to; `nil` for a unit without slices or one that does not decode.
    func decode(_ unit: Data) -> CVPixelBuffer? {
        guard let (session, sample) = prepareSample(unit) else { return nil }

        // The output handler runs before the wait below returns, and only this call reads the picture.
        final class Decoded: @unchecked Sendable { var picture: CVPixelBuffer? }
        let decoded = Decoded()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr {
                decoded.picture = image
            }
        }

        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if status == kVTInvalidSessionErr {
            reset()
        }
        return decoded.picture
    }

    /// Submits `unit` for asynchronous VideoToolbox decompression without blocking on completion.
    /// Returns `true` when the frame was accepted for decoding (decoded pictures arrive on `onFrame`).
    func decodeAsync(_ unit: Data, onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) -> Bool {
        guard let (session, sample) = prepareSample(unit) else { return false }

        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: nil
        ) { status, _, image, _, _ in
            if status == noErr, let image {
                onFrame(image)
            }
        }

        if status == kVTInvalidSessionErr {
            reset()
            return false
        }
        return status == noErr
    }

    private func prepareSample(_ unit: Data) -> (VTDecompressionSession, CMSampleBuffer)? {
        let ranges = Self.nalRanges(unit)
        var sliceRanges: [Range<Int>] = []
        sliceRanges.reserveCapacity(ranges.count)
        var parameters = false

        unit.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard let base = bytes.baseAddress else { return }

            func isHevcParameterSet(_ range: Range<Int>, type: UInt8) -> Bool {
                guard range.count >= 3 else { return false }
                let b0 = bytes[range.lowerBound]
                let b1 = bytes[range.lowerBound + 1]
                // Require base-layer HEVC headers (nuh_layer_id == 0, nuh_temporal_id_plus1 >= 1).
                // Checking bit 0 of b0 prevents H.264 non-IDR P-slices (0x41, nal_ref_idc=2, type=1)
                // from colliding with HEVC VPS (0x40, type=32).
                return (b0 & 0x81) == 0 && ((b0 >> 1) & 0x3F) == type && (b1 >> 3) == 0 && (b1 & 0x07) >= 1
            }

            let detectedHevc = ranges.contains { isHevcParameterSet($0, type: 32) }
                && ranges.contains { isHevcParameterSet($0, type: 33) }
                && ranges.contains { isHevcParameterSet($0, type: 34) }
            let detectedH264 = !detectedHevc && ranges.contains { range in
                !range.isEmpty && (bytes[range.lowerBound] & 0x1F) == 7
            } && ranges.contains { range in
                !range.isEmpty && (bytes[range.lowerBound] & 0x1F) == 8
            }

            if detectedHevc, codec != .hevc {
                codec = .hevc
                vps = nil
                sps = nil
                pps = nil
                parameters = true
            } else if detectedH264, codec != .h264 {
                codec = .h264
                vps = nil
                sps = nil
                pps = nil
                parameters = true
            }

            for range in ranges {
                guard !range.isEmpty else { continue }
                switch codec {
                case .h264:
                    switch bytes[range.lowerBound] & 0x1F {
                    case 7:
                        let nal = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                        if nal != sps { sps = nal; parameters = true }
                    case 8:
                        let nal = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                        if nal != pps { pps = nal; parameters = true }
                    case 1, 5:
                        sliceRanges.append(range)
                    default:
                        break
                    }
                case .hevc:
                    guard range.count >= 2 else { continue }
                    switch (bytes[range.lowerBound] >> 1) & 0x3F {
                    case 32:
                        let nal = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                        if nal != vps { vps = nal; parameters = true }
                    case 33:
                        let nal = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                        if nal != sps { sps = nal; parameters = true }
                    case 34:
                        let nal = Data(bytes: base.advanced(by: range.lowerBound), count: range.count)
                        if nal != pps { pps = nal; parameters = true }
                    case 0...9, 16...21:
                        sliceRanges.append(range)
                    default:
                        break
                    }
                }
            }
        }

        if parameters || session == nil {
            configure()
        }

        guard !sliceRanges.isEmpty, let session, let format else { return nil }
        guard let sample = Self.sample(in: unit, sliceRanges: sliceRanges, format: format) else { return nil }
        return (session, sample)
    }

    /// Forgets the stream: the next unit must carry its parameters.
    func reset() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        codec = .h264
        session = nil
        format = nil
        vps = nil
        sps = nil
        pps = nil
    }

    private func configure() {
        if let session {
            VTDecompressionSessionInvalidate(session)
            self.session = nil
        }

        var description: CMFormatDescription?
        let status: OSStatus
        switch codec {
        case .h264:
            guard let sps, let pps else { return }
            status = sps.withUnsafeBytes { spsBytes in
                pps.withUnsafeBytes { ppsBytes in
                    let pointers = [
                        spsBytes.bindMemory(to: UInt8.self).baseAddress!,
                        ppsBytes.bindMemory(to: UInt8.self).baseAddress!,
                    ]
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: pointers,
                        parameterSetSizes: [sps.count, pps.count],
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &description
                    )
                }
            }
        case .hevc:
            guard let vps, let sps, let pps else { return }
            status = vps.withUnsafeBytes { vpsBytes in
                sps.withUnsafeBytes { spsBytes in
                    pps.withUnsafeBytes { ppsBytes in
                        let pointers = [
                            vpsBytes.bindMemory(to: UInt8.self).baseAddress!,
                            spsBytes.bindMemory(to: UInt8.self).baseAddress!,
                            ppsBytes.bindMemory(to: UInt8.self).baseAddress!,
                        ]
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: pointers,
                            parameterSetSizes: [vps.count, sps.count, pps.count],
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &description
                        )
                    }
                }
            }
        }
        guard status == noErr, let description else { return }

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: PhoneCameraShared.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var session: VTDecompressionSession?
        let created = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: Self.hardwareDecoderSpecification,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard created == noErr, let session else { return }

        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = description
        self.session = session
    }

    /// The NAL units of an Annex-B byte stream, without their start codes.
    static func nalUnits(_ data: Data) -> [Data] {
        let ranges = nalRanges(data)
        guard !ranges.isEmpty else { return [] }
        return data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return [] }
            return ranges.map { Data(bytes: base.advanced(by: $0.lowerBound), count: $0.count) }
        }
    }

    /// The byte ranges (0-based within `data`) of NAL payloads, without start codes.
    /// Scans directly over `data`'s raw bytes without copying the frame into a `[UInt8]`.
    static func nalRanges(_ data: Data) -> [Range<Int>] {
        guard data.count >= 3 else { return [] }
        return data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var starts: [(code: Int, payload: Int)] = []
            var i = 0
            while i + 2 < bytes.count {
                if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                    let code = i > 0 && bytes[i - 1] == 0 ? i - 1 : i
                    starts.append((code, i + 3))
                    i += 3
                } else {
                    i += 1
                }
            }

            return starts.enumerated().compactMap { index, start in
                let end = index + 1 < starts.count ? starts[index + 1].code : bytes.count
                guard end > start.payload else { return nil }
                return start.payload..<end
            }
        }
    }

    /// Writes `sliceRanges` directly into one length-prefixed AVCC `CMBlockBuffer` (single copy per frame).
    private static func sample(in unit: Data, sliceRanges: [Range<Int>], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let totalLength = sliceRanges.reduce(0) { $0 + 4 + $1.count }
        guard totalLength > 0 else { return nil }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalLength,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalLength,
            flags: 0,
            blockBufferOut: &block
        ) == noErr, let block else { return nil }

        guard CMBlockBufferAssureBlockMemory(block) == noErr else { return nil }
        var lengthAtOffset = 0
        var destination: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            block,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: nil,
            dataPointerOut: &destination
        ) == noErr, let destination, lengthAtOffset >= totalLength else {
            return nil
        }

        unit.withUnsafeBytes { raw in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            for range in sliceRanges {
                var length = UInt32(range.count).bigEndian
                withUnsafeBytes(of: &length) { lenBytes in
                    destination.advanced(by: offset).update(
                        from: lenBytes.bindMemory(to: CChar.self).baseAddress!,
                        count: 4
                    )
                }
                offset += 4
                memcpy(destination.advanced(by: offset), src.advanced(by: range.lowerBound), range.count)
                offset += range.count
            }
        }

        var sample: CMSampleBuffer?
        var size = totalLength
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sample
        ) == noErr else { return nil }
        return sample
    }
}
