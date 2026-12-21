import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.alert, .sound])
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let center = UNUserNotificationCenter.current()
    FlutterMethodChannel(name: "yangyang/reminders", binaryMessenger: engineBridge.applicationRegistrar.messenger())
      .setMethodCallHandler { call, result in
        switch call.method {
        case "space":
          DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let root = NSHomeDirectory()
            var values: [Int64]?
            defer { DispatchQueue.main.async { [values] in result(values) } }
            var failed = false
            guard let free = (try? fm.attributesOfFileSystem(forPath: root))?[.systemFreeSize] as? NSNumber,
                  let files = fm.enumerator(at: URL(fileURLWithPath: root),
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    errorHandler: { _, _ in failed = true; return false }) else { return }
            var used: Int64 = 0
            for case let url as URL in files {
              guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return }
              if info.isRegularFile == true { used += Int64(info.fileSize ?? 0) }
            }
            if !failed { values = [free.int64Value, used] }
          }
        case "authorized":
          center.getNotificationSettings { settings in
            DispatchQueue.main.async { result(settings.authorizationStatus == .authorized) }
          }
        case "request":
          center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async { result(allowed) }
          }
        case "clear":
          center.removePendingNotificationRequests(withIdentifiers: ["reminder"])
          center.removeDeliveredNotifications(withIdentifiers: ["reminder"])
          result(nil)
        case "show":
          let content = UNMutableNotificationContent()
          content.title = "秧秧"
          content.body = "有新提醒，请打开应用查看"
          content.sound = .default
          center.add(UNNotificationRequest(identifier: "reminder", content: content, trigger: nil)) { error in
            DispatchQueue.main.async { result(error == nil) }
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
    SceneDelegate.privacy = FlutterMethodChannel(name: "yangyang/privacy", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    let channel = FlutterMethodChannel(
      name: "yangyang/epoch", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      if call.method == "diaryDirectory" {
        do {
          let fm = FileManager.default
          var dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                               appropriateFor: nil, create: true).appendingPathComponent("diary")
          try fm.createDirectory(at: dir, withIntermediateDirectories: true)
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try dir.setResourceValues(values)
          guard try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            result(FlutterError(code: "backup", message: nil, details: nil))
            return
          }
          result(dir.path)
        } catch {
          result(FlutterError(code: "storage", message: nil, details: nil))
        }
        return
      }
      guard let args = call.arguments as? [String: String],
            let id = args["id"], UUID(uuidString: id) != nil else {
        result(FlutterError(code: "invalid", message: nil, details: nil))
        return
      }
      do {
        let fm = FileManager.default
        var dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                             appropriateFor: nil, create: true).appendingPathComponent("epochs")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        let file = dir.appendingPathComponent(id)
        if let token = args["token"] {
          try token.write(to: file, atomically: true, encoding: .utf8)
        }
        result(fm.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : nil)
      } catch {
        result(FlutterError(code: "storage", message: nil, details: nil))
      }
    }
  }
}
