import XCTest
@testable import FlurryCore

final class SetupFlowTests: XCTestCase {
    private let signedOut = SetupFacts(consented: true, signedIn: false, permissionGranted: false)
    private let signedIn = SetupFacts(consented: true, signedIn: true, permissionGranted: false)
    private let everything = SetupFacts(consented: true, signedIn: true, permissionGranted: true)

    func testTheOrganisationIsAskedOnlyOfSomeoneSignedIn() {
        XCTAssertEqual(SetupFlow.next(after: .signIn, signedOut), .inputMonitoring)
        XCTAssertEqual(SetupFlow.next(after: .signIn, signedIn), .organisation)
        XCTAssertEqual(SetupFlow.previous(before: .inputMonitoring, signedOut), .signIn)
        XCTAssertEqual(SetupFlow.previous(before: .inputMonitoring, signedIn), .organisation)
    }

    func testTheFirstMinuteNeedsBothTheBoardAndThePermission() {
        XCTAssertEqual(SetupFlow.next(after: .extras, signedOut), .done)
        XCTAssertEqual(SetupFlow.next(after: .extras, signedIn), .done)
        XCTAssertEqual(SetupFlow.next(after: .extras, SetupFacts(consented: true, signedIn: false, permissionGranted: true)), .done)
        XCTAssertEqual(SetupFlow.next(after: .extras, everything), .firstMinute)
        XCTAssertEqual(SetupFlow.next(after: .firstMinute, everything), .done)
        XCTAssertNil(SetupFlow.next(after: .done, everything))
    }

    func testBackStopsAtTheEnds() {
        XCTAssertNil(SetupFlow.previous(before: .welcome, everything))
        XCTAssertNil(SetupFlow.previous(before: .done, everything), "what was sent cannot be unsent")
        XCTAssertEqual(SetupFlow.previous(before: .done, signedOut), nil)
        XCTAssertEqual(SetupFlow.previous(before: .firstMinute, everything), .extras)
    }

    func testTheDotsAreTheScreensThatApply() {
        XCTAssertEqual(SetupFlow.visibleSteps(signedOut), [.welcome, .signIn, .inputMonitoring, .notifications, .extras, .done])
        XCTAssertEqual(SetupFlow.visibleSteps(everything).count, SetupStep.allCases.count)
    }

    func testOnlyTheScreensInTheMiddleAreSaved() {
        XCTAssertNil(SetupFlow.savedValue(for: .welcome))
        XCTAssertNil(SetupFlow.savedValue(for: .done))
        XCTAssertEqual(SetupFlow.savedValue(for: .inputMonitoring), SetupStep.inputMonitoring.rawValue)
    }

    func testTheWindowOpensWhereSetupWasLeft() {
        XCTAssertEqual(SetupFlow.start(saved: nil, SetupFacts()), .welcome)
        XCTAssertEqual(SetupFlow.start(saved: 3, SetupFacts()), .welcome, "nothing is skipped past the rules")
        XCTAssertEqual(SetupFlow.start(saved: SetupStep.inputMonitoring.rawValue, signedOut), .inputMonitoring)
        XCTAssertEqual(SetupFlow.start(saved: SetupStep.notifications.rawValue, signedOut), .notifications)
        // Agreed earlier (the terminal's setup) with nothing saved: the permission is what is missing.
        XCTAssertEqual(SetupFlow.start(saved: nil, signedOut), .inputMonitoring)
        // A saved screen that no longer applies moves on to the next that does.
        XCTAssertEqual(SetupFlow.start(saved: SetupStep.organisation.rawValue, signedOut), .inputMonitoring)
        XCTAssertEqual(SetupFlow.start(saved: SetupStep.firstMinute.rawValue, signedIn), .done)
        // Garbage in the store, and a finished setup, do not reopen the first or last screen.
        XCTAssertEqual(SetupFlow.start(saved: 99, signedOut), .inputMonitoring)
        XCTAssertEqual(SetupFlow.start(saved: SetupStep.done.rawValue, everything), .inputMonitoring)
    }

    func testClosingTheWindowEndsSetupOnlyAfterThePermissionScreen() {
        XCTAssertFalse(SetupFlow.closingEndsSetup(at: .welcome))
        XCTAssertFalse(SetupFlow.closingEndsSetup(at: .signIn))
        XCTAssertFalse(SetupFlow.closingEndsSetup(at: .inputMonitoring))
        XCTAssertTrue(SetupFlow.closingEndsSetup(at: .notifications))
        XCTAssertTrue(SetupFlow.closingEndsSetup(at: .done))
    }

    func testTheBoardLinkNamesThePersonAndRefusesAnAddressThatIsNotOne() {
        XCTAssertEqual(SetupFlow.boardURL(server: "https://example.com", handle: "demo_you")?.absoluteString,
                       "https://example.com/board?period=day&you=demo_you")
        XCTAssertEqual(SetupFlow.boardURL(server: "", handle: nil)?.absoluteString, Boards.siteAddress + "/board?period=day")
        XCTAssertEqual(SetupFlow.boardURL(server: "https://example.com", handle: "bad handle!")?.absoluteString,
                       "https://example.com/board?period=day")
        XCTAssertNil(SetupFlow.boardURL(server: "ftp://example.com", handle: "demo_you"))
    }

