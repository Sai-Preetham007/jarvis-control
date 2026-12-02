//! W3 property-based tests (proptest), over the catalogue v1 positive fixtures.
//!
//! 1. Case, punctuation and filler changes never change a resolution
//!    (non-payload commands: a payload is literal, so its text may change).
//! 2. Random strings never produce a destructive action (and never panic).
//! 3. Random word sequences from command vocabulary are destructive only when
//!    they are exactly a destructive catalogue phrase (with "please" at most).
//! 4. Command phrases embedded in longer sentences never resolve to an action.

use std::collections::BTreeSet;
use std::fs;
use std::path::PathBuf;
use std::sync::LazyLock;

use jarvis_commands::router::normalize::tokenize;
use jarvis_commands::*;
use proptest::prelude::*;
use serde_json::Value;

struct Fixtures {
    router: Router,
    /// Positive utterances whose command has no literal payload.
    plain: Vec<String>,
    /// All positive utterances.
    all: Vec<String>,
}

static FIXTURES: LazyLock<Fixtures> = LazyLock::new(|| {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/v1/commands.json");
    let f: Value = serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap();
    let ctx = &f["context"];
    let apps: Vec<String> = ctx["apps"]
        .as_array()
        .unwrap()
        .iter()
        .map(|a| a.as_str().unwrap().into())
        .collect();
    let routines: Vec<Routine> = ctx["routines"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| Routine {
            id: r["id"].as_str().unwrap().into(),
            name: r["name"].as_str().unwrap().into(),
            aliases: r["aliases"]
                .as_array()
                .unwrap()
                .iter()
                .map(|s| s.as_str().unwrap().into())
                .collect(),
            has_script: r["has_script"].as_bool().unwrap(),
        })
        .collect();
    let cases = f["cases"].as_array().unwrap();
    let all: Vec<String> = cases
        .iter()
        .map(|c| c["text"].as_str().unwrap().to_string())
        .collect();
    let plain = cases
        .iter()
        .filter(|c| c["action"].get("SearchWeb").is_none() && c["action"].get("TypeText").is_none())
        .map(|c| c["text"].as_str().unwrap().to_string())
        .collect();
    Fixtures {
        router: Router::v1(&apps, &routines),
        plain,
        all,
    }
});

fn words(text: &str) -> Vec<&str> {
    text.split_whitespace().collect()
}

const PUNCTUATION: &[&str] = &[",", ".", "!", "?", ";", ":", "…", " -", ",,", "?!"];
const FILLERS: &[&str] = &["um", "uh", "umm", "uhh", "uhm", "er", "erm", "hmm", "ah"];
/// Words that can't make a sentence into a command when put in front of one.
const PREFIX_WORDS: &[&str] = &[
    "i",
    "think",
    "we",
    "should",
    "so",
    "yeah",
    "then",
    "and",
    "well",
    "basically",
    "literally",
    "my",
    "friend",
    "said",
    "to",
    "ok",
    "okay",
    "hey",
    "lol",
    "guys",
    "right",
    "maybe",
    "tomorrow",
    "he",
    "she",
    "never",
];
/// Words that can't extend a command into another valid command when appended.
const SUFFIX_WORDS: &[&str] = &[
    "today", "later", "again", "quickly", "right", "away", "guys", "here", "there", "maybe",
    "tomorrow", "ok", "yeah", "lol", "or", "not",
];
/// Vocabulary for random word sequences: destructive words, wrappers, apps, glue.
const VOCAB: &[&str] = &[
    "quit", "close", "shut", "down", "restart", "log", "out", "the", "computer", "laptop", "mac",
    "chrome", "spotify", "vs", "code", "please", "can", "you", "could", "jarvis", "and", "then",
    "now", "don't", "open", "start", "deploy", "mode", "on", "um", "thanks", "phone", "my", "of",
    "github",
];

/// Exact destructive phrases for the fixture context (normalised words).
static DESTRUCTIVE_PHRASES: LazyLock<BTreeSet<Vec<String>>> = LazyLock::new(|| {
    let mut set = BTreeSet::new();
    let mut add = |s: &str| {
        set.insert(s.split_whitespace().map(str::to_string).collect::<Vec<_>>());
    };
    for verb in ["shut down", "restart"] {
        for the in ["", " the"] {
            for device in ["computer", "laptop", "mac"] {
                add(&format!("{verb}{the} {device}"));
            }
        }
    }
    add("log out");
    add("start deploy mode");
    add("deploy mode on");
    // quit/close + every installed app name or alias that the vocabulary can spell.
    for verb in ["quit", "close"] {
        for app in [
            "chrome",
            "spotify",
            "vs code",
            "code",
            "vscode",
            "visual studio code",
            "visual studio",
        ] {
            add(&format!("{verb} {app}"));
        }
    }
    set
});

