// Plain-Swift checks for JarvisCore. Runs with only the Command Line Tools
// installed (no Xcode, no test-framework macros):  make test
import Foundation
import JarvisCore

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func expect(_ ok: @autoclosure () -> Bool, _ line: UInt = #line) {
    if ok() { passes += 1 } else { failures += 1; print("✘ check failed at JarvisCoreChecks/main.swift:\(line)") }
}


enum TextDiffTests {
    static func correctsTailOnly() {
        expect(TextDiff.edit(from: "hello word", to: "hello world") == TextEdit(backspaces: 1, insert: "ld"))
        expect(TextDiff.edit(from: "hello world", to: "hello word") == TextEdit(backspaces: 2, insert: "d"))
        expect(TextDiff.edit(from: "I scream", to: "ice cream") == TextEdit(backspaces: 8, insert: "ice cream"))
    }

    static func appendAndClear() {
        expect(TextDiff.edit(from: "", to: "hi") == TextEdit(backspaces: 0, insert: "hi"))
        expect(TextDiff.edit(from: "hi", to: "") == TextEdit(backspaces: 2, insert: ""))
        expect(TextDiff.edit(from: "same", to: "same").isEmpty)
    }

    static func countsGraphemesNotBytes() {
        expect(TextDiff.edit(from: "café 👍🏽", to: "café") == TextEdit(backspaces: 2, insert: ""))
    }

    static func replayReproducesTarget() {
        // Simulate typing a stream of partials and check the screen ends up correct.
        let partials = ["the", "the quick", "the quack", "the quick brown", "The quick brown fox."]
        var screen = ""
        for p in partials {
            let e = TextDiff.edit(from: screen, to: p)
            screen.removeLast(e.backspaces)
            screen += e.insert
            expect(screen == p)
        }
    }
}

enum TranscriptTests {
    static func volatileReplacesFinalAppends() {
        var t = Transcript()
        t.apply("hello", isFinal: false)
        expect(t.text == "hello")
        t.apply("hello there", isFinal: false)
        expect(t.text == "hello there")
        t.apply("Hello there.", isFinal: true)
        expect(t.text == "Hello there.")
        t.apply("how are", isFinal: false)
        expect(t.text == "Hello there. how are")
        t.apply(" How are you?", isFinal: true)
        expect(t.text == "Hello there. How are you?")
    }

    static func noSpaceBeforePunctuation() {
        var t = Transcript()
        t.apply("Yes", isFinal: true)
        t.apply(", indeed", isFinal: true)
        expect(t.text == "Yes, indeed")
    }

    static func trimsLeadingSpace() {
        var t = Transcript()
        t.apply("  Hi", isFinal: false)
        expect(t.text == "Hi")
    }
}

enum HotkeyGestureTests {
    static func holdIsPushToTalk() {
        var g = HotkeyGesture()
        expect(g.keyDown(at: 0) == .start)
        expect(g.isRecording)
        expect(g.keyUp(at: 2.0) == .stop)
        expect(!g.isRecording)
    }

    static func tapTogglesOnThenOff() {
        var g = HotkeyGesture()
        expect(g.keyDown(at: 0) == .start)
        expect(g.keyUp(at: 0.1) == .none)
        expect(g.isRecording)
        expect(g.keyDown(at: 5) == .stop)
        expect(g.keyUp(at: 5.1) == .none)
        expect(!g.isRecording)
        expect(g.keyDown(at: 6) == .start) // ready again
    }

    static func modifierUseCancels() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0)
        expect(g.otherKeyPressed() == .cancel)
        expect(g.keyUp(at: 0.5) == .none)
        expect(!g.isRecording)
    }

    static func typingWhileLatchedDoesNotCancel() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0)
        _ = g.keyUp(at: 0.1)
        expect(g.otherKeyPressed() == .none)
        expect(g.isRecording)
    }

    static func resetWhileHeldWaitsForRelease() {
        var g = HotkeyGesture()
        _ = g.keyDown(at: 0)
        g.reset()
        expect(g.keyDown(at: 0.5) == .none) // repeat while still held
        expect(g.keyUp(at: 1) == .none)
        expect(g.keyDown(at: 2) == .start)
    }
}

