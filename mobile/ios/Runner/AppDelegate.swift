import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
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
