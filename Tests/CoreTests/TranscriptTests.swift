import XCTest
@testable import LocalVoiceCapture

final class TranscriptTests: XCTestCase {

    private func makeTranscript() -> Transcript {
        Transcript(
            id: UUID(),
            transcript: "",
            segments: [
                TranscriptSegment(speaker: "SPEAKER_00", start: 0, end: 2, text: "Hallo zusammen."),
                TranscriptSegment(speaker: "SPEAKER_00", start: 2, end: 4, text: "Schön, dass ihr da seid."),
                TranscriptSegment(speaker: "SPEAKER_01", start: 4, end: 6, text: "Guten Morgen!")
            ],
            speakerNames: [:],
            numSpeakers: 2,
            recordingDate: Date(timeIntervalSince1970: 1_780_000_000),
            model: "large-v3",
            language: "de"
        )
    }

    func testFlattenedTextLabelsOnlySpeakerChanges() {
        let text = Transcript.flattenedText(
            segments: makeTranscript().segments,
            speakerNames: [:]
        )
        XCTAssertEqual(text, """
        SPEAKER_00: Hallo zusammen.
        Schön, dass ihr da seid.
        SPEAKER_01: Guten Morgen!
        """)
    }

    func testRenameSpeakerRegeneratesFlattenedText() {
        var transcript = makeTranscript()
        transcript.renameSpeaker("SPEAKER_00", to: "Jürgen")

        XCTAssertEqual(transcript.speakerNames["SPEAKER_00"], "Jürgen")
        XCTAssertTrue(transcript.transcript.hasPrefix("Jürgen: Hallo zusammen."))
        // Segmente behalten die generischen Labels (verlustfrei umbenennbar).
        XCTAssertEqual(transcript.segments[0].speaker, "SPEAKER_00")
    }

    func testRenameWithEmptyNameRemovesMapping() {
        var transcript = makeTranscript()
        transcript.renameSpeaker("SPEAKER_00", to: "Jürgen")
        transcript.renameSpeaker("SPEAKER_00", to: "   ")
        XCTAssertNil(transcript.speakerNames["SPEAKER_00"])
    }

    func testSpeakerLabelsInOrderOfAppearance() {
        XCTAssertEqual(makeTranscript().speakerLabels, ["SPEAKER_00", "SPEAKER_01"])
    }

    func testJSONUsesSpecifiedSnakeCaseKeys() throws {
        var transcript = makeTranscript()
        transcript.renameSpeaker("SPEAKER_00", to: "Jürgen")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(transcript)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertNotNil(json["transcript"])
        XCTAssertNotNil(json["segments"])
        XCTAssertNotNil(json["speaker_names"])
        XCTAssertNotNil(json["num_speakers"])
        XCTAssertNotNil(json["recording_date"])
        XCTAssertNotNil(json["model"])
        XCTAssertNotNil(json["language"])
    }
}
