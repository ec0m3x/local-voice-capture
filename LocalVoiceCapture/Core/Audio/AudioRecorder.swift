import Foundation

/// Gemeinsame Schnittstelle für Mikrofon- und Systemaudio-Aufnahme.
/// Beide Implementierungen liefern dieselbe WAV-Datei (16 kHz/mono/16-bit) –
/// die restliche App muss die Quelle nicht kennen.
@MainActor
protocol AudioRecorder: AnyObject {
    var isRecording: Bool { get }

    /// Startet die Aufnahme in die angegebene Datei. Fragt fehlende Berechtigungen an
    /// und wirft einen verständlichen Fehler, wenn sie verweigert wurden.
    func start(outputURL: URL) async throws

    /// Stoppt die Aufnahme und liefert die Dauer in Sekunden.
    func stop() async -> TimeInterval
}

enum AudioRecorderError: LocalizedError {
    case microphonePermissionDenied
    case systemAudioPermissionDenied
    case noDisplayFound
    case alreadyRecording

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Mikrofon-Zugriff verweigert. Bitte in Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon erlauben."
        case .systemAudioPermissionDenied:
            return "Systemaudio-Aufnahme verweigert. Bitte in Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudio-Aufnahme erlauben."
        case .noDisplayFound:
            return "Kein Display für die Systemaudio-Aufnahme gefunden."
        case .alreadyRecording:
            return "Es läuft bereits eine Aufnahme."
        }
    }
}
