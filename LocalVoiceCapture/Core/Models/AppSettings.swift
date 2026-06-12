import Foundation

/// Audioquelle für Aufnahmen.
enum AudioSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case microphone
    case systemAudio

    var id: String { rawValue }

    var label: String {
        switch self {
        case .microphone: return "Mikrofon"
        case .systemAudio: return "Systemaudio"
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