enum WakePhraseTests {
    static func findsWakeAndRemainder() {
        expect(WakePhrase.textAfterWake(in: "I was just talking about lunch hey Jarvis remind me to buy milk") == "Remind me to buy milk")
        expect(WakePhrase.textAfterWake(in: "Hi, Jarvis! how do you do?") == "How do you do?")
        expect(WakePhrase.textAfterWake(in: "OKAY JARVIS, write a note") == "Write a note")
        expect(WakePhrase.textAfterWake(in: "hey Jarvis") == "")
        expect(WakePhrase.textAfterWake(in: "hey jarvis,") == "")
    }

    static func ignoresNonWake() {
        expect(WakePhrase.textAfterWake(in: "I watched a Jarvis movie") == nil)
        expect(WakePhrase.textAfterWake(in: "hey there") == nil)
        expect(!WakePhrase.contains("they jarvis")) // "hey" must be its own word
        expect(WakePhrase.contains("so hey jarvis"))
    }

    static func usesFirstWakeOnly() {
        // Saying "hey Jarvis" again inside the dictation must not cut it off.
        expect(WakePhrase.textAfterWake(in: "hey jarvis tell them I said hey Jarvis") == "Tell them I said hey Jarvis")
    }

    static func countsAndPicksOccurrence() {
        // A rejected "hey Jarvis" (someone else) followed by the owner's own.
        let heard = "hey Jarvis what's up, hey Jarvis remind me to call mom"
        expect(WakePhrase.count(in: heard) == 2)
        expect(WakePhrase.count(in: "nothing here") == 0)
        expect(WakePhrase.textAfterWake(in: heard, occurrence: 1) == "Remind me to call mom")
        expect(WakePhrase.textAfterWake(in: heard, occurrence: 0) == "What's up, hey Jarvis remind me to call mom")
        // The recognizer revised one away: fall back to the last one there is.
        expect(WakePhrase.textAfterWake(in: "hey Jarvis note this", occurrence: 3) == "Note this")
    }

    static func tailKeepsLastWords() {
        expect(WakePhrase.tail("so I said hey") == "said hey")
        expect(WakePhrase.contains(WakePhrase.tail("blah blah hey") + " Jarvis open notes"))
        expect(WakePhrase.tail("") == "")
    }
}

enum StopPhraseTests {
    static func stripsTrailingStop() {
        expect(StopPhrase.textBeforeStop(in: "Buy milk tomorrow stop Jarvis") == "Buy milk tomorrow")
        expect(StopPhrase.textBeforeStop(in: "Buy milk tomorrow. Thanks, Jarvis.") == "Buy milk tomorrow.")
        expect(StopPhrase.textBeforeStop(in: "Send it thank you Jarvis") == "Send it")
        expect(StopPhrase.textBeforeStop(in: "okay stop Jarvis") == "")
        expect(StopPhrase.textBeforeStop(in: "Stop Jarvis") == "")
    }

    static func realRecognizerOutput() {
        // Exact strings the on-device recognizer produced for spoken test audio.
        func run(_ heard: String) -> String? {
            WakePhrase.textAfterWake(in: heard).flatMap { StopPhrase.textBeforeStop(in: $0) }
        }
        expect(run("Hey Jarvis, remind me to call mom tonight. Stop Jarvis.") == "Remind me to call mom tonight.")
        expect(run("Hey Jarvis book the meeting room for Friday thanks, Jarvis") == "Book the meeting room for Friday")
    }

    static func onlyAtTheEnd() {
        // Mid-sentence mentions keep going: only a phrase at the very end stops.
        expect(StopPhrase.textBeforeStop(in: "tell him to stop Jarvis from crashing") == nil)
        expect(StopPhrase.textBeforeStop(in: "Buy milk tomorrow") == nil)
        expect(StopPhrase.textBeforeStop(in: "the bus stop Jarvisville") == nil)
    }
}

enum SwitchPhraseTests {
    static let apps = ["Google Chrome", "Slack", "Notes", "TextEdit", "Visual Studio Code", "Safari"]

    static func switchesToNamedApp() {
        let r = SwitchPhrase.find(in: "Buy milk tomorrow. Switch typing to Slack. Also eggs", apps: apps, isFinal: true)
        expect(r == .switchTo(before: "Buy milk tomorrow.", app: "Slack", after: "Also eggs"))
        expect(SwitchPhrase.find(in: "switch typing to notes", apps: apps, isFinal: true)
               == .switchTo(before: "", app: "Notes", after: ""))
        expect(SwitchPhrase.find(in: "Switch typing over to Safari.", apps: apps, isFinal: true)
               == .switchTo(before: "", app: "Safari", after: ""))
    }

