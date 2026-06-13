import AVFoundation
import Foundation
import Observation
import WhisperKit

/// Live-Transkription on-device über WhisperKit (CoreML, Apple Silicon).
///
/// Architektur (Spezifikation §6): Es wird **nichts gespeichert** – das Mikrofon-
/// Signal wird in einem Ring-Puffer gesammelt und in kurzen Abständen erneut
/// transkribiert ("rolling hypothesis"). Überschreitet der Puffer ~30 s (Whisper-
/// Fenstergröße), wird der bisherige Text festgeschrieben und der Puffer geleert.
/// Keine Diarisierung – hier zählt nur schneller Live-Text.
@MainActor
@Observable
final class LiveTranscriber {
    enum State: Equatable {
        case idle
        case loadingModel   // Modell-Download/-Kompilierung beim ersten Start
        case listening
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Festgeschriebener Text (abgeschlossene 30-s-Fenster).
    private(set) var committedText: String = ""
    /// Aktuelle Hypothese für das laufende Fenster.
    private(set) var hypothesisText: String = ""

    /// Gesamter anzeigbarer Text (für Popup + Copy-Button).
    var fullText: String {
        [committedText, hypothesisText]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    @ObservationIgnored private let whisperEngine = WhisperEngine()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var transcribeTask: Task<Void, Never>?
    @ObservationIgnored private let sampleBuffer = SampleBuffer()

    /// Kapselt die WhisperKit-Instanz außerhalb jeder Actor-Isolation: WhisperKits
    /// API ist `nonisolated async` und die Klasse nicht Sendable – jeder Aufruf aus
    /// einem Actor heraus würde die Region-Analyse von Swift 6 verletzen. Diese
    /// Engine ist deshalb selbst nicht isoliert (@unchecked Sendable); die Aufrufe
    /// erfolgen ausschließlich seriell aus der Transkriptions-Schleife des
    /// LiveTranscribers, die Instanz wird nie herausgereicht.
    private final class WhisperEngine: @unchecked Sendable {
        private var whisperKit: WhisperKit?
        private var loadedModelName: String?

        func load(model: String) async throws {
            if whisperKit == nil || loadedModelName != model {
                // WhisperKit lädt das Modell selbst herunter und cacht es lokal.
                whisperKit = try await WhisperKit(WhisperKitConfig(model: model))
                loadedModelName = model
            }
        }

        func transcribe(samples: [Float], language: String) async throws -> String {
            guard let whisperKit else { return "" }
            let options = DecodingOptions(
                task: .transcribe,
                language: language,
                temperature: 0,
                withoutTimestamps: true
            )
            let results = try await whisperKit.transcribe(audioArray: samples, decodeOptions: options)
            return results.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Thread-sicherer Sammelpuffer für 16-kHz-Float-Samples (Tap-Thread → Task).
    private final class SampleBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [Float] = []

        func append(_ newSamples: [Float]) {
            lock.lock(); defer { lock.unlock() }
            samples.append(contentsOf: newSamples)
        }

        func snapshot() -> [Float] {
            lock.lock(); defer { lock.unlock() }
            return samples
        }

        func reset() {
            lock.lock(); defer { lock.unlock() }
            samples.removeAll()
        }
    }

    /// Konvertiert die Mikrofon-Tap-Buffer auf 16 kHz Mono-Float und hängt sie an den
    /// `SampleBuffer`. `@unchecked Sendable`, weil `AVAudioConverter` nicht Sendable ist,
    /// aber ausschließlich seriell vom Tap-Thread benutzt wird. Entscheidend: Dadurch kann
    /// der Tap-Block `@Sendable` (nicht main-actor-isoliert) sein – sonst löst die
    /// Swift-Runtime beim Aufruf auf dem Audio-Thread eine Isolations-Assertion aus
    /// (Crash, identisch zum früheren MicrophoneRecorder-Bug).
    private final class TapConverter: @unchecked Sendable {
        private let converter: AVAudioConverter
        private let targetFormat: AVAudioFormat
        private let sourceSampleRate: Double
        private let sink: SampleBuffer

        init?(sourceFormat: AVAudioFormat, sink: SampleBuffer) {
            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
                return nil
            }
            self.converter = converter
            self.targetFormat = targetFormat
            self.sourceSampleRate = sourceFormat.sampleRate
            self.sink = sink
        }

        func process(_ pcmBuffer: AVAudioPCMBuffer) {
            let ratio = 16_000.0 / sourceSampleRate
            let capacity = AVAudioFrameCount(Double(pcmBuffer.frameLength) * ratio) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var consumed = false
            _ = converter.convert(to: outBuffer, error: nil) { _, inputStatus in
                if consumed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                inputStatus.pointee = .haveData
                return pcmBuffer
            }
            guard outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] else { return }
            sink.append(Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength))))
        }
    }

    // MARK: - Lebenszyklus

    /// Startet den Live-Modus. Lädt beim ersten Mal das WhisperKit-Modell
    /// (Download von Hugging Face, danach lokal gecacht).
    func start(model: String, language: String) async {
        guard !isActive else { return }
        committedText = ""
        hypothesisText = ""

        do {
            // Modell beim ersten Mal laden (Download + CoreML-Kompilierung); ein
            // granularer Download-Fortschritt ist über die einfache Init-API
            // nicht verfügbar → die UI zeigt einen unbestimmten Spinner.
            state = .loadingModel
            try await whisperEngine.load(model: model)

            try startEngine()
            state = .listening
            startTranscriptionLoop(language: language)
        } catch {
            state = .failed(error.localizedDescription)
            stopEngine()
        }
    }

    func stop() {
        transcribeTask?.cancel()
        transcribeTask = nil
        stopEngine()
        // Text bleibt stehen (Spezifikation): Popup zeigt ihn weiter an, bis der
        // Nutzer es schließt; erst der nächste start() setzt ihn zurück.
        if hypothesisText.isEmpty == false {
            committedText = fullText
            hypothesisText = ""
        }
        state = .idle
    }

    var isActive: Bool {
        state == .listening || state == .loadingModel
    }

    // MARK: - Audio

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)

        guard let tapConverter = TapConverter(sourceFormat: format, sink: sampleBuffer) else {
            throw NSError(domain: "LiveTranscriber", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Audio-Konverter für Live-Transkription konnte nicht erstellt werden."
            ])
        }

        // @Sendable-Tap-Block: nicht main-actor-isoliert (läuft auf dem Audio-Thread),
        // arbeitet nur über die Sendable TapConverter-Box – sonst Isolations-Crash.
        let tapBlock: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { pcmBuffer, _ in
            tapConverter.process(pcmBuffer)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: tapBlock)

        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        sampleBuffer.reset()
    }

    // MARK: - Transkriptions-Schleife

    private func startTranscriptionLoop(language: String) {
        transcribeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !Task.isCancelled else { return }
                await self.transcribeCurrentBuffer(language: language)
            }
        }
    }

    private func transcribeCurrentBuffer(language: String) async {
        let samples = sampleBuffer.snapshot()
        // Mindestens 1 s Audio, sonst liefert Whisper nur Rauschen.
        guard samples.count >= 16_000 else { return }

        do {
            let text = try await whisperEngine.transcribe(samples: samples, language: language)
            guard state == .listening else { return }
            hypothesisText = text

            // Whisper-Fenster ist 30 s: Puffer festschreiben und neu beginnen.
            if samples.count >= 28 * 16_000 {
                committedText = fullText
                hypothesisText = ""
                sampleBuffer.reset()
            }
        } catch {
            // Einzelne fehlgeschlagene Durchläufe ignorieren (nächster Tick versucht es erneut).
        }
    }
}
