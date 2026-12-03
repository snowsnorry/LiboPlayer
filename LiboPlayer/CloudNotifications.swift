#if os(watchOS)
import WatchKit

final class CloudNotifications: NSObject, WKApplicationDelegate {
    #if DEBUG
    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        if ProcessInfo.processInfo.arguments.contains("-LiboCloudProbe") { print("Libo probe: watch APNs registered") }
    }
    #endif
    func applicationDidFinishLaunching() {
        WKApplication.shared().registerForRemoteNotifications()
    }
}
#else
import UIKit

final class CloudNotifications: NSObject, UIApplicationDelegate {
    #if DEBUG
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if ProcessInfo.processInfo.arguments.contains("-LiboCloudProbe") { print("Libo probe: iOS APNs registered") }
    }
    #endif
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }
}
#endif
