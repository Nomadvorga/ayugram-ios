import UIKit
import AyuPluginBridge

// Match //Tests/Common:Main. The host supplies UIKit's application lifecycle and
// the Frameworks directory used by CPython's iOS extension loader. It starts no
// plugin service; the tests create their own isolated stores and synthetic code.
private let linkBridge: Any.Type = AyuPluginService.self

@objc(Application)
final class Application: UIApplication {
}

@objc(AppDelegate)
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
