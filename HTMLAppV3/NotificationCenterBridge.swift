import Foundation
import UserNotifications

final class HTMLNotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = HTMLNotificationCenterDelegate()

    private override init() {
        super.init()
    }

    func activate() {
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if #available(iOS 14.0, *) {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([.alert, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let backendID = info["htmlapp_backend_id"] as? String
        let localID = backendID.flatMap { UserDefaults.standard.string(forKey: "htmlapp.runtime.localID." + $0) }
        var opensApp = true
        if let appID = info["htmlAppID"] as? String {
            let actionID: String
            switch response.actionIdentifier {
            case UNNotificationDefaultActionIdentifier: actionID = "open"
            case UNNotificationDismissActionIdentifier: actionID = "dismiss"
            default: actionID = response.actionIdentifier
            }
            let prefix = "native.\(appID)."
            let requestID = response.notification.request.identifier
            HTMLAppNotificationActionStore.append(appID: appID, entry: [
                "id": requestID.hasPrefix(prefix) ? String(requestID.dropFirst(prefix.count)) : requestID,
                "actionID": actionID,
                "userInfo": info["htmlAppUserInfo"] as? [String: String] ?? [:],
                "at": Date().timeIntervalSince1970 * 1000
            ])
            // Background actions (like "Mark done") are handled without opening the app.
            let foreground = info["htmlAppForegroundActions"] as? [String] ?? []
            opensApp = actionID == "open" || foreground.contains(actionID)
        }
        if opensApp, let appID = (info["htmlAppID"] as? String) ?? localID,
           let url = URL(string: "htmlapp://open?id=\(appID)") {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .htmlAppNotificationOpened, object: url)
            }
        }
        completionHandler()
    }
}

/// Notification taps and action buttons waiting for their app to run next.
/// Each app drains its own list through notifications.pendingActions.
enum HTMLAppNotificationActionStore {
    private static func key(_ appID: String) -> String { "htmlapp.notificationActions." + appID }

    static func append(appID: String, entry: [String: Any]) {
        var list = UserDefaults.standard.array(forKey: key(appID)) as? [[String: Any]] ?? []
        list.append(entry)
        if list.count > 50 { list.removeFirst(list.count - 50) }
        UserDefaults.standard.set(list, forKey: key(appID))
    }

    static func drain(appID: String) -> [[String: Any]] {
        let list = UserDefaults.standard.array(forKey: key(appID)) as? [[String: Any]] ?? []
        UserDefaults.standard.removeObject(forKey: key(appID))
        return list
    }
}

extension Notification.Name {
    static let htmlAppNotificationOpened = Notification.Name("HTMLAppNotificationOpened")
}
