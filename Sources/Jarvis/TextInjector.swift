import AppKit
import ApplicationServices
import CoreGraphics
import JarvisCore

/// Types text into the app a dictation is *locked to*, by posting synthetic key events.
/// Needs the Accessibility permission.
///
/// Synthetic key events always go to whichever app is frontmost. So the injector never
/// types while another app is in front: the words wait here, and are typed the moment the
/// locked app is frontmost again. Without this, switching apps mid-sentence typed the
/// rest into the wrong app, and the live self-correction sent Backspaces into it too,
/// deleting the user's own text.
@MainActor
final class TextInjector {
    /// Marks our own events so the hotkey monitor can ignore them.
    nonisolated static let eventMarker: Int64 = 0x4A41_5256 // "JARV"

    /// The app text is being typed into.
    struct Target: Equatable {
        let pid: pid_t
        let name: String
    }

    /// One dictation's text for one app.
    private final class Session {
        let target: Target
        /// What we believe is on screen in the target from this dictation.
        var typed = ""
        /// What should be on screen (the live transcript), possibly not typed yet.
        var desired = ""
        /// Paste mode: the whole text, waiting for its app to come to the front.
        var pastePending: String?
        /// The app is in front but nothing there accepts text (a mail list, a button…), so
        /// nothing was sent. Backspace in such a place can delete things.
        var blockedNoTextField = false

        init(target: Target) { self.target = target }

        var hasUndelivered: Bool { pastePending != nil || typed != desired }
    }

    private let source = CGEventSource(stateID: .privateState)
    private var current: Session?
    /// Earlier sessions whose app wasn't in front when they ended (or were switched away from).
    private var held: [Session] = []
    private var lastHoldMessage: String?
    private var observers: [NSObjectProtocol] = []
    private var retryTask: Task<Void, Never>?

    /// Tells the UI when words are waiting for an app ("Holding your words for Notes …"),
    /// and nil when nothing is.
    var onHold: ((String?) -> Void)?

