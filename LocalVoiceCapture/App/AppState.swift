import Foundation
import Observation

/// Ein gespeichertes Transkript-JSON im Transkript-Ordner (für die Dashboard-Übersicht).
struct TranscriptFile: Identifiable, Equatable {
    var url: URL
    var transcript: Transcript
    var id: UUID { transcript.id }

    var displayName: String { url.deletingPathExtension().lastPathComponent }
}

/// Aufnahme-Modus des Floating Buttons.
enum CaptureMode: String, CaseIterable, Identifiable {
    case record   // normale Aufnahme → Queue → Server-Transkription
    case live     // Live-Transkription on-device, nichts wird gespeichert

    var id: String { rawValue }

    var label: String {
        switch self {
        case .record: return "Aufnahme"
        case .live: return "Live-Transkription"
        }
    }
}

/// Zentrale Fassade zwischen Core-Logik und UI. Die Views sprechen ausschließlich
/// mit dem AppState; die Core-Services kennen umgekehrt keine UI. (Für die spätere
/// Android-Portierung entspräche das einem ViewModel über denselben Core-Klassen.)
@MainActor
@Observable
final class AppState {
    // MARK: - Settings

    var settings: AppSettings {
        didSet {
            settingsStore.save(settings) // Blob ohne apiKey (siehe AppSettings.CodingKeys)
            if settings.apiKey != oldValue.apiKey {
                keychain.save(settings.apiKey) // API-Key sicher in die Keychain
            }
        }
    }

    // MARK: - Services

    let queue: TranscriptionQueue
    let health: HealthChecker
    let liveTranscriber = LiveTranscriber()
    @ObservationIgnored let fileStore: FileStore
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let microphoneRecorder = MicrophoneRecorder()
    @ObservationIgnored private let systemAudioRecorder = SystemAudioRecorder()
    @ObservationIgnored private let dualStreamRecorder = DualStreamRecorder()
    /// Bei laufender Aufnahme die tatsächlich gestartete Quelle (damit Stop korrekt
    /// arbeitet, auch wenn der Nutzer die Einstellung zwischendurch ändert).
    @ObservationIgnored private var recordingSource: AudioSource?

    // MARK: - UI-Zustand

    var captureMode: CaptureMode = .record
    private(set) var isRecording = false
    private(set) var recordingStartedAt: Date?
    var lastErrorMessage: String?
    private(set) var transcriptFiles: [TranscriptFile] = []
    /// Signal an den FloatingPanelController, das Live-Popup zu zeigen/verstecken.
    var isLivePopupVisible = false

    init(
        settingsStore: SettingsStore = SettingsStore(),
        fileStore: FileStore = .shared,
        keychain: KeychainStore = KeychainStore()
    ) {
        self.settingsStore = settingsStore
        self.fileStore = fileStore
        self.keychain = keychain

        var loaded = settingsStore.load()
        // API-Key aus der Keychain hydrieren. Einmal-Migration: lag er noch im Klartext
        // im UserDefaults-Blob, in die Keychain umziehen und den Blob ohne Key neu schreiben.
        var key = keychain.load()
        if key == nil, let legacy = settingsStore.legacyPlaintextAPIKey() {
            keychain.save(legacy)
            settingsStore.save(loaded) // loaded.apiKey ist "" → Klartext-Key wird entfernt
            key = legacy
        }
        loaded.apiKey = key ?? ""
        self.settings = loaded // didSet feuert im init nicht – kein versehentliches Zurückschreiben

        // Settings-Zugriff der Services über Closure, damit Änderungen sofort greifen.
        // Der API-Key wird dabei jeweils frisch aus der Keychain hydriert.
        let store = settingsStore
        let keychainRef = keychain
        let provider: @MainActor () -> AppSettings = {
            var s = store.load()
            s.apiKey = keychainRef.load() ?? ""
            return s
        }

        let apiClient = TranscriptionAPIClient()
        self.queue = TranscriptionQueue(
            fileStore: fileStore,
            apiClient: apiClient,
            settingsProvider: provider
        )
        self.health = HealthChecker(apiClient: apiClient, settingsProvider: provider)

        queue.onTranscriptCompleted = { recording, _ in
            NotificationService.shared.notifyTranscriptCompleted(recordingName: recording.fileName)
        }
        health.onHealthy = { [weak self] in
            await self?.queue.processQueue()
            self?.reloadTranscripts()
        }

        reloadTranscripts()
    }

    /// Beim App-Start: Health-Check-Timer (15 min) starten, Notification-Erlaubnis holen.
    func startServices() {
        NotificationService.shared.requestAuthorization()
        health.start()
    }

    // MARK: - Aufnahme

    /// Einzelquellen-Recorder; der Meeting-Modus läuft über `dualStreamRecorder`.
    private func singleRecorder(for source: AudioSource) -> AudioRecorder {
        switch source {
        case .systemAudio: return systemAudioRecorder
        case .microphone, .meeting: return microphoneRecorder
        }
    }

    /// Dateiname der Systemaudio-Spur einer Meeting-Aufnahme ("…_system.wav").
    private static func systemTrackName(for micFileName: String) -> String {
        let base = (micFileName as NSString).deletingPathExtension
        return "\(base)_system.wav"
    }

    func toggleRecording() {
        Task {
            if isRecording {
                await stopRecording()
            } else {
                await startRecording()
            }
        }
    }

