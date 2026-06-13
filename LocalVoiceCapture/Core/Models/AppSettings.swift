import Foundation

/// Audioquelle für Aufnahmen.
enum AudioSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Nur Mikrofon – eigene Stimme / Raumton.
    case microphone
    /// Nur Systemaudio – der vom System ausgegebene Ton (z. B. Remote-Teilnehmer
    /// eines Online-Meetings über Lautsprecher/Kopfhörer).
    case systemAudio
    /// Meeting-Modus: Mikrofon UND Systemaudio gleichzeitig, aber in zwei **getrennte**
    /// Spuren. Mic = du (eindeutig, eigener Name), Systemaudio wird diarisiert; beide
    /// werden transkribiert und per Zeitstempel zu einem Transkript zusammengeführt.
    /// Der wichtige Modus für Meeting-Mitschnitte (Teams/Zoom) – deutlich bessere
    /// Sprechertrennung als ein Mono-Mix.
    case meeting

    var id: String { rawValue }

    var label: String {
        switch self {
        case .microphone: return "Mikrofon"
        case .systemAudio: return "Systemaudio"
        case .meeting: return "Meeting (Mikrofon + Systemaudio, getrennt)"
        }
    }

    /// Erläuterung für Wizard/Settings.
    var detail: String {
        switch self {
        case .microphone: return "Nur die eigene Stimme bzw. der Raumton."
        case .systemAudio: return "Nur der System-Sound, z. B. Remote-Teilnehmer eines Online-Meetings."
        case .meeting: return "Mic und Systemaudio getrennt aufnehmen: du wirst eindeutig erkannt, die Remote-Teilnehmer diarisiert, alles zu einem Transkript zusammengeführt. Empfohlen für Teams/Zoom."
        }
    }

    /// SF-Symbol für die kompakte Anzeige (Floating Panel).
    var systemImage: String {
        switch self {
        case .microphone: return "mic"
        case .systemAudio: return "speaker.wave.2"
        case .meeting: return "person.2.wave.2"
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
    /// Dein Anzeigename – im Meeting-Modus bekommt die Mikrofon-Spur dieses Label
    /// (im Dashboard wie jeder Sprecher umbenennbar).
    var userName: String
    /// Speicherorte; `nil` = App-Support-Standardordner.
    var audioDirectoryPath: String?
    var transcriptDirectoryPath: String?
    /// Standard-Export-Ordner für Text/Markdown-Exporte (`nil` = App-Support-Standard).
    var exportDirectoryPath: String?
    /// Security-Scoped Bookmarks für die vom Nutzer gewählten Ordner
    /// (nötig, damit der Sandbox-Zugriff App-Neustarts übersteht).
    var audioDirectoryBookmark: Data?
    var transcriptDirectoryBookmark: Data?
    var exportDirectoryBookmark: Data?
    /// Alle fertigen Transkripte automatisch in den Standard-Export-Ordner schreiben.
    var autoExportEnabled: Bool
    /// Format für den (Auto-)Export.
    var exportFormat: TranscriptExportFormat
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
        userName: "Ich",
        audioDirectoryPath: nil,
        transcriptDirectoryPath: nil,
        exportDirectoryPath: nil,
        audioDirectoryBookmark: nil,
        transcriptDirectoryBookmark: nil,
        exportDirectoryBookmark: nil,
        autoExportEnabled: false,
        exportFormat: .text,
        hasCompletedSetup: false,
        liveModel: "openai_whisper-base"
    )
}

extension AppSettings {
    /// Persistierte Felder. **`apiKey` fehlt bewusst** – er liegt in der Keychain, nicht
    /// im UserDefaults-Blob. Encode/Decode überspringen ihn dadurch automatisch.
    enum CodingKeys: String, CodingKey {
        case endpointURL, backendProfile, model, audioSource, language, userName
        case audioDirectoryPath, transcriptDirectoryPath, exportDirectoryPath
        case audioDirectoryBookmark, transcriptDirectoryBookmark, exportDirectoryBookmark
        case autoExportEnabled, exportFormat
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
        // Enums mit `try?`: ein unbekannter Raw-Value (z. B. eine entfernte Audioquelle
        // wie das frühere "mixed") fällt auf den Default zurück, statt das ganze Laden
        // scheitern zu lassen und damit alle Settings zu verlieren.
        backendProfile = (try? c.decodeIfPresent(BackendProfileKind.self, forKey: .backendProfile)) ?? d.backendProfile
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        audioSource = (try? c.decodeIfPresent(AudioSource.self, forKey: .audioSource)) ?? d.audioSource
        language = (try? c.decodeIfPresent(TranscriptLanguage.self, forKey: .language)) ?? d.language
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? d.userName
        audioDirectoryPath = try c.decodeIfPresent(String.self, forKey: .audioDirectoryPath)
        transcriptDirectoryPath = try c.decodeIfPresent(String.self, forKey: .transcriptDirectoryPath)
        exportDirectoryPath = try c.decodeIfPresent(String.self, forKey: .exportDirectoryPath)
        audioDirectoryBookmark = try c.decodeIfPresent(Data.self, forKey: .audioDirectoryBookmark)
        transcriptDirectoryBookmark = try c.decodeIfPresent(Data.self, forKey: .transcriptDirectoryBookmark)
        exportDirectoryBookmark = try c.decodeIfPresent(Data.self, forKey: .exportDirectoryBookmark)
        autoExportEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoExportEnabled) ?? d.autoExportEnabled
        exportFormat = (try? c.decodeIfPresent(TranscriptExportFormat.self, forKey: .exportFormat)) ?? d.exportFormat
        hasCompletedSetup = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedSetup) ?? d.hasCompletedSetup
        liveModel = try c.decodeIfPresent(String.self, forKey: .liveModel) ?? d.liveModel
    }
}
