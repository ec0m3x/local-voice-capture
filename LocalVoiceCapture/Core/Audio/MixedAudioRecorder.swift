import AVFoundation
import Foundation
import ScreenCaptureKit

/// Gemischte Aufnahme aus **Mikrofon + Systemaudio** in eine einzige WAV-Datei
/// (16 kHz/mono/16-bit). Der wichtige Modus für Meeting-Mitschnitte (Teams/Zoom):
/// nur so sind die eigene Stimme *und* alle Remote-Teilnehmer in der Aufnahme –
/// Voraussetzung dafür, dass die anschließende Diarisierung alle Stimmen trennen kann.
///
/// Architektur – gemeinsamer AVAudioEngine-Mixer-Graph:
///
///   Mikrofon  (inputNode) ─┐
///                          ├─▶ Mixer ──▶ mainMixerNode (outputVolume 0) ──▶ Output
///   Systemaudio (Player) ──┘     │
///                                └─▶ Tap ──▶ WAVFileWriter (16 kHz mono)
///
/// - Das Systemaudio kommt von ScreenCaptureKit als `CMSampleBuffer` und wird über
///   einen `AVAudioPlayerNode` in den Graphen eingespeist.
/// - Die Engine resampelt beide Quellen automatisch auf ihre Render-Clock; das
///   gleicht die unterschiedlichen Clock-Domains von Mic- und Systemaudio aus
///   (wichtig bei langen Meetings, sonst driften die Spuren auseinander).
/// - `mainMixerNode.outputVolume = 0` verhindert akustisches Feedback (das Mikro
///   wird nicht über die Lautsprecher ausgegeben); der Tap auf dem Zwischen-Mixer
///   greift das Summensignal in voller Lautstärke ab.
///
/// Berechtigungen: Dieser Modus braucht **beide** Freigaben – Mikrofon
/// (`NSMicrophoneUsageDescription`) und Bildschirm-/Systemaudio-Aufnahme (TCC).
/// Beide werden in `start()` nacheinander angefragt.
@MainActor
final class MixedAudioRecorder: NSObject, AudioRecorder {
    /// Teilt den Writer zwischen Mixer-Tap (Audio-Thread) und MainActor-Stop.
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

    /// Hält den Player für die nonisolated ScreenCaptureKit-Callbacks bereit und
    /// plant die eingehenden Systemaudio-Buffer threadsicher ein. `scheduleBuffer`
    /// ist selbst threadsicher; die Box stellt nur sicher, dass Start/Stop den
    /// Player nicht unter dem Callback wegziehen, und konvertiert die Buffer auf
    /// das Verbindungsformat des Players (exakter ASBD-Match ist Pflicht).
    private final class PlayerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var player: AVAudioPlayerNode?
        private var converter: AVAudioConverter?
        private let targetFormat: AVAudioFormat

        init(targetFormat: AVAudioFormat) {
            self.targetFormat = targetFormat
        }

        func set(_ player: AVAudioPlayerNode?) {
            lock.lock(); defer { lock.unlock() }
            self.player = player
            if player == nil { converter = nil }
        }

        func enqueue(_ incoming: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            guard let player else { return }

            // WICHTIG: `incoming` ist ein No-Copy-Buffer auf die CMSampleBuffer-Memory und
            // nur während des SCStream-Callbacks gültig. Der Player spielt asynchron später
            // ab – wir müssen den Buffer deshalb IMMER in einen eigenen (kopierten) Buffer
            // überführen, sonst rendert der Player freigegebenen Speicher → EXC_BAD_ACCESS
            // in AudioUnitRender. Der Konverter erzeugt stets einen eigenen Ziel-Buffer
            // (bei identischem Format eine reine Kopie).
            if converter == nil {
                converter = AVAudioConverter(from: incoming.format, to: targetFormat)
            }
            guard let converter, let owned = convert(incoming, with: converter) else { return }
            player.scheduleBuffer(owned, completionHandler: nil)
        }

