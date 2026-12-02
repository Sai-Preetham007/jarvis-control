// Plain-Swift checks for ControlLogic. Runs with only the Command Line Tools.
import Foundation
import JarvisCore
import ControlLogic

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var passes = 0

func expect(_ ok: @autoclosure () -> Bool, _ line: UInt = #line) {
    if ok() { passes += 1 } else { failures += 1; print("✘ check failed at JarvisControlChecks/main.swift:\(line)") }
}

enum ModeTests {
    static func shiftOrWakeMeansCommand() {
        expect(ControlModePolicy.mode(trigger: .hotkey, shiftHeld: true,  wakeRunsCommands: false) == .command)
        expect(ControlModePolicy.mode(trigger: .hotkey, shiftHeld: false, wakeRunsCommands: true)  == .dictation)
        expect(ControlModePolicy.mode(trigger: .voice,  shiftHeld: false, wakeRunsCommands: true)  == .command)
        expect(ControlModePolicy.mode(trigger: .voice,  shiftHeld: false, wakeRunsCommands: false) == .dictation)
    }
}
enum FollowUpTests {
    static func opensForItsTime() {
        var w = FollowUpWindow()
        w.open(now: 0, seconds: 120); expect(w.isOpen(now: 119)); expect(!w.isOpen(now: 121))
        expect(!w.isOpen(now: 120)) // closes exactly at its end (strict <, as in the old code)
        w.close(); expect(!w.isOpen(now: 1))
        w.open(now: 0, seconds: 0); expect(!w.isOpen(now: 0.1))
    }
}
enum DefaultsTests {
    static func keysAndDefaultsNeverChange() {
        expect(ControlDefaults.wakeRunsCommands == ("wakeRunsCommands", true))
        expect(ControlDefaults.duckWhileListening == ("duckWhileListening", true))
        expect(ControlDefaults.followUpSeconds == ("followUpSeconds", 120.0))
        expect(ControlDefaults.echoCancellation == ("echoCancellation", false))
    }
}

let suites: [(String, [() -> Void])] = [
    ("ModeTests", [ModeTests.shiftOrWakeMeansCommand]),
    ("FollowUpTests", [FollowUpTests.opensForItsTime]),
    ("DefaultsTests", [DefaultsTests.keysAndDefaultsNeverChange]),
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