    func startRecording() async {
        guard !isRecording else { return }
        lastErrorMessage = nil
        let source = settings.audioSource
        let startedAt = Date()
        let directory = fileStore.audioDirectory(settings: settings)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let micName = FileStore.audioFileName(for: startedAt)
        let micURL = directory.appendingPathComponent(micName)

        do {
            if source == .meeting {
                let systemURL = directory.appendingPathComponent(Self.systemTrackName(for: micName))
                try await dualStreamRecorder.start(micURL: micURL, systemURL: systemURL)
            } else {
                try await singleRecorder(for: source).start(outputURL: micURL)
            }
            recordingSource = source
            isRecording = true
            recordingStartedAt = startedAt
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stopRecording() async {
        guard isRecording else { return }
        let source = recordingSource ?? settings.audioSource

        let duration: TimeInterval
        if source == .meeting {
            let durations = await dualStreamRecorder.stop()
            duration = max(durations.mic, durations.system)
        } else {
            duration = await singleRecorder(for: source).stop()
        }
        isRecording = false
        recordingSource = nil

        guard let startedAt = recordingStartedAt else { return }
        recordingStartedAt = nil

        let directory = fileStore.audioDirectory(settings: settings)
        let micName = FileStore.audioFileName(for: startedAt)
        let micURL = directory.appendingPathComponent(micName)

        let recording: Recording
        if source == .meeting {
            let systemName = Self.systemTrackName(for: micName)
            let systemURL = directory.appendingPathComponent(systemName)
            recording = Recording(
                fileName: micName,
                filePath: micURL.path,
                recordedAt: startedAt,
                duration: duration,
                sourceLabel: source.label,
                systemFileName: systemName,
                systemFilePath: systemURL.path
            )
        } else {
            recording = Recording(
                fileName: micName,
                filePath: micURL.path,
                recordedAt: startedAt,
                duration: duration,
                sourceLabel: source.label
            )
        }
        queue.enqueue(recording)

        // Sofort prüfen, ob der Dienst läuft – nicht erst beim nächsten 15-min-Tick.
        Task { await health.checkNow() }
    }

    // MARK: - Live-Transkription

    func toggleLive() {
        if liveTranscriber.isActive {
            liveTranscriber.stop()
        } else {
            isLivePopupVisible = true
            Task {
                await liveTranscriber.start(
                    model: settings.liveModel,
                    language: settings.language.rawValue
                )
            }
        }
    }

    func closeLivePopup() {
        liveTranscriber.stop()
        isLivePopupVisible = false
    }

    // MARK: - Transkripte

    /// Lädt alle Transkript-JSONs aus dem konfigurierten Ordner (Dashboard-Übersicht).
    func reloadTranscripts() {
        let directory = fileStore.transcriptDirectory(settings: settings)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        transcriptFiles = urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url in
                guard let transcript = try? fileStore.readTranscript(at: url) else { return nil }
                return TranscriptFile(url: url, transcript: transcript)
            }
            .sorted { $0.transcript.recordingDate > $1.transcript.recordingDate }
    }

    /// Sprecher umbenennen: Mapping aktualisieren, Fließtext regenerieren, JSON neu schreiben.
    func renameSpeaker(in file: TranscriptFile, label: String, to name: String) {
        var transcript = file.transcript
        transcript.renameSpeaker(label, to: name)
        saveTranscript(transcript, at: file.url)
    }

    /// Transkript-Datei umbenennen und/oder verschieben (Name + Speicherort, Spez. §5).
    func moveTranscript(_ file: TranscriptFile, to destination: URL) {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: file.url, to: destination)
            reloadTranscripts()
        } catch {
            lastErrorMessage = "Transkript konnte nicht verschoben werden: \(error.localizedDescription)"
        }
    }

    // MARK: - Export

    /// Export-Text eines Transkripts im gewünschten Format.
    func exportText(for file: TranscriptFile, format: TranscriptExportFormat) -> String {
        TranscriptExporter.export(file.transcript, title: file.displayName, format: format)
    }

    /// Manueller Export: schreibt den Export-Text an eine konkrete URL (NSSavePanel).
    func writeExport(for file: TranscriptFile, to url: URL, format: TranscriptExportFormat) {
        do {
            try exportText(for: file, format: format).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            lastErrorMessage = "Export fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    /// Exportiert alle Transkripte im gewünschten Format in den Standard-Export-Ordner.
    /// Liefert die Anzahl geschriebener Dateien.
    @discardableResult
    func exportAllToDefault(format: TranscriptExportFormat) -> Int {
        let directory = fileStore.exportDirectory(settings: settings)
        var count = 0
        for file in transcriptFiles {
            let content = exportText(for: file, format: format)
            if (try? fileStore.writeExport(
                content,
                name: file.displayName,
                fileExtension: format.fileExtension,
                to: directory
            )) != nil {
                count += 1
            }
        }
        return count
    }

    private func saveTranscript(_ transcript: Transcript, at url: URL) {
        do {
            let directory = url.deletingLastPathComponent()
            let name = url.deletingPathExtension().lastPathComponent
            _ = try fileStore.writeTranscript(transcript, name: name, to: directory)
            reloadTranscripts()
        } catch {
            lastErrorMessage = "Transkript konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }
}
