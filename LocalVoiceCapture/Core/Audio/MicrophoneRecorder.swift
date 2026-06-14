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
    private var configObserver: NSObjectProtocol?
    private var monitorTask: Task<Void, Never>?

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
        writerBox.set(try WAVFileWriter(outputURL: outputURL, sourceFormat: input.inputFormat(forBus: 0)))

        installTap(on: input)
        engine.prepare()
        try engine.start()
        self.engine = engine
        isRecording = true

        // Geräte-/Formatwechsel (z. B. Bluetooth A2DP → HFP nach dem Start) abfangen:
        // Tap + Engine mit dem neuen Format neu aufsetzen, sonst zieht die Engine kein
        // Audio (stille Aufnahme) und das Headset fällt aus dem HFP-Modus zurück.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleConfigurationChange() }
        }

        // Sicherheitsnetz: Kommt kurz nach Start kein Audio (z. B. beim ersten Start
        // nach App-Launch, wenn der A2DP→HFP-Wechsel nicht automatisch greift), den
        // Reconfigure erzwingen, statt eine stille Aufnahme zu produzieren.
        monitorTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self, self.isRecording else { return }
                if self.writerBox.duration > 0 { return } // Audio fließt – fertig.
                ticks += 1
                if ticks == 2 || ticks == 4 { self.handleConfigurationChange() }
                if ticks >= 6 { return }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// @Sendable-Tap-Block: nicht main-actor-isoliert, greift nur über die Sendable-Box
    /// auf den Writer zu. `format: nil` → echtes Laufzeit-Format (robust für Bluetooth).
    private func installTap(on input: AVAudioInputNode) {
        let box = writerBox
        let tapBlock: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            box.write(buffer)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: nil, block: tapBlock)
    }

    private var lastReconfigure = Date.distantPast

    /// Voller Stop+Start: nur so wird das BT-Eingabeformat (A2DP→HFP) neu verhandelt.
    /// Entprellt gegen Notification-Schleifen.
    private func handleConfigurationChange() {
        guard isRecording, let engine else { return }
        guard Date().timeIntervalSince(lastReconfigure) > 0.3 else { return }
        lastReconfigure = Date()

        let input = engine.inputNode
        input.removeTap(onBus: 0)
        engine.stop()
        installTap(on: input)
        engine.prepare()
        try? engine.start()
    }

    func stop() async -> TimeInterval {
        monitorTask?.cancel()
        monitorTask = nil
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        let duration = writerBox.duration
        engine = nil
        writerBox.set(nil) // AVAudioFile finalisiert die Datei beim Freigeben.
        isRecording = false
        return duration
    }
}
