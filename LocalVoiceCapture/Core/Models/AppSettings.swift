import Foundation

/// Audioquelle für Aufnahmen.
enum AudioSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Nur Mikrofon – eigene Stimme / Raumton.
    case microphone
    /// Nur Systemaudio – der vom System ausgegebene Ton (z. B. Remote-Teilnehmer
    /// eines Online-Meetings über Lautsprecher/Kopfhörer).
    case systemAudio
    /// Mikrofon + Systemaudio in eine Datei gemischt – der wichtige Modus für
    /// Meeting-Mitschnitte (Teams/Zoom): nur so sind eigene Stimme UND alle
    /// Remote-Teilnehmer in der Aufnahme, Voraussetzung für die Sprecherdiarisierung.
    case mixed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .microphone: return "Mikrofon"
        case .systemAudio: return "Systemaudio"
        case .mixed: return "Mikrofon + Systemaudio (gemischt)"
        }
    }

    /// Erläuterung für Wizard/Settings.
    var detail: String {
        switch self {
        case .microphone: return "Nur die eigene Stimme bzw. der Raumton."
        case .systemAudio: return "Nur der System-Sound, z. B. Remote-Teilnehmer eines Online-Meetings."
        case .mixed: return "Beide Quellen gemischt – empfohlen für Meeting-Mitschnitte, damit alle Stimmen diarisiert werden können."
        }
    }
}

/// Unterstützte Transkript-Sprachen (Deutsch im Fokus, Englisch optional; weitere später).
enum TranscriptLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case german = "de"
    case english = "en"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .german: return "Deutsch"
        case .english: return "Englisch"
        }
    }
}

/// Backend-Profil des Transkriptions-Dienstes – siehe `BackendProfile.swift`.
enum BackendProfileKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Selbst gehosteter, diarisierungsfähiger Whisper-Dienst (WhisperX / whisper-diarization
    /// mit Pyannote auf dem GPU-Node). Liefert Sprecher-Segmente. Standard.
    case diarization
    /// Einfacher OpenAI-kompatibler STT-Dienst (/v1/audio/transcriptions) ohne Diarisierung.
    case openAICompatible

    var id: String { rawValue }

    var label: String {
        switch self {
        case .diarization: return "Diarization-Dienst (WhisperX)"
        case .openAICompatible: return "OpenAI-kompatibel (ohne Sprecher)"
        }
    }
}

/// Alle Nutzer-Einstellungen als ein Codable-Wert. Persistenz über `SettingsStore`
/// (UserDefaults). UI-frei gehalten – auf Android würde dasselbe Modell mit
/// SharedPreferences/DataStore funktionieren.
struct AppSettings: Codable, Equatable, Sendable {
    /// Basis-URL des Transkriptions-Dienstes, z. B. "http://gpu-node:9000".
    var endpointURL: String
    /// Optionaler API-Key. Wird als `Authorization: Bearer <key>` mitgesendet,
    /// wenn gesetzt (der WhisperX-Dienst antwortet sonst mit 403). Leer = kein Header.
    ///
    /// **Wird NICHT in UserDefaults persistiert** (siehe `CodingKeys` – kein `apiKey`),
    /// sondern sicher in der Keychain (`KeychainStore`). `AppState` hydriert dieses Feld
    /// beim Start aus der Keychain und schreibt Änderungen dorthin zurück.
    var apiKey: String
    var backendProfile: BackendProfileKind
    /// Transkriptions-Modell auf dem Server (z. B. "large-v3").
    var model: String
    var audioSource: AudioSource
    var language: TranscriptLanguage
    /// Speicherorte; `nil` = App-Support-Standardordner.
    var audioDirectoryPath: String?
    var transcriptDirectoryPath: String?
    /// Security-Scoped Bookmarks für die vom Nutzer gewählten Ordner
    /// (nötig, damit der Sandbox-Zugriff App-Neustarts übersteht).
    var audioDirectoryBookmark: Data?
    var transcriptDirectoryBookmark: Data?
    /// Onboarding-Status: Wizard nur beim allerersten Start zeigen.
    var hasCompletedSetup: Bool
    /// WhisperKit-Modell für die Live-Transkription (klein = schnell).
    var liveModel: String

    static let `default` = AppSettings(
        endpointURL: "",
        apiKey: "",
        backendProfile: .diarization,
        model: "large-v3",
        audioSource: .microphone,
        language: .german,
        audioDirectoryPath: nil,
        transcriptDirectoryPath: nil,
        audioDirectoryBookmark: nil,
        transcriptDirectoryBookmark: nil,
        hasCompletedSetup: false,
        liveModel: "openai_whisper-base"
    )
}

extension AppSettings {
    /// Persistierte Felder. **`apiKey` fehlt bewusst** – er liegt in der Keychain, nicht
    /// im UserDefaults-Blob. Encode/Decode überspringen ihn dadurch automatisch.
    enum CodingKeys: String, CodingKey {
        case endpointURL, backendProfile, model, audioSource, language
        case audioDirectoryPath, transcriptDirectoryPath
        case audioDirectoryBookmark, transcriptDirectoryBookmark
        case hasCompletedSetup, liveModel
    }

    /// Toleranter Decoder: fehlende Felder fallen auf den `.default`-Wert zurück, statt
    /// das ganze Laden scheitern zu lassen. Hält die Persistenz vorwärts-/rückwärtskompatibel.
    /// `apiKey` wird hier auf "" gesetzt und anschließend von `AppState` aus der Keychain hydriert.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.default
        endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL) ?? d.endpointURL
        apiKey = "" // niemals aus dem UserDefaults-Blob – kommt aus der Keychain
        backendProfile = try c.decodeIfPresent(BackendProfileKind.self, forKey: .backendProfile) ?? d.backendProfile
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        audioSource = try c.decodeIfPresent(AudioSource.self, forKey: .audioSource) ?? d.audioSource
        language = try c.decodeIfPresent(TranscriptLanguage.self, forKey: .language) ?? d.language
        audioDirectoryPath = try c.decodeIfPresent(String.self, forKey: .audioDirectoryPath)
        transcriptDirectoryPath = try c.decodeIfPresent(String.self, forKey: .transcriptDirectoryPath)
        audioDirectoryBookmark = try c.decodeIfPresent(Data.self, forKey: .audioDirectoryBookmark)
        transcriptDirectoryBookmark = try c.decodeIfPresent(Data.self, forKey: .transcriptDirectoryBookmark)
        hasCompletedSetup = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedSetup) ?? d.hasCompletedSetup
        liveModel = try c.decodeIfPresent(String.self, forKey: .liveModel) ?? d.liveModel
    }
}
