import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let rawAddress = Bundle.main.object(forInfoDictionaryKey: "FungameServerAddress") as? String ?? ""
        let bundleUI = Self.parseBoolFlag(Bundle.main.object(forInfoDictionaryKey: "FungameBundleUI"))
        let offlineOnly = Self.parseBoolFlag(Bundle.main.object(forInfoDictionaryKey: "FungameOfflineOnly"))

        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = WebViewController(
            rawAddress: rawAddress,
            bundleUI: bundleUI,
            offlineOnly: offlineOnly
        )
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

    private static func parseBoolFlag(_ raw: Any?) -> Bool {
        if let flag = raw as? Bool { return flag }
        if let number = raw as? NSNumber { return number.boolValue }
        if let text = raw as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "yes", "true", "1": return true
            default: return false
            }
        }
        return false
    }
}
