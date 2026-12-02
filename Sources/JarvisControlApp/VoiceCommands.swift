import AppKit
import JarvisCore
import JarvisDictation

/// Voice commands: a finished utterance → the Rust router (`jarvis-route`, bundled in
/// the app) → a typed action → done on this Mac. The router only *decides*; this file
/// is the one place that *acts*. Destructive actions (quit an app, restart, shut down,
/// log out) always ask first.
@MainActor
final class VoiceCommands {
    /// One line for the overlay, e.g. "Opened Spotify" or "Not a command: …".
    var onFeedback: ((String) -> Void)?
    /// "Jarvis, pause": stop listening until resumed (⌃⌥P or the menu).
    var onPause: (() -> Void)?
    private let injector: TextInjector
    /// After "go to Brave": the app that must be in front before Jarvis clicks anything, so a
    /// chained "… and play music" never clicks in the app you just left.
    private var expectedFront: (name: String, url: URL?, until: Date)?
    /// The sentence being handled, for the capture log.
    private var heard = ""
    /// After "new tab" in a browser: the next sentence is a search (until this time).
    private var awaitingSearchUntil = Date.distantPast
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.brave.Browser", "com.google.Chrome", "org.mozilla.firefox",
        "company.thebrowser.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]
    private var frontBrowser: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier.map(Self.browsers.contains) ?? false
    }

    init(injector: TextInjector) {
        self.injector = injector
        // A browser coming to the front: have it build its accessibility tree now ("play video 2" needs it).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier, Self.browsers.contains(id) else { return }
            PageVideos.warmUp(pid: app.processIdentifier)
        }
    }

    func run(_ utterance: String) {
        let text = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        // Stray noise ("." or a single sound) is not a command: ignore it silently.
        guard text.filter(\.isLetter).count >= 2 else { return }
        heard = text
        if isPausePhrase(text) {
            CommandLog.write(text, "OK", "Paused listening")
            onPause?()
            return
        }
        if let key = mediaKey(text) {
            pressMediaKey(key.code)
            CommandLog.write(text, "OK", key.message)
            onFeedback?(key.message)
            sound("Pop")
            return
        }
        if let mute = muteChange(text) {
            appleScript("set volume output muted \(mute)")
            CommandLog.write(text, "OK", mute ? "Muted" : "Unmuted")
            onFeedback?(mute ? "Sound muted" : "Sound on")
            sound("Pop")
            return
        }
        if let level = volumeLevel(text) {
            appleScript("set volume output volume \(level)")
            CommandLog.write(text, "OK", "Volume \(level)%")
            onFeedback?("Volume \(level)%")
            sound("Pop")
            return
        }
        if let delta = volumeChange(text) {
            changeVolume(by: delta)
            return
        }
        if let shortcut = Self.windowShortcut(text) {
            // "Close tab" only ever acts on a browser: elsewhere ⌘W would close a document window.
            if shortcut.message == "Close tab", !frontBrowser {
                CommandLog.write(text, "FAILED", "close tab: front app is not a browser")
                onFeedback?("Close tab only works in a browser")
                sound("Basso")
                return
            }
            injector.tapKey(shortcut.key, flags: .maskCommand)
            CommandLog.write(text, "OK", shortcut.message)
            if shortcut.key == 17, frontBrowser {
                // A new tab in a browser: whatever you say next is a search.
                awaitingSearchUntil = Date().addingTimeInterval(45)
                onFeedback?("New tab: say “search for …”")
            } else {
                onFeedback?(shortcut.message)
            }
            sound("Pop")
            return
        }
        let apps = InstalledApps.scan()
        Task.detached {
            let result = Self.route(Self.withoutAppWord(text), apps: Array(apps.keys))
            await MainActor.run { self.handle(result, utterance: text, apps: apps) }
        }
    }

    // MARK: Volume in everyday words ("reduce the sound", "a little louder", "lower the volume by 20")

    /// +/- percentage points, or nil. Every word in the sentence must be a known volume word, so a
    /// longer sentence that happens to contain "volume" or "louder" never changes anything.
    private func volumeChange(_ text: String) -> Int? {
        let ws = cleaned(text).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard (1...9).contains(ws.count) else { return nil }
        let down: Set<String> = ["reduce", "lower", "decrease", "down", "quieter", "softer", "less", "lesser", "low", "reduced", "lowered"]
        let up: Set<String> = ["increase", "raise", "up", "louder", "higher", "more", "increased", "raised", "high"]
        let small: Set<String> = ["little", "bit", "slightly", "slight", "tiny"]
        let glue: Set<String> = ["the", "a", "volume", "sound", "audio", "it", "please", "turn", "make", "by", "percent", "of",
                                 "bit", "little", "slightly", "slight", "tiny", "some", "just", "can", "you", "to", "music", "my"]
        guard ws.allSatisfy({ down.contains($0) || up.contains($0) || glue.contains($0) || Int($0) != nil }) else { return nil }
        let goesDown = ws.contains { down.contains($0) }, goesUp = ws.contains { up.contains($0) }
        guard goesDown != goesUp else { return nil }
        // Needs a volume word, unless it's "louder" / "quieter" / "softer" by itself.
        guard ws.contains(where: { ["volume", "sound", "audio", "louder", "quieter", "softer", "music"].contains($0) }) else { return nil }
        var step = ws.contains(where: { small.contains($0) }) ? 5 : 10
        if let n = ws.compactMap({ Int($0) }).first, (0...100).contains(n) {
            // "reduce the volume TO 30" is a target level; "… BY 30" (or just "… 30") is a change.
            if ws.contains("to") {
                if let at = ws.firstIndex(of: "to"), ws.index(after: at) < ws.endIndex, Int(ws[ws.index(after: at)]) == n { return Int.min + n }
            }
            step = n
        }
        return goesDown ? -step : step
    }

    /// "mute", "mute the sound", "unmute" (the Mac's sound). "Mute Jarvis" is a different command: it pauses Jarvis.
    private func muteChange(_ text: String) -> Bool? {
        let ws = cleaned(text).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard (1...5).contains(ws.count), !ws.contains("jarvis") else { return nil }
        let glue: Set<String> = ["the", "sound", "volume", "audio", "it", "please", "my", "mac", "system", "music", "all"]
        let verbs = ws.filter { !glue.contains($0) }
        if verbs == ["mute"] { return true }
        if verbs == ["unmute"] || verbs == ["un", "mute"] { return false }
        return nil
    }

    /// "max volume", "full volume", "half volume", "minimum volume": a named level (0 / 50 / 100).
    private func volumeLevel(_ text: String) -> Int? {
        let ws = cleaned(text).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard (2...6).contains(ws.count) else { return nil }
        let levels: [String: Int] = ["max": 100, "maximum": 100, "full": 100, "highest": 100, "half": 50, "min": 0, "minimum": 0, "lowest": 0]
        let glue: Set<String> = ["volume", "sound", "audio", "the", "set", "to", "at", "it", "please", "turn", "make", "my", "up", "down"]
        let found = ws.compactMap { levels[$0] }
        guard found.count == 1, ws.contains(where: { ["volume", "sound", "audio"].contains($0) }),
              ws.allSatisfy({ levels[$0] != nil || glue.contains($0) }) else { return nil }
        return found[0]
    }

    // MARK: Music / media keys ("next song", "previous track", "pause the music")

    private func mediaKey(_ text: String) -> (code: Int32, message: String)? {
        let ws = cleaned(text).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard (1...5).contains(ws.count), !ws.contains("jarvis") else { return nil }
        let things: Set<String> = ["song", "songs", "track", "music", "video", "one", "audio", "playing", "it", "that"]
        let glue: Set<String> = ["the", "a", "this", "to", "please", "go", "skip", "again", "now"]
        let rest = ws.filter { !glue.contains($0) }
        // "resume" / "continue" on their own mean "play".
        if rest.count == 1, ["resume", "continue"].contains(rest[0]) { return (16, "Play / pause") }
        guard rest.count == 2, things.contains(rest[1]) else { return nil }
        switch rest[0] {
        case "next": return (17, "Next song")           // NX_KEYTYPE_NEXT
        case "previous", "last", "back": return (18, "Previous song") // NX_KEYTYPE_PREVIOUS
        case "pause", "stop", "resume", "continue", "play", "start": return (16, "Play / pause") // NX_KEYTYPE_PLAY
        default: return nil
        }
    }

    /// Presses a media key (the ones on the keyboard's F-row): the app that is playing responds.
    private func pressMediaKey(_ code: Int32) {
        for down in [true, false] {
            let state = down ? 0xA00 : 0xB00
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state)),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: Int((code << 16) | Int32(state)), data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private func changeVolume(by delta: Int) {
        if delta < Int.min / 2 { // encoded "to N": set the level directly
            let level = delta - Int.min
            appleScript("set volume output volume \(level)")
            CommandLog.write(heard, "OK", "Volume \(level)%")
            onFeedback?("Volume \(level)%")
            sound("Pop")
            return
        }
        appleScript("""
        set v to (output volume of (get volume settings)) + (\(delta))
        if v > 100 then set v to 100
        if v < 0 then set v to 0
        set volume output volume v
        """)
        let msg = delta < 0 ? "Volume down" : "Volume up"
        CommandLog.write(heard, "OK", "\(msg) \(abs(delta))")
        onFeedback?(msg)
        sound("Pop")
    }

    /// The WHOLE sentence must be one of these ("Hey Jarvis" / "Jarvis" in front is ignored).
    private func isPausePhrase(_ text: String) -> Bool {
        let t = cleaned(text).lowercased().trimmingCharacters(in: CharacterSet.letters.inverted)
        let phrases: Set<String> = ["pause", "pause jarvis", "pause listening", "pause listening jarvis", "stop listening",
                                    "stop listening jarvis", "mute jarvis", "go to sleep", "go to sleep jarvis",
                                    "jarvis pause", "jarvis go to sleep"]
        return phrases.contains(t)
    }

    // MARK: New tab / new window (exact phrases only, sent to the app in front)

    /// Not part of the router's frozen catalogue: a tiny separate layer. The WHOLE sentence
    /// must be one of these phrases (optionally with "please" / "Jarvis" around it), so a
    /// longer sentence that merely contains "new tab" never triggers anything.
    private nonisolated static func windowShortcut(_ text: String) -> (key: CGKeyCode, message: String)? {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty && !["please", "jarvis", "hey", "yeah", "yes", "okay", "ok", "so", "now", "just", "then", "and", "um", "uh"].contains($0) }
            .joined(separator: " ")
        switch words {
        case "new tab", "open new tab", "open a new tab", "open the new tab", "open another tab", "another tab", "new tab please":
            return (17, "New tab") // T
        case "new window", "open new window", "open a new window", "open another window":
            return (45, "New window") // N
        case "close tab", "close this tab", "close the tab", "close current tab", "close the current tab", "close that tab":
            return (13, "Close tab") // W
        default:
            return nil
        }
    }

    /// "open YouTube app" / "launch the Notes application" → "open YouTube" / "launch the Notes":
    /// the router knows app names, not the word "app". Apps are tried before websites.
    private nonisolated static func withoutAppWord(_ text: String) -> String {
        var t = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,…"))
        for tail in [" application", " app"] where t.lowercased().hasSuffix(tail) {
            t = String(t.dropLast(tail.count))
            break
        }
        return t
    }

    // MARK: Routing (runs the bundled jarvis-route; ~10 ms)

    private nonisolated static func route(_ text: String, apps: [String]) -> [String: Any]? {
        guard let exe = Bundle.main.url(forAuxiliaryExecutable: "jarvis-route") else {
            NSLog("Jarvis: jarvis-route missing from the app bundle")
            return nil
        }
        let p = Process()
        p.executableURL = exe
        // No routines yet (an empty list, not the CLI's demo routines).
        p.arguments = ["--apps", apps.filter { !$0.contains(",") }.joined(separator: ","), "--routines", "", text]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { NSLog("Jarvis: jarvis-route failed: \(error)"); return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let line = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return line["resolution"] as? [String: Any]
    }

    private func handle(_ resolution: [String: Any]?, utterance: String, apps: [String: URL]) {
        guard let resolution else { onFeedback?("Command router unavailable"); return }
        NSLog("Jarvis: command “\(utterance)” → \(resolution)")
        if let r = resolution["Action"] as? [String: Any],
           let action = r["action"] as? [String: Any],
           let (kind, value) = action.first.map({ ($0.key, $0.value as? [String: Any] ?? [:]) }) as (String, [String: Any])? {
            awaitingSearchUntil = .distantPast
            perform(kind, value, apps: apps)
        } else if let a = resolution["Ambiguous"] as? [String: Any] {
            let c = (a["candidates"] as? [String] ?? []).joined(separator: " or ")
            CommandLog.write(heard, "AMBIGUOUS", c)
            onFeedback?("Which one? \(c)")
            sound("Basso")
        } else {
            if let name = websiteName(utterance) { search(name, openTopResult: true); return }
            if let query = searchQuery(utterance) { search(query); return }
            if let target = screenTarget(utterance) { screenClick(target); return }
            if tryChain(utterance, apps: apps) { return }
            // "open W3 schools" (not an installed app) while a browser is in front: open that website.
            if frontBrowser, (resolution["Unknown"] as? [String: Any])?["reason"] as? String == "NoMatch",
               let name = bareOpenName(utterance) { search(name, openTopResult: true); return }
            let u = resolution["Unknown"] as? [String: Any]
            let hint = u?["hint"] as? String
            CommandLog.write(heard, "NOT_A_COMMAND", "\(u?["reason"] ?? "")")
            onFeedback?(hint ?? "Not a command: “\(utterance)”")
            sound("Basso")
        }
    }

    // MARK: Search by voice

    private static let leadFillers: Set<String> = ["just", "please", "yeah", "yes", "okay", "ok", "so", "now", "then",
                                                    "and", "jarvis", "hey", "um", "uh"]

    /// Sentence without leading punctuation/filler words ("Yeah, just open …" → "open …").
    private func cleaned(_ utterance: String) -> String {
        var words = utterance.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        func core(_ w: String) -> String { w.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted) }
        while let w = words.first, core(w).isEmpty || Self.leadFillers.contains(core(w)) { words.removeFirst() }
        return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,…"))
    }

    /// A search only when you SAY so: "search for X", "find X", "look up X", "google X" at the start of
    /// the sentence. Nothing else is ever typed into a page (typing needs the word "type").
    private func searchQuery(_ utterance: String) -> String? {
        let t = cleaned(utterance), lower = t.lowercased()
        let prefixes = ["search the web for ", "search the internet for ", "search online for ", "search for ",
                        "look up ", "look for ", "find ", "google ", "search "]
        for p in prefixes where lower.hasPrefix(p) {
            let q = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            return q.isEmpty ? nil : q
        }
        return nil
    }

    /// "open W3 schools website", "go to Wikipedia site": the site's name → its top search result.
    /// Pulls a site name out of: "open W3 schools website", "go to website Outlook", "open the
    /// Outlook site", "visit Wikipedia". `needWord` = the sentence must say "website"/"site"/"page".
    private func siteName(_ utterance: String, needWord: Bool) -> String? {
        var words = cleaned(utterance).split(separator: " ").map(String.init)
        let low = { (w: String) in w.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted) }
        // lead: open | go to | take me to | visit | launch
        if words.count >= 3, ["go", "take"].contains(low(words[0])), ["to"].contains(low(words[1])) || low(words[1]) == "me" {
            words.removeFirst(low(words[0]) == "take" ? 3 : 2)
        } else if let w = words.first, ["open", "visit", "launch"].contains(low(w)) {
            words.removeFirst()
        } else { return nil }
        var sawWord = false
        let siteWords: Set<String> = ["website", "site", "webpage", "homepage", "page"]
        let fillers: Set<String> = ["the", "a", "my", "web", "web-site"]
        while let w = words.first, siteWords.contains(low(w)) || fillers.contains(low(w)) {
            if siteWords.contains(low(w)) { sawWord = true }
            words.removeFirst()
        }
        while let w = words.last, siteWords.contains(low(w)) || low(w) == "web" {
            if siteWords.contains(low(w)) { sawWord = true }
            words.removeLast()
        }
        let banned: Set<String> = ["and", "or", "then", "it", "this", "that", "them"]
        guard !needWord || sawWord, (1...5).contains(words.count),
              !words.contains(where: { banned.contains(low($0)) }) else { return nil }
        return words.joined(separator: " ")
    }

    private func websiteName(_ utterance: String) -> String? { siteName(utterance, needWord: true) }

    /// The address of the top web result, fetched directly (so no "Redirect Notice" page in between).
    private nonisolated static func topResult(for query: String) async -> URL? {
        guard let endpoint = URL(string: "https://html.duckduckgo.com/html/") else { return nil }
        var req = URLRequest(url: endpoint, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let enc = query.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
        req.httpBody = "q=\(enc)".data(using: .utf8)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: data, encoding: .utf8),
              let re = try? NSRegularExpression(pattern: "class=\"result__a\" href=\"([^\"]+)\""),
              let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else { return nil }
        var link = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
        if link.hasPrefix("//") { link = "https:" + link }
        // DuckDuckGo's redirect form: …/l/?uddg=<encoded target>
        if let comps = URLComponents(string: link), let target = comps.queryItems?.first(where: { $0.name == "uddg" })?.value { link = target }
        guard let url = URL(string: link), url.scheme == "https", let host = url.host, !host.hasSuffix("duckduckgo.com") else { return nil }
        return url
    }

    private func openSite(_ url: URL?, query: String, newTabOpen: Bool) {
        guard let url else {
            CommandLog.write(heard, "FAILED", "no result for \(query)")
            onFeedback?("Couldn't find \(query)")
            sound("Basso")
            return
        }
        if frontBrowser {
            if !newTabOpen { injector.tapKey(17, flags: .maskCommand) }
            DispatchQueue.main.asyncAfter(deadline: .now() + (newTabOpen ? 0 : 0.5)) { [injector] in
                injector.pasteToFrontApp(url.absoluteString)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { injector.tapKey(36) }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
        CommandLog.write(heard, "OK", "Opened \(url.host ?? url.absoluteString)")
        onFeedback?("Opening \(url.host ?? query)")
        sound("Pop")
    }

    /// Known mis-hearings of names → what you meant. Add one per real mistake seen in the log.
    private static let spellingFixes: [(String, String)] = [
        ("wt schools", "W3 Schools"), ("w three schools", "W3 Schools"), ("w 3 schools", "W3 Schools"),
        ("w3 school", "W3 Schools"), ("clot skills", "Claude skills"),
    ]

    private func fixSpelling(_ text: String) -> String {
        var t = text
        for (wrong, right) in Self.spellingFixes {
            t = t.replacingOccurrences(of: wrong, with: right, options: [.caseInsensitive])
        }
        return t
    }

    /// "open W3 schools": a short name after "open" that the router didn't know as an app.
    private func bareOpenName(_ utterance: String) -> String? { siteName(utterance, needWord: false) }

    // MARK: Click something you can see ("play Dada Dhamaka", "click Sign in")

    /// "play X", "click X", "click on X", "select X": X is text to find on screen.
    private func screenTarget(_ utterance: String) -> String? {
        var words = cleaned(utterance).split(separator: " ").map(String.init)
        let low = { (w: String) in w.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted) }
        guard let first = words.first.map(low) else { return nil }
        if ["play", "click", "select", "press", "tap"].contains(first) {
            words.removeFirst()
        } else if words.count <= 4, words.contains(where: { ["video", "videos"].contains(low($0)) }),
                  Self.ordinal(words.joined(separator: " ")) != nil {
            // "the second video", "video 2", "last video": a position on its own means "play it".
            return words.joined(separator: " ")
        } else { return nil }
        // Skip glue words, and the trailing "… song and play" / "… on YouTube".
        let glue: Set<String> = ["on", "the", "video", "song", "named", "called", "titled", "that", "is", "button", "link", "a", "this"]
        while let w = words.first, glue.contains(low(w)) { words.removeFirst() }
        while let w = words.last, ["play", "song", "video", "youtube", "and", "on", "please", "now"].contains(low(w)) { words.removeLast() }
        let target = words.joined(separator: " ")
        return (1...8).contains(words.count) && !target.isEmpty ? fixSpelling(target) : nil
    }

    /// "1", "first", "2nd", "number three" → 1…10; "last" → -1. Nil if it isn't a position.
    private nonisolated static func ordinal(_ target: String) -> Int? {
        let names = ["first": 1, "1st": 1, "one": 1, "second": 2, "2nd": 2, "two": 2, "third": 3, "3rd": 3, "three": 3,
                     "fourth": 4, "4th": 4, "four": 4, "fifth": 5, "5th": 5, "five": 5, "sixth": 6, "six": 6,
                     "seventh": 7, "seven": 7, "eighth": 8, "eight": 8, "ninth": 9, "nine": 9, "tenth": 10, "ten": 10, "last": -1]
        let ws = target.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let filler: Set<String> = ["video", "videos", "number", "no", "one", "the", "a", "item", "result", "link", "song", "thing"]
        var found: Int?
        for w in ws {
            if let n = names[w], !(w == "one" && ws.count > 1 && found != nil) { found = found ?? n }
            else if let n = Int(w), (1...30).contains(n) { found = found ?? n }
            else if !filler.contains(w) { return nil } // some other word: it's a title, not a position
        }
        return found
    }

    /// "play video 2": click the 2nd visible video, in reading order.
    private func playVideo(number n: Int) {
        onFeedback?("Looking at the videos on screen…")
        Task {
            guard await frontIsReady() else { return }
            let items = await PageVideos.visible()
            guard !items.isEmpty else {
                CommandLog.write(heard, "FAILED", "no videos found on this page")
                onFeedback?("I can't see numbered videos here: say the title")
                sound("Basso")
                return
            }
            let index = n == -1 ? items.count - 1 : n - 1
            guard items.indices.contains(index) else {
                CommandLog.write(heard, "FAILED", "video \(n) requested, \(items.count) visible")
                onFeedback?("I only see \(items.count) videos")
                sound("Basso")
                return
            }
            let it = items[index]
            // Click inside the thumbnail's upper-left area, away from badges and the menu button.
            ScreenClick.post(clickAt: CGPoint(x: it.frame.minX + min(it.frame.width * 0.4, 120), y: it.frame.minY + min(it.frame.height * 0.4, 60)))
            let label = n == -1 ? "last video" : "video \(n)"
            CommandLog.write(heard, "OK", "Clicked \(label) of \(items.count): \(it.title.prefix(60))")
            onFeedback?("Playing \(label)")
            sound("Pop")
        }
    }

    private func screenClick(_ target: String) {
        // "the second video", "the first one", "the top left": a position, not a title. Jarvis finds
        // words on screen, so it must not guess: ask for the title instead of clicking the word "second".
        let positional: Set<String> = ["first", "second", "third", "fourth", "fifth", "sixth", "last", "next", "previous",
                                       "one", "two", "three", "four", "five", "top", "bottom", "left", "right", "middle",
                                       "1st", "2nd", "3rd", "4th", "5th", "it", "this", "that", "thing", "result", "item"]
        if let n = Self.ordinal(target) { playVideo(number: n); return }
        let ws = target.lowercased().components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
        if ws.allSatisfy({ positional.contains($0) }) {
            CommandLog.write(heard, "REFUSED", "position, not a title: “\(target)”")
            onFeedback?("Say the title, e.g. “play Dada Dhamaka”")
            sound("Basso")
            return
        }
        if ScreenClick.isBlocked(target) {
            CommandLog.write(heard, "REFUSED", "won't click “\(target)” by voice")
            onFeedback?("I won't click that by voice")
            sound("Basso")
            return
        }
        guard ScreenClick.hasPermission else {
            ScreenClick.requestPermission()
            Permissions.openSettings("Privacy_ScreenCapture")
            CommandLog.write(heard, "FAILED", "Screen Recording permission needed")
            onFeedback?("Allow Screen Recording for Jarvis, then say it again")
            sound("Basso")
            return
        }
        onFeedback?("Looking for “\(target)”…")
        Task {
            guard await frontIsReady() else { return }
            let outcome = await ScreenClick.click(target)
            switch outcome {
            case .clicked(let t): CommandLog.write(heard, "OK", "Clicked “\(t)” on screen"); onFeedback?("Clicked “\(t)”"); sound("Pop")
            case .notFound: CommandLog.write(heard, "FAILED", "“\(target)” not found on screen"); onFeedback?("Can't see “\(target)” on screen"); sound("Basso")
            case .failed(let why): CommandLog.write(heard, "FAILED", why); onFeedback?(why); sound("Basso")
            }
        }
    }

    /// True when it's safe to click: either no app switch is pending, or the app you asked for is now
    /// in front (waits up to 3 s for it). Otherwise nothing is clicked: the click would land in
    /// whatever app is still in front, e.g. on a Delete button in Mail.
    private func frontIsReady() async -> Bool {
        guard let want = expectedFront, Date() < want.until else { expectedFront = nil; return true }
        for _ in 0..<15 {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.localizedName == want.name || (want.url != nil && front?.bundleURL == want.url) {
                expectedFront = nil
                return true
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        expectedFront = nil
        CommandLog.write(heard, "REFUSED", "\(want.name) didn't come to the front, so nothing was clicked")
        onFeedback?("\(want.name) isn't in front, so I didn't click")
        sound("Basso")
        return false
    }

    // MARK: Chained commands ("go to Brave, open a new tab and open W3 schools")

    private enum Plan { case ok, destructive, no }

    /// Splits at "and"/"then"/a new command verb. A search keeps the rest of the sentence as its text.
    private nonisolated static func splitChain(_ text: String) -> [String] {
        let verbs = "open|go to|switch to|close|search|find|look up|google|volume|set|launch|start|quit|type|play"
        guard let re = try? NSRegularExpression(pattern: "(?:,\\s*)?\\b(?:and then|and|then)\\b\\s*(?=\\b(?:\(verbs)|new tab|new window)\\b)|(?:,\\s*)?(?=\\b(?:\(verbs))\\b)|(?:,\\s*)?(?=\\b(?:the\\s+)?(?:first|second|third|fourth|fifth|last|\\d+(?:st|nd|rd|th)?)\\s+(?:video|one)\\b|\\bvideo\\s+(?:number\\s+)?\\d+\\b)",
                                                options: [.caseInsensitive]) else { return [text] }
        let ns = text as NSString
        var parts: [String] = []
        var curStart = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let loc = m.range.location, end = loc + m.range.length
            if loc <= curStart { curStart = max(curStart, end); continue }
            let rest = ns.substring(from: curStart).lowercased()
            if ["search", "find", "look up", "look for", "google"].contains(where: { rest.hasPrefix($0) }) { break }
            parts.append(ns.substring(with: NSRange(location: curStart, length: loc - curStart)))
            curStart = end
        }
        parts.append(ns.substring(from: curStart))
        // A cut can leave a lone "play" / "the": glue it back onto what follows ("play" + "the" + "last video").
        var merged: [String] = []
        var carry = ""
        for raw in parts.map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,…")) }) where !raw.isEmpty {
            let t = carry.isEmpty ? raw : carry + " " + raw
            if ["the", "play", "play the", "a"].contains(t.lowercased()) { carry = t } else { merged.append(t); carry = "" }
        }
        if !carry.isEmpty { merged.append(carry) }
        return merged
    }

    private func plan(_ part: String, apps: [String: URL]) -> Plan {
        if Self.windowShortcut(part) != nil || mediaKey(part) != nil || volumeChange(part) != nil
            || volumeLevel(part) != nil || muteChange(part) != nil { return .ok }
        if let r = Self.route(part, apps: Array(apps.keys))?["Action"] as? [String: Any] {
            let kind = (r["action"] as? [String: Any])?.keys.first ?? ""
            if r["destructive"] as? Bool == true || kind == "QuitApp" || kind == "Power" { return .destructive }
            return kind == "TypeText" || kind == "RunRoutine" ? .no : .ok
        }
        return websiteName(part) != nil || searchQuery(part) != nil || bareOpenName(part) != nil
            || screenTarget(part) != nil ? .ok : .no
    }

    /// Runs the parts one after another, only if EVERY part is a safe command.
    private func tryChain(_ utterance: String, apps: [String: URL]) -> Bool {
        let parts = Self.splitChain(cleaned(utterance))
        guard parts.count >= 2 else { return false }
        for part in parts {
            switch plan(part, apps: apps) {
            case .ok: continue
            case .destructive:
                CommandLog.write(heard, "REFUSED", "chain contains a quit/power command: say it on its own")
                onFeedback?("Say quit / restart / shut down on its own, not in a chain")
                sound("Basso")
                return true
            case .no: return false
            }
        }
        CommandLog.write(heard, "CHAIN", parts.joined(separator: " | "))
        for (i, part) in parts.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.6) {
                MainActor.assumeIsolated { self.run(part) }
            }
        }
        return true
    }

    private func search(_ rawQuery: String, openTopResult: Bool = false) {
        let query = fixSpelling(rawQuery)
        if openTopResult {
            let newTabOpen = Date() < awaitingSearchUntil
            awaitingSearchUntil = .distantPast
            onFeedback?("Opening \(query)…")
            Task.detached {
                let url = await Self.topResult(for: query)
                await MainActor.run { self.openSite(url, query: query, newTabOpen: newTabOpen) }
            }
            return
        }
        let newTabAlreadyOpen = Date() < awaitingSearchUntil
        awaitingSearchUntil = .distantPast
        let enc = query.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
        // "I'm Feeling Lucky": jumps straight to the top result (the site itself).
        let lucky = openTopResult ? "&btnI=1" : ""
        let urlString = "https://www.google.com/search?q=\(enc)\(lucky)"
        if frontBrowser {
            // Type it into the address bar of a (new) tab.
            let wait = newTabAlreadyOpen ? 0.0 : 0.5
            if !newTabAlreadyOpen { injector.tapKey(17, flags: .maskCommand) }
            let text = openTopResult ? urlString : query
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [injector] in
                injector.pasteToFrontApp(text)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { injector.tapKey(36) } // Return
            }
        } else if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
        let msg = openTopResult ? "Opening \(query)" : "Searching: \(query)"
        CommandLog.write(heard, "OK", msg)
        onFeedback?(msg)
        sound("Pop")
    }

    // MARK: Actions

    private func perform(_ kind: String, _ v: [String: Any], apps: [String: URL]) {
        switch kind {
        case "OpenApp", "SwitchApp":
            guard let name = v["name"] as? String, let url = apps[name] else { return fail("App not found") }
            expectedFront = (name, url, Date().addingTimeInterval(8))
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
                if let error { NSLog("Jarvis: open \(name) failed: \(error)") }
            }
            done(kind == "OpenApp" ? "Opening \(name)" : "Switching to \(name)")

        case "QuitApp":
            guard let name = v["name"] as? String else { return fail("App not found") }
            let running = NSWorkspace.shared.runningApplications.filter {
                $0.bundleURL == apps[name] || $0.localizedName == name
            }
            guard !running.isEmpty else { return fail("\(name) isn't running") }
            guard ask("Quit \(name)?", button: "Quit") else { return fail("Cancelled") }
            running.forEach { $0.terminate() }
            done("Quitting \(name)")

        case "SetVolume":
            guard let level = v["level"] as? Int else { return fail("Bad volume") }
            appleScript("set volume output volume \(level)")
            done("Volume \(level)%")

        case "ChangeVolume":
            let step = v["step"] as? Int ?? 10
            let sign = (v["direction"] as? String) == "Down" ? "-" : "+"
            appleScript("set volume output volume ((output volume of (get volume settings)) \(sign) \(step))")
            done(sign == "+" ? "Volume up" : "Volume down")

        case "SearchWeb":
            // The router builds the URL from an allowlisted template; anything else is refused.
            guard let s = v["url"] as? String, let url = URL(string: s), url.scheme == "https" else { return fail("Bad search") }
            NSWorkspace.shared.open(url)
            done("Searching \(v["query"] as? String ?? "")")

        case "OpenFolder":
            let dirs: [String: FileManager.SearchPathDirectory] =
                ["Downloads": .downloadsDirectory, "Documents": .documentDirectory, "Desktop": .desktopDirectory]
            guard let f = v["folder"] as? String, let d = dirs[f],
                  let url = FileManager.default.urls(for: d, in: .userDomainMask).first else { return fail("Folder not found") }
            NSWorkspace.shared.open(url)
            done("Opening \(f)")

        case "TypeText":
            guard let text = v["text"] as? String else { return }
            injector.pasteToFrontApp(text)
            done("Typed")

        case "Power":
            let a = v["action"] as? String ?? ""
            let (question, button, script): (String, String, String) = switch a {
            case "Restart": ("Restart this Mac?", "Restart", "restart")
            case "ShutDown": ("Shut down this Mac?", "Shut Down", "shut down")
            case "LogOut": ("Log out?", "Log Out", "log out")
            default: ("", "", "")
            }
            guard !script.isEmpty else { return fail("Unknown power action") }
            // Always confirmed, whatever the router says.
            guard ask(question, button: button) else { return fail("Cancelled") }
            appleScript("tell application \"System Events\" to \(script)")
            done(button)

        default:
            // RunRoutine: no routines exist yet, so the router never returns it.
            fail("Not supported yet")
        }
    }

    // MARK: Helpers

    private func done(_ msg: String) { CommandLog.write(heard, "OK", msg); onFeedback?(msg); sound("Pop") }
    private func fail(_ msg: String) { CommandLog.write(heard, "FAILED", msg); onFeedback?(msg); sound("Basso") }

    private func sound(_ name: String) { NSSound(named: NSSound.Name(name))?.play() }

    private func ask(_ question: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = "Jarvis heard a voice command that needs your confirmation."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: button)
        alert.buttons[0].keyEquivalent = "\r" // Return = Cancel: the safe default
        alert.buttons[1].keyEquivalent = ""
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func appleScript(_ source: String) {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("Jarvis: AppleScript failed: \(error)") }
    }
}

/// A private, local record of every spoken command and what Jarvis did with it:
/// ~/Library/Application Support/Jarvis Control/commands.log. Never leaves this Mac.
enum CommandLog {
    static let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppIdentity.control.supportFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("commands.log")
    }()

    static func write(_ heard: String, _ outcome: String, _ detail: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))\t\(outcome)\t\(heard)\t\(detail)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

/// Apps installed in the usual places: name ("Spotify") → bundle URL.
enum InstalledApps {
    static func scan() -> [String: URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications",
                    "/System/Applications/Utilities", "\(home)/Applications"]
        var apps: [String: URL] = [:]
        // Also the app folders browsers create for installed web apps ("Brave Browser Apps.localized",
        // "Chrome Apps.localized" …), one level down.
        var all = dirs
        for dir in dirs {
            for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !item.hasSuffix(".app")
                && (item.hasSuffix(".localized") || item.contains(" Apps")) {
                all.append(dir + "/" + item)
            }
        }
        for dir in all {
            for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
                let name = String(item.dropLast(4))
                if apps[name] == nil { apps[name] = URL(fileURLWithPath: dir).appendingPathComponent(item) }
            }
        }
        apps["Finder"] = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        return apps
    }
}
