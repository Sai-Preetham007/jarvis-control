import Foundation
import ControlLogic
import JarvisDictation

/// Jarvis Control's own settings. Same UserDefaults keys and defaults as before the split
/// (`ControlDefaults`), so existing users keep their choices. The engine's settings
/// (hotkey, wake word, voice lock…) stay in `AppSettings`.
final class ControlSettings: ObservableObject {
    private let d = UserDefaults.standard
    /// The engine's settings, which also hold echo cancellation (see `echoCancellation`).
    let app: AppSettings

    /// "Hey Jarvis, open Spotify": what follows the wake word is run as a command
    /// instead of being typed. (Shift + hotkey is always a command.)
    @Published var wakeRunsCommands: Bool { didSet { d.set(wakeRunsCommands, forKey: ControlDefaults.wakeRunsCommands.0) } }
    /// Turn the Mac's sound down while a "Hey Jarvis" command is being spoken, then put it back.
    @Published var duckWhileListening: Bool { didSet { d.set(duckWhileListening, forKey: ControlDefaults.duckWhileListening.0) } }
    /// After a voice command, keep listening this long for the next one without
    /// needing "Hey Jarvis" again. Each command restarts the countdown. 0 = off.
    @Published var followUpSeconds: Double { didSet { d.set(followUpSeconds, forKey: ControlDefaults.followUpSeconds.0) } }

    /// "Hear me over music": cancel the Mac's own sound from the microphone. Kept by the engine
    /// (`AppSettings.echoCancellation`, the same "echoCancellation" key), which reads it at the
    /// start of each listening session, so there is only one copy of it.
    var echoCancellation: Bool {
        get { app.echoCancellation }
        set { app.echoCancellation = newValue }
    }

    init(app: AppSettings) {
        self.app = app
        wakeRunsCommands = d.object(forKey: ControlDefaults.wakeRunsCommands.0) as? Bool ?? ControlDefaults.wakeRunsCommands.1
        duckWhileListening = d.object(forKey: ControlDefaults.duckWhileListening.0) as? Bool ?? ControlDefaults.duckWhileListening.1
        followUpSeconds = d.object(forKey: ControlDefaults.followUpSeconds.0) as? Double ?? ControlDefaults.followUpSeconds.1
    }
}
