@preconcurrency import UserNotifications
import Foundation

enum NotificationActionEvent {
    case callBack(phone: String, reminderID: UUID?)
    case completeReminder(UUID)
    case openSystemMessages
    case openApp
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var authorizationGranted = false
    var onAction: ((NotificationActionEvent) -> Void)?

    private var center: UNUserNotificationCenter?

    override init() {
        super.init()
        if Bundle.main.bundleURL.pathExtension == "app" {
            let notificationCenter = UNUserNotificationCenter.current()
            center = notificationCenter
            notificationCenter.delegate = self
            registerCategories()
            refreshAuthorizationStatus()
        }
    }

    func requestAuthorization() {
        center?.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            Task { @MainActor in self?.authorizationGranted = granted }
        }
    }

    func showIncoming(contact: Contact, playsSound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "Входящий звонок"
        content.body = contact.note.isEmpty ? contact.phone : "\(contact.phone)\n\(contact.note)"
        content.sound = playsSound ? .default : nil
        content.categoryIdentifier = "SIPL_INCOMING_CALL"
        content.userInfo = ["phone": contact.phone]
        center?.add(UNNotificationRequest(identifier: "sipl-incoming", content: content, trigger: nil))
    }

    func clearIncoming() {
        center?.removeDeliveredNotifications(withIdentifiers: ["sipl-incoming"])
        center?.removePendingNotificationRequests(withIdentifiers: ["sipl-incoming"])
    }

    func showSystemMessage(sender: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = "Сообщение от \(sender)"
        content.body = body
        content.sound = nil
        content.categoryIdentifier = "SIPL_SYSTEM_MESSAGE"
        center?.add(UNNotificationRequest(identifier: "sipl-message-\(UUID().uuidString)", content: content, trigger: nil))
    }

    func scheduleCallback(_ reminder: CallbackReminder, contact: Contact, playsSound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "Пора перезвонить"
        content.body = contact.note.isEmpty ? contact.phone : "\(contact.phone)\n\(contact.note)"
        content.sound = playsSound ? .default : nil
        content.categoryIdentifier = "SIPL_CALLBACK_REMINDER"
        content.userInfo = [
            "phone": contact.phone,
            "reminderID": reminder.id.uuidString
        ]
        let interval = max(1, reminder.fireAt.timeIntervalSinceNow)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        center?.add(UNNotificationRequest(identifier: reminder.id.uuidString, content: content, trigger: trigger))
    }

    func cancelReminder(id: UUID) {
        center?.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        center?.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }

    private func registerCategories() {
        let incoming = UNNotificationCategory(
            identifier: "SIPL_INCOMING_CALL",
            actions: [],
            intentIdentifiers: []
        )

        let callBack = UNNotificationAction(identifier: "SIPL_CALL_BACK", title: "Перезвонить", options: [.foreground])
        let complete = UNNotificationAction(identifier: "SIPL_REMINDER_DONE", title: "Готово")
        let reminder = UNNotificationCategory(
            identifier: "SIPL_CALLBACK_REMINDER",
            actions: [callBack, complete],
            intentIdentifiers: []
        )
        let systemMessage = UNNotificationCategory(
            identifier: "SIPL_SYSTEM_MESSAGE",
            actions: [],
            intentIdentifiers: []
        )
        center?.setNotificationCategories([incoming, reminder, systemMessage])
    }

    private func refreshAuthorizationStatus() {
        center?.getNotificationSettings { [weak self] settings in
            Task { @MainActor in
                self?.authorizationGranted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.content.categoryIdentifier == "SIPL_SYSTEM_MESSAGE" {
            completionHandler([.banner])
        } else {
            completionHandler([.banner, .sound])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.content.categoryIdentifier == "SIPL_SYSTEM_MESSAGE" {
            Task { @MainActor [weak self] in
                self?.onAction?(.openSystemMessages)
            }
            completionHandler()
            return
        }

        let userInfo = response.notification.request.content.userInfo
        let phone = userInfo["phone"] as? String ?? ""
        let reminderID = (userInfo["reminderID"] as? String).flatMap(UUID.init(uuidString:))
        let event: NotificationActionEvent
        switch response.notification.request.content.categoryIdentifier {
        case "SIPL_CALLBACK_REMINDER":
            switch response.actionIdentifier {
            case "SIPL_CALL_BACK":
                event = .callBack(phone: phone, reminderID: reminderID)
            case "SIPL_REMINDER_DONE":
                event = reminderID.map(NotificationActionEvent.completeReminder) ?? .openApp
            default:
                event = .openApp
            }
        default:
            event = .openApp
        }
        Task { @MainActor [weak self] in
            self?.onAction?(event)
        }
        completionHandler()
    }
}
