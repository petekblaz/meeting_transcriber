import Foundation
import UserNotifications

/// "Zoom call detected — Record?" notifications with a Record button,
/// plus "Notes ready" notifications that open the meeting.
@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    var onRecord: (() -> Void)?
    var onOpenMeeting: ((UUID) -> Void)?

    private let center = UNUserNotificationCenter.current()
    private let askID = "call-detected"

    func setUp() {
        center.delegate = self
        let record = UNNotificationAction(identifier: "RECORD", title: "Record", options: [])
        let ignore = UNNotificationAction(identifier: "IGNORE", title: "Ignore", options: [])
        let category = UNNotificationCategory(identifier: "CALL", actions: [record, ignore], intentIdentifiers: [])
        center.setNotificationCategories([category])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func askToRecord(title: String, app: String, profileName: String) {
        let content = UNMutableNotificationContent()
        content.title = "\(app) call detected"
        content.body = "Record “\(title)” as \(profileName)?"
        content.categoryIdentifier = "CALL"
        content.sound = .default
        center.add(UNNotificationRequest(identifier: askID, content: content, trigger: nil))
    }

    func removeAsk() {
        center.removeDeliveredNotifications(withIdentifiers: [askID])
    }

    func notify(title: String, body: String, meetingID: UUID?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let meetingID { content.userInfo = ["meetingID": meetingID.uuidString] }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let category = response.notification.request.content.categoryIdentifier
        let meetingID = (response.notification.request.content.userInfo["meetingID"] as? String).flatMap(UUID.init)
        Task { @MainActor in
            if category == "CALL" {
                // Clicking the notification itself also means "record".
                if action == "RECORD" || action == UNNotificationDefaultActionIdentifier { self.onRecord?() }
            } else if let meetingID {
                self.onOpenMeeting?(meetingID)
            }
            completionHandler()
        }
    }
}
