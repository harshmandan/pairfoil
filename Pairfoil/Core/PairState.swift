//
//  PairState.swift
//  Pairfoil
//

import Foundation

enum PairState: String, Codable, Sendable {
    case notPaired
    case requested
    case requestedByPeer
    case paired

    /// A pairing request waiting for an answer, from either side.
    nonisolated var isRequest: Bool { self == .requested || self == .requestedByPeer }
}
