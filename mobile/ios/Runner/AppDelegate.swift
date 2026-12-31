import CoreLocation
import HealthKit
import Speech
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif
import AVFoundation
import BackgroundTasks
import ImageIO
import Network
import UniformTypeIdentifiers
import Photos
import PhotosUI
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
  private var openedCard: String?
  private var openedEntry: String?
  private var entryID: String?

  override func userNotificationCenter(_ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void) {
    let request = response.notification.request
    if request.identifier.hasPrefix("card.") && response.actionIdentifier == UNNotificationDefaultActionIdentifier {
      openedCard = String(request.identifier.dropFirst(5))
      completionHandler()
      return
    }
    guard request.content.categoryIdentifier == "YY_ENTRY" else {
      super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
      return
    }
    if request.identifier == entryID &&
        (response.actionIdentifier == "YY_OPEN" || response.actionIdentifier == UNNotificationDefaultActionIdentifier) {
      openedEntry = request.identifier
    }
    completionHandler()
  }

  private var point = SinglePoint()
  private var drawingReply: FlutterResult?

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    let reply = drawingReply
    drawingReply = nil
    picker.dismiss(animated: true) { reply?(nil) }
  }

  func imagePickerController(_ picker: UIImagePickerController,
                             didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    let reply = drawingReply
    drawingReply = nil
    let photo = info[.originalImage] as? UIImage
    picker.dismiss(animated: true) {
      guard let data = photo?.jpegData(compressionQuality: 0.88) else {
        reply?(FlutterError(code: "camera", message: nil, details: nil))
        return
      }
      reply?(FlutterStandardTypedData(bytes: data))
    }
  }

  private var visitReply: FlutterResult?
  private var choose: FlutterResult?
  private var destination: URL?
  private var folder: URL?
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if let reply = visitReply { visitReply = nil; reply(nil); return }
    choose?(false)
    choose = nil
  }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if let reply = visitReply {
      visitReply = nil
      guard let url = urls.first, url.startAccessingSecurityScopedResource() else {
        reply(FlutterError(code: "scope", message: nil, details: nil)); return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        defer { url.stopAccessingSecurityScopedResource() }
        do {
          let handle = try FileHandle(forReadingFrom: url)
          defer { try? handle.close() }
          let bytes = try handle.read(upToCount: 65537) ?? Data()
          DispatchQueue.main.async { reply(FlutterStandardTypedData(bytes: bytes)) }
        } catch {
          DispatchQueue.main.async { reply(FlutterError(code: "read", message: nil, details: nil)) }
        }
      }
      return
    }
    destination = urls.first
    choose?(destination != nil)
    choose = nil
  }
  private var stream: FileHandle?
  private var pickerMethod = ""
  private var photoReply: FlutterResult?
  // The picker removes the URL when its callback returns. Retain only the open
  // handle and serialize seeks, reads and close, including overlapping ranges.
  private var stagedVideos: [String: FileHandle] = [:]
  private let videoQueue = DispatchQueue(label: "yangyang.journal.video", qos: .userInitiated)

  // Photos can return an Apple-optimized PNG. Flutter's PNG codec cannot
  // decode CgBI, so normalize only that variant and preserve other originals.
  private static func diaryPhoto(_ bytes: Data) -> Any {
    let limit = 4 * 1024 * 1024
    let tooLarge = FlutterError(code: "size", message: nil, details: nil)
    guard bytes.count <= limit else { return tooLarge }
    guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          bytes.dropFirst(12).starts(with: "CgBI".utf8) else {
      return FlutterStandardTypedData(bytes: bytes)
    }
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          (1...8192).contains(width), (1...8192).contains(height),
          width * height <= 16_777_216,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let target = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { return FlutterError(code: "read", message: nil, details: nil) }
    CGImageDestinationAddImage(target, image, nil)
    guard CGImageDestinationFinalize(target) else {
      return FlutterError(code: "read", message: nil, details: nil)
    }
    guard output.length <= limit else { return tooLarge }
    return FlutterStandardTypedData(bytes: output as Data)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard let reply = photoReply else { return }
    photoReply = nil
    let method = pickerMethod
    let mixed = method == "pickJournalMedia"
    var selection: [Any] = []
    // Don't publish file handles until every item in the selection is usable.
    var pending: [String: FileHandle] = [:]
    func finish(_ value: Any?) {
      if value is FlutterError {
        for file in pending.values { try? file.close() }
      } else {
        for (id, file) in pending { self.stagedVideos[id] = file }
      }
      picker.dismiss(animated: true) { reply(value) }
    }
    func loadNext() {
      guard selection.count < results.count else {
        if mixed { finish(selection) } else { finish(selection.first) }
        return
      }
      let item = results[selection.count].itemProvider
      let movie = method == "journalVideo" ||
        (mixed && item.hasItemConformingToTypeIdentifier(UTType.movie.identifier))
      let gif = item.hasItemConformingToTypeIdentifier(UTType.gif.identifier)
      let type = movie ? UTType.movie : (gif ? UTType.gif : UTType.image)
      // Read one provider at a time, preserving the order chosen in Photos.
      item.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
        func fail(_ code: String) {
          DispatchQueue.main.async { finish(FlutterError(code: code, message: nil, details: nil)) }
        }
        guard let url, let file = try? FileHandle(forReadingFrom: url) else { fail("read"); return }
        if !movie {
          defer { try? file.close() }
          guard let data = try? file.read(upToCount: 4194305) else { fail("read"); return }
          let result = Self.diaryPhoto(data)
          DispatchQueue.main.async {
            if let error = result as? FlutterError {
              if mixed && error.code == "size" {
                finish(FlutterError(code: "photoSize", message: nil, details: nil))
              } else { finish(error) }
              return
            }
            selection.append(result)
            loadNext()
          }
          return
        }
        if method == "journalVideo" {
          DispatchQueue.main.async {
            self.stream = file
            finish(true)
          }
          return
        }
        guard let size = try? file.seekToEnd() else { try? file.close(); fail("read"); return }
        guard size <= 50 * 1024 * 1024 else { try? file.close(); fail("size"); return }
        guard size >= 12 else { try? file.close(); fail("format"); return }
        DispatchQueue.main.async {
          let id = UUID().uuidString
          pending[id] = file
          selection.append(["id": id, "size": Int(size)])
          loadNext()
        }
      }
    }
    loadNext()
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let files = FileManager.default
    try? files.removeItem(at: files.temporaryDirectory.appendingPathComponent("growth-render"))
    if let cache = files.urls(for: .cachesDirectory, in: .userDomainMask).first {
      try? files.removeItem(at: cache.appendingPathComponent("growth-preview"))
    }
    monitor.pathUpdateHandler = { [weak self] path in
      if path.status == .satisfied { self?.dailyUI?.invokeMethod("check", arguments: nil) }
    }
    monitor.start(queue: .main)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: dailyID, using: .main) { [weak self] task in
      self?.refresh(task)
    }
    let notifications = UNUserNotificationCenter.current()
    let open = UNNotificationAction(identifier: "YY_OPEN", title: "在手机打开",
      options: [.foreground, .authenticationRequired])
    notifications.setNotificationCategories([UNNotificationCategory(identifier: "YY_ENTRY",
      actions: [open], intentIdentifiers: [], options: [])])
    notifications.getDeliveredNotifications { items in
      notifications.removeDeliveredNotifications(withIdentifiers: items.filter {
        $0.request.content.categoryIdentifier == "YY_ENTRY"
      }.map { $0.request.identifier })
    }
    notifications.delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *), notification.request.content.categoryIdentifier == "YY_ENTRY" {
      completionHandler([.banner, .list])
      return
    }
    if notification.request.identifier == "appointment" {
      let end = notification.request.content.userInfo["end"] as? NSNumber
      guard let end = end, Date().timeIntervalSince1970 * 1000 < end.doubleValue else {
        completionHandler([])
        return
      }
      completionHandler(notification.request.content.sound == nil ? [.alert] : [.alert, .sound])
      return
    }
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
    FlutterMethodChannel(name: "yangyang/system-health", binaryMessenger: engineBridge.applicationRegistrar.messenger())
      .setMethodCallHandler(systemHealth)
    FlutterMethodChannel(name: "yangyang/soothing", binaryMessenger: engineBridge.applicationRegistrar.messenger())
      .setMethodCallHandler(Soothing().handle)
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
        case "artworkCamera":
          guard self.drawingReply == nil, UIImagePickerController.isSourceTypeAvailable(.camera),
                let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
                root.presentedViewController == nil else {
            result(FlutterError(code: "camera", message: nil, details: nil))
            return
          }
          let camera = UIImagePickerController()
          camera.sourceType = .camera
          camera.delegate = self
          self.drawingReply = result
          root.present(camera, animated: true)
        case "growthMovie":
          guard let args = call.arguments as? [String: Any],
                let images = args["images"] as? [FlutterStandardTypedData],
                let music = args["music"] as? FlutterStandardTypedData else {
            result(FlutterError(code: "input", message: nil, details: nil)); return
          }
          DispatchQueue.global(qos: .userInitiated).async {
            let bytes = try? renderGrowth(images, music.data)
            DispatchQueue.main.async {
              if let bytes { result(FlutterStandardTypedData(bytes: bytes)) }
              else { result(FlutterError(code: "render", message: nil, details: nil)) }
            }
          }
        case "pickStories", "visitText":
          guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
            root.presentedViewController == nil else { result(false); return }
          let text = call.method == "visitText"
          let picker = UIDocumentPickerViewController(forOpeningContentTypes: text ? [.plainText] : [.folder])
          if text { self.visitReply = result } else { self.choose = result }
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
              if name == "Growth.png" || name.hasPrefix("Copy."), try Data(contentsOf: target) != bytes.data {
                throw CocoaError(.fileReadCorruptFile)
              }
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
        case "closeStagedVideo":
          guard let id = call.arguments as? String,
                let file = self.stagedVideos.removeValue(forKey: id) else { result(nil); return }
          self.videoQueue.async {
            try? file.close()
            DispatchQueue.main.async { result(nil) }
          }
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
        case "readVideo", "readStagedVideo":
          let staged = call.method == "readStagedVideo"
          let args = call.arguments as? [String: Any]
          let offset = args?["offset"] as? Int
          let length = args?["length"] as? Int ?? 131072
          let id = args?["id"] as? String ?? ""
          guard let file = staged ? self.stagedVideos[id] : self.stream,
                !staged || (0..<52428800).contains(offset ?? -1),
                (1...131072).contains(length) else {
            result(FlutterError(code: "read", message: nil, details: nil)); return
          }
          self.videoQueue.async {
            do {
              if staged, let offset { try file.seek(toOffset: UInt64(offset)) }
              var buffer = Data()
              while buffer.count < length {
                guard let part = try file.read(upToCount: length - buffer.count), !part.isEmpty else { break }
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
        case "journalPhoto", "journalVideo", "pickJournalMedia":
          guard self.photoReply == nil,
                let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController,
                root.presentedViewController == nil else {
            result(FlutterError(code: "busy", message: nil, details: nil))
            return
          }
          var config = PHPickerConfiguration()
          self.pickerMethod = call.method
          if call.method == "pickJournalMedia" {
            config.filter = .any(of: [.images, .videos])
            config.selectionLimit = min(9, max(1, call.arguments as? Int ?? 9))
            config.selection = .ordered
          } else {
            config.filter = call.method == "journalVideo" ? .videos : .images
            config.selectionLimit = 1
          }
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
        case "allowAlbumAdd":
          PHPhotoLibrary.requestAuthorization(for: .addOnly) { state in
            DispatchQueue.main.async { result(state == .authorized || state == .limited) }
          }
        case "addGrantedOriginal":
          guard let args = call.arguments as? [String: Any],
                let bytes = args["bytes"] as? FlutterStandardTypedData,
                let video = args["video"] as? Bool,
                !bytes.data.isEmpty, bytes.data.count <= (video ? 50 : 4) * 1024 * 1024
          else { result(false); return }
          let permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
          guard permission == .authorized || permission == .limited else { result(false); return }
          if video {
            // PhotoKit needs a file URL for a standalone video. Stage the original
            // only after the save request and remove it on both completion paths.
            self.videoQueue.async {
              let isMov = bytes.data.dropFirst(8).starts(with: "qt  ".utf8)
              let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(isMov ? "mov" : "mp4")
              do {
                try bytes.data.write(to: url, options: [.atomic, .completeFileProtection])
              } catch {
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { result(false) }
                return
              }
              PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
              }, completionHandler: { saved, _ in
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { result(saved) }
              })
            }
          } else {
            PHPhotoLibrary.shared().performChanges({
              PHAssetCreationRequest.forAsset().addResource(with: .photo, data: bytes.data, options: nil)
            }, completionHandler: { saved, _ in
              DispatchQueue.main.async { result(saved) }
            })
          }
        case "setCard", "setCourse", "setTodo", "setAnniversary":
          let anniversary = call.method == "setAnniversary"
          guard let args = call.arguments as? [String: Any],
                let key = args["id"] as? String,
                key.count == 64, key.allSatisfy({ "0123456789abcdef".contains($0) }),
                let due = args["dueMs"] as? NSNumber else { result(false); return }
          let identifier = (call.method == "setCard" ? "card." : call.method == "setCourse" ? "course." : anniversary ? "anniversary." : "todo.") + key
          center.removePendingNotificationRequests(withIdentifiers: [identifier])
          center.removeDeliveredNotifications(withIdentifiers: [identifier])
          if due.int64Value == 0 { result(true); return }
          center.getNotificationSettings { settings in
            let delay = due.doubleValue / 1000 - Date().timeIntervalSince1970
            guard delay > 0, settings.authorizationStatus == .authorized else {
              DispatchQueue.main.async { result(false) }
              return
            }
            let content = UNMutableNotificationContent()
            content.title = "秧秧"
            content.body = call.method == "setCard" ? "有新提醒，请打开应用查看" : call.method == "setCourse" ? "有一节课即将开始，请打开应用查看" : anniversary ? "有一条纪念日提醒，打开秧秧查看" : "有一项待办到期了，打开秧秧查看"
            content.userInfo = ["dueMs": due]
            content.sound = .default
            let trigger: UNNotificationTrigger
            if anniversary {
              let yearly = args["yearly"] as? Bool == true
              let date = Date(timeIntervalSince1970: due.doubleValue / 1000)
              var calendar = Calendar(identifier: .gregorian)
              calendar.timeZone = .current
              var fields = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute], from: date)
              if yearly { fields.year = nil }
              let calendarTrigger = UNCalendarNotificationTrigger(dateMatching: fields, repeats: yearly)
              guard calendarTrigger.nextTriggerDate() != nil else {
                DispatchQueue.main.async { result(false) }
                return
              }
              trigger = calendarTrigger
            } else {
              trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            }
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { error in
              DispatchQueue.main.async { result(error == nil) }
            }
          }
        case "takeCardKey":
          result(self.openedCard)
          self.openedCard = nil
        case "deliveredCards":
          center.getDeliveredNotifications { delivered in
            let keys = delivered.map { $0.request.identifier }.filter { $0.hasPrefix("card.") }
              .map { String($0.dropFirst(5)) }
            DispatchQueue.main.async { result(keys) }
          }
        case "cardReminders", "courseRegistrations", "courseReminders", "anniversaryReminders", "pendingTodoReminders":
          let prefix = call.method == "cardReminders" ? "card." : call.method.hasPrefix("course") ? "course." : call.method == "anniversaryReminders" ? "anniversary." : "todo."
          center.getPendingNotificationRequests { pending in
            var values = [String: Int64]()
            for request in pending where request.identifier.hasPrefix(prefix) {
              if let due = request.content.userInfo["dueMs"] as? NSNumber {
                values[String(request.identifier.dropFirst(prefix.count))] = due.int64Value
              }
            }
            DispatchQueue.main.async { [values] in result(values) }
          }
        case "todoReminders":
          center.getDeliveredNotifications { delivered in
            center.getPendingNotificationRequests { pending in
              var reminders = [String: Int64]()
              for request in delivered.map(\.request) + pending where request.identifier.hasPrefix("todo.") {
                if let due = request.content.userInfo["dueMs"] as? NSNumber {
                  reminders[String(request.identifier.dropFirst(5))] = due.int64Value
                }
              }
              DispatchQueue.main.async { [reminders] in result(reminders) }
            }
          }
        case "clearCards", "clearCourses", "clearTodos", "clearAnniversaries":
          let prefix = call.method == "clearCards" ? "card." : call.method == "clearCourses" ? "course." : call.method == "clearTodos" ? "todo." : "anniversary."
          center.getPendingNotificationRequests { pending in
            let ids = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.getDeliveredNotifications { delivered in
              let old = delivered.map { $0.request.identifier }.filter { $0.hasPrefix(prefix) }
              center.removeDeliveredNotifications(withIdentifiers: old)
              DispatchQueue.main.async { result(nil) }
            }
          }
        case "notificationSettings":
          center.getNotificationSettings { settings in
            var summary = false
            if #available(iOS 15.0, *) {
              summary = settings.scheduledDeliverySetting == .enabled
            }
            let values = [
              "authorized": settings.authorizationStatus == .authorized,
              "lockScreen": settings.lockScreenSetting == .enabled,
              "notificationCenter": settings.notificationCenterSetting == .enabled,
              "scheduledDelivery": summary
            ]
            DispatchQueue.main.async { result(values) }
          }
        case "openNotificationSettings":
          let path: String
          if #available(iOS 16.0, *) {
            path = UIApplication.openNotificationSettingsURLString
          } else {
            path = UIApplication.openSettingsURLString
          }
          guard let url = URL(string: path) else { result(false); return }
          UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
        case "removeEntry", "consumeEntry", "postEntry":
          guard let args = call.arguments as? [String: Any], let id = args["id"] as? String else {
            result(false)
            return
          }
          if call.method == "consumeEntry" {
            let match = self.openedEntry == id && self.entryID == id
            if match { self.openedEntry = nil }
            result(match)
          } else if call.method == "removeEntry" {
            if self.entryID == id { self.entryID = nil; self.openedEntry = nil }
            center.removePendingNotificationRequests(withIdentifiers: [id])
            center.removeDeliveredNotifications(withIdentifiers: [id])
            result(true)
          } else {
            // No OS-enforced expiry for a delivered timer on this path.
            guard args["timer"] as? Bool == false else { result(false); return }
            self.entryID = id
            let content = UNMutableNotificationContent()
            content.title = "秧秧"
            content.body = "解锁查看"
            content.categoryIdentifier = "YY_ENTRY"
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
              DispatchQueue.main.async {
                if self.entryID != id { center.removeDeliveredNotifications(withIdentifiers: [id]) }
                result(error == nil && self.entryID == id)
              }
            }
          }
        case "authorized":
          center.getNotificationSettings { settings in
            DispatchQueue.main.async { result(settings.authorizationStatus == .authorized) }
          }
        case "request":
          center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async { result(allowed) }
          }
        case "onePoint": self.point.read(result)
        case "clearAppointment":
          center.removePendingNotificationRequests(withIdentifiers: ["appointment"])
          center.removeDeliveredNotifications(withIdentifiers: ["appointment"])
          result(nil)
        case "appointmentStatus":
          center.getPendingNotificationRequests { requests in
            center.getDeliveredNotifications { delivered in
              let pending = requests.contains { $0.identifier == "appointment" }
              let shown = delivered.contains { $0.request.identifier == "appointment" }
              DispatchQueue.main.async { result(pending ? "pending" : shown ? "delivered" : "none") }
            }
          }
        case "showAppointment":
          guard let args = call.arguments as? [String: Any],
                let end = args["end"] as? NSNumber,
                Date().timeIntervalSince1970 + 4 < end.doubleValue / 1000 else { result(false); return }
          let content = UNMutableNotificationContent()
          content.title = "秧秧"
          content.body = "有新提醒，请打开应用查看"
          content.userInfo = ["end": end]
          if args["silent"] as? Bool == false { content.sound = .default }
          let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 4, repeats: false)
          center.add(UNNotificationRequest(identifier: "appointment", content: content, trigger: trigger)) { error in
            DispatchQueue.main.async { result(error == nil) }
          }
        case "clearLocal":
          center.removePendingNotificationRequests(withIdentifiers: ["local"])
          center.removeDeliveredNotifications(withIdentifiers: ["local"])
          result(nil)
        case "clear", "clearDate":
          let ids = call.method == "clear" ? ["reminder", "date", "local"] : ["date"]
          center.removePendingNotificationRequests(withIdentifiers: ids)
          center.removeDeliveredNotifications(withIdentifiers: ids)
          result(nil)
        case "show", "showDate", "showLocal":
          let content = UNMutableNotificationContent()
          content.title = "秧秧"
          content.body = "有新提醒，请打开应用查看"
          content.sound = .default
          center.add(UNNotificationRequest(identifier: call.method == "showLocal" ? "local" : (call.method == "showDate" ? "date" : "reminder"), content: content, trigger: nil)) { error in
            DispatchQueue.main.async { result(error == nil) }
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
    SceneDelegate.configureSummary(engineBridge.applicationRegistrar.messenger())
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

extension AppDelegate {
  private func systemHealth(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    // HealthKit does not disclose whether the user has revoked read access.
    if call.method == "canRelease" { reply(false); return }
    if call.method == "available" { reply(HKHealthStore.isHealthDataAvailable()); return }
    let failure = FlutterError(code: "health", message: nil, details: nil)
    guard HKHealthStore.isHealthDataAvailable(), let category = call.arguments as? String else {
      reply(failure); return
    }
    let identifier: HKQuantityTypeIdentifier
    let unit: HKUnit
    switch category {
    case "身高": identifier = .height; unit = .meterUnit(with: .centi)
    case "体重": identifier = .bodyMass; unit = .gramUnit(with: .kilo)
    case "步数": identifier = .stepCount; unit = .count()
    case "运动距离": identifier = .distanceWalkingRunning; unit = .meter()
    default: reply(failure); return
    }
    guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { reply(failure); return }
    let store = HKHealthStore()
    if call.method == "authorize" {
      store.requestAuthorization(toShare: [], read: [type]) { success, _ in
        DispatchQueue.main.async { reply(success) }
      }
      return
    }
    guard call.method == "read" else { reply(FlutterMethodNotImplemented); return }
    let end = Date()
    let predicate = HKQuery.predicateForSamples(withStart: end.addingTimeInterval(-604800),
                                                end: end, options: .strictStartDate)
    let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
    store.execute(HKSampleQuery(sampleType: type, predicate: predicate, limit: 50,
                                sortDescriptors: [sort]) { _, samples, error in
      DispatchQueue.main.async {
        guard error == nil, let rows = samples as? [HKQuantitySample] else { reply(failure); return }
        reply(rows.map { sample -> [String: Any] in
          let version = sample.metadata?[HKMetadataKeySyncVersion] as? NSNumber
          let syncID = sample.metadata?[HKMetadataKeySyncIdentifier] as? String
          return ["category": category,
                  "source": "Apple Health · " + sample.sourceRevision.source.bundleIdentifier,
                  "id": syncID.map { "sync:" + $0 } ?? sample.uuid.uuidString,
                  "version": version?.int64Value ?? 0,
                  "time": Int64(sample.startDate.timeIntervalSince1970 * 1000),
                  "value": sample.quantity.doubleValue(for: unit)]
        })
      }
    })
  }
}

private func renderGrowth(_ images: [FlutterStandardTypedData], _ music: Data) throws -> Data {
  let invalid = CocoaError(.fileReadCorruptFile)
  guard images.count == 3 else { throw invalid }
  let fm = FileManager.default
  let dir = fm.temporaryDirectory.appendingPathComponent("growth-render").appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: dir) }
  let sound = dir.appendingPathComponent("sound.m4a")
  let silent = dir.appendingPathComponent("video.mp4")
  let output = dir.appendingPathComponent("preview.mp4")
  try music.write(to: sound)
  let audio = AVURLAsset(url: sound)
  let duration = CMTime(seconds: 9, preferredTimescale: 600)
  guard audio.tracks.count == 1, let track = audio.tracks(withMediaType: .audio).first,
        track.timeRange.duration >= duration, !audio.hasProtectedContent else { throw invalid }
  let writer = try AVAssetWriter(outputURL: silent, fileType: .mp4)
  let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 640
  ])
  let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
    sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 640])
  writer.add(input)
  guard writer.startWriting() else { throw invalid }
  writer.startSession(atSourceTime: .zero)
  let end = Date().addingTimeInterval(45)
  for (index, item) in images.enumerated() {
    guard let image = UIImage(data: item.data), let pool = pixels.pixelBufferPool else { throw invalid }
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
          let frame = buffer else { throw invalid }
    CVPixelBufferLockBaseAddress(frame, [])
    do {
      defer { CVPixelBufferUnlockBaseAddress(frame, []) }
      guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(frame), width: 640, height: 640,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(frame),
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw invalid }
      let bounds = CGRect(x: 0, y: 0, width: 640, height: 640)
      ctx.setFillColor(UIColor.black.cgColor)
      ctx.fill(bounds)
      ctx.translateBy(x: 0, y: 640)
      ctx.scaleBy(x: 1, y: -1)
      UIGraphicsPushContext(ctx)
      image.draw(in: AVMakeRect(aspectRatio: image.size, insideRect: bounds))
      UIGraphicsPopContext()
    }
    for j in 0..<30 {
      while !input.isReadyForMoreMediaData {
        guard writer.status == .writing, Date() < end else { writer.cancelWriting(); throw invalid }
        Thread.sleep(forTimeInterval: 0.005)
      }
      guard pixels.append(frame, withPresentationTime: CMTime(value: Int64(index*30+j), timescale: 10))
        else { throw invalid }
    }
  }
  input.markAsFinished()
  writer.endSession(atSourceTime: duration)
  let done = DispatchSemaphore(value: 0)
  writer.finishWriting { done.signal() }
  guard done.wait(timeout: .now() + 5) == .success else { writer.cancelWriting(); throw invalid }
  let video = AVURLAsset(url: silent)
  let mix = AVMutableComposition()
  guard writer.status == .completed, let frames = video.tracks(withMediaType: .video).first,
        let v = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
        let a = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw invalid }
  try v.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: frames, at: .zero)
  try a.insertTimeRange(CMTimeRange(start: track.timeRange.start, duration: duration), of: track, at: .zero)
  guard let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetHighestQuality)
    else { throw invalid }
  export.outputFileType = .mp4
  export.outputURL = output
  export.metadata = []
  export.exportAsynchronously { done.signal() }
  guard done.wait(timeout: .now() + 8) == .success else { export.cancelExport(); throw invalid }
  guard export.status == .completed else { throw invalid }
  return try Data(contentsOf: output)
}

