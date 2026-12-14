import AVFoundation
import XCTest
@testable import MochiCapture

final class SilenceFillTests: XCTestCase {
    /// The 16 Nov 2026 crash: a 47-hour gap at 48 kHz is more frames than UInt32 holds.
    func testHugeGapIsCappedNotTrapped() {
        let frames = SilenceFill.frameCount(seconds: 47 * 3600, rate: 48_000)
        XCTAssertEqual(frames, AVAudioFramePosition(SilenceFill.maxSeconds * 48_000))
        XCTAssertTrue(SilenceFill.capped(47 * 3600))
        XCTAssertFalse(SilenceFill.capped(0.2))
    }

    func testNonsenseGapsWriteNothing() {
        for seconds in [-1.0, 0, .nan, .infinity, -.infinity, 1e300] {
            let frames = SilenceFill.frameCount(seconds: seconds, rate: 48_000)
            XCTAssert(frames >= 0 && frames <= AVAudioFramePosition(SilenceFill.maxSeconds * 48_000), "\(seconds)")
        }
        XCTAssertEqual(SilenceFill.frameCount(seconds: .nan, rate: 48_000), 0)
        XCTAssertEqual(SilenceFill.frameCount(seconds: 1, rate: 0), 0)
        XCTAssertEqual(SilenceFill.frameCount(seconds: 1, rate: .nan), 0)
        XCTAssertTrue(SilenceFill.capped(.nan))
    }

    func testNormalGap() {
        XCTAssertEqual(SilenceFill.frameCount(seconds: 0.25, rate: 48_000), 12_000)
    }

    func testFramesNeverTraps() {
        XCTAssertNil(SilenceFill.frames(.nan))
        XCTAssertNil(SilenceFill.frames(.infinity))
        XCTAssertNil(SilenceFill.frames(-3))
        XCTAssertNil(SilenceFill.frames(1e12, extra: 64))
        XCTAssertNil(SilenceFill.frames(Double(UInt32.max), extra: 64))
        XCTAssertEqual(SilenceFill.frames(480.2, extra: 64), 545)
    }

    func testRateLabelsNeverTrap() {
        XCTAssertEqual(hz(24_000), "24000")
        XCTAssertEqual(hz(.nan), "?")
        XCTAssertEqual(hz(.infinity), "?")
    }

    /// A long gap is written in pieces and lands in the file at the capped length.
    func testWriteInChunks() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("silence-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        var file: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let written = SilenceFill.write(seconds: 2.5, rate: 48_000, format: file!.processingFormat, to: file!)
        XCTAssertEqual(written, 120_000)
        XCTAssertEqual(SilenceFill.write(seconds: 3 * 86_400, rate: 48_000, format: file!.processingFormat, to: file!),
                       AVAudioFramePosition(SilenceFill.maxSeconds * 48_000))
        file = nil
        let read = try AVAudioFile(forReading: url)
        XCTAssertEqual(read.length, 120_000 + AVAudioFramePosition(SilenceFill.maxSeconds * 48_000))
    }
}

