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
    /// Realer, verifizierter Vertrag (in README dokumentiert):
    ///   POST {endpoint}/v1/audio/transcriptions – multipart: file, model, language,
    ///        response_format=diarized_json (Pflicht für die Diarisierung!)
    ///   Response: { "text": "…", "language": "de", "duration": 12.3, "usage": {…},
    ///               "segments": [{ "id": 0, "type": "speech", "speaker": "SPEAKER_00",
    ///                              "start": 0.0, "end": 4.2, "text": "…" }] }
    /// Es gibt kein `num_speakers` (wird aus den distinkten Speaker-Labels abgeleitet).
    /// Modell-Listing über `GET /v1/models` (OpenAI-Format `{ data: [{ id }] }`, Bearer-Auth);
    /// `/models` ohne `v1` und `/` geben dagegen 404.
    static let diarization = BackendProfile(
        transcribePath: "/v1/audio/transcriptions",
        healthPath: "/health",
        modelsPath: "/v1/models",
        extraFormFields: ["response_format": "diarized_json"]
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