private final class SinglePoint: NSObject, CLLocationManagerDelegate {
  private var manager: CLLocationManager?
  private var reply: FlutterResult?
  private var requested = false

  func read(_ result: @escaping FlutterResult) {
    finish(nil)
    reply = result
    let source = CLLocationManager()
    manager = source
    source.delegate = self
    source.desiredAccuracy = kCLLocationAccuracyHundredMeters
    NotificationCenter.default.addObserver(self, selector: #selector(resumePoint),
      name: UIApplication.didBecomeActiveNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(stop),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
      if self?.manager === source { self?.finish(nil) }
    }
    if source.authorizationStatus == .notDetermined { source.requestWhenInUseAuthorization() }
    else { locationManagerDidChangeAuthorization(source) }
  }

  @objc private func resumePoint() {
    if let source = manager { locationManagerDidChangeAuthorization(source) }
  }

  @objc private func stop() { finish(nil) }

  private func finish(_ value: [Double]?) {
    NotificationCenter.default.removeObserver(self)
    manager?.delegate = nil
    manager?.stopUpdatingLocation()
    manager = nil
    requested = false
    let callback = reply
    reply = nil
    callback?(value)
  }

  func locationManagerDidChangeAuthorization(_ source: CLLocationManager) {
    guard source === manager else { return }
    switch source.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways:
      if !requested && UIApplication.shared.applicationState == .active {
        requested = true
        source.requestLocation()
      }
    case .notDetermined: break
    default: finish(nil)
    }
  }

  func locationManager(_ source: CLLocationManager, didFailWithError error: Error) {
    if source === manager { finish(nil) }
  }

  func locationManager(_ source: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard source === manager else { return }
    finish(locations.last.map { [$0.coordinate.latitude, $0.coordinate.longitude] })
  }
}

