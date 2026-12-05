import AppKit
import UserNotifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  private let center = UNUserNotificationCenter.current()
  var onRerun: ((String) -> Void)?
  var onOpen: ((String?, String?) -> Void)?
  var debugLog: URL?

  func debug(_ message: String) {
    guard let debugLog, let data = "\(Date()) \(message)\n".data(using: .utf8) else { return }
    if let h = try? FileHandle(forWritingTo: debugLog) {
      h.seekToEndOfFile(); h.write(data); try? h.close()
    } else {
      try? data.write(to: debugLog)
    }
  }

  func setup() {
    center.delegate = self
    let open = UNNotificationAction(identifier: "open", title: "詳細を開く")
    let rerun = UNNotificationAction(identifier: "rerun", title: "再実行")
    center.setNotificationCategories([
      UNNotificationCategory(identifier: "run", actions: [open, rerun], intentIdentifiers: [])
    ])
    center.requestAuthorization(options: [.alert, .sound]) { granted, error in
      self.debug("authorization granted=\(granted) error=\(String(describing: error))")
      self.center.getNotificationSettings { settings in
        self.debug("settings auth=\(settings.authorizationStatus.rawValue) alert=\(settings.alertSetting.rawValue) style=\(settings.alertStyle.rawValue)")
      }
    }
  }

  func checkAllowed(_ done: @escaping (Bool) -> Void) {
    center.getNotificationSettings { settings in
      let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
      DispatchQueue.main.async { done(allowed) }
    }
  }

  func post(job: String, runID: String?, title: String, body: String) {
    let c = UNMutableNotificationContent()
    c.title = title
    c.body = body
    c.sound = .default
    c.categoryIdentifier = "run"
    c.threadIdentifier = job
    c.userInfo = ["job": job, "run": runID ?? ""]
    // One identifier per job: a new result replaces the previous notification instead of piling up.
    center.add(UNNotificationRequest(identifier: "ccjobs.\(job)", content: c, trigger: nil)) { error in
      self.debug("post \(job): \(title) error=\(String(describing: error))")
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let info = response.notification.request.content.userInfo
    let job = info["job"] as? String ?? ""
    let run = info["run"] as? String ?? ""
    DispatchQueue.main.async {
      if response.actionIdentifier == "rerun" {
        self.onRerun?(job)
      } else {
        self.onOpen?(job.isEmpty ? nil : job, run.isEmpty ? nil : run)
      }
    }
    completionHandler()
  }
}
