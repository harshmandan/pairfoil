//
//  RefusalNotice.swift
//  Pairfoil
//
//  Says in a notification why something wasn't sent, where there's no window
//  to say it in: the Services menu, a widget, a drop on the menu bar icon.
//

import Foundation

enum RefusalNotice {
    /// Nothing when it was sent, so an action's result can be passed as it is.
    static func post(_ refusal: ShareRefusal?) {
        guard let refusal else { return }
        Banner.post(title: refusal.title, body: refusal.message, deviceId: nil)
    }
}
