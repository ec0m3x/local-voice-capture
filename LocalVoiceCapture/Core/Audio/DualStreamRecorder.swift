import Foundation

/// Meeting-Aufnahme: nimmt **Mikrofon und Systemaudio gleichzeitig in zwei getrennte
/// WAV-Dateien** auf (kein Mischen). Beide Quellen bleiben damit sauber getrennt –
/// Voraussetzung dafür, dass später „du" (Mic-Spur) eindeutig zugeordnet und nur die
/// Remote-Teilnehmer (System-Spur) diarisiert werden müssen.
///
/// Komposition der bestehenden Einzel-Recorder; beide laufen unabhängig (AVAudioEngine
/// bzw. ScreenCaptureKit) und kommen sich nicht in die Quere.
@MainActor
final class DualStreamRecorder {
    private let mic = MicrophoneRecorder()
    private let system = SystemAudioRecorder()

    private(set) var isRecording = false

    /// Startet beide Spuren. Fragt Mikrofon- UND Bildschirm-/Systemaudio-Berechtigung an.
    /// Schlägt der Systemaudio-Start fehl, wird die bereits laufende Mic-Aufnahme sauber
    /// zurückgerollt, damit keine halbe Aufnahme entsteht.
    func start(micURL: URL, systemURL: URL) async throws {
        guard !isRecording else { throw AudioRecorderError.alreadyRecording }
        try await mic.start(outputURL: micURL)
        do {
            try await system.start(outputURL: systemURL)
        } catch {
            _ = await mic.stop()
            try? FileManager.default.removeItem(at: micURL)
            throw error
        }
        isRecording = true
    }

    /// Stoppt beide Spuren und liefert deren Dauern.
    func stop() async -> (mic: TimeInterval, system: TimeInterval) {
        let micDuration = await mic.stop()
        let systemDuration = await system.stop()
        isRecording = false
        return (micDuration, systemDuration)
    }
}
