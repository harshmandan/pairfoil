//
//  WindowNotifications.swift
//  Pairfoil
//
//  Which phone notifications the window lists under Notifications. Texts
//  have their own page, Messages, as in the menu bar, so a texting app's
//  notifications aren't shown twice.
//

import Foundation

nonisolated enum WindowNotifications {
    /// The notifications to list: all of them, less a texting app's while
    /// the Messages page is there to show those texts.
    static func listed(_ notifications: [PhoneNotification], textsHaveOwnPage: Bool) -> [PhoneNotification] {
        guard textsHaveOwnPage else { return notifications }
        return notifications.filter { !isText($0) }
    }

    /// From a text-message app, such as Google Messages.
    static func isText(_ notification: PhoneNotification) -> Bool {
        SMSNotificationMatcher.isSMSApp(appName: notification.appName, notificationId: notification.id)
    }

    /// One app's notifications, newest first.
    struct AppGroup: Equatable {
        let app: String
        let items: [PhoneNotification]
    }

    /// Notifications grouped by app, the app with the newest one first.
    static func groups(_ notifications: [PhoneNotification]) -> [AppGroup] {
        Dictionary(grouping: notifications, by: \.appName)
            .map { AppGroup(app: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { lhs, rhs in
                let left = lhs.items.first?.date ?? .distantPast
                let right = rhs.items.first?.date ?? .distantPast
                // By name when two apps' newest came at once, so the order
                // doesn't change from one redraw to the next.
                return left == right ? lhs.app < rhs.app : left > right
            }
    }
}

extension DeviceViewModel {
    /// The notifications the window lists, without texts while the Messages
    /// page shows them.
    var windowNotifications: [PhoneNotification] {
        WindowNotifications.listed(notifications, textsHaveOwnPage: shows(.messages))
    }
}
