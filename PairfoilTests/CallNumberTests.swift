//
//  CallNumberTests.swift
//  PairfoilTests
//

import Testing
@testable import Pairfoil

@MainActor
struct CallNumberTests {
    @Test(arguments: [
        ("+918952815902", "+91 89528 15902"),
        ("+91 89528 15902", "+91 89528 15902"),
        ("+91-8952815902", "+91 89528 15902"),
        ("00918952815902", "+91 89528 15902"),
        // Others keep the phone's own form.
        ("+1 415 555 0134", "+1 415 555 0134"),
        ("8952815902", "8952815902"),
        ("Unknown number", "Unknown number"),
        ("Maya", "Maya"),
    ])
    func spacesIndianNumbers(number: String, expected: String) {
        #expect(CallCardView.spaced(number) == expected)
    }
}