    /// Mirrors DictationController: each command moves `consumed` past itself, so the next
    /// app is sent only the words after the command, and the old app keeps its words.
    static func segmentsFollowEachSwitch() {
        let heard = "Fix the bug. Switch typing to Slack. Standup at ten. Switch typing to notes. Buy eggs"
        var consumed = 0
        var delivered: [(app: String, text: String)] = []
        var app = "Xcode"
        for _ in 0..<3 {
            let text = String(heard.dropFirst(consumed))
            guard case .switchTo(let before, let next, let after) = SwitchPhrase.find(in: text, apps: apps + ["Xcode"], isFinal: true) else { break }
            delivered.append((app, before))
            consumed += text.count - after.count
            app = next
        }
        delivered.append((app, SwitchPhrase.visible(in: String(heard.dropFirst(consumed)))))
        expect(delivered.map(\.app) == ["Xcode", "Slack", "Notes"])
        expect(delivered.map(\.text) == ["Fix the bug.", "Standup at ten.", "Buy eggs"])
    }

    static func matchesSpokenShortNames() {
        // "chrome" → "Google Chrome"; three-word names; the longest spoken name wins.
        expect(SwitchPhrase.find(in: "switch typing to chrome. hello", apps: apps, isFinal: true)
               == .switchTo(before: "", app: "Google Chrome", after: "Hello"))
        expect(SwitchPhrase.find(in: "switch typing to visual studio code and then more", apps: apps, isFinal: true)
               == .switchTo(before: "", app: "Visual Studio Code", after: "And then more"))
        expect(SwitchPhrase.match("text edit", in: apps) == "TextEdit")
        expect(SwitchPhrase.match("slak", in: apps) == nil) // 4 letters: too short for a fuzzy match
        expect(SwitchPhrase.match("safary", in: apps) == "Safari")
    }

    static func waitsUntilFinal() {
        // Interim guesses can still change, so nothing is switched yet and the text from the
        // command on is held back, not typed.
        let heard = "Buy milk switch typing to goo"
        expect(SwitchPhrase.find(in: heard, apps: apps, isFinal: false) == .pending(before: "Buy milk"))
        expect(SwitchPhrase.visible(in: heard) == "Buy milk")
        expect(SwitchPhrase.visible(in: "Buy milk and eggs") == "Buy milk and eggs")
        expect(SwitchPhrase.find(in: "Buy milk and eggs", apps: apps, isFinal: true) == .none)
    }

    static func unknownAppIsReportedNotGuessed() {
        let r = SwitchPhrase.find(in: "switch typing to Zoomzoom. thanks", apps: apps, isFinal: true)
        expect(r == .unknownApp(before: "", spoken: "Zoomzoom", after: "Thanks"))
    }

    static func ordinaryUseOfTheWordsIsLeftAlone() {
        expect(SwitchPhrase.find(in: "please switch the lights on", apps: apps, isFinal: true) == .none)
        expect(SwitchPhrase.find(in: "typing to slack is slow", apps: apps, isFinal: true) == .none)
        expect(SwitchPhrase.visible(in: "I switch my typing style") == "I switch my typing style")
    }
}

enum WakeTimingTests {
    static func w(_ t: String, _ a: Double, _ b: Double) -> TimedWord { TimedWord(text: t, start: a, end: b) }
    static func near(_ r: (start: Double, end: Double)?, _ a: Double, _ b: Double) -> Bool {
        guard let r else { return false }
        return abs(r.start - a) < 0.01 && abs(r.end - b) < 0.01
    }

    /// Final results: one run per word (real recognizer output).
    static func perWord() {
        let words = [w("So", 0, 0.33), w("anyway", 0.33, 0.96), w(",", 0.96, 0.96), w("hey", 0.96, 1.26),
                     w("Jarvis", 1.26, 1.92), w(",", 1.92, 1.92), w("remind", 1.92, 2.46)]
        expect(near(WakePhrase.timeRange(in: words), 0.96, 1.92))
        expect(near(WakePhrase.timeRange(in: [w("hey", 0.5, 0.8), w(",", 0.8, 0.8), w("Jarvis", 0.8, 1.3)]), 0.5, 1.3))
        expect(near(WakePhrase.timeRange(in: [w("Jarvis", 3.0, 3.5)]), 2.4, 3.5))
    }

