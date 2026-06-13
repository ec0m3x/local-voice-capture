import Foundation

/// Ergebnis einer Dienst-Transkription, bereits auf das interne Modell gemappt.
struct TranscriptionResult: Equatable, Sendable {
    var segments: [TranscriptSegment]
    var language: String?
    var numSpeakers: Int?
}

/// Zentrale Anpassstelle: mappt die JSON-Response des konfigurierten Dienstes auf das
/// interne Segment-Modell. Wer einen anderen WhisperX-Wrapper einsetzt, passt nur
/// diese Datei (Feldnamen) an – Client, Queue und UI bleiben unverändert.
enum TranscriptionResponseMapper {

    enum MappingError: LocalizedError {
        case invalidJSON
        case missingFields

        var errorDescription: String? {
            switch self {
            case .invalidJSON: return "Antwort des Dienstes ist kein gültiges JSON."
            case .missingFields: return "Antwort des Dienstes enthält keine Transkript-Daten."
            }
        }
    }

    static func map(data: Data, profile kind: BackendProfileKind) throws -> TranscriptionResult {
        switch kind {
        case .diarization:
            return try mapDiarization(data: data)
        case .openAICompatible:
            return try mapOpenAI(data: data)
        }
    }

    // MARK: - Diarization-Dienst (WhisperX-/whisper-diarization-Stil)

    /// Reale `diarized_json`-Response des Dienstes:
    ///   { text, language?, duration?, usage?,
    ///     segments: [{ id?, type?, speaker?, start, end, text }] }
    /// `num_speakers` liefert der Dienst nicht – es wird aus den distinkten
    /// Speaker-Labels abgeleitet. Zusätzliche Felder (id, type, usage …) werden
    /// ignoriert; tolerant gegenüber fehlendem `speaker`.
    private struct DiarizationResponse: Decodable {
        struct Segment: Decodable {
            var speaker: String?
            var start: Double?
            var end: Double?
            var text: String
        }
        var language: String?
        /// Manche Wrapper liefern `num_speakers` direkt – falls vorhanden, hat es Vorrang.
        var num_speakers: Int?
        var segments: [Segment]
    }

    private static func mapDiarization(data: Data) throws -> TranscriptionResult {
        guard let response = try? JSONDecoder().decode(DiarizationResponse.self, from: data) else {
            throw MappingError.invalidJSON
        }
        let segments = response.segments.map { segment in
            TranscriptSegment(
                speaker: segment.speaker,
                start: segment.start ?? 0,
                end: segment.end ?? segment.start ?? 0,
                text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        guard !segments.isEmpty else { throw MappingError.missingFields }
        // num_speakers aus den distinkten Speaker-Labels ableiten (Dienst liefert es nicht).
        let derivedSpeakers = Set(segments.compactMap(\.speaker)).count
        return TranscriptionResult(
            segments: segments,
            language: response.language,
            numSpeakers: response.num_speakers ?? (derivedSpeakers > 0 ? derivedSpeakers : nil)
        )
    }

    // MARK: - OpenAI-kompatibler Fallback (ohne Diarisierung)

    /// Erwartet verbose_json ({ text, language?, segments?: [{start,end,text}] })
    /// oder minimal { text }. Sprecher bleibt leer, num_speakers = nil – die App
    /// bildet diesen Fall laut Spezifikation als ein Segment ohne Label ab.
    private struct OpenAIResponse: Decodable {
        struct Segment: Decodable {
            var start: Double?
            var end: Double?
            var text: String
        }
        var text: String?
        var language: String?
        var duration: Double?
        var segments: [Segment]?
    }

    private static func mapOpenAI(data: Data) throws -> TranscriptionResult {
        if let response = try? JSONDecoder().decode(OpenAIResponse.self, from: data) {
            if let apiSegments = response.segments, !apiSegments.isEmpty {
                let segments = apiSegments.map {
                    TranscriptSegment(
                        speaker: nil,
                        start: $0.start ?? 0,
                        end: $0.end ?? $0.start ?? 0,
                        text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
                return TranscriptionResult(segments: segments, language: response.language, numSpeakers: nil)
            }
            if let text = response.text, !text.isEmpty {
                let segment = TranscriptSegment(speaker: nil, start: 0, end: response.duration ?? 0, text: text)
                return TranscriptionResult(segments: [segment], language: response.language, numSpeakers: nil)
            }
            throw MappingError.missingFields
        }
        // Letzter Fallback: Dienst liefert Plain-Text.
        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return TranscriptionResult(
                segments: [TranscriptSegment(speaker: nil, start: 0, end: 0, text: text)],
                language: nil,
                numSpeakers: nil
            )
        }
        throw MappingError.invalidJSON
    }
}
