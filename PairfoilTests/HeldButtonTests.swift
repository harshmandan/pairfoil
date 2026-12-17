//
//  HeldButtonTests.swift
//  PairfoilTests
//

import Testing
@testable import Pairfoil

struct HeldButtonTests {
    @Test func comesUpWhenThePhoneHoldingItLeaves() {
        var button = HeldButton()
        // #expect can't call a mutating method itself.
        func release(_ phone: String) -> Bool { button.release(by: phone) }
        #expect(!release("phone"))
        button.press(by: "phone")
        #expect(!release("tablet"))
        #expect(button.isDown)
        #expect(release("phone"))
        #expect(!button.isDown)
        button.press(by: nil)
        #expect(release("tablet"))
    }
}
