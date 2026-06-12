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
        didSet { settingsStore.save(settings) }
    }

    // MARK: - Services

    let queue: TranscriptionQueue
    let health: HealthChecker
    let liveTranscriber = LiveTranscriber()
    @ObservationIgnored let fileStore: FileStore
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let microphoneRecorder = MicrophoneRecorder()
    @ObservationIgnored private let systemAudioRecorder = SystemAudioRecorder()

    // MARK: - UI-Zustand

    var captureMode: CaptureMode = .record
    private(set) var isRecording = false
    private(set) var recordingStartedAt: Date?
    var lastErrorMessage: String?
    private(set) var transcriptFiles: [TranscriptFile] = []
    /// Signal an den FloatingPanelController, das Live-Popup zu zeigen/verstecken.
    var isLivePopupVisible = false

    init(settingsStore: SettingsStore = SettingsStore(), fileStore: FileStore = .shared) {
        self.settingsStore = settingsStore
        self.fileStore = fileStore
        let loaded = settingsStore.load()
        self.settings = loaded

        // Settings-Zugriff der Services über Closure, damit Änderungen sofort greifen.
        // (settingsStore.load() statt self.settings vermeidet eine Retain-Zyklus-Falle
        //  und ist hier unkritisch, da save() bei jeder Änderung sofort schreibt.)
        let store = settingsStore
        let provider: @MainActor () -> AppSettings = { store.load() }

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

    private var activeRecorder: AudioRecorder {
        settings.audioSource == .microphone ? microphoneRecorder : systemAudioRecorder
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
        let startedAt = Date()
        let fileName = FileStore.audioFileName(for: startedAt)
        let directory = fileStore.audioDirectory(settings: settings)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName)

        do {
            try await activeRecorder.start(outputURL: url)
            isRecording = true
            recordingStartedAt = startedAt
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func stopRecording() async {
        guard isRecording else { return }
        let recorder = activeRecorder
        let duration = await recorder.stop()
        isRecording = false

        guard let startedAt = recordingStartedAt else { return }
        recordingStartedAt = nil

        let fileName = FileStore.audioFileName(for: startedAt)
        let directory = fileStore.audioDirectory(settings: settings)
        let url = directory.appendingPathComponent(fileName)

        let recording = Recording(
            fileName: fileName,
            filePath: url.path,
            recordedAt: startedAt,
            duration: duration,
            sourceLabel: settings.audioSource.label
        )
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
