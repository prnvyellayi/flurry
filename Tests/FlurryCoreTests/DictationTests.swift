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

    func testTheVoiceFiguresComeFromSpeakingTimeAndTheEstimatesSaySo() {
        // Two minutes of speaking over 6 dictations, beside 8 minutes of typing at 60 wpm.
        let v = VoiceInsights(totals: VoiceTotals(dictations: 6, seconds: 120, longest: 41), typingSeconds: 480, typingWPM: 60)
        XCTAssertEqual(v.averageSeconds, 20)
        XCTAssertEqual(v.share ?? 0, 0.2, accuracy: 0.0001)
        // 150 words a minute for 2 minutes is 300 words; at 60 wpm that is 5 minutes of typing, 3 saved.
        XCTAssertEqual(v.estimatedWords, 300)
        XCTAssertEqual(v.estimatedSecondsSaved ?? 0, 180, accuracy: 0.0001)
        XCTAssertEqual(v.speedUp ?? 0, 2.5, accuracy: 0.0001)
        // No typing speed: no saving and no comparison, and nothing is made up.
        let alone = VoiceInsights(totals: VoiceTotals(dictations: 1, seconds: 30), typingSeconds: 0, typingWPM: nil)
        XCTAssertNil(alone.estimatedSecondsSaved)
        XCTAssertNil(alone.speedUp)
        XCTAssertEqual(alone.share, 1)
        // Someone who types faster than speech is reckoned at: nothing saved, never a negative.
        XCTAssertEqual(VoiceInsights(totals: VoiceTotals(dictations: 1, seconds: 60), typingSeconds: 60, typingWPM: 200).estimatedSecondsSaved, 0)
        let none = VoiceInsights(totals: VoiceTotals(), typingSeconds: 0, typingWPM: 60)
        XCTAssertTrue(none.isEmpty)
        XCTAssertNil(none.averageSeconds)
        XCTAssertNil(none.share)
        XCTAssertNil(none.estimatedSecondsSaved)
        // With words counted, the figures are measured: 280 words in those 2 minutes is 140 wpm by voice.
        let measured = VoiceInsights(totals: VoiceTotals(dictations: 6, seconds: 120, longest: 41, words: 280, counted: 6, countedSeconds: 120, fixes: 6),
                                     typingSeconds: 480, typingWPM: 60)
        XCTAssertTrue(measured.wordsMeasured)
        XCTAssertFalse(v.wordsMeasured)
        XCTAssertNil(v.voiceWPM)
        XCTAssertEqual(measured.voiceWPM ?? 0, 140, accuracy: 0.0001)
        XCTAssertEqual(measured.words, 280)
        // Six fixes in 280 words; each is two keys at 300 keys a minute, 0.4 s, so 2.4 s of fixing.
        XCTAssertEqual(measured.fixesPer100Words ?? 0, 6.0 / 280 * 100, accuracy: 0.0001)
        XCTAssertEqual(measured.fixSeconds, 2.4, accuracy: 0.0001)
        // 280 words at 60 wpm is 280 s of typing; less 120 s speaking and 2.4 s fixing.
        XCTAssertEqual(measured.secondsSaved ?? 0, 157.6, accuracy: 0.0001)
        XCTAssertEqual(measured.speedUp ?? 0, 280 / (122.4 / 60) / 60, accuracy: 0.0001)
        // Half counted: the rest is reckoned at the pace the counted half was spoken at.
        let half = VoiceInsights(totals: VoiceTotals(dictations: 2, seconds: 120, words: 100, counted: 1, countedSeconds: 60), typingSeconds: 0, typingWPM: 60)
        XCTAssertFalse(half.wordsMeasured)
        XCTAssertEqual(half.words, 200)
        XCTAssertEqual(VoiceInsights.wordCount("  ship it,  then\nwe talk "), 5)
        XCTAssertEqual(VoiceInsights.wordCount(""), 0)
        // Dictations counted without a speaking time have no average length.
        XCTAssertNil(VoiceInsights(totals: VoiceTotals(dictations: 3, seconds: 0), typingSeconds: 10, typingWPM: 60).averageSeconds)
    }

    func testTheStreakCountsBackFromTodayOrYesterday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let today = ISO8601DateFormatter().date(from: "2026-12-26T10:00:00Z")!
        XCTAssertEqual(VoiceInsights.streak(days: ["2026-12-26", "2026-12-25", "2026-12-24", "2026-12-22"], today: today, calendar: calendar), 3)
        // Nothing yet today: yesterday's run still stands.
        XCTAssertEqual(VoiceInsights.streak(days: ["2026-12-25", "2026-12-24"], today: today, calendar: calendar), 2)
        XCTAssertEqual(VoiceInsights.streak(days: ["2026-12-23"], today: today, calendar: calendar), 0)
        XCTAssertEqual(VoiceInsights.streak(days: [], today: today, calendar: calendar), 0)
    }

    func testADuetMessageIsCountedFromItsTextNotItsLabel() {
        // What went wrong first: the label is five words whatever was said.
        let spoken = DuetMessage.parse(description: "You: ship the board fix today, then we look at voice, 110 of 112", value: "10:42 am and spoken aloud")
        XCTAssertEqual(spoken?.words, 10)
        XCTAssertEqual(spoken?.spoken, true)
        XCTAssertEqual(spoken?.position, 110)
        let typed = DuetMessage.parse(description: "You: Yes., 7 of 9", value: "9:05 pm")
        XCTAssertEqual(typed?.words, 1)
        XCTAssertEqual(typed?.spoken, false)
        // Renumbered by Duet, as was seen: still the same message. Another message, or another minute, is not.
        let moved = DuetMessage.parse(description: "You: ship the board fix today, then we look at voice, 109 of 111", value: "10:42 am and spoken aloud")
        XCTAssertEqual(moved?.mark, spoken?.mark)
        XCTAssertNotEqual(moved?.position, spoken?.position)
        XCTAssertNotEqual(typed?.mark, spoken?.mark)
        XCTAssertNotEqual(DuetMessage.parse(description: "You: ship the board fix today, then we look at voice, 110 of 112", value: "10:43 am and spoken aloud")?.mark, spoken?.mark)
        // A message with its own colons, commas and numbers keeps all its words.
        XCTAssertEqual(DuetMessage.parse(description: "You: note: add 3 of 5, then stop, 2 of 2", value: "1:00 pm and spoken aloud")?.words, 7)
        XCTAssertEqual(DuetMessage.parse(description: "You: , 1 of 1", value: "")?.words, 0)
        // A label of another shape is not guessed at.
        XCTAssertNil(DuetMessage.parse(description: "ship the board fix today", value: "10:42 am and spoken aloud"))
        XCTAssertNil(DuetMessage.parse(description: "You: hello", value: ""))
        XCTAssertNil(DuetMessage.parse(description: "", value: ""))
    }

    func testTheTimeOnADuetLabel() {
        XCTAssertEqual(DuetMessage.minute(ofLabel: "10:42 am and spoken aloud"), 642)
        XCTAssertEqual(DuetMessage.minute(ofLabel: "12:05 AM"), 5)
        XCTAssertEqual(DuetMessage.minute(ofLabel: "12:05 p.m. and spoken aloud"), 725)
        XCTAssertEqual(DuetMessage.minute(ofLabel: "9:05 pm"), 21 * 60 + 5)
        XCTAssertEqual(DuetMessage.minute(ofLabel: "21:05 and spoken aloud"), 21 * 60 + 5)
        for odd in ["", "Yesterday and spoken aloud", "13:05 pm", "10:4 am", "25:00", "10.42 am", "spoken aloud"] {
            XCTAssertNil(DuetMessage.minute(ofLabel: odd), odd)
        }
    }

    private func said(_ text: String, at label: String, place: Int = 5) -> DuetMessage {
        DuetMessage.parse(description: "You: \(text), \(place) of 9", value: label)!
    }

    func testOnlyWhatIsNewlySpokenInDuetIsCounted() {
        var counter = DuetVoiceCounter()
        let old = said("this was said before Flurry looked", at: "10:41 am and spoken aloud")
        // Whatever is in view at the first look is never counted, however recent its label.
        XCTAssertEqual(counter.take([old], minuteNow: 642), [])
        let spoken = said("ship the board fix today, then we look at voice", at: "10:42 am and spoken aloud")
        let typed = said("typed this one by hand", at: "10:42 am")
        XCTAssertEqual(counter.take([old, typed, spoken], minuteNow: 642), [10])
        // Still in view, scrolled away and back, renumbered by Duet: the same message, not again.
        XCTAssertEqual(counter.take([old, spoken], minuteNow: 643), [])
        XCTAssertEqual(counter.take([], minuteNow: 643), [])
        XCTAssertEqual(counter.take([said("ship the board fix today, then we look at voice", at: "10:42 am and spoken aloud", place: 4)], minuteNow: 644), [])
        // An old spoken message scrolled into view is not new: its time is long past.
        XCTAssertEqual(counter.take([said("something from this morning", at: "8:15 am and spoken aloud")], minuteNow: 645), [])
        // Nor is one whose label carries no time: nothing is guessed.
        XCTAssertEqual(counter.take([said("from another day", at: "Monday and spoken aloud")], minuteNow: 645), [])
        // Two in one look, and one landing a minute or two after it was spoken.
        XCTAssertEqual(counter.take([said("one two three", at: "10:45 am and spoken aloud"), said("four five", at: "10:44 am and spoken aloud")], minuteNow: 646), [3, 2])
        // Past midnight the clock wraps.
        XCTAssertEqual(counter.take([said("late one", at: "11:59 pm and spoken aloud")], minuteNow: 0), [2])
        XCTAssertEqual(counter.take([said("too late", at: "11:50 pm and spoken aloud")], minuteNow: 1), [])
    }

    func testDuetSpeakingTimeIsReckonedFromTheWords() {
        // 87 words at the ordinary 150 a minute, and at this person's own measured 120.
        XCTAssertEqual(DuetVoiceCounter.seconds(forWords: 87, pace: nil), 34.8, accuracy: 0.001)
        XCTAssertEqual(DuetVoiceCounter.seconds(forWords: 87, pace: 120), 43.5, accuracy: 0.001)
        // A pace no one speaks at is not believed.
        XCTAssertEqual(DuetVoiceCounter.seconds(forWords: 100, pace: 900), 24, accuracy: 0.001)
        XCTAssertEqual(DuetVoiceCounter.seconds(forWords: 100, pace: 3), 75, accuracy: 0.001)
        XCTAssertEqual(DuetVoiceCounter.seconds(forWords: -4, pace: nil), 0)
        // Stored as counted words, the pace it was reckoned at is the pace that comes back: nothing moves.
        let seconds = DuetVoiceCounter.seconds(forWords: 87, pace: 120)
        let after = VoiceInsights(totals: VoiceTotals(dictations: 2, seconds: 60 + seconds, words: 120 + 87, counted: 2, countedSeconds: 60 + seconds), typingSeconds: 0, typingWPM: 60)
        XCTAssertEqual(after.voiceWPM ?? 0, 120, accuracy: 0.001)
        XCTAssertEqual(after.words, 207)
        XCTAssertTrue(after.wordsMeasured)
    }

    func testCountingInDuetIsOffUnlessTurnedOn() throws {
        XCTAssertFalse(UserSettings().countDuetVoice)
        XCTAssertNil(UserSettings().accessibilityAsk)
        // Settings saved by an older Flurry have neither key.
        let older = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(older.countDuetVoice)
        var on = UserSettings()
        on.countDuetVoice = true
        let back = try JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(back.countDuetVoice)
    }

    func testFlurryAsksAboutWordCountingOnceAndNeverSwitchesItOnItself() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // New settings: counting is off until the person answers. It is never on by itself.
        XCTAssertFalse(UserSettings().countDictatedWords)
        var settings = UserSettings()
        settings.consentedAt = now.addingTimeInterval(-86_400)
        XCTAssertTrue(WordCountOffer.isOpen(settings))
        XCTAssertTrue(WordCountOffer.appShouldAsk(settings, setupOpen: false, now: now))
        // Not while setup is open (it has the switch), nor while paused, nor before the rules, nor just after them.
        XCTAssertFalse(WordCountOffer.appShouldAsk(settings, setupOpen: true, now: now))
        var paused = settings
        paused.paused = true
        XCTAssertFalse(WordCountOffer.appShouldAsk(paused, setupOpen: false, now: now))
        XCTAssertFalse(WordCountOffer.appShouldAsk(UserSettings(), setupOpen: false, now: now))
        var fresh = settings
        fresh.consentedAt = now.addingTimeInterval(-60)
        XCTAssertFalse(WordCountOffer.appShouldAsk(fresh, setupOpen: false, now: now))
        // Someone who updates with settings saved by an older build (no such key) and counting off: asked.
        let old = try! JSONDecoder().decode(UserSettings.self, from: Data(#"{"consentedAt": 0, "countDictatedWords": false}"#.utf8))
        XCTAssertTrue(WordCountOffer.appShouldAsk(old, setupOpen: false, now: now))
        // Someone who already has it on: not asked, and nothing changes.
        let on = try! JSONDecoder().decode(UserSettings.self, from: Data(#"{"consentedAt": 0, "countDictatedWords": true}"#.utf8))
        XCTAssertFalse(WordCountOffer.isOpen(on))
        XCTAssertTrue(on.countDictatedWords)
        // No: recorded, nothing switched on, and never raised again.
        var refused = settings
        WordCountOffer.answer(false, &refused, now: now)
        XCTAssertFalse(refused.countDictatedWords)
        XCTAssertFalse(WordCountOffer.appShouldAsk(refused, setupOpen: false, now: now.addingTimeInterval(1e7)))
        // Yes: on, and the question closed. Turning it off later is their decision: not asked again.
        var agreed = settings
        WordCountOffer.answer(true, &agreed, now: now)
        XCTAssertTrue(agreed.countDictatedWords)
        WordCountOffer.answer(false, &agreed, now: now)
        XCTAssertFalse(WordCountOffer.isOpen(agreed))
        // The answer survives being saved.
        let back = try! JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(refused))
        XCTAssertFalse(WordCountOffer.isOpen(back))
    }

    /// The question must stay true: Flurry does look at the clipboard, for that moment.
    func testTheWordCountQuestionSaysWhatIsLookedAt() {
        let text = WordCountOffer.explanation.lowercased()
        XCTAssertTrue(text.contains("clipboard"))
        XCTAssertTrue(text.contains("looks at the clipboard"))
        XCTAssertTrue(text.contains("never saved or sent"))
        XCTAssertFalse(text.contains("never looks"))
        XCTAssertFalse(text.contains("never reads"))
        XCTAssertTrue(WordCountOffer.why.contains("150"))
    }

    func testFlurryAsksAboutDuetOnceAndOnlyWhenItIsThere() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var settings = UserSettings()
        settings.consentedAt = now.addingTimeInterval(-86_400)
        // No Duet on the Mac: nothing to ask. It turns up later: now there is.
        XCTAssertFalse(DuetOffer.isOpen(settings, duetInstalled: false))
        XCTAssertFalse(DuetOffer.appShouldAsk(settings, duetInstalled: false, setupOpen: false, now: now))
        XCTAssertTrue(DuetOffer.isOpen(settings, duetInstalled: true))
        XCTAssertTrue(DuetOffer.appShouldAsk(settings, duetInstalled: true, setupOpen: false, now: now))
        // Not while setup is open (it asks itself), nor while paused, nor before the rules were agreed to.
        XCTAssertFalse(DuetOffer.appShouldAsk(settings, duetInstalled: true, setupOpen: true, now: now))
        var paused = settings
        paused.paused = true
        XCTAssertFalse(DuetOffer.appShouldAsk(paused, duetInstalled: true, setupOpen: false, now: now))
        XCTAssertFalse(DuetOffer.appShouldAsk(UserSettings(), duetInstalled: true, setupOpen: false, now: now))
        // Just set up: setup has its own moment for the question, so the app holds back a while.
        var fresh = settings
        fresh.consentedAt = now.addingTimeInterval(-60)
        XCTAssertFalse(DuetOffer.appShouldAsk(fresh, duetInstalled: true, setupOpen: false, now: now))
        XCTAssertTrue(DuetOffer.isOpen(fresh, duetInstalled: true))
        fresh.consentedAt = now.addingTimeInterval(-DuetOffer.quietAfterConsent)
        XCTAssertTrue(DuetOffer.appShouldAsk(fresh, duetInstalled: true, setupOpen: false, now: now))
        // No: recorded, nothing switched on, macOS not asked, and never raised again.
        var refused = settings
        DuetOffer.answer(false, &refused, now: now)
        XCTAssertFalse(refused.countDuetVoice)
        XCTAssertNil(refused.accessibilityAsk)
        XCTAssertFalse(DuetOffer.isOpen(refused, duetInstalled: true))
        XCTAssertFalse(DuetOffer.appShouldAsk(refused, duetInstalled: true, setupOpen: false, now: now.addingTimeInterval(1e7)))
        // Yes: on, macOS to be asked now, and the question closed.
        var agreed = settings
        DuetOffer.answer(true, &agreed, now: now)
        XCTAssertTrue(agreed.countDuetVoice)
        XCTAssertEqual(agreed.accessibilityAsk, now)
        XCTAssertFalse(DuetOffer.isOpen(agreed, duetInstalled: true))
        // Someone who had it on before this build is not asked; turning it off later is their decision, also not asked.
        var already = settings
        already.countDuetVoice = true
        XCTAssertFalse(DuetOffer.isOpen(already, duetInstalled: true))
        DuetOffer.answer(false, &already, now: now)
        XCTAssertFalse(DuetOffer.isOpen(already, duetInstalled: true))
        // The answer survives being saved.
        let back = try! JSONDecoder().decode(UserSettings.self, from: JSONEncoder().encode(refused))
        XCTAssertFalse(DuetOffer.isOpen(back, duetInstalled: true))
    }

    func testFamilies() {
        XCTAssertEqual(DictationDetector.family("com.electron.wispr-flow.accessibility-mac-app"), "com.electron.wispr-flow")
        XCTAssertEqual(DictationDetector.family("Com.Apple.Notes"), "com.apple.notes")
        XCTAssertEqual(DictationDetector.family(""), "")
    }
}
