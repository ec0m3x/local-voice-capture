import AVFoundation
import Foundation

/// Mikrofonaufnahme über AVAudioEngine. Der Input-Tap liefert Buffer im nativen
/// Geräteformat; `WAVFileWriter` konvertiert auf 16 kHz/mono/16-bit.
@MainActor
final class MicrophoneRecorder: AudioRecorder {
    private var engine: AVAudioEngine?
    private var writer: WAVFileWriter?

    private(set) var isRecording = false

    func start(outputURL: URL) async throws {
        guard !isRecording else { throw AudioRecorderError.alreadyRecording }

        // Mikrofon-Berechtigung (Info.plist: NSMicrophoneUsageDescription).
        let granted = await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                continuation.resume(returning: allowed)
            }
        }
        guard granted else { throw AudioRecorderError.microphonePermissionDenied }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let writer = try WAVFileWriter(outputURL: outputURL, sourceFormat: format)

        // Der Tap läuft auf einem Audio-Thread; WAVFileWriter wird ausschließlich
        // von diesem einen Tap benutzt (keine weitere Synchronisation nötig).
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            try? writer.write(buffer)
        }

        engine.prepare()
        try engine.start()

        self.engine = engine
        self.writer = writer
        isRecording = true
    }

    func stop() async -> TimeInterval {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        let duration = writer?.duration ?? 0
        engine = nil
        writer = nil // AVAudioFile finalisiert die Datei beim Freigeben.
        isRecording = false
        return duration
    }
}