final class Soothing: NSObject, AVAudioPlayerDelegate {
  private var tracks = [AVAudioPlayer]()
  private var deadline: Timer?
  private var session = ""
  private let audio = AVAudioSession.sharedInstance()

  override init() {
    super.init()
    for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification,
                 UIApplication.willResignActiveNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(interrupt),
                                             name: name, object: nil)
    }
    NotificationCenter.default.addObserver(self, selector: #selector(route(_:)),
      name: AVAudioSession.routeChangeNotification, object: nil)
  }

  @objc private func route(_ note: Notification) {
    if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ==
        AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { interrupt() }
  }

  @objc private func interrupt() {
    if Thread.isMainThread { stop() }
    else { DispatchQueue.main.async { self.stop() } }
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    if player.numberOfLoops == 0 && tracks.contains(where: { $0 === player }) { stop() }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    if tracks.contains(player) { stop() }
  }

  private func stop() {
    deadline?.invalidate()
    deadline = nil
    tracks.forEach { $0.stop() }
    tracks.removeAll()
    if !session.isEmpty { try? audio.setActive(false, options: .notifyOthersOnDeactivation) }
    session = ""
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let id = args?["id"] as? String ?? ""
    do {
      if call.method == "attached" {
        result(session == id && !tracks.isEmpty)
        return
      }
      if call.method == "play" {
        stop()
        guard let data = args?["tracks"] as? [FlutterStandardTypedData],
              let seconds = args?["seconds"] as? Int, seconds > 0, !data.isEmpty,
              UIApplication.shared.applicationState == .active else { result(0); return }
        session = id
        tracks = try data.map { try AVAudioPlayer(data: $0.data) }
        for player in tracks {
          player.delegate = self
          player.volume = 0.4
          player.numberOfLoops = (args?["once"] as? Bool) == true ? 0 : -1
        }
        deadline = Timer(timeInterval: Double(seconds), repeats: false) {
          [weak self] _ in if self?.session == id { self?.stop() }
        }
        if let deadline { RunLoop.main.add(deadline, forMode: .common) }
      }
      if session == id && !id.isEmpty {
        switch call.method {
        case "play", "resume":
          guard UIApplication.shared.applicationState == .active else { stop(); result(0); return }
          try audio.setCategory(.playback, mode: .default)
          try audio.setActive(true)
          if !tracks.allSatisfy({ $0.play() }) { stop() }
        case "pause": tracks.forEach { $0.pause() }
        case "stop": stop()
        default: break
        }
      }
      result(tracks.filter { $0.isPlaying }.count)
    } catch { stop(); result(0) }
  }
}