    init() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.appBecameActive(pid) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { self?.appQuit(pid) }
        })
    }

    deinit {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }

    // MARK: - Target

    /// The app that has keyboard focus right now.
    static func frontmostTarget() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return Target(pid: app.processIdentifier, name: app.localizedName ?? "that app")
    }

    /// Start typing a new dictation (or a new segment after "switch typing to …") into
    /// `target`. Words still waiting from an earlier dictation keep waiting for their app.
    func begin(target: Target?) {
        retireCurrent()
        guard let target else { current = nil; reportHold(); return }
        // Anything left over for this very app goes in first, so the order is kept.
        if isFrontmost(target.pid) { flush(pid: target.pid) }
        current = Session(target: target)
        reportHold()
    }

    var currentTarget: Target? { current?.target }

    // MARK: - Voice commands (explicit: always act on the app in front)

    /// Paste into the front app (a search into the address bar). Voice commands only.
    func pasteToFrontApp(_ text: String) {
        guard !text.isEmpty else { return }
        pasteNow(text)
    }

    // MARK: - Typing

    /// Live mode: bring the on-screen text in line with `target` using the fewest
    /// backspaces and keystrokes. This is the in-place self-correction.
    func update(to text: String) {
        guard let current else { return }
        current.desired = text
        if isFrontmost(current.target.pid) { deliver(current) }
        reportHold()
    }

    /// Paste mode: put the whole text in at once through the clipboard, then restore
    /// the clipboard. More reliable in apps that handle synthetic typing badly.
    func paste(_ text: String) {
        guard let current, !text.isEmpty else { return }
        current.pastePending = text
        current.desired = text
        if isFrontmost(current.target.pid) { deliver(current) }
        reportHold()
    }

    // MARK: - Waiting for the locked app

    private func isFrontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func retireCurrent() {
        if let current, current.hasUndelivered { held.append(current) }
        current = nil
    }

    private func appBecameActive(_ pid: pid_t) {
        guard current?.target.pid == pid || held.contains(where: { $0.target.pid == pid }) else { return }
        // Give the app a moment to take keyboard focus before typing into it.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.flush(pid: pid)
        }
    }

    private func appQuit(_ pid: pid_t) {
        held.removeAll { $0.target.pid == pid }
        if current?.target.pid == pid { current = nil }
        reportHold()
    }

    /// Type everything that's been waiting for `pid`, oldest first. Does nothing unless
    /// that app is in front.
    private func flush(pid: pid_t) {
        guard isFrontmost(pid) else { return }
        for session in held where session.target.pid == pid { deliver(session) }
        held.removeAll { $0.target.pid == pid }
        if let current, current.target.pid == pid { deliver(current) }
        reportHold()
    }

    private func reportHold() {
        var waiting = held.filter(\.hasUndelivered).map(\.target.name)
        if let current, current.hasUndelivered, !isFrontmost(current.target.pid) { waiting.append(current.target.name) }
        var unique: [String] = []
        for n in waiting where !unique.contains(n) { unique.append(n) }
        var message = unique.isEmpty ? nil : "Holding your words for \(unique.joined(separator: ", ")). Switch back to type them."
        // In front, but not on a text box: say what to do instead of typing blind.
        if let current, current.hasUndelivered, current.blockedNoTextField, isFrontmost(current.target.pid) {
            message = "Click into a text box in \(current.target.name) to type your words (nothing is typed into lists or buttons)."
        }
        if message != nil { ensureRetrying() }
        guard message != lastHoldMessage else { return }
        lastHoldMessage = message
        onHold?(message)
    }

    // MARK: - Delivery (the target is frontmost)

    private func deliver(_ s: Session) {
        // Never press keys unless the focused thing is a text box. In a list, Backspace
        // deletes the selected item (a mail, a file); some web apps turn letters into commands.
        let hasWork = s.pastePending != nil || !TextDiff.edit(from: s.typed, to: s.desired).isEmpty
        guard hasWork else { return }
        if Self.focusKind(ofPid: s.target.pid) == .notTextInput {
            s.blockedNoTextField = true
            return
        }
        s.blockedNoTextField = false
        if let text = s.pastePending {
            pasteNow(text)
            s.pastePending = nil
            s.typed = text
            return
        }
        let edit = TextDiff.edit(from: s.typed, to: s.desired)
        guard !edit.isEmpty else { return }
        for _ in 0..<edit.backspaces { tapKey(51) } // kVK_Delete
        type(edit.insert)
        s.typed = s.desired
    }

    private func pasteNow(_ text: String) {
        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> NSPasteboardItem? in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        } ?? []
        pb.clearContents()
        pb.setString(text, forType: .string)
        tapKey(9, flags: .maskCommand) // ⌘V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
    }

    // MARK: - Is a text box focused?

    enum FocusKind { case textInput, notTextInput, unknown }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// What has keyboard focus inside the app. `unknown` when the app doesn't say (web pages in
    /// browsers often don't); only a clear "this is not a text box" blocks typing.
    static func focusKind(ofPid pid: pid_t) -> FocusKind {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25) // never hang on an unresponsive app
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unknown }
        let element = focused as! AXUIElement
        var roleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue) == .success,
              let role = roleValue as? String else { return .unknown }
        if textRoles.contains(role) { return .textInput }
        // Custom editors (code editors, rich text) can set the caret even if they aren't a "text field".
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable) == .success, settable.boolValue {
            return .textInput
        }
        if role == "AXWebArea" { return .unknown }
        return .notTextInput
    }

    /// While words are waiting, look again twice a second: the user may click into a text box.
    private func ensureRetrying() {
        guard retryTask == nil else { return }
        retryTask = Task { @MainActor [weak self] in
            while let self, self.hasWaitingWords {
                try? await Task.sleep(for: .milliseconds(500))
                if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { self.flush(pid: pid) }
            }
            self?.retryTask = nil
        }
    }

    private var hasWaitingWords: Bool {
        held.contains(where: \.hasUndelivered) || (current?.hasUndelivered ?? false)
    }

    // MARK: - Low level

    private func type(_ text: String) {
        // CGEvent carries at most ~20 UTF-16 units per event. Chunk on character
        // boundaries so emoji/surrogate pairs are never split.
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            post(keyCode: 0, down: true, unicode: chunk)
            post(keyCode: 0, down: false, unicode: chunk)
            chunk.removeAll()
        }
        for ch in text {
            let units = Array(String(ch).utf16)
            if chunk.count + units.count > 16 { flush() }
            chunk += units
        }
        flush()
    }

    /// A keyboard shortcut for the front app ("new tab" = ⌘T). Voice commands act on the app in
    /// front by definition; this is never used for dictation.
    func tapKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        post(keyCode: code, down: true, flags: flags)
        post(keyCode: code, down: false, flags: flags)
    }

    private func post(keyCode: CGKeyCode, down: Bool, flags: CGEventFlags = [], unicode: [UniChar]? = nil) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { return }
        // Explicit flags: the user may be physically holding the hotkey modifier (⌥),
        // which must not turn our letters into ⌥-characters.
        e.flags = flags
        if let unicode { e.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
        e.setIntegerValueField(.eventSourceUserData, value: Self.eventMarker)
        e.post(tap: .cghidEventTap)
    }
}
