import AppKit

/// Lowers the Mac's sound while a "Hey Jarvis" command is being spoken, then puts it back
/// (Settings: "Lower the music while I give a command").
@MainActor
final class MusicDucker {
    private let settings: ControlSettings
    private var duckedFrom: Int?
    private var duckedTo: Int?

    init(settings: ControlSettings) {
        self.settings = settings
    }

    private static func systemVolume() -> Int? {
        var err: NSDictionary?
        guard let d = NSAppleScript(source: "output volume of (get volume settings)")?.executeAndReturnError(&err), err == nil else { return nil }
        return Int(d.int32Value)
    }

    private static func setSystemVolume(_ v: Int) {
        var err: NSDictionary?
        NSAppleScript(source: "set volume output volume \(v)")?.executeAndReturnError(&err)
    }

    func duck() {
        guard settings.duckWhileListening, duckedFrom == nil, let v = Self.systemVolume(), v > 8 else { return }
        let to = max(4, v / 4)
        Self.setSystemVolume(to)
        duckedFrom = v
        duckedTo = to
        // Safety net: never leave the Mac quiet if something goes wrong.
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in MainActor.assumeIsolated { self?.restore() } }
    }

    /// Put the sound back, unless you changed it yourself meanwhile (e.g. "volume up" as the command).
    func restore() {
        guard let from = duckedFrom, let to = duckedTo else { return }
        duckedFrom = nil
        duckedTo = nil
        if let now = Self.systemVolume(), abs(now - to) <= 2 { Self.setSystemVolume(from) }
    }
}
