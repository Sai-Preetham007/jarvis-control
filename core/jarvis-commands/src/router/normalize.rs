//! Normalisation: original text → words, each remembering where it came from, so
//! literal payloads (`search … for {query}`, `type {text}`) are cut from the
//! *original* text, never from the normalised form.
//!
//! - Words are separated by Unicode whitespace (ICU / 1.1 rules, `jarvis_core::icu`) and
//!   by punctuation; hyphens and dashes separate words ("log-out" = "log out").
//! - Each word is NFC-normalised and lowercased with Swift's per-scalar mapping
//!   (`jarvis_core::unicode`), and curly apostrophes become `'`.
//! - An apostrophe *inside* a word is kept ("don't"); one at a word edge is treated
//!   as a quotation mark. `"` `“` `”` `„` `«` `»` are quotation marks too. Quote
//!   positions are recorded for the quoted-speech guard.
//! - `%` becomes its own word "percent" ("50%" = "50 percent").

use unicode_normalization::UnicodeNormalization;

use jarvis_core::icu::is_space;
use jarvis_core::unicode::lowercased;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Token {
    /// Normalised word.
    pub word: String,
    /// Byte range in the original text.
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, Clone, Default)]
pub struct Normalized {
    pub tokens: Vec<Token>,
    /// Byte offsets of quotation marks in the original text.
    pub quotes: Vec<usize>,
}

const QUOTE_MARKS: &str = "\"“”„«»";
const APOSTROPHES: &str = "'‘’";
const PUNCTUATION: &str = ",.!?;:()[]{}…—–-/\\*";

fn normalize_word(raw: &str) -> String {
    let nfc: String = raw.nfc().collect();
    lowercased(&nfc)
        .chars()
        .map(|c| if c == '‘' || c == '’' { '\'' } else { c })
        .collect()
}

pub fn tokenize(text: &str) -> Normalized {
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut out = Normalized::default();
    let mut start: Option<usize> = None;

    let flush = |out: &mut Normalized, start: &mut Option<usize>, end: usize| {
        if let Some(s) = start.take() {
            out.tokens.push(Token {
                word: normalize_word(&text[s..end]),
                start: s,
                end,
            });
        }
    };

    for (k, &(i, c)) in chars.iter().enumerate() {
        let next_is_word = chars.get(k + 1).is_some_and(|&(_, n)| n.is_alphanumeric());
        let prev_is_word = k > 0 && chars[k - 1].1.is_alphanumeric();
        if is_space(c) || PUNCTUATION.contains(c) {
            flush(&mut out, &mut start, i);
        } else if QUOTE_MARKS.contains(c) {
            flush(&mut out, &mut start, i);
            out.quotes.push(i);
        } else if APOSTROPHES.contains(c) {
            if prev_is_word && next_is_word && start.is_some() {
                continue; // inside a word: "don't", "what's"
            }
            flush(&mut out, &mut start, i);
            out.quotes.push(i);
        } else if c == '%' {
            flush(&mut out, &mut start, i);
            out.tokens.push(Token {
                word: "percent".into(),
                start: i,
                end: i + 1,
            });
        } else if c == '&' {
            flush(&mut out, &mut start, i);
            out.tokens.push(Token {
                word: "&".into(),
                start: i,
                end: i + 1,
            });
        } else if start.is_none() {
            start = Some(i);
        }
    }
    flush(&mut out, &mut start, text.len());
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(text: &str) -> Vec<String> {
        tokenize(text).tokens.into_iter().map(|t| t.word).collect()
    }

    #[test]
    fn splits_and_normalises() {
        assert_eq!(
            words("Could you open VS Code?"),
            ["could", "you", "open", "vs", "code"]
        );
        assert_eq!(
            words("Set the volume to 50%."),
            ["set", "the", "volume", "to", "50", "percent"]
        );
        assert_eq!(words("Don’t open Spotify"), ["don't", "open", "spotify"]);
        assert_eq!(words("log-out"), ["log", "out"]);
        assert_eq!(words("CAFE\u{301}"), ["café"]);
        assert_eq!(words("open\u{00A0}chrome"), ["open", "chrome"]);
    }

    #[test]
    fn records_quotes_but_not_contractions() {
        assert!(tokenize("The instructor said, 'Open Chrome'.").quotes.len() == 2);
        assert!(tokenize("He wrote “shut down” here").quotes.len() == 2);
        assert!(tokenize("what's up, don't go").quotes.is_empty());
    }

    #[test]
    fn keeps_original_spans() {
        let n = tokenize("type: Hello, World!");
        assert_eq!(n.tokens[1].word, "hello");
        assert_eq!(&"type: Hello, World!"[n.tokens[1].start..], "Hello, World!");
    }
}
