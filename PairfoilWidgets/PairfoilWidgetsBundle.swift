//
//  PairfoilWidgetsBundle.swift
//  PairfoilWidgets
//
//  Desktop and Notification Center widgets on macOS 15 and later.
//

import SwiftUI
import WidgetKit

@main
struct PairfoilWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PhoneBatteryWidget()
        UnreadTextsWidget()
        PhoneNowPlayingWidget()
    }
}
