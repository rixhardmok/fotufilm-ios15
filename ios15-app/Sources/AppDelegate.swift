import UIKit

/// 应用入口：采用经典 UIWindow 架构，零依赖 SwiftUI 与新版 Scene 生命周期，稳定兼容 iOS 15.0。
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .black
        window.rootViewController = CameraViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
