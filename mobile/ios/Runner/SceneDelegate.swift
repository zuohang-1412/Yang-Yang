import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
    static var privacy: FlutterMethodChannel?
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