        private func convert(
            _ buffer: AVAudioPCMBuffer,
            with converter: AVAudioConverter
        ) -> AVAudioPCMBuffer? {
            let ratio = targetFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return nil
            }
            var consumed = false
            var conversionError: NSError?
            let status = converter.convert(to: out, error: &conversionError) { _, inputStatus in
                if consumed { inputStatus.pointee = .noDataNow; return nil }
                consumed = true
                inputStatus.pointee = .haveData
                return buffer
            }
            guard conversionError == nil, status != .error, out.frameLength > 0 else { return nil }
            return out
        }
    }

    /// 48 kHz Stereo Float32 (deinterleaved) – Verbindungsformat Player → Mixer und
    /// gleichzeitig die SCStream-Konfiguration.
    private static let systemFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private var engine: AVAudioEngine?
    private var mixer: AVAudioMixerNode?
    private var systemPlayer: AVAudioPlayerNode?
    private var stream: SCStream?
    private let writerBox = WriterBox()
    // `let` + Sendable: Zugriff aus dem nonisolated SCStream-Callback erlaubt.
    private let playerBox = PlayerBox(targetFormat: MixedAudioRecorder.systemFormat)
    private let sampleQueue = DispatchQueue(label: "MixedAudioRecorder.samples")

    private(set) var isRecording = false

    func start(outputURL: URL) async throws {
        guard !isRecording else { throw AudioRecorderError.alreadyRecording }

        // 1) Mikrofon-Berechtigung.
        let micGranted = await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                continuation.resume(returning: allowed)
            }
        }
        guard micGranted else { throw AudioRecorderError.microphonePermissionDenied }

        // 2) Bildschirm-/Systemaudio-Berechtigung (löst bei Bedarf den TCC-Dialog aus).
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            throw AudioRecorderError.systemAudioPermissionDenied
        }
        guard let display = content.displays.first else {
            throw AudioRecorderError.noDisplayFound
        }

        // 3) Mixer-Graph aufbauen.
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)

        let mixer = AVAudioMixerNode()
        let player = AVAudioPlayerNode()
        engine.attach(mixer)
        engine.attach(player)

        engine.connect(input, to: mixer, format: inputFormat)
        engine.connect(player, to: mixer, format: Self.systemFormat)
        // Mixer an den Output hängen, damit die Engine den Graphen zieht; Output
        // stummschalten, damit nichts über die Lautsprecher zurückläuft (Feedback).
        engine.connect(mixer, to: engine.mainMixerNode, format: nil)
        engine.mainMixerNode.outputVolume = 0

        // Tap auf dem Zwischen-Mixer greift das Summensignal ab (unabhängig von der
        // Output-Lautstärke) und schreibt es in die WAV-Datei.
        let tapFormat = mixer.outputFormat(forBus: 0)
        writerBox.set(try WAVFileWriter(outputURL: outputURL, sourceFormat: tapFormat))
        // @Sendable-Tap-Block: nicht main-actor-isoliert (läuft auf dem Audio-Thread),
        // greift nur über die Sendable-Box auf den Writer zu – sonst Isolations-Crash.
        let box = writerBox
        let tapBlock: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            box.write(buffer)
        }
        mixer.installTap(onBus: 0, bufferSize: 4096, format: tapFormat, block: tapBlock)

        // 4) Systemaudio-Stream konfigurieren (nur Audio; Video minimal, da SCStream
        //    ohne Video-Konfiguration nicht startet).
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scStream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)

        // 5) Starten: Engine + Player vor dem Stream, damit eingehende Buffer sofort
        //    eingeplant und gerendert werden.
        playerBox.set(player)
        engine.prepare()
        try engine.start()
        player.play()
        try await scStream.startCapture()

        self.engine = engine
        self.mixer = mixer
        self.systemPlayer = player
        self.stream = scStream
        isRecording = true
    }

    func stop() async -> TimeInterval {
        // Reihenfolge: erst keine neuen Systemaudio-Buffer mehr (Stream stoppen + Player aus
        // der Box nehmen), dann Player und Engine stoppen, und erst NACH dem Engine-Stop den
        // Tap entfernen – so kann der Tap nicht während des Renderns wegfallen.
        if let stream {
            try? await stream.stopCapture()
        }
        playerBox.set(nil)
        systemPlayer?.stop()
        engine?.stop()
        mixer?.removeTap(onBus: 0)

        let duration = writerBox.duration
        writerBox.set(nil) // AVAudioFile finalisiert die Datei beim Freigeben.
        stream = nil
        systemPlayer = nil
        mixer = nil
        engine = nil
        isRecording = false
        return duration
    }
}

extension MixedAudioRecorder: SCStreamOutput {
    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio, sampleBuffer.isValid else { return }
        guard let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)

        try? sampleBuffer.withAudioBufferList { audioBufferList, _ in
            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                bufferListNoCopy: audioBufferList.unsafePointer
            ) else { return }
            playerBox.enqueue(pcmBuffer)
        }
    }
}
