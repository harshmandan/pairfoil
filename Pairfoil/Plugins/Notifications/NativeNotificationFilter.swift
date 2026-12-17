import AppKit
import UserNotifications

/// Let the native WhatsApp app deliver its own alerts while it is running,
/// including when hidden or minimized. The mirrored list remains available.
enum NativeNotificationFilter {
    static let whatsAppBundleIdentifier = "net.whatsapp.WhatsApp"

    /// Settings › Notifications. On unless turned off: with WhatsApp for Mac
    /// open, two banners for one message is the worse default.
    static let deferToWhatsAppKey = "pairfoil_defer_to_native_whatsapp"

    static var defersToWhatsApp: Bool {
        UserDefaults.standard.object(forKey: deferToWhatsAppKey) as? Bool ?? true
    }

    static func shouldSuppress(_ item: PhoneNotification) -> Bool {
        guard defersToWhatsApp, isWhatsApp(appName: item.appName, notificationId: item.id) else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: whatsAppBundleIdentifier)
            .contains { !$0.isTerminated }
    }

    /// Only a click on the notification body opens the native app. Reply,
    /// dismiss and code-copy buttons retain their original behavior.
    static func applicationForDefaultAction(_ action: String, appName: String, notificationId: String) -> String? {
        guard action == UNNotificationDefaultActionIdentifier,
              isWhatsApp(appName: appName, notificationId: notificationId) else { return nil }
        return whatsAppBundleIdentifier
    }

    static func isWhatsApp(appName: String, notificationId: String) -> Bool {
        // Prefer the key's package over a display name, so similarly named
        // apps / WhatsApp Business stay distinct.
        if let key = AndroidNotificationKey(notificationId) { return key.package == "com.whatsapp" }
        // Older / compatible senders can use opaque IDs with only appName.
        return appName.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("WhatsApp") == .orderedSame
    }
}
