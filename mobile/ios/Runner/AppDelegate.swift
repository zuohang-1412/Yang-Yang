import UniformTypeIdentifiers
import PhotosUI
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
  private var choose: FlutterResult?
  private var destination: URL?
  private var folder: URL?
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    choose?(false)
    choose = nil
  }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    destination = urls.first
    choose?(destination != nil)
    choose = nil
  }
  private var stream: FileHandle?
  private var video = false
  private var photoReply: FlutterResult?

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard let reply = photoReply else { return }
    photoReply = nil
    guard let provider = results.first?.itemProvider else { picker.dismiss(animated: true) { reply(nil) }; return }
    if video {
      provider.loadFileRepresentation(forTypeIdentifier: "public.movie") { url, _ in
        let file = url.flatMap { try? FileHandle(forReadingFrom: $0) }
        DispatchQueue.main.async {
          self.stream = file
          picker.dismiss(animated: true) {
            if file != nil { reply(true) }
            else { reply(FlutterError(code: "read", message: nil, details: nil)) }
          }
        }
      }
      return
    }
    provider.loadFileRepresentation(forTypeIdentifier: "public.image") { url, _ in
      var response: Any = FlutterError(code: "read", message: nil, details: nil)
      if let url, let file = try? FileHandle(forReadingFrom: url) {
        defer { try? file.close() }
        if let data = try? file.read(upToCount: 4194305) {
          if data.count > 4194304 {
            response = FlutterError(code: "size", message: nil, details: nil)
          } else {
            response = FlutterStandardTypedData(bytes: data)
          }
        }
      }
      DispatchQueue.main.async { [response] in
        picker.dismiss(animated: true) { reply(response) }
      }
    }
  }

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
        case "pickStories":
          guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
            root.presentedViewController == nil else { result(false); return }
          let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
          self.choose = result
          picker.delegate = self
          root.present(picker, animated: true)
        case "writeStory":
          guard let root = self.destination, let args = call.arguments as? [String: Any],
            let name = args["name"] as? String, let bytes = args["bytes"] as? FlutterStandardTypedData,
            root.startAccessingSecurityScopedResource() else {
            result(FlutterError(code: "scope", message: nil, details: nil)); return
          }
          defer { root.stopAccessingSecurityScopedResource() }
          do {
            let dir = self.folder ?? root.appendingPathComponent("Stories-" + UUID().uuidString)
            if self.folder == nil {
              try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
              self.folder = dir
            }
            let target = dir.appendingPathComponent(name)
            if args["append"] as? Bool == true {
              let handle = try FileHandle(forWritingTo: target)
              defer { try? handle.close() }
              try handle.seekToEnd()
              try handle.write(contentsOf: bytes.data)
            } else {
              try bytes.data.write(to: target, options: .withoutOverwriting)
            }
            result(nil)
          } catch { result(FlutterError(code: "save", message: nil, details: nil)) }
        case "finishStories":
          defer { self.folder = nil; self.destination = nil }
          if call.arguments as? Bool != true, let dir = self.folder {
            guard let root = self.destination, root.startAccessingSecurityScopedResource() else {
              result(FlutterError(code: "cleanup", message: nil, details: nil)); return
            }
            defer { root.stopAccessingSecurityScopedResource() }
            do { try FileManager.default.removeItem(at: dir) }
            catch { result(FlutterError(code: "cleanup", message: nil, details: nil)); return }
          }
          result(nil)
        case "closeVideo":
          try? self.stream?.close()
          self.stream = nil
          result(nil)
        case "readVideo":
          guard let file = self.stream else { result(FlutterError(code: "read", message: nil, details: nil)); return }
          DispatchQueue.global(qos: .userInitiated).async {
            do {
              var buffer = Data()
              while buffer.count < 131072 {
                guard let part = try file.read(upToCount: 131072 - buffer.count), !part.isEmpty else { break }
                buffer.append(part)
              }
              let data = buffer
              DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: data)) }
            } catch {
              DispatchQueue.main.async { result(FlutterError(code: "read", message: nil, details: nil)) }
            }
          }
        case "journalPhoto", "journalVideo":
          guard self.photoReply == nil,
                let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
                root.presentedViewController == nil else {
            result(FlutterError(code: "busy", message: nil, details: nil))
            return
          }
          var config = PHPickerConfiguration()
          self.video = call.method == "journalVideo"
          config.filter = self.video ? .videos : .images
          config.selectionLimit = 1
          config.preferredAssetRepresentationMode = .current
          let picker = PHPickerViewController(configuration: config)
          picker.delegate = self
          self.photoReply = result
          root.present(picker, animated: true)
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