    /// Interim results: a single run spanning everything heard so far.
    static func singleRun() {
        expect(near(WakePhrase.timeRange(in: [w("So anyway, hey Jarvis", 0, 2.16)]), 1.06, 2.16))
        // "Jarvis" ends at character 10 of 20 → halfway through the run.
        expect(near(WakePhrase.timeRange(in: [w("hey Jarvis remind me", 0, 2.0)]), 0, 1.0))
    }

    static func noName() {
        expect(WakePhrase.timeRange(in: [w("hello there", 0, 1)]) == nil)
        expect(WakePhrase.timeRange(in: []) == nil)
    }
}

enum VoiceMatchTests {
    static func cosineAndCentroid() {
        expect(abs(VoiceMatch.cosine([1, 0], [1, 0]) - 1) < 1e-6)
        expect(abs(VoiceMatch.cosine([1, 0], [0, 1])) < 1e-6)
        expect(VoiceMatch.cosine([1, 0], [1, 0, 0]) == 0)
        let c = VoiceMatch.centroid([[2, 0], [0, 2]])
        expect(abs(c[0] - c[1]) < 1e-6 && abs(c[0] * c[0] + c[1] * c[1] - 1) < 1e-5)
    }

    static func trimsSilence() {
        let rate = 16_000.0
        let quiet = [Float](repeating: 0.001, count: 8000)
        let loud = (0..<8000).map { Float(sin(Double($0) * 0.3)) * 0.5 }
        let trimmed = VoiceMatch.trimSilence(quiet + loud + quiet, sampleRate: rate)
        expect(trimmed.count > 7000 && trimmed.count < 8000 + 2 * 1300)
        expect(VoiceMatch.trimSilence(quiet + quiet, sampleRate: rate).isEmpty)
    }
}

let suites: [(String, [() -> Void])] = [
    ("WakeTiming", [WakeTimingTests.perWord, WakeTimingTests.singleRun, WakeTimingTests.noName]),
    ("VoiceMatch", [VoiceMatchTests.cosineAndCentroid, VoiceMatchTests.trimsSilence]),
    ("StopPhrase", [StopPhraseTests.stripsTrailingStop, StopPhraseTests.realRecognizerOutput, StopPhraseTests.onlyAtTheEnd]),
    ("SwitchPhrase", [SwitchPhraseTests.switchesToNamedApp, SwitchPhraseTests.segmentsFollowEachSwitch, SwitchPhraseTests.matchesSpokenShortNames, SwitchPhraseTests.waitsUntilFinal, SwitchPhraseTests.unknownAppIsReportedNotGuessed, SwitchPhraseTests.ordinaryUseOfTheWordsIsLeftAlone]),
    ("WakePhrase", [WakePhraseTests.findsWakeAndRemainder, WakePhraseTests.ignoresNonWake, WakePhraseTests.usesFirstWakeOnly, WakePhraseTests.countsAndPicksOccurrence, WakePhraseTests.tailKeepsLastWords]),
    ("TextDiff", [TextDiffTests.correctsTailOnly, TextDiffTests.appendAndClear, TextDiffTests.countsGraphemesNotBytes, TextDiffTests.replayReproducesTarget]),
    ("Transcript", [TranscriptTests.volatileReplacesFinalAppends, TranscriptTests.noSpaceBeforePunctuation, TranscriptTests.trimsLeadingSpace]),
    ("HotkeyGesture", [HotkeyGestureTests.holdIsPushToTalk, HotkeyGestureTests.tapTogglesOnThenOff, HotkeyGestureTests.modifierUseCancels, HotkeyGestureTests.typingWhileLatchedDoesNotCancel, HotkeyGestureTests.resetWhileHeldWaitsForRelease]),
]
for (name, tests) in suites {
    tests.forEach { $0() }
    print("• \(name): \(tests.count) tests run")
}
if failures > 0 {
    print("✘ \(failures) failed, \(passes) passed")
    exit(1)
}
print("✔ all \(passes) checks passed")
