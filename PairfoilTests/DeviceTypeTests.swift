//
//  DeviceTypeTests.swift
//  PairfoilTests
//

import Foundation
import Testing
@testable import Pairfoil

@Suite struct DeviceTypeTests {
    @Test(arguments: [
        ("MacBookPro18,3", DeviceType.laptop),
        ("MacBookAir10,1", .laptop),
        ("MacBook10,1", .laptop),
        ("Macmini9,1", .desktop),
        ("iMac21,1", .desktop),
        ("iMacPro1,1", .desktop),
        ("MacPro7,1", .desktop),
    ])
    func theModelIdentifierSaysWhichKind(model: String, type: DeviceType) {
        // The battery is the opposite of the answer, so only the model decides.
        #expect(DeviceType.forMac(productName: nil, model: model, hasInternalBattery: type == .desktop) == type)
    }

    @Test(arguments: [
        ("MacBook Air (13-inch, M2, 2022)", DeviceType.laptop),
        ("MacBook Pro (14-inch, 2021)", .laptop),
        ("Mac mini (2023)", .desktop),
        ("Mac Studio (2023)", .desktop),
        ("Mac Pro (2023)", .desktop),
        ("iMac (24-inch, 2021)", .desktop),
    ])
    func theProductNameSaysWhichKind(name: String, type: DeviceType) {
        // Apple silicon identifiers like "Mac14,3" don't say; the name does.
        #expect(DeviceType.forMac(productName: name, model: "Mac14,3", hasInternalBattery: type == .desktop) == type)
    }

    @Test func anUnnamedMacIsALaptopOnlyWithABattery() {
        #expect(DeviceType.forMac(productName: nil, model: "Mac15,3", hasInternalBattery: true) == .laptop)
        #expect(DeviceType.forMac(productName: nil, model: "Mac14,3", hasInternalBattery: false) == .desktop)
        #expect(DeviceType.forMac(productName: nil, model: nil, hasInternalBattery: false) == .desktop)
    }

    @Test func thisMacIsALaptopOrADesktop() {
        #expect([.laptop, .desktop].contains(DeviceType.thisMac))
        // CI runs on a virtual Mac, which reports a model like "VirtualMac2,1".
        let model = MacModel.identifier() ?? ""
        #expect(["Mac", "iMac", "VirtualMac"].contains { model.hasPrefix($0) })
    }
}
