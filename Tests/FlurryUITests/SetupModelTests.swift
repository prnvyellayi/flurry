import XCTest
import FlurryCore
import FlurryStore
@testable import FlurryUI

/// The setup window's model, driven without a window, an agent or `flurry-sync`.
final class SetupModelTests: XCTestCase {
    private var folder: URL!
    private var databaseURL: URL!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var holds: [Bool] = []
    private var saved: [Int?] = []
    private var agreed = 0

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("flurry-setup-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        databaseURL = folder.appendingPathComponent("flurry.sqlite")
        holds = []
        saved = []
        agreed = 0
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func signIn() throws {
        try BoardsFiles(databaseURL: databaseURL).save(BoardsCredentials(server: "https://example.com", handle: "demo_you", installID: "id", secret: "secret"))
    }

    private func model(saved step: SetupStep?, consented: Bool = true, permission: Bool = true) -> SetupModel {
        var actions = SetupActions()
        actions.holdFirstMinute = { [unowned self] in holds.append($0) }
        actions.saveStep = { [unowned self] in saved.append($0) }
        actions.agree = { [unowned self] in agreed += 1 }
        return SetupModel(
            databaseURL: databaseURL, consented: consented, permissionGranted: permission, savedStep: step?.rawValue,
            editors: ["Cursor"], extensionBundled: true, actions: actions, now: { [unowned self] in clock }
        )
    }

    /// Types one character into the box, `after` seconds after the last one.
    private func type(_ character: Character, in model: SetupModel, after seconds: Double = 0.2) {
        clock.addTimeInterval(seconds)
        model.warmUpTyped(model.state.warmUp.typed + String(character))
    }

    private func typeTarget(_ model: SetupModel, characters: Int, after seconds: Double = 0.2) {
        for _ in 0..<characters {
            guard let next = model.state.warmUp.target.dropFirst(model.state.warmUp.typed.count).first else { return }
            type(next, in: model, after: seconds)
        }
    }

    // MARK: Claude Duet

    private func duetModel(open: Bool, answers: @escaping (Bool) -> Void) -> SetupModel {
        var actions = SetupActions()
        actions.duetOfferOpen = { open }
        actions.answerDuet = answers
        let model = SetupModel(databaseURL: databaseURL, consented: true, permissionGranted: true, savedStep: SetupStep.extras.rawValue,
                               editors: [], extensionBundled: false, actions: actions, now: { [unowned self] in clock })
        return model
    }

    func testSetupAsksAboutDuetOnlyWhenItIsOnTheMac() {
        var answers: [Bool] = []
        // Duet is there: the switch is shown, on, and Continue records yes once.
        let there = duetModel(open: true) { answers.append($0) }
        XCTAssertTrue(there.state.offersDuet)
        XCTAssertTrue(there.state.countDuet)
        there.applyExtras()
        XCTAssertEqual(answers, [true])
        there.applyExtras()
        XCTAssertEqual(answers, [true], "going on does not answer again")
        // Switched off on the screen: the answer is no, and it is still an answer.
        answers = []
        let refused = duetModel(open: true) { answers.append($0) }
        refused.state.countDuet = false
        refused.applyExtras()
        XCTAssertEqual(answers, [false])
        // No Duet, or already asked: no switch, and nothing is answered for the person.
        answers = []
        let absent = duetModel(open: false) { answers.append($0) }
        XCTAssertFalse(absent.state.offersDuet)
        absent.applyExtras()
        XCTAssertEqual(answers, [])
    }

    func testSetupShowsTheWordCountSwitchOnAndRecordsTheAnswer() {
        func wordModel(open: Bool, answers: @escaping (Bool) -> Void) -> SetupModel {
            var actions = SetupActions()
            actions.wordOfferOpen = { open }
            actions.answerWords = answers
            return SetupModel(databaseURL: databaseURL, consented: true, permissionGranted: true, savedStep: SetupStep.extras.rawValue,
                              editors: [], extensionBundled: false, actions: actions, now: { [unowned self] in clock })
        }
        var answers: [Bool] = []
        // Never asked: the switch is shown, already on, and nothing is recorded until Continue.
        let new = wordModel(open: true) { answers.append($0) }
        XCTAssertTrue(new.state.offersWords)
        XCTAssertTrue(new.state.countWords)
        XCTAssertEqual(answers, [])
        new.applyExtras()
        XCTAssertEqual(answers, [true])
        new.applyExtras()
        XCTAssertEqual(answers, [true], "going on does not answer again")
        // Switched off on the screen: the answer is no.
        answers = []
        let refused = wordModel(open: true) { answers.append($0) }
        refused.state.countWords = false
        refused.applyExtras()
        XCTAssertEqual(answers, [false])
        // Already on, or already asked: no switch, and nothing is answered for the person.
        answers = []
        let asked = wordModel(open: false) { answers.append($0) }
        XCTAssertFalse(asked.state.offersWords)
        asked.applyExtras()
        XCTAssertEqual(answers, [])
    }

    // MARK: Screens

    func testAgreeingRecordsConsentAndMovesOn() {
        let model = model(saved: nil, consented: false, permission: false)
        XCTAssertEqual(model.state.step, .welcome)
        model.agree()
        XCTAssertEqual(agreed, 1)
        XCTAssertTrue(model.state.consented)
        XCTAssertEqual(model.state.step, .signIn)
        XCTAssertEqual(saved.last, SetupStep.signIn.rawValue, "a relaunch resumes here")
    }

    func testTheScreenReachedIsSavedAndTheMiddleOfSetupSurvivesAClosedWindow() throws {
        let model = model(saved: .inputMonitoring, permission: false)
        XCTAssertEqual(model.state.step, .inputMonitoring)
        XCTAssertEqual(saved.last, SetupStep.inputMonitoring.rawValue)
        saved = []
        model.windowClosed()
        XCTAssertTrue(saved.isEmpty, "closed before the permission was passed: the next launch carries on")
    }

    func testClosingAfterThePermissionScreenForgetsTheStep() throws {
        try signIn()
        let model = model(saved: .notifications)
        XCTAssertEqual(model.state.step, .notifications)
        model.windowClosed()
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved.last, .some(nil))
    }

