import AVFoundation
import Foundation

/// Einmaliges „Aufwärmen" des Audio-Eingangs beim App-Start.
///
/// Die **erste** Aktivierung des Audio-Eingangs nach App-Launch primt das CoreAudio-
/// Eingangssubsystem (u. a. den Bluetooth-A2DP→HFP-Wechsel). Ohne diesen ersten Durchlauf
/// schlägt die erste echte Aufnahme bzw. Live-Transkription mit einem BT-Headset fehl
/// (das Headset bleibt im A2DP-Modus, kein Mikrofon-Signal). Erst der zweite Start klappt.
/// Dieses Warmup macht den ersten echten Start zum „zweiten": kurz den Eingang öffnen und
/// nach ~0,8 s wieder schließen. Sichtbar nur als kurz aufblitzendes Mikrofon-Symbol.
@MainActor
enum AudioWarmup {
    static func primeInput() {
        // Nur wenn die Mikrofon-Berechtigung bereits erteilt ist – sonst beim Launch
        // keinen Berechtigungsdialog auslösen.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Minimaler @Sendable-Tap (verwirft Buffer), damit der Eingang tatsächlich
        // gezogen wird und das BT-Gerät in den HFP-Modus wechselt.
        let tap: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { _, _ in }
        input.installTap(onBus: 0, bufferSize: 4096, format: nil, block: tap)
        engine.prepare()
        guard (try? engine.start()) != nil else { return }

        Task {
            try? await Task.sleep(for: .milliseconds(800))
            input.removeTap(onBus: 0)
            engine.stop()
        }
    }
}
