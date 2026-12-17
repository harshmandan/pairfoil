//
//  ClipboardMemoryTests.swift
//  PairfoilTests
//
//  What counts as a new copy, when it was made, and what stays on the Mac.
//

import Testing
@testable import Pairfoil

@MainActor
final class ClipboardMemoryTests {
    private var memory = ClipboardMemory(changeCount: 1, changedAt: 100)

    /// A look at the clipboard holding `text`, with a device to send to.
    private func look(_ count: Int, _ text: String?, paused: Bool = false, at now: Int64 = 200) -> String? {
        memory.looked(changeCount: count, isPaused: paused, now: now) { text }
    }

    @Test func sendsANewCopyOnce() {
        #expect(look(1, "a") == nil)
        #expect(look(2, "a") == "a")
        #expect(look(2, "a") == nil)
        // A clipboard manager putting the same text back.
        #expect(look(3, "a") == nil)
    }

    @Test func sendsTheSameTextAgainAfterAnother() {
        #expect(look(2, "a") == "a")
        #expect(look(3, "b") == "b")
        #expect(look(4, "a") == "a")
    }

    @Test func neverSendsBackWhatThePhoneSentButDoesLater() {
        memory.wrote("from phone", changeCount: 2, at: 150)
        #expect(look(2, "from phone") == nil)
        #expect(look(3, "from phone") == nil)
        #expect(look(4, "mine") == "mine")
        #expect(look(5, "from phone") == "from phone")
    }

    /// A copy made with no phone here gets its own time, so the phone can
    /// tell it's newer. The text isn't read then.
    @Test func notesWhenACopyWasMadeWithNobodyToSendItTo() {
        #expect(look(2, nil, at: 5_000) == nil)
        #expect(memory.changedAt == 5_000)
        #expect(memory.maySendOnConnect)
    }

    @Test func aPausedCopyIsNeverSentLater() {
        #expect(look(2, "secret", paused: true, at: 300) == nil)
        #expect(!memory.maySendOnConnect)
        // It still protects the Mac from an older clip of the phone's.
        #expect(memory.changedAt == 300)
        #expect(look(2, "secret") == nil)
        #expect(!memory.maySendOnConnect)
        #expect(look(3, "next") == "next")
        #expect(memory.maySendOnConnect)
    }

    /// Copied just before the pause ended, seen just after.
    @Test func aCopySeenRightAfterAPauseCountsAsPaused() {
        #expect(look(1, nil, paused: true) == nil)
        #expect(look(2, "secret") == nil)
        #expect(!memory.maySendOnConnect)
    }
}
