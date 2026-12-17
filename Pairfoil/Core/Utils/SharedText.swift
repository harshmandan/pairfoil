//
//  SharedText.swift
//  Pairfoil
//

import Foundation

nonisolated enum SharedText {
    /// A web link on its own opens in the phone's browser; anything else
    /// arrives as text the phone copies. KDE Connect sends the two as
    /// different packets for the same reason.
    static func link(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }
}
