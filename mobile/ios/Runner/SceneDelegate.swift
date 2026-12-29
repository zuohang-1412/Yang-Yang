import Flutter
import UIKit
import WidgetKit

class SceneDelegate: FlutterSceneDelegate {
    static var privacy: FlutterMethodChannel?
    private static var configured = Set<String>()
    static var pendingSummary: String?

    private func receive(_ urls: Set<UIOpenURLContext>) -> Bool {
        guard let url = urls.first?.url, url.scheme == "yangyang-home",
              let kind = url.host, ["today", "days"].contains(kind) else { return false }
        Self.pendingSummary = kind
        return true
    }

    override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                        options connectionOptions: UIScene.ConnectionOptions) {
        _ = receive(connectionOptions.urlContexts)
        super.scene(scene, willConnectTo: session, options: connectionOptions)
    }

    override func scene(_ scene: UIScene, openURLContexts urls: Set<UIOpenURLContext>) {
        if !receive(urls) { super.scene(scene, openURLContexts: urls) }
    }

    static func configureSummary(_ messenger: FlutterBinaryMessenger) {
        FlutterMethodChannel(name: "yangyang/home", binaryMessenger: messenger)
            .setMethodCallHandler { call, reply in
                switch call.method {
                case "active":
                    WidgetCenter.shared.getCurrentConfigurations { result in
                        DispatchQueue.main.async {
                            configured = Set((try? result.get().map { $0.kind }) ?? [])
                            reply(!configured.isEmpty)
                        }
                    }
                case "take":
                    let kind = pendingSummary
                    pendingSummary = nil
                    reply(kind)
                case "publish":
                    guard let store = UserDefaults(suiteName: "group.io.github.zuohang1412.yangyang"),
                          let data = call.arguments as? [String: NSNumber] else {
                        reply(FlutterError(code: "summary", message: nil, details: nil))
                        return
                    }
                    store.removeObject(forKey: "summary")
                    for kind in ["today", "days"] {
                        if configured.contains(kind), let expires = data["expires"] {
                            var payload = ["expires": expires]
                            payload[kind] = data[kind]
                            store.set(payload, forKey: kind)
                        } else {
                            store.removeObject(forKey: kind)
                        }
                    }
                    WidgetCenter.shared.reloadAllTimelines()
                    reply(nil)
                default: reply(FlutterMethodNotImplemented)
                }
            }
    }

    private var curtain: UIWindow?

    override func sceneWillResignActive(_ scene: UIScene) {
        if let scene = scene as? UIWindowScene {
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.rootViewController = UIViewController()
            cover.rootViewController?.view.backgroundColor = .black
            cover.isHidden = false
            curtain = cover
        }
        super.sceneWillResignActive(scene)
    }

    override func sceneDidBecomeActive(_ scene: UIScene) {
        super.sceneDidBecomeActive(scene)
        guard let cover = curtain else { return }
        Self.privacy?.invokeMethod("active", arguments: nil) { [weak self] result in
            guard result as? Bool == true, self?.curtain === cover,
                  scene.activationState == .foregroundActive else { return }
            cover.isHidden = true
            self?.curtain = nil
        }
    }
}
