import XCTest
@testable import LocalVoiceCapture

final class TranscriptionResponseMapperTests: XCTestCase {

    // MARK: - Diarization-Profil (WhisperX-Stil)

    func testMapsDiarizationResponseWithSpeakers() throws {
        let json = """
        {
          "language": "de",
          "num_speakers": 2,
          "segments": [
            { "speaker": "SPEAKER_00", "start": 0.0, "end": 4.2, "text": " Hallo zusammen. " },
            { "speaker": "SPEAKER_01", "start": 4.5, "end": 7.1, "text": "Guten Morgen!" }
          ]
        }
        """.data(using: .utf8)!

        let result = try TranscriptionResponseMapper.map(data: json, profile: .diarization)

        XCTAssertEqual(result.language, "de")
        XCTAssertEqual(result.numSpeakers, 2)
        XCTAssertEqual(result.segments.count, 2)
        XCTAssertEqual(result.segments[0].speaker, "SPEAKER_00")
        XCTAssertEqual(result.segments[0].text, "Hallo zusammen.")
        XCTAssertEqual(result.segments[1].start, 4.5)
    }

    func testDerivesNumSpeakersWhenMissing() throws {
        let json = """
        {
          "segments": [
            { "speaker": "SPEAKER_00", "start": 0, "end": 1, "text": "a" },
            { "speaker": "SPEAKER_01", "start": 1, "end": 2, "text": "b" },
            { "speaker": "SPEAKER_00", "start": 2, "end": 3, "text": "c" }
          ]
        }
        """.data(using: .utf8)!

        let result = try TranscriptionResponseMapper.map(data: json, profile: .diarization)
        XCTAssertEqual(result.numSpeakers, 2)
    }

    /// Reales `diarized_json`-Format des verifizierten Dienstes: Top-Level `text`,
    /// `duration`, `usage`; Segmente mit `id`/`type`/`speaker`; kein `num_speakers`.
    func testMapsRealDiarizedJSONFormat() throws {
        let json = """
        {
          "text": "Hallo zusammen. Guten Morgen!",
          "language": "de",
          "duration": 7.1,
          "usage": { "type": "duration", "seconds": 7 },
          "segments": [
            { "id": 0, "type": "speech", "speaker": "SPEAKER_00", "start": 0.0, "end": 4.2, "text": " Hallo zusammen. " },
            { "id": 1, "type": "speech", "speaker": "SPEAKER_01", "start": 4.5, "end": 7.1, "text": "Guten Morgen!" }
          ]
        }
        """.data(using: .utf8)!

        let result = try TranscriptionResponseMapper.map(data: json, profile: .diarization)

        XCTAssertEqual(result.language, "de")
        XCTAssertEqual(result.numSpeakers, 2) // aus distinkten Speaker-Labels abgeleitet
        XCTAssertEqual(result.segments.count, 2)
        XCTAssertEqual(result.segments[0].speaker, "SPEAKER_00")
        XCTAssertEqual(result.segments[0].text, "Hallo zusammen.")
        XCTAssertEqual(result.segments[1].end, 7.1)
    }

    func testDiarizationRejectsEmptySegments() {
        let json = #"{ "language": "de", "segments": [] }"#.data(using: .utf8)!
        XCTAssertThrowsError(try TranscriptionResponseMapper.map(data: json, profile: .diarization))
    }

    // MARK: - OpenAI-kompatibles Fallback-Profil

    func testMapsOpenAIVerboseJSON() throws {
        let json = """
        {
          "text": "Hallo Welt.",
          "language": "de",
          "duration": 3.0,
          "segments": [
            { "start": 0.0, "end": 3.0, "text": "Hallo Welt." }
          ]
        }
        """.data(using: .utf8)!

        let result = try TranscriptionResponseMapper.map(data: json, profile: .openAICompatible)

        XCTAssertEqual(result.segments.count, 1)
        XCTAssertNil(result.segments[0].speaker)
        XCTAssertNil(result.numSpeakers)
        XCTAssertEqual(result.segments[0].text, "Hallo Welt.")
    }

    func testMapsOpenAITextOnlyResponse() throws {
        let json = #"{ "text": "Nur Text." }"#.data(using: .utf8)!
        let result = try TranscriptionResponseMapper.map(data: json, profile: .openAICompatible)
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(result.segments[0].text, "Nur Text.")
        XCTAssertNil(result.numSpeakers)
    }

    func testMapsPlainTextFallback() throws {
        let data = "Reiner Fließtext ohne JSON.".data(using: .utf8)!
        let result = try TranscriptionResponseMapper.map(data: data, profile: .openAICompatible)
        XCTAssertEqual(result.segments[0].text, "Reiner Fließtext ohne JSON.")
    }

    // MARK: - Modell-Listing

    func testParsesOpenAIModelList() {
        let json = #"{ "data": [ { "id": "large-v3" }, { "id": "base" } ] }"#.data(using: .utf8)!
        XCTAssertEqual(TranscriptionAPIClient.parseModelList(json), ["large-v3", "base"])
    }

    func testParsesSimpleModelList() {
        let json = #"{ "models": ["large-v3", "medium"] }"#.data(using: .utf8)!
        XCTAssertEqual(TranscriptionAPIClient.parseModelList(json), ["large-v3", "medium"])
    }
}
