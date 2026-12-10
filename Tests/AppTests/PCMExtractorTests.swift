import XCTest
import CoreMedia
import AudioToolbox
@testable import LiveArabicTranslator

/// The broadcast extension's audio conversion, tested with buffers in the formats ReplayKit delivers.
final class PCMExtractorTests: XCTestCase {
    private func makeBuffer(flags: AudioFormatFlags, bits: UInt32, channels: UInt32, rate: Double, frames: Int, bytes: [UInt8]) -> CMSampleBuffer {
        let planar = (flags & kAudioFormatFlagIsNonInterleaved) != 0
        let bytesPerFrame = planar ? bits / 8 : bits / 8 * channels
        var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
                                               mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
                                               mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes.count)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!,
                                                             sampleCount: frames, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }

    private func int16Bytes(_ values: [Int16]) -> [UInt8] {
        values.flatMap { v -> [UInt8] in let u = UInt16(bitPattern: v); return [UInt8(u & 0xff), UInt8(u >> 8)] }
    }

    func testSignedSixteenBitInterleavedStereoIsConverted() throws {
        // two frames: (16384, 16384) and (-16384, 0)
        let buffer = makeBuffer(flags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, bits: 16, channels: 2, rate: 44_100,
                                frames: 2, bytes: int16Bytes([16384, 16384, -16384, 0]))
        let audio = try XCTUnwrap(PCMExtractor.monoFloatSamples(from: buffer), "16-bit audio was dropped")
        XCTAssertEqual(audio.sampleRate, 44_100)
        XCTAssertEqual(audio.samples.count, 2)
        XCTAssertEqual(audio.samples[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(audio.samples[1], -0.25, accuracy: 0.001)
    }

    func testSignedSixteenBitMonoIsConverted() throws {
        let buffer = makeBuffer(flags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, bits: 16, channels: 1, rate: 16_000,
                                frames: 3, bytes: int16Bytes([0, 8192, -8192]))
        let audio = try XCTUnwrap(PCMExtractor.monoFloatSamples(from: buffer))
        XCTAssertEqual(audio.samples.count, 3)
        XCTAssertEqual(audio.samples[1], 0.25, accuracy: 0.001)
    }

    func testFloatInterleavedStillWorks() throws {
        let floats: [Float] = [0.5, 0.5, -0.5, 0.0]
        let bytes = floats.flatMap { f -> [UInt8] in withUnsafeBytes(of: f.bitPattern.littleEndian) { Array($0) } }
        let buffer = makeBuffer(flags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, bits: 32, channels: 2, rate: 48_000, frames: 2, bytes: bytes)
        let audio = try XCTUnwrap(PCMExtractor.monoFloatSamples(from: buffer))
        XCTAssertEqual(audio.samples, [0.5, -0.25])
    }

    func testDiagnosticMessagesTravelOverTheSameStream() {
        var decoder = AudioFrameDecoder()
        let frame = AudioFrame(sampleRate: 16_000, samples: [0.1, 0.2])
        var stream = AudioFrameDecoder.encodeDiagnostic("format 44100Hz 2ch 16bit int interleaved")
        stream.append(frame.encoded())
        let frames = decoder.append(stream)
        XCTAssertEqual(frames, [frame])
        XCTAssertEqual(decoder.takeDiagnostics(), ["format 44100Hz 2ch 16bit int interleaved"])
    }
}
