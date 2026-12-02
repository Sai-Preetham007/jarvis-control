import JarvisCore

/// Control's rule for whether a session dictates or runs a command.
public enum ControlModePolicy {
    /// Hotkey: Shift held at press means command. "Hey Jarvis": the wakeRunsCommands setting decides.
    public static func mode(trigger: SessionTrigger, shiftHeld: Bool, wakeRunsCommands: Bool) -> SessionMode {
        switch trigger {
        case .hotkey: return shiftHeld ? .command : .dictation
        case .voice: return wakeRunsCommands ? .command : .dictation
        }
    }
}
