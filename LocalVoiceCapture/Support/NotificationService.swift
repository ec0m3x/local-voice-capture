import Foundation
import UserNotifications

/// macOS-Benachrichtigung nach abgeschlossener Transkription (Spezifikation §3).
final class NotificationService: Sendable {
    static let shared = NotificationService()

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyTranscriptCompleted(recordingName: String) {
        let content = UNMutableNotificationContent()
        content.title = "Transkription abgeschlossen"
        content.body = "\u{201E}\(recordingName)\u{201C} wurde transkribiert."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func notifyTranscriptFailed(recordingName: String, error: String) {
        let content = UNMutableNotificationContent()
        content.title = "Transkription fehlgeschlagen"
        content.body = "\u{201E}\(recordingName)\u{201C}: \(error)"
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
