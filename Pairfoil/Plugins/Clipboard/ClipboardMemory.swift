//
//  ClipboardMemory.swift
//  Pairfoil
//
//  What Pairfoil knows about this Mac's clipboard: which change it saw last,
//  when, and what must stay here. KDE Connect's ClipboardListener keeps the
//  same (its current content and update time). No pasteboard in here, so
//  tests can run it.
//

import Foundation

nonisolated struct ClipboardMemory: Equatable, Sendable {
    /// The pasteboard's change count when it was last looked at.
    private(set) var changeCount: Int
    /// When the clipboard last changed, in milliseconds since 1970, to tell
    /// whether a phone's clip on connect is newer.
    private(set) var changedAt: Int64
    /// The text on the clipboard, when it was read. Only what's there now
    /// counts as already sent or received, as for KDE: copying something
    /// again after something else is a new copy.
    private(set) var text: String?
    /// The change made while Pairfoil was paused: it's never sent by itself,
    /// not on the next connect either.
    private var withheld: Int?
    private var wasPaused = false

    /// It starts at launch: a phone's clip from before Pairfoil started
    /// mustn't replace what's on this Mac.
    init(changeCount: Int, changedAt: Int64) {
        self.changeCount = changeCount
        self.changedAt = changedAt
    }

    /// The clipboard was looked at. Returns the text to send when it's a new
    /// copy. `text` is asked for only when there's someone to send it to.
    mutating func looked(changeCount: Int, isPaused isPausedNow: Bool, now: Int64, text: () -> String?) -> String? {
        // A change since a look during the pause may have been made in it.
        let isPaused = isPausedNow || wasPaused
        wasPaused = isPausedNow
        guard changeCount != self.changeCount else { return nil }
        self.changeCount = changeCount
        // Whatever was copied, a picture or a file too: it's newer than what
        // the phone copied before.
        changedAt = now
        guard !isPaused else {
            withheld = changeCount
            self.text = nil
            return nil
        }
        let previous = self.text
        self.text = text()
        // The same text put there again (a clipboard manager does this)
        // isn't a new copy.
        guard let copied = self.text, !copied.isEmpty, copied != previous else { return nil }
        return copied
    }

    /// Pairfoil put `text` on the clipboard itself, so it isn't a new copy.
    mutating func wrote(_ text: String, changeCount: Int, at time: Int64) {
        self.changeCount = changeCount
        self.text = text
        changedAt = time
    }

    /// Whether what's on the clipboard may go to a phone that connects.
    var maySendOnConnect: Bool { withheld != changeCount }
}
