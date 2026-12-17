//
//  String+Blank.swift
//  Pairfoil
//

import Foundation

extension String {
    /// Empty, or nothing but spaces and line breaks: what a Send or Save
    /// button is turned off for. The views each spelled the check out their
    /// own way, some missing line breaks.
    var isBlank: Bool {
        allSatisfy(\.isWhitespace)
    }
}
