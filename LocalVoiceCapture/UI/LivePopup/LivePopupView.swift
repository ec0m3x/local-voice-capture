import AppKit
import SwiftUI

/// Pop-up unter dem Floating Button für die Live-Transkription (Spezifikation §6).
/// Der Text bleibt stehen, bis der Nutzer das Fenster schließt; der Copy-Button
/// kopiert den gesamten Text in die Zwischenablage.
struct LivePopupView: View {
    @Bindable var appState: AppState
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Divider()
            content
            if let warning = appState.liveTranscriber.inputWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if !appState.liveTranscriber.debugInfo.isEmpty {
                Text(appState.liveTranscriber.debugInfo)
                    .font(.system(size: 9).monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(width: 320, height: 220, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    private var header: some View {
        HStack {
            Label("Live-Transkription", systemImage: "text.bubble")
                .font(.headline)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(appState.liveTranscriber.fullText, forType: .string)
                didCopy = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    didCopy = false
                }
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.plain)
            .help("Gesamten Text kopieren")

            Button {
                appState.closeLivePopup()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Schließen")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch appState.liveTranscriber.state {
        case .loadingModel:
            VStack(spacing: 8) {
                ProgressView()
                Text("Sprachmodell wird geladen…\n(beim ersten Mal: einmaliger System-Download)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .idle, .listening:
            ScrollViewReader { proxy in
                ScrollView {
                    Text(displayText)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id("liveText")
                }
                .onChange(of: appState.liveTranscriber.fullText) {
                    proxy.scrollTo("liveText", anchor: .bottom)
                }
            }
        }
    }

    private var displayText: String {
        let text = appState.liveTranscriber.fullText
        if text.isEmpty {
            return appState.liveTranscriber.state == .listening
                ? "Sprich – der Text erscheint hier…"
                : "Kein Text."
        }
        return text
    }
}
