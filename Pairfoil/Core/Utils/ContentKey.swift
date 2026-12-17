//
//  ContentKey.swift
//  Pairfoil
//

import CryptoKit
import Foundation

nonisolated extension Data {
    /// Names these bytes in a cache. Not `hashValue`: how much of the data
    /// that covers is up to the system, and two pictures from one app can
    /// begin with the same bytes, so one could be shown for the other.
    var contentKey: String {
        SHA256.hash(data: self).withUnsafeBytes { digest in
            let halves = digest.bindMemory(to: UInt64.self)
            return "\(String(halves[0], radix: 36))-\(String(halves[1], radix: 36))"
        }
    }
}
