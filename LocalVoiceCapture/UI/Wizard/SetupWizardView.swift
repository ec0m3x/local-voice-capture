import AppKit
import SwiftUI

/// Setup-Wizard beim allerersten Start (Spezifikation §8).
/// Reihenfolge: Begrüßung → Dienst-URL (mit Live-Verbindungstest) → Modell-Auswahl
/// (vom Dienst gefetcht, Fallback: manuelle Eingabe) → restliche Einstellungen.
struct SetupWizardView: View {
    enum Step: Int, CaseIterable {
        case welcome
        case endpoint
        case model
        case preferences
    }

    @Bindable var appState: AppState
    @State private var step: Step = .welcome

    // Endpoint-Schritt
    @State private var connectionTestState: ConnectionTestState = .idle
    // Modell-Schritt
    @State private var availableModels: [String] = []
    @State private var isLoadingModels = false
    @State private var modelListingUnavailable = false

    enum ConnectionTestState: Equatable {
        case idle, testing, success, failure(String)
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(28)
            Divider()
            footer
                .padding(16)
        }
        .frame(minWidth: 640, minHeight: 440)
    }

    // MARK: - Schritte

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcomeStep
        case .endpoint: endpointStep
        case .model: modelStep
        case .preferences: preferencesStep
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Willkommen bei Local Voice Capture")
                .font(.largeTitle.bold())
            Text("""
            Diese App nimmt Audio auf, speichert es lokal und transkribiert es über deinen \
            selbst gehosteten Whisper-Dienst – inklusive Sprechererkennung. Zusätzlich gibt \
            es eine Live-Transkription, die komplett auf diesem Mac läuft.

            In den nächsten Schritten richten wir den Transkriptions-Dienst, das Modell und \
            deine bevorzugten Einstellungen ein.
            """)
            .font(.body)
            .foregroundStyle(.secondary)
        }
    }

    private var endpointStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Transkriptions-Dienst")
                .font(.title.bold())
            Text("Wo läuft dein diarisierungsfähiger Whisper-Dienst (z. B. WhisperX auf dem GPU-Node)?")
                .foregroundStyle(.secondary)

            TextField("Endpoint-URL", text: $appState.settings.endpointURL, prompt: Text("http://gpu-node:9000"))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 420)
                .onChange(of: appState.settings.endpointURL) {
                    connectionTestState = .idle
                }

            Picker("Backend-Profil", selection: $appState.settings.backendProfile) {
                ForEach(BackendProfileKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .frame(maxWidth: 420)

            VStack(alignment: .leading, spacing: 4) {
                SecureField("API-Key (optional)", text: $appState.settings.apiKey, prompt: Text("Bearer-Token, falls der Dienst einen verlangt"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 420)
                    .onChange(of: appState.settings.apiKey) {
                        connectionTestState = .idle
                    }
                Text("Wird als „Authorization: Bearer …“ gesendet. Leer lassen, wenn der Dienst keinen Key braucht.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("Verbindung testen") {
                    Task { await testConnection() }
                }
                .disabled(appState.settings.endpointURL.isEmpty || connectionTestState == .testing)

                switch connectionTestState {
                case .idle:
                    EmptyView()
                case .testing:
                    ProgressView().controlSize(.small)
                case .success:
                    Label("Dienst erreichbar", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .failure(let message):
                    Label(message, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }

            Text("Tipp: Der Dienst muss gerade nicht laufen – Aufnahmen werden gepuffert und transkribiert, sobald er erreichbar ist.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Modell auswählen")
                .font(.title.bold())

            if isLoadingModels {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verfügbare Modelle werden vom Dienst geladen…")
                        .foregroundStyle(.secondary)
                }
            } else if !availableModels.isEmpty {
                Text("Diese Modelle bietet dein Dienst an:")
                    .foregroundStyle(.secondary)
                List(availableModels, id: \.self, selection: Binding(
                    get: { appState.settings.model },
                    set: { appState.settings.model = $0 ?? appState.settings.model }
                )) { model in
                    Text(model).tag(model)
                }
                .frame(maxWidth: 420, maxHeight: 200)
                .border(.quaternary)
            } else {
                Text(modelListingUnavailable
                    ? "Der Dienst bietet kein Modell-Listing an – bitte trage das Modell manuell ein."
                    : "Modell manuell eintragen oder Liste vom Dienst laden.")
                    .foregroundStyle(.secondary)
                TextField("Modell", text: $appState.settings.model, prompt: Text("large-v3"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 420)
                Button("Liste erneut laden") {
                    Task { await loadModels() }
                }
            }
        }
        .task { await loadModels() }
    }

    private var preferencesStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Letzte Einstellungen")
                .font(.title.bold())

            Form {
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
                }
                LabeledContent("Audio-Speicherort") {
                    directoryPicker(
                        currentPath: appState.settings.audioDirectoryPath
                            ?? appState.fileStore.defaultAudioDirectory.path
                    ) { url, bookmark in
                        appState.settings.audioDirectoryPath = url.path
                        appState.settings.audioDirectoryBookmark = bookmark
                    }
                }
                LabeledContent("Transkript-Speicherort") {
                    directoryPicker(
                        currentPath: appState.settings.transcriptDirectoryPath
                            ?? appState.fileStore.defaultTranscriptDirectory.path
                    ) { url, bookmark in
                        appState.settings.transcriptDirectoryPath = url.path
                        appState.settings.transcriptDirectoryBookmark = bookmark
                    }
                }
            }
            .formStyle(.grouped)

            Text("Alle Einstellungen lassen sich später jederzeit im Dashboard ändern.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Footer / Navigation

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Zurück") {
                    step = Step(rawValue: step.rawValue - 1) ?? .welcome
                }
            }
            Spacer()
            Text("Schritt \(step.rawValue + 1) von \(Step.allCases.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(step == .preferences ? "Fertig" : "Weiter") {
                advance()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(step == .endpoint && appState.settings.endpointURL.isEmpty)
        }
    }

    private func advance() {
        switch step {
        case .preferences:
            appState.settings.hasCompletedSetup = true
            Task { await appState.health.checkNow() }
        default:
            step = Step(rawValue: step.rawValue + 1) ?? .preferences
        }
    }

    // MARK: - Aktionen

    private func testConnection() async {
        connectionTestState = .testing
        let healthy = await TranscriptionAPIClient().isHealthy(
            endpoint: appState.settings.endpointURL,
            apiKey: appState.settings.apiKey,
            profile: appState.settings.backendProfile
        )
        connectionTestState = healthy
            ? .success
            : .failure("Dienst nicht erreichbar – URL prüfen (er kann auch später gestartet werden).")
    }

    private func loadModels() async {
        guard !appState.settings.endpointURL.isEmpty else {
            modelListingUnavailable = true
            return
        }
        isLoadingModels = true
        defer { isLoadingModels = false }
        do {
            availableModels = try await TranscriptionAPIClient().listModels(
                endpoint: appState.settings.endpointURL,
                apiKey: appState.settings.apiKey,
                profile: appState.settings.backendProfile
            )
            modelListingUnavailable = availableModels.isEmpty
            if let first = availableModels.first,
               !availableModels.contains(appState.settings.model) {
                appState.settings.model = first
            }
        } catch {
            availableModels = []
            modelListingUnavailable = true
        }
    }

    private func directoryPicker(
        currentPath: String,
        onPick: @escaping (URL, Data?) -> Void
    ) -> some View {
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
                    onPick(url, appState.fileStore.bookmark(for: url))
                }
            }
            .controlSize(.small)
        }
    }
}
