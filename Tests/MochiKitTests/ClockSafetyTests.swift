import XCTest
@testable import MochiKit

/// Labels made from audio clocks must never trap on a nonsense number.
final class ClockSafetyTests: XCTestCase {
    func testClockAndDurationSurviveNonsense() {
        XCTAssertEqual(TranscriptText.clock(.nan), "0:00")
        XCTAssertEqual(TranscriptText.clock(-5), "0:00")
        XCTAssertFalse(TranscriptText.clock(.infinity).isEmpty)
        XCTAssertFalse(TranscriptText.clock(1e30).isEmpty)
        XCTAssertEqual(TranscriptText.clock(75), "1:15")
        XCTAssertEqual(TranscriptText.duration(.nan), "?")
        XCTAssertEqual(TranscriptText.duration(.infinity), "?")
        XCTAssertEqual(TranscriptText.duration(38 * 60), "38 min")
    }
}
