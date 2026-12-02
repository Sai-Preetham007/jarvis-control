import Foundation

/// The spoken command that moves dictation to another app: "Switch typing to Slack",
/// "Switch typing over to Google Chrome". The phrase itself is never typed.
///
/// Dictation is locked to the app it started in. Only this command (or starting a new
/// dictation) changes the target, so switching windows while you talk never moves the text.
public enum SwitchPhrase {
    public enum Result: Equatable, Sendable {
        /// No switch command in the text.
        case none
        /// The command has started but isn't complete or confirmed yet (the app name may
        /// still be coming, or the result isn't final). Hold back `before`'s successors.
        case pending(before: String)
        /// A confirmed switch. `before` is typed to the old app, `app` is the running app's
        /// name as given in `apps`, `after` is what follows the command (for the new app).
        case switchTo(before: String, app: String, after: String)
        /// The command was complete but no running app matches the spoken name.
        case unknownApp(before: String, spoken: String, after: String)
    }

    /// "switch typing to", "switch typing over to", "switch the typing to".
    static let pattern = try! NSRegularExpression(
        pattern: #"\bswitch\s+(?:the\s+)?typing\s+(?:over\s+)?(?:to\s+)?"#,
        options: [.caseInsensitive]
    )
    /// Just the start of the command, used to hide it while it's still being spoken.
    static let started = try! NSRegularExpression(
        pattern: #"\bswitch\s+(?:the\s+)?typing\b"#,
        options: [.caseInsensitive]
    )

    /// Longest app name we try, in words ("Visual Studio Code" = 3).
    static let maxNameWords = 4

    /// Looks at the first switch command in `text`.
    ///
    /// - Parameters:
    ///   - apps: names of the running apps the dictation could switch to.
    ///   - isFinal: `text` is locked-in recognizer output. A switch is only carried out on
    ///     final text, because interim guesses can still change ("Google" → "Google Chrome").
    public static func find(in text: String, apps: [String], isFinal: Bool) -> Result {
        let whole = NSRange(text.startIndex..., in: text)
        guard let started = started.firstMatch(in: text, range: whole),
              let startRange = Range(started.range, in: text) else { return .none }
        let before = trimmedEnd(String(text[..<startRange.lowerBound]))

        guard isFinal,
              let full = pattern.firstMatch(in: text, range: whole),
              let fullRange = Range(full.range, in: text) else { return .pending(before: before) }

        // Words after the command, up to the end of the sentence (recognizers add ". " after
        // a short command) and at most `maxNameWords`.
        let rest = text[fullRange.upperBound...]
        let tokens = tokenize(rest)
        var candidates: [Token] = []
        for token in tokens {
            candidates.append(token)
            if token.endsSentence || candidates.count == maxNameWords { break }
        }
        guard !candidates.isEmpty else { return .pending(before: before) }

        // Longest spoken name that matches a running app wins.
        for count in stride(from: candidates.count, through: 1, by: -1) {
            let spoken = candidates.prefix(count).map(\.word).joined(separator: " ")
            if let app = match(spoken, in: apps) {
                let after = afterTokens(rest, consuming: count, in: tokens)
                return .switchTo(before: before, app: app, after: after)
            }
        }
        // Nothing matched: drop the command and the (up to) words that ended the sentence.
        let spoken = candidates.map(\.word).joined(separator: " ")
        return .unknownApp(before: before, spoken: spoken, after: afterTokens(rest, consuming: candidates.count, in: tokens))
    }

    /// The text that is safe to type while a switch command may be in progress: everything
    /// before it. Returns `text` unchanged when there's no command.
    public static func visible(in text: String) -> String {
        guard let m = started.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return text }
        return trimmedEnd(String(text[..<r.lowerBound]))
    }

    // MARK: Matching

    /// Finds the running app the person meant by `spoken` ("chrome" → "Google Chrome").
    /// Exact name first, then a name containing all the spoken words, then a one-letter
    /// slip for names of 5+ letters. Ties go to the shortest name.
    public static func match(_ spoken: String, in apps: [String]) -> String? {
        let key = normalize(spoken)
        guard !key.isEmpty else { return nil }
        if let exact = apps.first(where: { normalize($0) == key }) { return exact }

        let spokenWords = Set(words(of: spoken))
        let containing = apps.filter { app in
            let appWords = Set(words(of: app))
            return !spokenWords.isEmpty && spokenWords.isSubset(of: appWords)
        }
        if let best = containing.min(by: { $0.count < $1.count }) { return best }

        if key.count >= 5 {
            let close = apps.filter { editDistance(normalize($0), key) <= 1 }
            if let best = close.min(by: { $0.count < $1.count }) { return best }
        }
        return nil
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func words(of s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: Tokens

    struct Token: Equatable {
        let word: String
        let range: Range<String.Index>
        /// Followed by . ! ? (the end of a sentence).
        let endsSentence: Bool
    }

    static func tokenize(_ s: Substring) -> [Token] {
        var tokens: [Token] = []
        var i = s.startIndex
        while i < s.endIndex {
            while i < s.endIndex, s[i].isWhitespace || ",".contains(s[i]) { i = s.index(after: i) }
            guard i < s.endIndex else { break }
            let start = i
            while i < s.endIndex, !s[i].isWhitespace, !",.!?".contains(s[i]) { i = s.index(after: i) }
            let wordEnd = i
            var end = wordEnd
            var sentenceEnd = false
            while end < s.endIndex, ",.!?".contains(s[end]) {
                if ".!?".contains(s[end]) { sentenceEnd = true }
                end = s.index(after: end)
            }
            if wordEnd > start { tokens.append(Token(word: String(s[start..<wordEnd]), range: start..<end, endsSentence: sentenceEnd)) }
            i = end // always progresses: a non-space char is either a word char or consumed punctuation
        }
        return tokens
    }

    /// Text after the first `count` tokens, tidied to start a sentence.
    static func afterTokens(_ rest: Substring, consuming count: Int, in tokens: [Token]) -> String {
        guard count <= tokens.count else { return "" }
        let from = count == 0 ? rest.startIndex : tokens[count - 1].range.upperBound
        var tail = String(rest[from...])
        tail = String(tail.drop(while: { $0.isWhitespace || ",.!?:;-".contains($0) }))
        guard let first = tail.first else { return "" }
        return first.uppercased() + tail.dropFirst()
    }

    static func trimmedEnd(_ s: String) -> String {
        var s = s
        while let last = s.last, last.isWhitespace || last == "," { s.removeLast() }
        return s
    }
}
