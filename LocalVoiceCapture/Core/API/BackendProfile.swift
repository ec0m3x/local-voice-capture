import Foundation

/// Beschreibt das konkrete HTTP-Format des konfigurierten Transkriptions-Dienstes.
/// Die Spezifikation verlangt, dass das Request-/Response-Format leicht anpassbar ist –
/// alle dienstspezifischen Pfade und Feldnamen liegen deshalb hier bzw. im
/// `TranscriptionResponseMapper`, nicht verstreut im Client.
struct BackendProfile: Sendable {
    /// Pfad für den Transkriptions-Upload (multipart/form-data, Feld "file").
    var transcribePath: String
    /// Pfad für den Health-Check. `nil` = Health-Check via Modell-Listing bzw. Basis-URL.
    var healthPath: String?
    /// Pfad für das Modell-Listing. `nil` = Dienst bietet keines an (manuelle Eingabe).
    var modelsPath: String?
    /// Zusätzliche Formularfelder, die der Dienst erwartet (z. B. response_format).
    var extraFormFields: [String: String]

    /// Profil für den selbst gehosteten Diarization-Dienst (WhisperX / whisper-diarization).
    /// Erwarteter Vertrag (in README dokumentiert):
    ///   POST {endpoint}/transcribe  – multipart: file, model, language
    ///   Response: { "language": "de", "num_speakers": 2,
    ///               "segments": [{ "speaker": "SPEAKER_00", "start": 0.0, "end": 4.2, "text": "…" }] }
    static let diarization = BackendProfile(
        transcribePath: "/transcribe",
        healthPath: "/health",
        modelsPath: "/models",
        extraFormFields: [:]
    )

    /// OpenAI-kompatibles Fallback-Profil ohne Diarisierung:
    ///   POST {endpoint}/v1/audio/transcriptions – multipart: file, model, language
    ///   Response: verbose_json (bevorzugt) oder { "text": "…" }
    static let openAICompatible = BackendProfile(
        transcribePath: "/v1/audio/transcriptions",
        healthPath: nil,
        modelsPath: "/v1/models",
        extraFormFields: ["response_format": "verbose_json"]
    )

    static func profile(for kind: BackendProfileKind) -> BackendProfile {
        switch kind {
        case .diarization: return .diarization
        case .openAICompatible: return .openAICompatible
        }
    }
}
