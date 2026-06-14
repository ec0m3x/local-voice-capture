import AVFoundation
import Foundation
import Observation
import os
import Speech

/// Diagnose-Logger (sichtbar via `log stream --predicate 'subsystem == "de.sks-concept.LocalVoiceCapture"'`).
private let liveLog = Logger(subsystem: "de.sks-concept.LocalVoiceCapture", category: "live")

/// Live-Transkription **on-device** über Apples natives `SpeechAnalyzer` /
/// `SpeechTranscriber` (macOS 26+, dieselbe Technik wie die System-Live-Transkription).
///
/// Spezifikation §6: Es wird **nichts gespeichert** und nichts in die Cloud gesendet –
/// die Erkennung läuft vollständig lokal. Das Sprachmodell wird beim ersten Start
/// einmalig vom System heruntergeladen (`AssetInventory`) und danach offline genutzt.
/// Der Transcriber liefert einen Strom aus vorläufigen (volatile) und finalisierten
/// Ergebnissen; daraus bauen wir den Live-Text auf.
@MainActor
@Observable
final class LiveTranscriber {
    enum State: Equatable {
        case idle
        case loadingModel   // Sprachmodell wird (einmalig) vom System geladen
        case listening
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Finalisierter Text (stabil, ändert sich nicht mehr).
    private(set) var committedText: String = ""
    /// Aktuelle, noch vorläufige Hypothese.
    private(set) var hypothesisText: String = ""

    var fullText: String {
        [committedText, hypothesisText]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var transcriber: SpeechTranscriber?
    @ObservationIgnored private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var resultsTask: Task<Void, Never>?
    @ObservationIgnored private var feeder: AudioFeeder?
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var debugTask: Task<Void, Never>?
    @ObservationIgnored private var formatDebug = ""
    @ObservationIgnored private var resultCount = 0

    /// Warnung, wenn vom gewählten Eingang kein Audio kommt (z. B. Bluetooth-Headset
    /// im A2DP-Modus, das dem System kein Mikrofon-Signal liefert).
    private(set) var inputWarning: String?

    /// Analyse-Zeile fürs Live-Popup: Eingabe-/Zielformat, gefütterte Buffer, Ergebnisse.
    private(set) var debugInfo: String = ""

    var isActive: Bool {
        state == .listening || state == .loadingModel
    }

    /// Wandelt die Mikrofon-Tap-Buffer in das Analyzer-Format und speist sie in den
    /// Eingabe-Stream. `@unchecked Sendable`, weil `AVAudioConverter` nicht Sendable ist,
    /// aber nur seriell vom Tap-Thread benutzt wird – so kann der Tap-Block `@Sendable`
    /// (nicht main-actor-isoliert) sein (sonst Isolations-Crash auf dem Audio-Thread).
    private final class AudioFeeder: @unchecked Sendable {
        private let lock = NSLock()
        private let targetFormat: AVAudioFormat
        private let continuation: AsyncStream<AnalyzerInput>.Continuation
        private var converter: AVAudioConverter?
        private var converterSourceFormat: AVAudioFormat?
        private var fedCount = 0

        var fedSnapshot: Int {
            lock.lock(); defer { lock.unlock() }
            return fedCount
        }

        init(targetFormat: AVAudioFormat,
             continuation: AsyncStream<AnalyzerInput>.Continuation) {
            self.targetFormat = targetFormat
            self.continuation = continuation
        }

        func feed(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            // Konverter lazy aus dem ECHTEN Buffer-Format bauen (für Bluetooth wichtig:
            // das Laufzeit-Format steht erst beim ersten Buffer fest und kann vom vorab
            // gelesenen abweichen).
            if converter == nil || converterSourceFormat?.isEqual(buffer.format) == false {
                converter = AVAudioConverter(from: buffer.format, to: targetFormat)
                converterSourceFormat = buffer.format
            }
            guard let converter else { return }

            let ratio = targetFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
            guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0 else {
                liveLog.error("LIVE feed convert failed: \(String(describing: error), privacy: .public)")
                return
            }
            continuation.yield(AnalyzerInput(buffer: out))
            fedCount += 1
            if fedCount % 50 == 1 { liveLog.notice("LIVE fed \(self.fedCount) buffers") }
        }
    }

    // MARK: - Lebenszyklus

    /// `nonisolated`: Der Completion-Handler von `requestAuthorization` ist nicht
    /// `@Sendable` und wird auf einer Hintergrund-Queue aufgerufen. In einer
    /// nonisolated-Funktion ist der Closure nicht main-actor-isoliert → keine
    /// Isolations-Assertion (sonst Crash). `continuation.resume` ist thread-sicher.
    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func start(localeIdentifier: String) async {
        liveLog.notice("LIVE start() called, isActive=\(self.isActive), state=\(String(describing: self.state), privacy: .public)")
        guard !isActive else { return }
        committedText = ""
        hypothesisText = ""
        resultCount = 0
        inputWarning = nil
        debugInfo = ""

        do {
            // Spracherkennungs-Berechtigung (Info.plist: NSSpeechRecognitionUsageDescription).
            let authorized = await Self.requestSpeechAuthorization()
            guard authorized else {
                state = .failed("Spracherkennung nicht erlaubt. Bitte in den Systemeinstellungen → Datenschutz & Sicherheit → Spracherkennung freigeben.")
                return
            }

            let supported = await SpeechTranscriber.supportedLocales
            let installed = await SpeechTranscriber.installedLocales
            liveLog.notice("LIVE auth=\(authorized) requested=\(localeIdentifier, privacy: .public)")
            liveLog.notice("LIVE supported=\(supported.map { $0.identifier(.bcp47) }.joined(separator: ","), privacy: .public)")
            liveLog.notice("LIVE installed=\(installed.map { $0.identifier(.bcp47) }.joined(separator: ","), privacy: .public)")

            let locale = Locale(identifier: localeIdentifier)
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: []
            )

            // Modell beim ersten Mal (system-verwaltet) installieren.
            state = .loadingModel
            try await ensureModelInstalled(for: transcriber, locale: locale)
            liveLog.notice("LIVE model ensured")

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                liveLog.error("LIVE no analyzer format")
                state = .failed("Kein kompatibles Audioformat für die Spracherkennung verfügbar.")
                return
            }
            liveLog.notice("LIVE analyzerFormat=\(analyzerFormat.description, privacy: .public)")

            let (inputSequence, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            self.transcriber = transcriber
            self.analyzer = analyzer
            self.inputContinuation = continuation

            // Reihenfolge: erst Ergebnis-Loop + Analyzer starten, DANN Audio füttern.
            startResultsLoop(transcriber: transcriber)
            try await analyzer.start(inputSequence: inputSequence)
            try startEngine(analyzerFormat: analyzerFormat, continuation: continuation)
            liveLog.notice("LIVE engine started, listening")
            startMonitorTask()
            state = .listening
        } catch {
            state = .failed(error.localizedDescription)
            teardown()
        }
    }

