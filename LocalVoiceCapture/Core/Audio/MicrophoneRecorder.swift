import AVFoundation
import Foundation

/// Mikrofonaufnahme über AVAudioEngine. Der Input-Tap liefert Buffer im nativen
/// Geräteformat; `WAVFileWriter` konvertiert auf 16 kHz/mono/16-bit.
@MainActor
final class MicrophoneRecorder: AudioRecorder {
    /// Der Tap-Block läuft auf dem Echtzeit-Audio-Thread und muss deshalb `@Sendable`
    /// (nicht main-actor-isoliert) sein – sonst löst die Swift-Runtime beim Aufruf
    /// eine Isolations-Assertion aus und die App stürzt ab. Der Writer wird über diese
    /// lock-geschützte Box geteilt, damit Tap-Thread und MainActor-Stop sich nicht
    /// in die Quere kommen.
    private final class WriterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var writer: WAVFileWriter?

        func set(_ writer: WAVFileWriter?) {
            lock.lock(); defer { lock.unlock() }
            self.writer = writer
        }

        func write(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            try? writer?.write(buffer)
        }

        var duration: TimeInterval {
            lock.lock(); defer { lock.unlock() }
            return writer?.duration ?? 0
        }
    }

    private var engine: AVAudioEngine?
    private let writerBox = WriterBox()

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
        writerBox.set(try WAVFileWriter(outputURL: outputURL, sourceFormat: format))

        // @Sendable-Tap-Block: nicht main-actor-isoliert, greift nur über die
        // Sendable-Box auf den Writer zu (siehe WriterBox-Doku).
        let box = writerBox
        let tapBlock: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            box.write(buffer)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: tapBlock)

        engine.prepare()
        try engine.start()

        self.engine = engine
        isRecording = true
    }

    func stop() async -> TimeInterval {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        let duration = writerBox.duration
        engine = nil
        writerBox.set(nil) // AVAudioFile finalisiert die Datei beim Freigeben.
        isRecording = false
        return duration
    }
}
