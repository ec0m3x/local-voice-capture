import XCTest
@testable import LocalVoiceCapture

final class TranscriptExporterTests: XCTestCase {

    private func makeTranscript() -> Transcript {
        let segments = [
            TranscriptSegment(speaker: "SPEAKER_00", start: 0, end: 2, text: "Hallo zusammen."),
            TranscriptSegment(speaker: "SPEAKER_00", start: 2, end: 4, text: "Fangen wir an."),
            TranscriptSegment(speaker: "SPEAKER_01", start: 4, end: 6, text: "Moin, bin dabei.")
        ]
        return Transcript(
            id: UUID(),
            transcript: "",
            segments: segments,
            speakerNames: ["SPEAKER_00": "Sebastian"],
            numSpeakers: 2,
            recordingDate: Date(timeIntervalSince1970: 0),
            model: "large-v3",
            language: "de"
        )
    }

    func testTextExportGroupsAndAppliesSpeakerNames() {
        let out = TranscriptExporter.export(makeTranscript(), title: "Meeting", format: .text)
        // Aufeinanderfolgende Segmente desselben Sprechers werden zusammengefasst.
        XCTAssertTrue(out.contains("Sebastian: Hallo zusammen. Fangen wir an."))
        XCTAssertTrue(out.contains("SPEAKER_01: Moin, bin dabei."))
        XCTAssertTrue(out.hasPrefix("Meeting\n"))
        XCTAssertTrue(out.contains("Modell: large-v3"))
        XCTAssertTrue(out.contains("Sprecher: 2"))
        XCTAssertFalse(out.contains("SPEAKER_00")) // umbenannt
    }

    func testMarkdownExportUsesBoldSpeakersAndHeading() {
        let out = TranscriptExporter.export(makeTranscript(), title: "Meeting", format: .markdown)
        XCTAssertTrue(out.hasPrefix("# Meeting"))
        XCTAssertTrue(out.contains("**Sebastian:** Hallo zusammen. Fangen wir an."))
        XCTAssertTrue(out.contains("**SPEAKER_01:** Moin, bin dabei."))
    }

    func testExportWithoutSpeakers() {
        let t = Transcript(
            id: UUID(), transcript: "",
            segments: [TranscriptSegment(speaker: nil, start: 0, end: 3, text: "Nur Text.")],
            speakerNames: [:], numSpeakers: nil,
            recordingDate: Date(timeIntervalSince1970: 0), model: "large-v3", language: "de"
        )
        let out = TranscriptExporter.export(t, title: "Solo", format: .text)
        // Body ohne Sprecher-Präfix: Absatz ist exakt der Text.
        XCTAssertTrue(out.hasSuffix("Nur Text.\n"))
        XCTAssertFalse(out.contains("SPEAKER"))
    }
}
