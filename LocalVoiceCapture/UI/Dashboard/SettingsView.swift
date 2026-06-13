import AppKit
import SwiftUI

/// Settings-UI (Spezifikation §7): Endpoint, Backend-Profil, Modell (mit Listing
/// vom Dienst), Audioquelle, Sprache, Speicherorte. Alle Änderungen werden über
/// `AppState.settings` sofort persistiert.
struct SettingsView: View {
    @Bindable var appState: AppState

    @State private var availableModels: [String] = []
    @State private var isLoadingModels = false
    @State private var modelLoadError: String?

    var body: some View {
        Form {
            Section("Transkriptions-Dienst") {
                TextField("Endpoint-URL", text: $appState.settings.endpointURL, prompt: Text("http://gpu-node:9000"))
                    .textFieldStyle(.roundedBorder)
                SecureField("API-Key (optional)", text: $appState.settings.apiKey, prompt: Text("Bearer-Token, falls verlangt"))
                    .textFieldStyle(.roundedBorder)
                Picker("Backend-Profil", selection: $appState.settings.backendProfile) {
                    ForEach(BackendProfileKind.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 8, height: 8)
                        Text(statusText).font(.callout)
                        Button("Prüfen") {
                            Task { await appState.health.checkNow() }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Modell") {
                HStack {
                    if availableModels.isEmpty {
                        TextField("Modell", text: $appState.settings.model, prompt: Text("large-v3"))
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: .infinity)
                    } else {
                        Picker("Modell", selection: $appState.settings.model) {
                            ForEach(availableModels, id: \.self) { model in
                                Text(model).tag(model)
                            }
                            if !availableModels.contains(appState.settings.model) {
                                Text(appState.settings.model).tag(appState.settings.model)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                    Button {
                        Task { await loadModels() }
                    } label: {
                        if isLoadingModels {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Vom Dienst laden", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(appState.settings.endpointURL.isEmpty || isLoadingModels)
                }
                if let modelLoadError {
                    Text(modelLoadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Aufnahme") {
                Picker("Audioquelle", selection: $appState.settings.audioSource) {
                    ForEach(AudioSource.allCases) { source in
                        Text(source.label).tag(source)
                    }
                }
                Text(appState.settings.audioSource.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Sprache", selection: $appState.settings.language) {
                    ForEach(TranscriptLanguage.allCases) { language in
                        Text(language.label).tag(language)
                    }
                }
                if appState.settings.audioSource == .meeting {
                    TextField("Dein Name", text: $appState.settings.userName, prompt: Text("Ich"))
                        .help("Label für die Mikrofon-Spur im Meeting-Modus – später wie jeder Sprecher umbenennbar.")
                }
            }

            Section("Speicherorte") {
                directoryRow(
                    title: "Audiodateien",
                    currentPath: appState.settings.audioDirectoryPath
                        ?? appState.fileStore.defaultAudioDirectory.path
                ) { url, bookmark in
                    appState.settings.audioDirectoryPath = url.path
                    appState.settings.audioDirectoryBookmark = bookmark
                }
                directoryRow(
                    title: "Transkripte",
                    currentPath: appState.settings.transcriptDirectoryPath
                        ?? appState.fileStore.defaultTranscriptDirectory.path
                ) { url, bookmark in
                    appState.settings.transcriptDirectoryPath = url.path
                    appState.settings.transcriptDirectoryBookmark = bookmark
                    appState.reloadTranscripts()
                }
            }

            Section("Export") {
                Picker("Format", selection: $appState.settings.exportFormat) {
                    ForEach(TranscriptExportFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                directoryRow(
                    title: "Export-Ordner",
                    currentPath: appState.settings.exportDirectoryPath
                        ?? appState.fileStore.defaultExportDirectory.path
                ) { url, bookmark in
                    appState.settings.exportDirectoryPath = url.path
                    appState.settings.exportDirectoryBookmark = bookmark
                }
                Toggle("Alle Transkripte automatisch exportieren", isOn: $appState.settings.autoExportEnabled)
                Text("Wenn aktiv, wird jedes fertige Transkript zusätzlich als \(appState.settings.exportFormat.label) in den Export-Ordner geschrieben.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Live-Transkription (on-device)") {
                TextField("WhisperKit-Modell", text: $appState.settings.liveModel, prompt: Text("openai_whisper-base"))
                    .textFieldStyle(.roundedBorder)
                Text("Kleines Modell = schneller; das Modell wird beim ersten Start des Live-Modus heruntergeladen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Einstellungen")
        .toolbarTitleDisplayMode(.inline)
    }

    // MARK: - Hilfen

    private func directoryRow(
        title: String,
        currentPath: String,
        onPick: @escaping (URL, Data?) -> Void
    ) -> some View {
        LabeledContent(title) {
            HStack {
                Text(currentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Ordner wählen…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    panel.prompt = "Auswählen"
                    if panel.runModal() == .OK, let url = panel.url {
                        // Security-Scoped Bookmark, damit der Sandbox-Zugriff
                        // auf den Ordner App-Neustarts übersteht.
                        onPick(url, appState.fileStore.bookmark(for: url))
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func loadModels() async {
        isLoadingModels = true
        modelLoadError = nil
        defer { isLoadingModels = false }
        do {
            let models = try await TranscriptionAPIClient().listModels(
                endpoint: appState.settings.endpointURL,
                apiKey: appState.settings.apiKey,
                profile: appState.settings.backendProfile
            )
            availableModels = models
            if models.isEmpty {
                modelLoadError = "Der Dienst bietet kein Modell-Listing an – Modell bitte manuell eintragen."
            }
        } catch {
            modelLoadError = error.localizedDescription
        }
    }

    private var statusColor: Color {
        switch appState.health.state {
        case .online: return .green
        case .offline: return .orange
        case .unknown: return .gray
        }
    }

    private var statusText: String {
        switch appState.health.state {
        case .online: return "erreichbar"
        case .offline: return "offline"
        case .unknown: return "unbekannt"
        }
    }
}
