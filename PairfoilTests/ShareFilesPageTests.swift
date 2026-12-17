//
//  ShareFilesPageTests.swift
//  PairfoilTests
//
//  The window's side of sending and receiving files: when a drop is taken,
//  and which folder the Share Files page names.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
struct ShareFilesPageTests {
    @Test func dropsAreTakenOnlyWhenTheyWouldBeSent() {
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.disabledPlugins = []
        #expect(DeviceDetailView.takesDrops(phone, on: .files))
        #expect(DeviceDetailView.takesDrops(phone, on: .overview))
        // Its own photos, let go over the page, aren't sent back to it.
        #expect(!DeviceDetailView.takesDrops(phone, on: .photos))
        phone.disabledPlugins = [.share]
        #expect(!DeviceDetailView.takesDrops(phone, on: .files))
        #expect(!DeviceDetailView.takesDrops(phone, on: .overview))
    }
}
