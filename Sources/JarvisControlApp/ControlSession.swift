import AppKit
import Combine
import ControlLogic
import JarvisCore
import JarvisDictation

/// Jarvis Control's voice commands on top of the dictation engine. Shift + hotkey, and
/// "Hey Jarvis" while "runs commands" is on, start a command session; for a while after a
/// "Hey Jarvis" command the next sentence is a command too (a follow-up, no "Hey Jarvis"
/// needed); and the music is lowered while a "Hey Jarvis" command is spoken.
@MainActor
final class ControlSession: DictationDelegate {
    private let controller: DictationController
    private let settings: ControlSettings
    private let commands: VoiceCommands
    private let ducker: MusicDucker
    private var followUp = FollowUpWindow()
    private var bag = Set<AnyCancellable>()

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(controller: DictationController, settings: ControlSettings, commands: VoiceCommands) {
        self.controller = controller
        self.settings = settings
        self.commands = commands
        ducker = MusicDucker(settings: settings)

        commands.onFeedback = { [weak controller] msg in controller?.showFeedback(msg) }
        commands.onPause = { [weak controller] in
            if controller?.userPaused == false { controller?.togglePause() }
        }
        // Pausing (menu, double-tap Right ⌥, ⌃⌥P or "Jarvis, pause") ends the follow-up window:
        // after resuming, the next command needs "Hey Jarvis" again.
        controller.$userPaused
            .sink { [weak self] paused in if paused { self?.followUp.close() } }
            .store(in: &bag)
        controller.delegate = self // weak in the engine: the app keeps this object alive
    }

    // MARK: DictationDelegate

    func sessionMode(trigger: SessionTrigger, shiftHeld: Bool) -> SessionMode {
        ControlModePolicy.mode(trigger: trigger, shiftHeld: shiftHeld, wakeRunsCommands: settings.wakeRunsCommands)
    }

    /// Follow-up window: right after a "Hey Jarvis" command, a sentence with no "Hey Jarvis" is
    /// a command too, if it's in the owner's voice. Another voice's sentence is dropped and logged.
    func armedSentence(_ sentence: String, words: [TimedWord]) -> Bool {
        guard settings.wakeRunsCommands, followUp.isOpen(now: Self.now) else { return false }
        // The voice check reads the audio just heard, so it runs now.
        switch controller.ownerCheck(sentenceWords: words) {
        case .owner, .unchecked:
            // The command runs once the engine has cleared this sentence (returning true), as it
            // did before the split: a confirmation ("Quit Safari?") keeps the run loop going, and
            // words heard meanwhile must start a new sentence, not be added to this one.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.runFollowUp(sentence) }
            }
        case .stranger(let score):
            // The bar ownerCheck used: a little below the voice strictness (short sentences score lower).
            let needs = settings.app.voiceStrictness.threshold - 0.10
            CommandLog.write(sentence, "IGNORED", String(format: "not your voice (match %.2f, needs %.2f)", score, needs))
        }
        return true
    }

    private func runFollowUp(_ sentence: String) {
        commands.run(sentence)
        if !controller.userPaused { followUp.open(now: Self.now, seconds: settings.followUpSeconds) }
    }

    /// A command session finished. `controller.mode` is still `.command` while this runs; the
    /// engine resets it afterwards, so nothing here relies on it.
    func runCommand(_ sentence: String, trigger: SessionTrigger) {
        commands.run(sentence)
        // Started by "Hey Jarvis": stay ready for the next command for a while.
        if trigger == .voice, !sentence.isEmpty, !controller.userPaused {
            followUp.open(now: Self.now, seconds: settings.followUpSeconds)
        }
    }

    func sessionWillStart(mode: SessionMode, trigger: SessionTrigger) {
        // Only "Hey Jarvis" commands lower the music; hotkey sessions (Shift + hotkey too) never do.
        if mode == .command, trigger == .voice { ducker.duck() }
    }

    func sessionDidEnd(mode: SessionMode, trigger: SessionTrigger) {
        // A no-op unless this session lowered the music.
        ducker.restore()
    }
}
