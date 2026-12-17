import Testing
@testable import Pairfoil

struct AddPhoneFlowTests {
    @Test func startsOnGetAppWithNoPhoneNearby() {
        let flow = AddPhoneFlow(pairedIds: [], nearbyCount: 0)
        #expect(flow.step(awaitingIds: [], pairedIds: []) == .getApp)
    }

    @Test func skipsGetAppWhenAPhoneIsAlreadyNearby() {
        // A phone that answers discovery has KDE Connect.
        let flow = AddPhoneFlow(pairedIds: [], nearbyCount: 1)
        #expect(flow.step(awaitingIds: [], pairedIds: []) == .choosePhone)
    }

    @Test func continueGoesToChoosePhone() {
        var flow = AddPhoneFlow(pairedIds: [], nearbyCount: 0)
        flow.hasContinued = true
        #expect(flow.step(awaitingIds: [], pairedIds: []) == .choosePhone)
    }

    @Test func waitingPhoneShowsConfirm() {
        let flow = AddPhoneFlow(pairedIds: [], nearbyCount: 1)
        #expect(flow.step(awaitingIds: ["pixel"], pairedIds: []) == .confirm(deviceId: "pixel"))
    }

    @Test func confirmKeepsThePhoneChosenFirst() {
        var flow = AddPhoneFlow(pairedIds: [], nearbyCount: 2)
        flow.entered(.confirm(deviceId: "b"))
        #expect(flow.step(awaitingIds: ["a", "b"], pairedIds: []) == .confirm(deviceId: "b"))
    }

    @Test func aPhonePairedSinceOpeningIsDone() {
        let flow = AddPhoneFlow(pairedIds: ["old"], nearbyCount: 1)
        // The one paired before doesn't count; the new one does, however it
        // paired (from this sheet, the menu bar or the phone's own request).
        #expect(flow.step(awaitingIds: [], pairedIds: ["old"]) == .choosePhone)
        #expect(flow.step(awaitingIds: [], pairedIds: ["old", "new"]) == .done(deviceId: "new"))
    }

    @Test func doneWinsOverAnotherWaitingPhone() {
        var flow = AddPhoneFlow(pairedIds: [], nearbyCount: 2)
        flow.entered(.confirm(deviceId: "b"))
        #expect(flow.step(awaitingIds: ["a"], pairedIds: ["c", "b"]) == .done(deviceId: "b"))
    }

    @Test func aPhoneThatStoppedWaitingIsNamedOnTheList() {
        var flow = AddPhoneFlow(pairedIds: [], nearbyCount: 1)
        flow.entered(.confirm(deviceId: "pixel"))
        let step = flow.step(awaitingIds: [], pairedIds: [])
        #expect(step == .choosePhone)
        #expect(flow.unansweredPhone(at: step) == "pixel")
        // Nothing to say before any phone was asked, or once it paired.
        #expect(AddPhoneFlow(pairedIds: [], nearbyCount: 1).unansweredPhone(at: .choosePhone) == nil)
        #expect(flow.unansweredPhone(at: .done(deviceId: "pixel")) == nil)
    }
}
