//
//  SettingsGateTests.swift
//  PairfoilTests
//
//  Each setting really stops what it says it stops.
//

import Foundation
import Testing
@testable import Pairfoil

@MainActor
@Suite struct SettingsGateTests {
    // MARK: - Phone drive

    @Test func theDriveFollowsShowPhonesInFinderAndEachPhonesPhoneFilesSwitch() {
        let all: Set<String> = ["a", "b", "c"]
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: all, ejected: [], filesOff: []) == all)
        #expect(PhoneFilesController.wantedMounts(isEnabled: false, connected: all, paired: all, ejected: [], filesOff: []).isEmpty)
        // Phone Files off: no drive, whichever way it would reach the phone.
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: all, ejected: ["c"], filesOff: ["b"]) == ["a"])
        // Not paired, no drive.
        #expect(PhoneFilesController.wantedMounts(isEnabled: true, connected: all, paired: ["a"], ejected: [], filesOff: []) == ["a"])
    }
}