fn is_exact_destructive_phrase(text: &str) -> bool {
    let mut w: Vec<String> = tokenize(text)
        .tokens
        .into_iter()
        .map(|t| t.word)
        .filter(|w| !FILLERS.contains(&w.as_str()))
        .collect();
    while w.first().is_some_and(|x| x == "please") {
        w.remove(0);
    }
    while w.last().is_some_and(|x| x == "please") {
        w.pop();
    }
    DESTRUCTIVE_PHRASES.contains(&w)
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 512, ..ProptestConfig::default() })]

    /// 1a. Changing letter case never changes a resolution.
    #[test]
    fn case_changes_do_not_matter(i in any::<prop::sample::Index>(), flips in prop::collection::vec(any::<bool>(), 64)) {
        let f = &*FIXTURES;
        let text = &f.plain[i.index(f.plain.len())];
        let changed: String = text
            .chars()
            .enumerate()
            .map(|(k, c)| if flips[k % flips.len()] { c.to_uppercase().next().unwrap() } else { c.to_lowercase().next().unwrap() })
            .collect();
        prop_assert_eq!(f.router.resolve(text), f.router.resolve(&changed), "{:?} vs {:?}", text, changed);
    }

    /// 1b. Punctuation between words and at the end never changes a resolution.
    #[test]
    fn punctuation_does_not_matter(i in any::<prop::sample::Index>(), marks in prop::collection::vec(prop::option::of(prop::sample::select(PUNCTUATION)), 12)) {
        let f = &*FIXTURES;
        let text = &f.plain[i.index(f.plain.len())];
        let mut out = String::new();
        for (k, w) in words(text).iter().enumerate() {
            if k > 0 { out.push(' '); }
            out.push_str(w);
            if let Some(m) = marks[k % marks.len()] { out.push_str(m); }
        }
        prop_assert_eq!(f.router.resolve(text), f.router.resolve(&out), "{:?} vs {:?}", text, out);
    }

    /// 1c. Fillers between words never change a resolution.
    #[test]
    fn fillers_do_not_matter(i in any::<prop::sample::Index>(), inserts in prop::collection::vec(prop::option::of(prop::sample::select(FILLERS)), 12)) {
        let f = &*FIXTURES;
        let text = &f.plain[i.index(f.plain.len())];
        let ws = words(text);
        let mut out: Vec<&str> = Vec::new();
        for (k, w) in ws.iter().enumerate() {
            if let Some(filler) = inserts[k % inserts.len()] { out.push(filler); }
            out.push(w);
        }
        let changed = out.join(" ");
        prop_assert_eq!(f.router.resolve(text), f.router.resolve(&changed), "{:?} vs {:?}", text, changed);
    }

    /// 2. Random strings: no panic, never a destructive action.
    #[test]
    fn random_strings_are_never_destructive(s in any::<String>()) {
        if let Some(a) = FIXTURES.router.resolve(&s).action() {
            prop_assert!(!a.destructive && !a.requires_confirmation, "{:?} → {:?}", s, a);
        }
    }

    /// 2b. Random ASCII-ish sentences: same property, denser in real letters.
    #[test]
    fn random_sentences_are_never_destructive(s in "[a-zA-Z ,.!?']{0,60}") {
        if let Some(a) = FIXTURES.router.resolve(&s).action() {
            prop_assert!(!a.destructive && !a.requires_confirmation, "{:?} → {:?}", s, a);
        }
    }

    /// 3. Word sequences from command vocabulary: destructive only when exactly a
    ///    destructive catalogue phrase, optionally with "please".
    #[test]
    fn destructive_only_from_exact_phrases(seq in prop::collection::vec(prop::sample::select(VOCAB), 1..8)) {
        let text = seq.join(" ");
        if let Some(a) = FIXTURES.router.resolve(&text).action() {
            if a.destructive || a.requires_confirmation {
                prop_assert!(is_exact_destructive_phrase(&text), "destructive from {:?} → {:?}", text, a);
                prop_assert!(!matches!(a.matched_by, MatchKind::Fuzzy { .. }), "destructive via fuzzy: {:?}", text);
            }
        }
    }

    /// 4a. Any positive command after 1–3 lead-in words is not a command.
    #[test]
    fn embedded_after_words_is_not_a_command(i in any::<prop::sample::Index>(), prefix in prop::collection::vec(prop::sample::select(PREFIX_WORDS), 1..4)) {
        let f = &*FIXTURES;
        let text = format!("{} {}", prefix.join(" "), f.all[i.index(f.all.len())]);
        let r = f.router.resolve(&text);
        prop_assert!(r.action().is_none(), "{:?} → {:?}", text, r);
    }

    /// 4b. A non-payload command followed by 1–3 more words is not a command.
    #[test]
    fn embedded_before_words_is_not_a_command(i in any::<prop::sample::Index>(), suffix in prop::collection::vec(prop::sample::select(SUFFIX_WORDS), 1..4)) {
        let f = &*FIXTURES;
        let base = f.plain[i.index(f.plain.len())].trim_end_matches(['.', '!', '?']);
        let text = format!("{base} {}", suffix.join(" "));
        let r = f.router.resolve(&text);
        prop_assert!(r.action().is_none(), "{:?} → {:?}", text, r);
    }

    /// 4c. A command phrase inside a longer sentence (words on both sides).
    #[test]
    fn embedded_in_the_middle_is_not_a_command(
        i in any::<prop::sample::Index>(),
        prefix in prop::collection::vec(prop::sample::select(PREFIX_WORDS), 1..4),
        suffix in prop::collection::vec(prop::sample::select(SUFFIX_WORDS), 1..4),
    ) {
        let f = &*FIXTURES;
        let base = f.plain[i.index(f.plain.len())].trim_end_matches(['.', '!', '?']);
        let text = format!("{} {base} {}", prefix.join(" "), suffix.join(" "));
        let r = f.router.resolve(&text);
        prop_assert!(r.action().is_none(), "{:?} → {:?}", text, r);
    }
}
