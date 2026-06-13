import AppKit
import SwiftUI

/// Verwaltet das Always-on-Top-Panel (Spezifikation §1) und das Live-Popup darunter.
///
/// - `NSPanel` mit `.floating`-Level: bleibt über allen normalen Fenstern.
/// - `.nonactivatingPanel`: Klicks aufs Panel entreißen der aktiven App nicht den Fokus.
/// - `isMovableByWindowBackground` + `setFrameAutosaveName`: frei verschiebbar,
///   Position wird automatisch über Neustarts hinweg gespeichert.
@MainActor
final class FloatingPanelController {
    private let panel: NSPanel
    private let appState: AppState
    private var livePopup: NSPanel?

    init(appState: AppState, openDashboard: @escaping () -> Void) {
        self.appState = appState

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isRestorable = false // keine System-Window-Restoration (Konsolen-Meldung)
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // Auf allen Spaces sichtbar – der Button soll den Nutzer überallhin begleiten.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrameAutosaveName("FloatingPanel")

        let view = FloatingButtonView(appState: appState, openDashboard: openDashboard)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = panel.contentRect(forFrameRect: panel.frame)
        panel.contentView = hosting

        observeLivePopupState()
    }

    func show() {
        if panel.frameAutosaveName.isEmpty || !panel.setFrameUsingName("FloatingPanel") {
            // Erststart: oben rechts platzieren.
            if let screen = NSScreen.main {
                let frame = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(
                    x: frame.maxX - panel.frame.width - 24,
                    y: frame.maxY - panel.frame.height - 24
                ))
            }
        }
        panel.orderFrontRegardless()
    }

    // MARK: - Live-Popup (klappt unter dem Button auf)

    /// Beobachtet `appState.isLivePopupVisible` über Observation-Tracking
    /// (Standard-Muster: bei jeder Änderung neu registrieren und Zustand anwenden).
    private func observeLivePopupState() {
        let visible = withObservationTracking {
            appState.isLivePopupVisible
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeLivePopupState()
            }
        }
        setLivePopupVisible(visible)
    }

    private func setLivePopupVisible(_ visible: Bool) {
        if visible {
            showLivePopup()
        } else {
            hideLivePopup()
        }
    }

    private func showLivePopup() {
        guard livePopup == nil else { return }
        let popup = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        popup.level = .floating
        popup.backgroundColor = .clear
        popup.isOpaque = false
        popup.hasShadow = true
        popup.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = LivePopupView(appState: appState)
        popup.contentView = NSHostingView(rootView: view)

        // Direkt unter dem Floating Button positionieren; als Child-Window
        // wandert das Popup beim Verschieben des Buttons automatisch mit.
        let origin = NSPoint(
            x: panel.frame.minX,
            y: panel.frame.minY - popup.frame.height - 8
        )
        popup.setFrameOrigin(origin)
        panel.addChildWindow(popup, ordered: .below)
        popup.orderFrontRegardless()
        livePopup = popup
    }

    private func hideLivePopup() {
        guard let popup = livePopup else { return }
        panel.removeChildWindow(popup)
        popup.orderOut(nil)
        livePopup = nil
    }
}
