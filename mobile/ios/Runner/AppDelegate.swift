import Speech
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif
import AVFoundation
import BackgroundTasks
import Network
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
    monitor.pathUpdateHandler = { [weak self] path in
      if path.status == .satisfied { self?.dailyUI?.invokeMethod("check", arguments: nil) }
    }
    monitor.start(queue: .main)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: dailyID, using: .main) { [weak self] task in
      self?.refresh(task)
    }
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.alert, .sound])
  }

  private var voiceResult: FlutterResult?
  private var voiceTask: SFSpeechRecognitionTask?
  private var voiceEngine: AVAudioEngine?
  private var voiceID = UUID()
  @objc private func stopVoice() { finishVoice(nil) }
  private func finishVoice(_ text: String?) {
    guard let reply = voiceResult else { return }
    voiceResult = nil
    voiceID = UUID()
    if let engine = voiceEngine {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      voiceEngine = nil
    }
    voiceTask?.cancel()
    voiceTask = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    reply(text)
  }
  private func voice(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "cancel" { stopVoice(); result(nil); return }
    let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    let supported = recognizer?.supportsOnDeviceRecognition == true
    if call.method == "available" { result(supported); return }
    guard call.method == "listen", supported, let recognizer, recognizer.isAvailable,
          voiceResult == nil, UIApplication.shared.applicationState == .active else { result(nil); return }
    let audio = AVAudioSession.sharedInstance()
    guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
      if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
        SFSpeechRecognizer.requestAuthorization { _ in }
      }
      result(nil); return
    }
    guard audio.recordPermission == .granted else {
      if audio.recordPermission == .undetermined { audio.requestRecordPermission { _ in } }
      result(nil); return
    }
    voiceResult = result
    let id = UUID()
    voiceID = id
    do {
      try audio.setCategory(.record, mode: .measurement)
      try audio.setActive(true)
      let engine = AVAudioEngine()
      let node = engine.inputNode
      let format = node.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else { stopVoice(); return }
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.requiresOnDeviceRecognition = true
      request.shouldReportPartialResults = false
      node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
      voiceEngine = engine
      voiceTask = recognizer.recognitionTask(with: request) { [weak self] response, error in
        DispatchQueue.main.async {
          guard let self, self.voiceID == id else { return }
          if error != nil { self.stopVoice() }
          else if let response, response.isFinal { self.finishVoice(response.bestTranscription.formattedString) }
        }
      }
      try engine.start()
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
        if self?.voiceID == id { engine.stop(); request.endAudio() }
      }
    } catch { stopVoice() }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    NotificationCenter.default.addObserver(self, selector: #selector(stopVoice), name: UIApplication.willResignActiveNotification, object: nil)
    FlutterMethodChannel(name: "yangyang/voice", binaryMessenger: engineBridge.applicationRegistrar.messenger())
      .setMethodCallHandler { [weak self] call, result in self?.voice(call, result: result) }
    // Stateless per request. Only the visible conversation crosses the bridge.
    FlutterMethodChannel(name: "yangyang/conversation", binaryMessenger: engineBridge.applicationRegistrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "available" || call.method == "reply" else {
          result(FlutterMethodNotImplemented)
          return
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
          let model = SystemLanguageModel.default
          let ready = model.isAvailable && model.supportsLocale(Locale(identifier: "zh-Hans"))
          if call.method == "available" { result(ready); return }
          guard ready, let input = call.arguments as? String, !input.isEmpty else { result(nil); return }
          Task { @MainActor in
            let session = LanguageModelSession(model: model, instructions:
              "你是秧秧的对话助手。用简短自然的简体中文回应最后一条用户消息。只能聊天，无权读取资料、发送、分享或执行任何操作。请勿声称做过这些事。")
            do {
              let response = try await session.respond(to: String(input.suffix(1800)),
                options: GenerationOptions(maximumResponseTokens: 384))
              result(response.content)
            } catch {
              result(FlutterError(code: "local_reply_unavailable", message: nil, details: nil))
            }
          }
          return
        }
        #endif
        if call.method == "available" { result(false) } else { result(nil) }
      }
    dailyUI = dailyChannel(engineBridge.applicationRegistrar.messenger())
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
        case "videoCover":
          guard let value = call.arguments as? String, let url = URL(string: value),
                url.scheme == "http", url.host == "127.0.0.1" else {
            result(FlutterError(code: "cover", message: nil, details: nil))
            return
          }
          DispatchQueue.global(qos: .userInitiated).async {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 320)
            guard let frame = try? generator.copyCGImage(at: .zero, actualTime: nil),
                  let bytes = UIImage(cgImage: frame).jpegData(compressionQuality: 0.75) else {
              DispatchQueue.main.async { result(FlutterError(code: "cover", message: nil, details: nil)) }
              return
            }
            DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: bytes)) }
          }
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
        case "receiptOCR":
          guard let bytes = call.arguments as? FlutterStandardTypedData, bytes.data.count <= 4194304 else {
            result(FlutterError(code: "image", message: nil, details: nil))
            return
          }
          DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            #if targetEnvironment(simulator)
            request.usesCPUOnly = true
            #endif
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary
            guard let source = CGImageSourceCreateWithData(bytes.data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
                  (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else {
              DispatchQueue.main.async { result(FlutterError(code: "ocr", message: nil, details: nil)) }
              return
            }
            let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            DispatchQueue.main.async { result(text) }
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
        case "clear", "clearDate":
          let ids = call.method == "clear" ? ["reminder", "date"] : ["date"]
          center.removePendingNotificationRequests(withIdentifiers: ids)
          center.removeDeliveredNotifications(withIdentifiers: ids)
          result(nil)
        case "show", "showDate":
          let content = UNMutableNotificationContent()
          content.title = "秧秧"
          content.body = "有新提醒，请打开应用查看"
          content.sound = .default
          center.add(UNNotificationRequest(identifier: call.method == "showDate" ? "date" : "reminder", content: content, trigger: nil)) { error in
            DispatchQueue.main.async { result(error == nil) }
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
    SceneDelegate.privacy = FlutterMethodChannel(name: "yangyang/privacy", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    epochChannel(engineBridge.applicationRegistrar.messenger())
  }

  private let monitor = NWPathMonitor()
  private let dailyID = "io.github.zuohang1412.yangyang.daily"
  private var dailyUI: FlutterMethodChannel?
  private var worker: FlutterEngine?
  private var holder: UUID?

  private func scheduleDaily(_ delay: TimeInterval) throws {
    let request = BGAppRefreshTaskRequest(identifier: dailyID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: delay)
    try BGTaskScheduler.shared.submit(request)
  }

  private func refresh(_ task: BGTask?, simulated: ((Bool) -> Void)? = nil) {
    guard worker == nil else {
      task?.setTaskCompleted(success: false)
      simulated?(false)
      return
    }
    try? scheduleDaily(86400)
    let engine = FlutterEngine(name: "daily", project: nil, allowHeadlessExecution: true)
    worker = engine
    let token = UUID()
    let complete: (Bool) -> Void = { [weak self, weak engine] ok in
      guard let self, let engine, self.worker === engine else { return }
      self.worker = nil
      if self.holder == token { self.holder = nil }
      if !ok { try? self.scheduleDaily(1800) }
      task?.expirationHandler = nil
      task?.setTaskCompleted(success: ok)
      simulated?(ok)
      engine.destroyContext()
    }
    task?.expirationHandler = { DispatchQueue.main.async { complete(false) } }
    guard engine.run(withEntrypoint: "dailyMain") else { complete(false); return }
    GeneratedPluginRegistrant.register(with: engine)
    epochChannel(engine.binaryMessenger)
    _ = dailyChannel(engine.binaryMessenger, token: token, finish: complete)
  }

  private func dailyChannel(_ messenger: FlutterBinaryMessenger, token: UUID = UUID(),
                            finish: ((Bool) -> Void)? = nil) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "yangyang/daily", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(false) }
      switch call.method {
      #if targetEnvironment(simulator)
      case "simulateDaily":
        self.refresh(nil) { result($0) }
      #endif
      case "claim":
        let free = self.holder == nil
        if free { self.holder = token }
        result(free)
      case "release":
        if self.holder == token { self.holder = nil }
        result(nil)
      case "network":
        let path = self.monitor.currentPath
        let wifi = path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.cellular)
        result(path.status == .satisfied ? (wifi ? "wifi" : "other") : "offline")
      case "pending":
        BGTaskScheduler.shared.getPendingTaskRequests { requests in
          DispatchQueue.main.async { result(requests.contains { $0.identifier == self.dailyID }) }
        }
      case "schedule":
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: self.dailyID)
        do {
          if call.arguments as? Bool == true { try self.scheduleDaily(86400) }
          result(nil)
        } catch {
          result(FlutterError(code: "schedule", message: nil, details: nil))
        }
      case "finish":
        result(nil)
        DispatchQueue.main.async { finish?(call.arguments as? Bool == true) }
      default: result(FlutterMethodNotImplemented)
      }
    }
    return channel
  }

  private func epochChannel(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "yangyang/epoch", binaryMessenger: messenger)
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
