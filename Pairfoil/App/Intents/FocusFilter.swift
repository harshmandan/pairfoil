//
//  FocusFilter.swift
//  Pairfoil
//
//  A Focus filter: System Settings › Focus › (a Focus) › Focus Filters ›
//  Pairfoil. It quiets the phone's mirrored notifications while that Focus
//  is on; the in-app list still fills as usual. It can also turn on the
//  phone's Do Not Disturb for the Focus (DoNotDisturbFocusSync), with a
//  KDE Connect for Android that has the proposed Do Not Disturb plugin.
//

import AppIntents
import Foundation

nonisolated enum FocusNotificationMode: String, AppEnum {
    case all
    case callsAndTexts
    case none

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Phone Notifications" }
    static var caseDisplayRepresentations: [FocusNotificationMode: DisplayRepresentation] {
        [
            .all: "Show All",
            .callsAndTexts: "Only Calls and Texts",
            .none: "Show None",
        ]
    }
}

/// Decides whether a mirrored notification gets a banner under the current
/// Focus. Read from the notification path; written by the filter intent.
nonisolated enum FocusNotificationFilter {
    static let modeKey = "pairfoil_focus_notification_mode"

    /// Show All when no Focus has set anything, and after the Focus ends.
    static func mode(in defaults: UserDefaults = .standard) -> FocusNotificationMode {
        defaults.string(forKey: modeKey).flatMap(FocusNotificationMode.init) ?? .all
    }

    static func setMode(_ mode: FocusNotificationMode, in defaults: UserDefaults = .standard) {
        if mode == .all {
            defaults.removeObject(forKey: modeKey)
        } else {
            defaults.set(mode.rawValue, forKey: modeKey)
        }
    }

    /// The one call the notification path makes before posting a banner.
    static func allowsBanner(for item: PhoneNotification, defaults: UserDefaults = .standard) -> Bool {
        allowsBanner(packageName: item.packageName, appName: item.appName, mode: mode(in: defaults))
    }

    static func allowsBanner(packageName: String?, appName: String, mode: FocusNotificationMode) -> Bool {
        switch mode {
        case .all: true
        case .none: false
        case .callsAndTexts: isCallOrText(packageName: packageName, appName: appName)
        }
    }

    /// The phone's SMS and dialer apps. Chat apps (WhatsApp, Signal) aren't
    /// texts here: letting them through would make the filter pointless for
    /// most people, and "calls and texts" is what a Focus usually means.
    static func isCallOrText(packageName: String?, appName: String) -> Bool {
        if let packageName {
            return callAndTextPackages.contains(packageName.lowercased())
        }
        // An older sender gives only the app's name.
        return callAndTextAppNames.contains(appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static let callAndTextPackages: Set<String> = [
        // Texts
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.android.mms",
        "com.android.messaging",
        "com.oneplus.mms",
        "com.motorola.messaging",
        "com.microsoft.android.smsorganizer",
        "com.textra",
        "xyz.klinker.messenger",
        "org.fossify.messages",
        "com.simplemobiletools.smsmessenger",
        // Calls
        "com.google.android.dialer",
        "com.android.dialer",
        "com.samsung.android.dialer",
        "com.samsung.android.incallui",
        "com.android.incallui",
        "com.android.server.telecom",
        "com.android.phone",
        "com.oneplus.dialer",
        "org.fossify.phone",
        "com.simplemobiletools.dialer",
    ]

    static let callAndTextAppNames: Set<String> = ["messages", "message", "messaging", "sms", "phone", "dialer"]
}

struct PairfoilFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource { "Phone Notifications" }
    static var description: IntentDescription? {
        IntentDescription("Choose which of your phone's notifications Pairfoil shows on this Mac while this Focus is on.")
    }

    /// Show All by default because the system runs `perform` again with
    /// every parameter at its default when the Focus ends: the default has
    /// to be "no filtering", or the filter would outlive the Focus.
    @Parameter(title: "Show", default: .all) var mode: FocusNotificationMode

    /// Off by default for the same reason: the system sends the default
    /// when the Focus ends, and that's what turns the phone's Do Not Disturb
    /// off again. It's the only way Pairfoil learns a Focus has ended.
    @Parameter(title: "Turn On Phone's Do Not Disturb", default: false) var phoneDoNotDisturb: Bool

    var displayRepresentation: DisplayRepresentation {
        let shown: LocalizedStringResource = switch mode {
        case .all: "All phone notifications"
        case .callsAndTexts: "Only calls and texts from the phone"
        case .none: "No phone notifications"
        }
        guard phoneDoNotDisturb else { return DisplayRepresentation(title: shown) }
        return DisplayRepresentation(title: shown, subtitle: "Phone's Do Not Disturb on")
    }

    @MainActor func perform() async throws -> some IntentResult {
        FocusNotificationFilter.setMode(mode)
        DoNotDisturbFocusSync.setFocusWantsDoNotDisturb(phoneDoNotDisturb)
        PairfoilService.shared.doNotDisturbPlugin.focusChanged()
        PairfoilLog("[Focus] Phone notification banners: \(mode.rawValue); phone Do Not Disturb: \(phoneDoNotDisturb)")
        return .result()
    }
}
