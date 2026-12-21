import XCTest
import FlurryCore
@testable import FlurryCLI

final class PracticeScreenTests: XCTestCase {
    private let color = Style(styled: true, trueColor: true, columns: 90)
    private func plain(_ lines: [String]) -> [String] {
        lines.map { $0.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression) }
    }

    func testKeysAreReadFromBytes() {
        XCTAssertEqual(DrillKey.parse(Array("ab".utf8)), [.character("a"), .character("b")])
        XCTAssertEqual(DrillKey.parse([0x7F]), [.backspace])
        XCTAssertEqual(DrillKey.parse([0x09]), [.skip])
        XCTAssertEqual(DrillKey.parse([0x1B]), [.done])
        XCTAssertEqual(DrillKey.parse([0x04]), [.done])
        // An arrow key is an escape sequence, not Esc; Return means nothing.
        XCTAssertEqual(DrillKey.parse([0x1B, 0x5B, 0x41]), [])
        XCTAssertEqual(DrillKey.parse([0x0D]), [])
        XCTAssertEqual(DrillKey.parse([]), [])
        XCTAssertEqual(DrillKey.parse(Array("é".utf8)), [.character("é")])
    }

    func testTheLineWrapsAfterASpaceAndLosesNothing() {
        let target = Array("their other method north thing bath ether worth")
        for width in [8, 12, 20, 40, 76] {
            let rows = PracticeScreen.rows(target, width: width)
            XCTAssertEqual(rows.flatMap { Array($0) }, Array(0..<target.count), "width \(width)")
            for row in rows.dropLast() { XCTAssertEqual(target[row.upperBound - 1], " ", "width \(width)") }
            for row in rows { XCTAssertLessThanOrEqual(row.count, width + 1, "width \(width)") }
        }
        XCTAssertEqual(PracticeScreen.rows(target, width: 76).count, 1)
    }

    func testTheScreenShowsTheLineAndKeepsItsHeight() {
        var screen = PracticeScreen(pair: "th", pairDetail: "12 errors in 240 uses this week · 38s lost", position: "pair 1 of 5",
                                    target: Array("their other"), typed: [])
        let empty = plain(screen.lines(color))
        XCTAssertTrue(empty.contains("  their other"))
        XCTAssertTrue(empty.joined(separator: "\n").contains("pair 1 of 5"))
        screen.typed = Array("thxir ")
        screen.wpm = 62
        screen.accuracy = 0.83
        screen.last = "he   66 wpm   97%"
        screen.sitting = "1 line   66 wpm   97%"
        let typed = screen.lines(color)
        XCTAssertEqual(typed.count, empty.count)
        // The wrong character is red and shows what should have been typed.
        XCTAssertTrue(typed.joined().contains("\u{1B}[31me\u{1B}[0m"))
        XCTAssertTrue(plain(typed).joined(separator: "\n").contains("62 wpm   83% accurate"))
        for line in plain(typed) { XCTAssertLessThanOrEqual(line.count, 90) }
    }

    func testANoticeIsShownInRed() {
        let screen = PracticeScreen(pair: "th", target: Array("the"), notice: "Flurry is STILL counting keys")
        XCTAssertTrue(screen.lines(color).contains { $0.contains("\u{1B}[31mFlurry is STILL counting keys") })
    }

    func testTheSummarySaysWhenNothingWasSaved() {
        XCTAssertTrue(plain(PracticeSummary.lines(color, total: PracticeStat(), byPair: [])).joined().contains("nothing was saved"))
        let stat = PracticeStat(drills: 2, chars: 100, errors: 5, seconds: 20)
        let lines = plain(PracticeSummary.lines(color, total: stat, byPair: [(pair: "th", stat: stat)])).joined(separator: "\n")
        XCTAssertTrue(lines.contains("th   2 lines   60 wpm   95%"), lines)
    }

    func testFeedbackCarriesTheDetailsAndHidesTheHomeFolder() throws {
        XCTAssertEqual(Feedback.withoutHome("/Users/someone/Applications/Flurry.app", home: "/Users/someone"), "~/Applications/Flurry.app")
        let url = try XCTUnwrap(Feedback.newIssueURL(details: ["Flurry 0.2.6 (17), release signed", "Agent: NOT running"]))
        XCTAssertTrue(url.absoluteString.hasPrefix("https://github.com/prnvyellayi/flurry/issues/new?body="))
        let body = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value)
        XCTAssertTrue(body.contains("Flurry 0.2.6 (17), release signed\nAgent: NOT running"))
        let lines = plain(Feedback.lines(color, details: ["Agent: NOT running"])).joined(separator: "\n")
        XCTAssertTrue(lines.contains("github.com/prnvyellayi/flurry/issues"))
        XCTAssertTrue(lines.contains("    Agent: NOT running"))
    }
}
