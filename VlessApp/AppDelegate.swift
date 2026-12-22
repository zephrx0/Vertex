import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let vc = UINavigationController(rootViewController: MainViewController())
        let appWindow = UIWindow(frame: UIScreen.main.bounds)
        appWindow.backgroundColor = colorBg
        appWindow.tintColor = colorAccent
        appWindow.rootViewController = vc
        appWindow.makeKeyAndVisible()
        window = appWindow
        return true
    }

    /// Импорт ссылки по схеме vlesslite://<vless://...>
    func application(_ app: UIApplication,
                     open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        let raw = url.absoluteString
        var payload = raw
        if raw.lowercased().hasPrefix("vlesslite://") {
            payload = String(raw.dropFirst("vlesslite://".count))
            // Декодируем только закодированную схему. Декодирование всей вложенной
            // VLESS URI раскрывало бы %26/%23 внутри path в разделители query/fragment.
            if payload.lowercased().hasPrefix("vless%3a%2f%2f") {
                payload = payload.removingPercentEncoding ?? payload
            }
        }
        guard payload.lowercased().hasPrefix("vless://") else { return false }
        NotificationCenter.default.post(name: Notification.Name("importLink"),
                                        object: payload)
        return true
    }
}
