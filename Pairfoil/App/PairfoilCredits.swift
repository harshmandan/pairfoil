//
//  PairfoilCredits.swift
//  Pairfoil
//

import AppKit

/// Who made Pairfoil, shared with the app menu's About panel.
enum PairfoilCredits {
    static let author = "Subhash"
    static let authorURL = URL(string: "https://github.com/subhashhhhhh")!
    static let originalURL = URL(string: "https://github.com/subhashhhhhh/Tether")!
    static let sourceURL = URL(string: "https://github.com/harshmandan/pairfoil")!
    static let issuesURL = URL(string: "https://github.com/harshmandan/pairfoil/issues")!

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "Version \(short) (\(build))"
    }

    /// Credits for the standard About panel.
    static var aboutPanelCredits: NSAttributedString {
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let text = NSMutableAttributedString()
        let parts: [(String, URL?)] = [("Based on ", nil), ("Tether", originalURL), (" by ", nil), (author, authorURL),
                                       (". Thank you.\n", nil), ("github.com/harshmandan/pairfoil", sourceURL)]
        for (string, link) in parts {
            var attributes: [NSAttributedString.Key: Any] = [.font: small]
            attributes[.link] = link
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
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
