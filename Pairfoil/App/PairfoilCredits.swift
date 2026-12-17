//
//  PairfoilCredits.swift
//  Pairfoil
//

import AppKit

/// Who made Pairfoil, shared with the app menu's About panel.
enum PairfoilCredits {
    static let sourceURL = URL(string: "https://github.com/harshmandan/pairfoil")!
    static let issuesURL = URL(string: "https://github.com/harshmandan/pairfoil/issues")!

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return String(localized: "Version \(short) (\(build))")
    }

    /// Credits for the standard About panel.
    static var aboutPanelCredits: NSAttributedString {
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "github.com/harshmandan/pairfoil",
                                       attributes: [.font: small, .link: sourceURL]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    static func showAboutPanel() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: aboutPanelCredits])
    }
}