    func testReachingTheEndForgetsTheStep() throws {
        try signIn()
        let model = model(saved: .extras, permission: false)
        model.advance()
        XCTAssertEqual(model.state.step, .done)
        XCTAssertEqual(saved.last, .some(nil))
    }

    func testTheMinuteIsOfferedOnlyToSomeoneSignedInWithThePermission() throws {
        let unsigned = model(saved: .extras)
        unsigned.advance()
        XCTAssertEqual(unsigned.state.step, .done)
        XCTAssertTrue(unsigned.state.doneNotes.contains { $0.contains("not signed in") })
        try signIn()
        let signed = model(saved: .extras)
        signed.advance()
        XCTAssertEqual(signed.state.step, .firstMinute)
    }

    func testDoneSaysWhatDidNotHappen() throws {
        try signIn()
        let model = model(saved: .extras, permission: false)
        model.advance()
        XCTAssertEqual(model.state.doneNotes.count, 1)
        XCTAssertTrue(model.state.doneNotes[0].contains("Input Monitoring is off"))
    }

    // MARK: The first minute

    func testTheFirstMinuteAsksForProseWhileOpenAndWithdrawsItOnLeaving() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        XCTAssertEqual(model.state.step, .firstMinute)
        XCTAssertEqual(holds, [true])
        model.windowKeyChanged(false)
        XCTAssertEqual(holds, [true, false], "another window in front: nothing typed there may count")
        model.windowKeyChanged(true)
        XCTAssertEqual(holds, [true, false, true])
        model.skipFirstMinute()
        XCTAssertEqual(holds.last, false)
        XCTAssertEqual(model.state.step, .done)
        XCTAssertEqual(model.state.warmUp.typed, "")
        XCTAssertEqual(model.state.warmUp.target, "", "the line goes with the screen")
        if case .skipped = model.state.outcome {} else { XCTFail("skipping says so") }
    }

    func testTheRequestIsRenewedWhileTheWindowIsInFront() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        holds = []
        clock.addTimeInterval(2)
        model.tick()
        XCTAssertTrue(holds.isEmpty)
        clock.addTimeInterval(1.5)
        model.tick()
        XCTAssertEqual(holds, [true])
        model.windowKeyChanged(false)
        holds = []
        clock.addTimeInterval(10)
        model.tick()
        XCTAssertTrue(holds.isEmpty, "not renewed while the window is not key")
    }

    func testOnlyTypingIsMeasured() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        typeTarget(model, characters: 5, after: 0.5)
        XCTAssertEqual(model.state.warmUp.keystrokes, 5)
        // The first key starts the clock; each of the next four adds its gap.
        XCTAssertEqual(model.state.warmUp.seconds, 2.0, accuracy: 0.001)
        // A pause of ten seconds is left out.
        typeTarget(model, characters: 1, after: 10)
        XCTAssertEqual(model.state.warmUp.seconds, 2.0, accuracy: 0.001)
        typeTarget(model, characters: 1, after: 1)
        XCTAssertEqual(model.state.warmUp.seconds, 3.0, accuracy: 0.001)
        XCTAssertEqual(model.state.warmUp.errors, 0)
    }

    func testAWrongKeyIsAnErrorAndABackspaceIsNot() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        let wrong: Character = model.state.warmUp.target.first == "z" ? "y" : "z"
        type(wrong, in: model)
        XCTAssertEqual(model.state.warmUp.errors, 1)
        model.warmUpTyped("")
        XCTAssertEqual(model.state.warmUp.keystrokes, 1)
        XCTAssertEqual(model.state.warmUp.errors, 1)
        XCTAssertEqual(model.state.warmUp.accuracy ?? 0, 0, accuracy: 0.001)
    }

    func testAPasteIsNotTyping() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        typeTarget(model, characters: 2)
        let before = model.state.warmUp
        model.warmUpTyped(before.typed + "pasted words")
        XCTAssertEqual(model.state.warmUp.typed, before.typed, "put back as it was")
        XCTAssertEqual(model.state.warmUp.keystrokes, before.keystrokes)
        // An edit in the middle is put back too.
        model.warmUpTyped("X" + String(before.typed.dropFirst()))
        XCTAssertEqual(model.state.warmUp.typed, before.typed)
    }

    func testAFinishedLineGivesWayToANewOneAndNothingOfItIsKept() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        let first = model.state.warmUp.target
        typeTarget(model, characters: first.count)
        XCTAssertEqual(model.state.warmUp.typed, "")
        XCTAssertFalse(model.state.warmUp.target.isEmpty)
        XCTAssertEqual(model.state.warmUp.keystrokes, first.count)
    }

    func testAMinuteOfTypingEndsTheScreenAndStartsTheSend() throws {
        try signIn()
        let model = model(saved: .firstMinute)
        // One second per key, the first only starting the clock: the 65th key brings the seconds to 64.
        var keys = 0
        while model.state.step == .firstMinute, keys < 200 {
            typeTarget(model, characters: 1, after: 1)
            keys += 1
        }
        XCTAssertEqual(model.state.step, .done)
        XCTAssertEqual(keys, 65, "the first key starts the clock")
        if case .working = model.state.outcome {} else { XCTFail("the minute is being sent") }
        XCTAssertEqual(holds.last, false)
    }

    // MARK: How the send ends

    func testASendThatFailedSaysWhatDidNotHappen() {
        let failed = (status: Int32(1), output: "flurry-sync: could not reach the board\n")
        let fine = (status: Int32(0), output: "")
        guard case .failed(let what, let why, _) = SetupModel.outcome(pushed: failed, ranks: fine, today: fine, handle: "demo_you") else {
            return XCTFail("a failed push is a failure")
        }
        XCTAssertTrue(what.contains("NOT sent"))
        XCTAssertEqual(why, "could not reach the board")
        guard case .failed(let second, _, _) = SetupModel.outcome(pushed: fine, ranks: fine, today: failed, handle: "demo_you") else {
            return XCTFail("a board that cannot be read is a failure")
        }
        XCTAssertTrue(second.contains("could NOT be read"))
        guard case .failed(let third, _, _) = SetupModel.outcome(pushed: fine, ranks: fine, today: fine, handle: "demo_you") else {
            return XCTFail("an answer with no board in it is a failure")
        }
        XCTAssertTrue(third.contains("could not be understood"))
    }

    func testTextFromTheServerIsCleanedBeforeItIsShown() {
        XCTAssertEqual(SetupModel.firstLine("flurry-sync: bad\u{1B}[31m name\n", fallback: "x"), "bad[31m name")
        XCTAssertEqual(SetupModel.firstLine("{\"json\":1}\n", fallback: "fallback"), "fallback")
    }

    // MARK: The permission screen and the organisation

    func testARelaunchThatCannotStartIsSaidOnTheScreen() {
        var actions = SetupActions()
        actions.relaunch = { "Flurry could NOT restart itself: no shell." }
        actions.saveStep = { [unowned self] in saved.append($0) }
        let model = SetupModel(databaseURL: databaseURL, consented: true, permissionGranted: false, savedStep: SetupStep.inputMonitoring.rawValue,
                               editors: [], extensionBundled: false, actions: actions)
        model.turnedItOn()
        XCTAssertFalse(model.state.relaunching, "the button is usable again")
        XCTAssertEqual(model.state.relaunchProblem, "Flurry could NOT restart itself: no shell.")
        XCTAssertEqual(saved.last, SetupStep.inputMonitoring.rawValue, "and a relaunch by hand still resumes here")
    }

    private func wait(for condition: () -> Bool) {
        let end = Date().addingTimeInterval(3)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testJoiningAnOrganisationAnAdminHasNotLetYouIntoSaysSo() throws {
        try signIn()
        var calls: [[String]] = []
        let lock = NSLock()
        var actions = SetupActions()
        actions.runSync = { arguments in
            lock.lock(); calls.append(arguments); lock.unlock()
            switch arguments.first {
            case "join": return (0, "Joined.\n")
            default:
                return (0, #"{"orgs":[{"code":"aa1","name":"Night owls","members":41}],"yours":[{"code":"aa1","name":"Night owls","role":"pending","pending":0}]}"#)
            }
        }
        let model = SetupModel(databaseURL: databaseURL, consented: true, permissionGranted: true, savedStep: SetupStep.organisation.rawValue,
                               editors: [], extensionBundled: false, actions: actions)
        wait { if case .loaded = model.state.organisations { return true }; return false }
        model.join(OrgListing.Org(code: "aa1", name: "Night owls", members: 41))
        XCTAssertNotNil(model.state.organisationBusy)
        wait { model.state.organisationBusy == nil }
        XCTAssertEqual(model.state.organisationNotice, "Asked to join Night owls. An admin has to let you in.")
        XCTAssertNil(model.state.organisationFailure)
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(calls.map { $0.first }, ["orgs", "join", "orgs"], "the list is read again after the answer")
    }

    func testAFailedJoinIsShownWithTheServersWords() throws {
        try signIn()
        var actions = SetupActions()
        actions.runSync = { arguments in
            arguments.first == "join" ? (1, "flurry-sync: that organisation is full\n") : (0, #"{"orgs":[],"yours":[]}"#)
        }
        let model = SetupModel(databaseURL: databaseURL, consented: true, permissionGranted: true, savedStep: SetupStep.organisation.rawValue,
                               editors: [], extensionBundled: false, actions: actions)
        model.join(OrgListing.Org(code: "aa1", name: "Night owls", members: 41))
        wait { model.state.organisationBusy == nil && model.state.organisationFailure != nil }
        XCTAssertEqual(model.state.organisationFailure, "that organisation is full")
        XCTAssertNil(model.state.organisationNotice)
    }
}
