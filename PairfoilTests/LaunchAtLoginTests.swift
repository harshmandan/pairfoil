//
//  LaunchAtLoginTests.swift
//  PairfoilTests
//
//  The Open at Login switch must show what macOS will really do, including
//  when the user turned Pairfoil off in System Settings › Login Items.
//

import ServiceManagement
import Testing
@testable import Pairfoil

struct LaunchAtLoginTests {
    @Test func switchFollowsTheServiceStatus() {
        #expect(LaunchAtLoginState(.enabled) == .on)
        #expect(LaunchAtLoginState(.notRegistered) == .off)
        #expect(LaunchAtLoginState(.notFound) == .off)
        #expect(LaunchAtLoginState(.requiresApproval) == .needsApproval)
    }

    /// Turned off in System Settings means the switch is off, with the
    /// explanation and button beside it.
    @Test func needingApprovalIsNotOn() {
        #expect(LaunchAtLoginState.on.isOn)
        #expect(!LaunchAtLoginState.off.isOn)
        #expect(!LaunchAtLoginState.needsApproval.isOn)
    }
}
