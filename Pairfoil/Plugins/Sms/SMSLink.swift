//
//  SMSLink.swift
//  Pairfoil
//
//  An `sms:` link, as web pages and other apps write them.
//

import Foundation

/// Who an `sms:` link is to and what it suggests saying. Opening one shows
/// the conversation with the text ready to send; nothing is sent by itself.
nonisolated struct SMSLink: Equatable, Sendable {
    /// Empty when the link names nobody, as `sms:?body=hi` does.
    var recipients: [String]
    var body: String?

    init(recipients: [String], body: String?) {
        self.recipients = recipients
        self.body = body
    }

    /// Reads the forms in use: RFC 5724's `sms:+123,+456?body=hi`, the
    /// `sms:+123&body=hi` iOS writes, and `sms://+123`. Nil for another scheme
    /// or a link with neither a number nor text.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "sms" else { return nil }
        self.init(string: url.absoluteString)
    }

    init?(string: String) {
        guard let colon = string.firstIndex(of: ":"), string[..<colon].lowercased() == "sms" else { return nil }
        var rest = Substring(string[string.index(after: colon)...])
        while rest.hasPrefix("/") { rest = rest.dropFirst() }

        // The numbers end at the query, which iOS starts with "&" instead of "?".
        let numbersEnd = rest.firstIndex { $0 == "?" || $0 == "&" } ?? rest.endIndex
        let numbers = rest[..<numbersEnd]
        let query = numbersEnd < rest.endIndex ? rest[rest.index(after: numbersEnd)...] : ""

        recipients = numbers
            // RFC 5724 separates numbers with commas; some senders use semicolons.
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .compactMap { Self.decode($0)?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        body = query.split(separator: "&")
            .compactMap { field -> String? in
                let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, parts[0].lowercased() == "body" else { return nil }
                return Self.decode(parts[1])
            }
            .first
            .flatMap { $0.isEmpty ? nil : $0 }
        guard !recipients.isEmpty || body != nil else { return nil }
    }

    /// Percent-decoded. A "+" stays a "+": it starts international numbers,
    /// and RFC 5724 has spaces written as %20.
    private static func decode(_ text: Substring) -> String? {
        String(text).removingPercentEncoding
    }
}
