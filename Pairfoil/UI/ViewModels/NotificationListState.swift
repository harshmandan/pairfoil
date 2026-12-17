//
//  NotificationListState.swift
//  Pairfoil
//
//  What a list of a phone's notifications shows when it has none, decided
//  in one place: the glass menu, the classic menu and the window each
//  decided it themselves, and a state fixed in one was missed in another.
//

import Foundation

nonisolated enum NotificationListState: Equatable {
    /// The notifications themselves.
    case list
    /// Asked for and not all in yet: the phone sends no "that's all".
    case loading
    /// Notifications are paused: the pause banner says why the list is quiet.
    case paused
    /// None on the phone.
    case empty

    static func of(count: Int, isLoading: Bool, isPaused: Bool) -> Self {
        if count > 0 { return .list }
        if isLoading { return .loading }
        return isPaused ? .paused : .empty
    }
}
