import XCTest
@testable import LocalVoiceCapture

final class TranscriptMergerTests: XCTestCase {

    private func seg(_ speaker: String?, _ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
    }

    func testRelabelOverridesAllSpeakers() {
        let input = [seg("SPEAKER_00", 0, 1, "a"), seg(nil, 1, 2, "b")]
        let out = TranscriptMerger.relabel(input, speaker: "Sebastian")
        XCTAssertEqual(out.map(\.speaker), ["Sebastian", "Sebastian"])
        XCTAssertEqual(out.map(\.text), ["a", "b"]) // Text/Zeiten unverändert
        XCTAssertEqual(out[1].start, 1)
    }

    func testMergeSortsByStartAndCountsSpeakers() {
        let user = [seg("Sebastian", 0.0, 2.0, "Hallo"), seg("Sebastian", 5.0, 6.0, "Genau")]
        let system = [seg("SPEAKER_00", 2.1, 4.0, "Moin"), seg("SPEAKER_01", 6.1, 7.0, "Servus")]

        let result = TranscriptMerger.merge(userSegments: user, systemSegments: system, language: "de")

        XCTAssertEqual(result.segments.map(\.start), [0.0, 2.1, 5.0, 6.1])
        XCTAssertEqual(result.segments.map(\.speaker), ["Sebastian", "SPEAKER_00", "Sebastian", "SPEAKER_01"])
        XCTAssertEqual(result.numSpeakers, 3) // Sebastian + SPEAKER_00 + SPEAKER_01
        XCTAssertEqual(result.language, "de")
    }

    func testMergeKeepsUserFirstOnTie() {
        let user = [seg("Sebastian", 1.0, 2.0, "ich")]
        let system = [seg("SPEAKER_00", 1.0, 2.0, "anderer")]
        let result = TranscriptMerger.merge(userSegments: user, systemSegments: system, language: nil)
        XCTAssertEqual(result.segments.first?.speaker, "Sebastian") // bei Gleichstand Mic zuerst
    }

    func testMergeWithOneEmptyTrack() {
        let user = [seg("Sebastian", 0, 1, "nur ich")]
        let result = TranscriptMerger.merge(userSegments: user, systemSegments: [], language: "de")
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(result.numSpeakers, 1)
    }
}