    // MARK: Organisations

    private func listing(_ json: String) -> OrgListing? { OrgListing.parse(json) }

    func testTheOrganisationListIsCleanedAndOrdered() throws {
        var entries = (1...9).map { #"{"code":"o\#($0)","name":"Org \#($0)","members":\#($0)}"# }
        entries.append(#"{"code":"BAD CODE","name":"Nope","members":50}"#)
        entries.append("{\"code\":\"ctl1\",\"name\":\"Evil\\u001b[31m name\",\"members\":2}")
        entries.append(#"{"code":"empty","name":"   ","members":9}"#)
        let output = "flurry-sync: noise\n{\"orgs\":[\(entries.joined(separator: ","))],\"yours\":[]}\n"
        let parsed = try XCTUnwrap(listing(output))
        XCTAssertEqual(parsed.orgs.count, 10, "a bad code and an empty name are dropped")
        XCTAssertFalse(parsed.orgs.contains { $0.name.unicodeScalars.contains { $0.value < 0x20 } })
        let choices = parsed.choices
        XCTAssertEqual(choices.count, OrgListing.choiceLimit)
        XCTAssertEqual(choices.map(\.members), choices.map(\.members).sorted(by: >), "biggest first")
        XCTAssertEqual(choices.first?.code, "o9")
        XCTAssertTrue(parsed.hasMore)
        XCTAssertNil(parsed.membershipSentence)
    }

    func testAnOrganisationThePersonIsInIsShownNotOffered() throws {
        let json = #"{"orgs":[{"code":"aa1","name":"Night owls","members":41},{"code":"bb2","name":"Ops","members":3}],"yours":[{"code":"aa1","name":"Night owls","role":"admin","pending":2}]}"#
        let parsed = try XCTUnwrap(listing(json))
        XCTAssertEqual(parsed.choices.map(\.code), ["bb2"], "their own is not offered")
        XCTAssertEqual(parsed.membershipSentence, "You are in Night owls · 41 people · you are an admin · 2 waiting to join")
        XCTAssertNil(parsed.pendingSentence)
    }

    func testAPendingRequestSaysAnAdminHasToLetThemIn() throws {
        let json = #"{"orgs":[{"code":"aa1","name":"Night owls","members":41}],"yours":[{"code":"aa1","name":"Night owls","role":"pending","pending":0}]}"#
        let parsed = try XCTUnwrap(listing(json))
        XCTAssertEqual(parsed.pendingSentence, "Asked to join Night owls. An admin has to let you in.")
        XCTAssertEqual(parsed.membershipSentence, parsed.pendingSentence)
    }

    func testSeveralOrganisationsEachGetALineAndFiveIsFull() throws {
        let orgs = (1...6).map { #"{"code":"o\#($0)","name":"Org \#($0)","members":\#($0)}"# }.joined(separator: ",")
        let own = { (count: Int) in (1...count).map { #"{"code":"o\#($0)","name":"Org \#($0)","role":"\#($0 == 2 ? "pending" : "member")","pending":0}"# }.joined(separator: ",") }
        let two = try XCTUnwrap(listing("{\"orgs\":[\(orgs)],\"yours\":[\(own(2))]}"))
        XCTAssertEqual(two.membershipSentences.map(\.text), ["You are in Org 1 · 1 person", "Asked to join Org 2. An admin has to let you in."])
        XCTAssertEqual(two.membershipSentences.map(\.good), [true, false])
        XCTAssertEqual(two.choices.map(\.code), ["o6", "o5", "o4", "o3"], "none of their own is offered")
        XCTAssertFalse(two.isFull)
        XCTAssertTrue(try XCTUnwrap(listing("{\"orgs\":[\(orgs)],\"yours\":[\(own(5))]}")).isFull)
    }

    func testNoAnswerIsNoListing() {
        XCTAssertNil(listing(""))
        XCTAssertNil(listing("flurry-sync: not signed in"))
        XCTAssertNil(listing("{not json"))
    }

    func testOrganisationNames() {
        XCTAssertEqual(OrgListing.cleanName("  Night   owls "), "Night owls")
        XCTAssertTrue(OrgListing.isPlausibleName("Night owls"))
        XCTAssertFalse(OrgListing.isPlausibleName("N"))
        XCTAssertFalse(OrgListing.isPlausibleName("Night-owls"))
        XCTAssertFalse(OrgListing.isPlausibleName(String(repeating: "a", count: 33)))
    }

    // MARK: Today's board

    private func line(code: String, name: String, org: Bool, rows: [(Int, String, Double)], youRank: Int?, ranked: Bool, reason: String? = nil) throws -> String {
        let you = BoardsCache.You(handle: "demo_you", value: ranked ? 66.2 : nil, activeMinutes: 1, hidden: false, ranked: ranked, rank: youRank, reason: reason)
        let view = BoardsCache.View(
            week: "today", mode: "all", metric: "speed",
            rows: rows.map { BoardsCache.Row(rank: $0.0, handle: $0.1, value: $0.2, activeMinutes: 3) }, you: you
        )
        let encoded = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        return #"{"code":"\#(code)","name":"\#(name)","org":\#(org),"view":\#(encoded)}"#
    }

    func testTheStandingReadsTheGlobalAndTheOrganisationBoard() throws {
        let rows = [(1, "quiet_keys", 78.4), (2, "mara-types", 71.9), (3, "demo_you", 66.2), (4, "a_b", 50.0), (5, "c_d", 49.0), (6, "e_f", 40.0)]
        let output = try [
            "pushed 14 days",
            line(code: "global", name: "Global", org: false, rows: rows, youRank: 3, ranked: true),
            line(code: "k7m2", name: "Friday typists", org: true, rows: Array(rows.prefix(4)), youRank: 1, ranked: true),
        ].joined(separator: "\n")
        let standing = try XCTUnwrap(SetupStanding.parse(todayOutput: output, handle: "demo_you"))
        XCTAssertEqual(standing.rank, 3)
        XCTAssertEqual(standing.ranked, 6)
        XCTAssertEqual(standing.top.count, 5, "the top five rows")
        XCTAssertEqual(standing.headline, "You start at #3 of 6 on today's global board, and #1 of 4 at Friday typists, at 66 wpm.")
        XCTAssertEqual(standing.detail, "It moves with your real typing from here.")
    }

    func testAnUnrankedPersonIsToldWhy() throws {
        let output = try line(code: "global", name: "Global", org: false, rows: [(1, "quiet_keys", 78.4)], youRank: nil, ranked: false, reason: "0 of the 1 active minute needed")
        let standing = try XCTUnwrap(SetupStanding.parse(todayOutput: output, handle: "demo_you"))
        XCTAssertNil(standing.rank)
        XCTAssertEqual(standing.headline, "You are not ranked yet today.")
        XCTAssertTrue(standing.detail.contains("0 of the 1 active minute needed"))
    }

    func testTextFromTheServerIsCleanedAndHandlesAreChecked() throws {
        let output = try line(code: "global", name: "Glo\\u001bbal", org: false, rows: [(1, "bad handle!", 70), (2, "fine_one", 60)], youRank: nil, ranked: false, reason: "line\u{07}break")
        let standing = try XCTUnwrap(SetupStanding.parse(todayOutput: output, handle: "demo_you"))
        XCTAssertEqual(standing.top.map(\.handle), ["fine_one"])
        XCTAssertFalse((standing.reason ?? "").unicodeScalars.contains { $0.value < 0x20 })
    }

    func testNoGlobalLineIsNoStanding() throws {
        XCTAssertNil(SetupStanding.parse(todayOutput: "", handle: "demo_you"))
        let output = try line(code: "k7m2", name: "Friday typists", org: true, rows: [], youRank: nil, ranked: false)
        XCTAssertNil(SetupStanding.parse(todayOutput: output, handle: "demo_you"))
    }

    // MARK: Flurry's own window

    func testOnlyTheFirstMinuteCountsInFlurrysOwnWindow() {
        let now = Date()
        var settings = UserSettings()
        let own = "app.flurry.Flurry"
        XCTAssertEqual(settings.rules.resolve(bundleID: own), .excluded)
        XCTAssertFalse(settings.countsOwnWindow(frontmost: own, at: now), "no hold: the dashboard's practice stays uncounted")

        settings.practiceHold = PracticeHold(until: now.addingTimeInterval(10), bundleID: ModeRules.ownBundleID, countAs: "prose")
        XCTAssertTrue(settings.countsOwnWindow(frontmost: own, at: now))
        XCTAssertFalse(settings.countsOwnWindow(frontmost: "com.apple.Safari", at: now), "only Flurry's own window")
        XCTAssertFalse(settings.countsOwnWindow(frontmost: own, at: now.addingTimeInterval(11)), "it runs out by itself")

        // A drill's hold (no mode) never makes the window count.
        settings.practiceHold = PracticeHold(until: now.addingTimeInterval(10), bundleID: ModeRules.ownBundleID)
        XCTAssertFalse(settings.countsOwnWindow(frontmost: own, at: now))
        // Nor does a warm-up hold that names another app.
        settings.practiceHold = PracticeHold(until: now.addingTimeInterval(10), bundleID: "com.apple.Terminal", countAs: "prose")
        XCTAssertFalse(settings.countsOwnWindow(frontmost: own, at: now))
        // A hold with no app at all applies everywhere, and so must not reach Flurry's window.
        settings.practiceHold = PracticeHold(until: now.addingTimeInterval(10), bundleID: nil, countAs: "prose")
        XCTAssertFalse(settings.countsOwnWindow(frontmost: own, at: now))
    }
}
