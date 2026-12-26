import XCTest
@testable import FlurryCore

final class DictationTests: XCTestCase {
    private let helper = "com.electron.wispr-flow.helper"
    private let paster = "com.electron.wispr-flow.accessibility-mac-app"

    /// The timings a probe logged on 26 Dec 2026 while Wispr Flow dictated into Cursor, Notes and Terminal.
    func testWhatWisprFlowDoesIsOneDictationEach() {
        var detector = DictationDetector()
        var found: [Double] = []
        for (on, off, paste) in [(235.27, 241.37, 241.76), (265.48, 269.27, 269.55), (280.67, 284.77, 285.06)] {
            detector.microphoneOn(app: helper, at: on)
            detector.microphoneOff(app: helper, at: off)
            if let dictation = detector.textInserted(by: paster, at: paste) { found.append(dictation.seconds) }
        }
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found[0], 6.1, accuracy: 0.001)
        XCTAssertEqual(found[1], 3.79, accuracy: 0.001)
    }

    func testAPasteWithoutARecordingIsNotDictation() {
        var detector = DictationDetector()
        // A text expander, a password manager: they put text in and never record.
        XCTAssertNil(detector.textInserted(by: "com.raycast.macos", at: 10))
        // A call in another app does not make the expander's paste a dictation.
        detector.microphoneOn(app: "us.zoom.xos", at: 5)
        XCTAssertNil(detector.textInserted(by: "com.raycast.macos", at: 12))
        detector.microphoneOff(app: "us.zoom.xos", at: 900)
        XCTAssertNil(detector.textInserted(by: "com.raycast.macos", at: 901))
    }

    func testOneRecordingIsCountedOnceAndOnlySoonAfter() {
        var detector = DictationDetector()
        detector.microphoneOn(app: helper, at: 0)
        detector.microphoneOff(app: helper, at: 4)
        XCTAssertEqual(detector.textInserted(by: paster, at: 4.3), DictationDetector.Dictation(seconds: 4))
        // Characters sent one by one, or a second paste, are the same dictation.
        XCTAssertNil(detector.textInserted(by: paster, at: 4.4))
        XCTAssertNil(detector.textInserted(by: paster, at: 5.9))
        // Later, with no recording seen: this app is known to dictate by now, so its paste is one
        // more dictation, with no speaking time. A recording of a second can be missed; the paste is not.
        XCTAssertEqual(detector.textInserted(by: paster, at: 30), DictationDetector.Dictation(seconds: 0))
        // An app never seen to record stays uncounted, however often it pastes.
        XCTAssertNil(detector.textInserted(by: "com.raycast.macos", at: 31))
        XCTAssertNil(detector.textInserted(by: "com.raycast.macos", at: 40))
    }

    func testAnAppThatKeepsTheMicrophoneOpenIsCountedWithoutSpeakingTime() {
        var detector = DictationDetector()
        detector.microphoneOn(app: "app.always.listening", at: 0)
        XCTAssertEqual(detector.textInserted(by: "app.always.listening.typer", at: 5000)?.seconds, 0)
        // The next one, a minute on, is timed from the last.
        XCTAssertEqual(detector.textInserted(by: "app.always.listening.typer", at: 5060)?.seconds, 60)
    }

    func testTwoHelpersRecordingAreOneRecording() {
        var detector = DictationDetector()
        detector.microphoneOn(app: helper, at: 0)
        detector.microphoneOn(app: "com.electron.wispr-flow.helper.renderer", at: 0.1)
        detector.microphoneOff(app: helper, at: 3)
        detector.microphoneOff(app: "com.electron.wispr-flow.helper.renderer", at: 5)
        XCTAssertEqual(detector.textInserted(by: paster, at: 5.2)?.seconds, 5)
    }

    func testARecordingLongBeforeThePasteIsNotWhatAnUnknownAppPasted() {
        var detector = DictationDetector()
        detector.microphoneOn(app: helper, at: 100)
        detector.microphoneOff(app: helper, at: 103)
        XCTAssertNil(detector.textInserted(by: paster, at: 103 + DictationDetector.window + 0.5))
    }

    /// The five dictations of the second check, as a slower look at the microphone might have seen
    /// them: the one-second recording missed altogether.
    func testAMissedShortRecordingStillCounts() {
        var detector = DictationDetector()
        var found: [Double] = []
        for (on, off, paste) in [(917.67, 928.08, 928.53), (930.18, 935.27, 935.51), (nil, nil, 937.94), (940.08, 941.88, 943.23), (945.28, 948.08, 948.40)] as [(Double?, Double?, Double)] {
            if let on, let off {
                detector.microphoneOn(app: helper, at: on)
                detector.microphoneOff(app: helper, at: off)
            }
            if let dictation = detector.textInserted(by: paster, at: paste) { found.append(dictation.seconds) }
        }
        XCTAssertEqual(found.count, 5)
        XCTAssertEqual(found[2], 0)
        XCTAssertEqual(found[0], 10.41, accuracy: 0.001)
    }

    func testFamilies() {
        XCTAssertEqual(DictationDetector.family("com.electron.wispr-flow.accessibility-mac-app"), "com.electron.wispr-flow")
        XCTAssertEqual(DictationDetector.family("Com.Apple.Notes"), "com.apple.notes")
        XCTAssertEqual(DictationDetector.family(""), "")
    }
}