    func stop() {
        resultsTask?.cancel()
        resultsTask = nil
        debugTask?.cancel()
        debugTask = nil
        feeder = nil
        inputContinuation?.finish()
        inputContinuation = nil
        // Text bleibt stehen (Spezifikation): Popup zeigt ihn weiter, bis es geschlossen
        // wird; erst der nächste start() setzt ihn zurück.
        if !hypothesisText.isEmpty {
            committedText = fullText
            hypothesisText = ""
        }
        let finishing = analyzer
        Task { try? await finishing?.finalizeAndFinishThroughEndOfInput() }
        analyzer = nil
        transcriber = nil
        stopEngine()
        state = .idle
    }

    private func teardown() {
        resultsTask?.cancel(); resultsTask = nil
        debugTask?.cancel(); debugTask = nil
        inputContinuation?.finish(); inputContinuation = nil
        analyzer = nil
        transcriber = nil
        feeder = nil
        stopEngine()
    }

    /// Überwacht, ob Audio vom Eingang ankommt. Bleibt die gefütterte Buffer-Anzahl
    /// nach ~2 s bei 0 (z. B. Bluetooth-Headset im A2DP-Modus ohne Mikrofon), wird eine
    /// verständliche Warnung gesetzt; sobald Audio fließt, verschwindet sie wieder.
    private func startMonitorTask() {
        debugTask?.cancel()
        debugTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                let fed = self.feeder?.fedSnapshot ?? 0
                ticks += 1
                self.debugInfo = "\(self.formatDebug) · fed=\(fed) · res=\(self.resultCount)"
                if fed > 0 {
                    self.inputWarning = nil
                } else {
                    // Kein Audio: Reconfigure erzwingen (fängt den ersten Start nach
                    // App-Launch ab, wo der A2DP→HFP-Wechsel nicht automatisch greift).
                    if ticks == 2 || ticks == 4 { self.handleConfigurationChange() }
                    if ticks >= 6 {
                        self.inputWarning = "Vom gewählten Mikrofon kommt kein Audio. Bluetooth-Headsets liefern dem System oft kein Mikrofon-Signal (A2DP-Modus) – bitte das interne Mikrofon verwenden."
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    // MARK: - Modell

    private func ensureModelInstalled(for transcriber: SpeechTranscriber, locale: Locale) async throws {
        let installed = await SpeechTranscriber.installedLocales
        let target = locale.identifier(.bcp47)
        if installed.contains(where: { $0.identifier(.bcp47) == target }) { return }

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }

    // MARK: - Audio

    private func startEngine(analyzerFormat: AVAudioFormat,
                             continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.inputFormat(forBus: 0)
        formatDebug = "in \(Int(inFormat.sampleRate))Hz/\(inFormat.channelCount)ch → \(Int(analyzerFormat.sampleRate))Hz/\(analyzerFormat.channelCount)ch"
        liveLog.notice("LIVE \(self.formatDebug, privacy: .public)")

        let feeder = AudioFeeder(targetFormat: analyzerFormat, continuation: continuation)
        self.feeder = feeder

        installTap(on: input, feeder: feeder)
        engine.prepare()
        try engine.start()
        self.engine = engine

        // Bei einem Geräte-/Format-Wechsel (z. B. Bluetooth A2DP → HFP nach dem Start)
        // stoppt die Engine und das Eingabeformat ändert sich. Darauf reagieren und den
        // Tap + die Engine mit dem neuen Format neu aufsetzen – sonst zieht die Engine
        // kein Audio und der HFP-Modus fällt nach 1–2 s wieder ab.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleConfigurationChange() }
        }
    }

    /// Installiert den Mikrofon-Tap. `format: nil` → die Engine nutzt das echte
    /// Laufzeit-Format des Eingangs (robust für Bluetooth, wo es sich bei HFP ändert).
    /// Der `@Sendable`-Block ist nicht main-actor-isoliert und greift nur über die
    /// Sendable AudioFeeder-Box zu.
    private func installTap(on input: AVAudioInputNode, feeder: AudioFeeder) {
        let tapBlock: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            feeder.feed(buffer)
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: nil, block: tapBlock)
    }

    private var lastReconfigure = Date.distantPast

    /// Setzt Tap **und** Engine neu auf (voller Stop+Start). Nur ein echter Neustart
    /// verhandelt das Eingabeformat des BT-Geräts neu (A2DP→HFP) – ein bloßes
    /// Neu-Installieren des Taps reicht nicht. Entprellt gegen Notification-Schleifen.
    private func handleConfigurationChange() {
        guard isActive, let engine, let feeder else { return }
        guard Date().timeIntervalSince(lastReconfigure) > 0.3 else { return }
        lastReconfigure = Date()

        let input = engine.inputNode
        input.removeTap(onBus: 0)
        engine.stop()
        installTap(on: input, feeder: feeder)
        engine.prepare()
        do {
            try engine.start()
            let inFormat = input.inputFormat(forBus: 0)
            liveLog.notice("LIVE reconfigure → in \(Int(inFormat.sampleRate), privacy: .public)Hz")
        } catch {
            liveLog.error("LIVE reconfigure start failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func stopEngine() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    // MARK: - Ergebnis-Strom

    private func startResultsLoop(transcriber: SpeechTranscriber) {
        resultsTask = Task { [weak self] in
            do {
                liveLog.notice("LIVE results loop started")
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters)
                    resultCount += 1
                    liveLog.notice("LIVE result isFinal=\(result.isFinal) text=\(text, privacy: .public)")
                    if result.isFinal {
                        self.appendFinal(text)
                    } else {
                        self.updateHypothesis(text)
                    }
                }
            } catch {
                // Stiller Abbruch (z. B. beim Stoppen) – kein Fehlerzustand nötig.
            }
        }
    }

    private func appendFinal(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { hypothesisText = ""; return }
        committedText = committedText.isEmpty ? trimmed : committedText + " " + trimmed
        hypothesisText = ""
    }

    private func updateHypothesis(_ text: String) {
        hypothesisText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
