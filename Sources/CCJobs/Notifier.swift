import AppKit
import UserNotifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  private let center = UNUserNotificationCenter.current()
  var onRerun: ((String) -> Void)?

  func setup() {
    center.delegate = self
    let open = UNNotificationAction(identifier: "open-log", title: "ログを開く")
    let rerun = UNNotificationAction(identifier: "rerun", title: "再実行")
    center.setNotificationCategories([
      UNNotificationCategory(identifier: "run", actions: [open, rerun], intentIdentifiers: [])
    ])
    center.requestAuthorization(options: [.alert, .sound]) { granted, error in
      NSLog("ccjobs: notification authorization granted=\(granted) error=\(String(describing: error))")
    }
  }

  func post(job: String, title: String, body: String, log: String) {
    let c = UNMutableNotificationContent()
    c.title = title
    c.body = body
    c.sound = .default
    c.categoryIdentifier = "run"
    c.threadIdentifier = job
    c.userInfo = ["job": job, "log": log]
    // One identifier per job: a new result replaces the previous notification instead of piling up.
    center.add(UNNotificationRequest(identifier: "ccjobs.\(job)", content: c, trigger: nil))
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let info = response.notification.request.content.userInfo
    let job = info["job"] as? String ?? ""
    let log = info["log"] as? String ?? ""
    DispatchQueue.main.async {
      if response.actionIdentifier == "rerun" {
        self.onRerun?(job)
      } else if !log.isEmpty {
        NSWorkspace.shared.open(URL(fileURLWithPath: log))
      }
    }
    completionHandler()
  }
}
