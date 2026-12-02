//! Jarvis 2.0 grammar router (Phase 0, W3): utterance → typed action, `Unknown`
//! or `Ambiguous`. **It never executes anything.**
//!
//! Pipeline (catalogue v1, `catalogue/v1.json`):
//! 1. normalise (words, case, Unicode, punctuation; `normalize`)
//! 2. drop fillers ("um", "uh" …)
//! 3. strip request wrappers ("please", "can you", a leading "Jarvis" …)
//! 4. match every catalogue pattern against the **whole** remaining utterance
//! 5. resolve slots: exact name → alias → restricted fuzzy (app/routine names only)
//! 6. guards on everything outside a literal payload: quoted speech, negation,
//!    questions, reported speech, hypotheticals, narration, compound commands
//! 7. destructive commands: exact whole-utterance match, no fuzzy matching, no
//!    wrapper except "please", always `requires_confirmation`
//! 8. parameter validation, ambiguity handling, URL templates
//!
//! The app and routine lists are injected; the router holds no other state and is
//! immutable after construction (`Send + Sync`, safe to share across threads).

pub mod catalogue;
pub mod normalize;

use serde::Serialize;

use catalogue::{AliasPolicy, Catalogue, Confirm, FuzzyPolicy, Pattern, SlotKind, CATALOGUE_V1};
use normalize::{tokenize, Token};

use crate::commands::{CommandId, JarvisAction, PowerAction, VolumeDirection};

/// Lowest Jaro-Winkler similarity a fuzzy app/routine match may have.
pub const FUZZY_MIN_SCORE: f64 = 0.90;
/// If the second-best fuzzy candidate is within this margin of the best, the
/// result is `Ambiguous` instead of a guess.
pub const AMBIGUITY_MARGIN: f64 = 0.03;

/// A routine the user created (injected; the router never runs it).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Routine {
    pub id: String,
    pub name: String,
    pub aliases: Vec<String>,
    /// Contains a script step: destructive, confirmation required, exact match only.
    pub has_script: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub enum MatchKind {
    Exact,
    Alias,
    Fuzzy { score: f64 },
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Resolved {
    pub command: CommandId,
    pub action: JarvisAction,
    pub requires_confirmation: bool,
    pub destructive: bool,
    pub matched_by: MatchKind,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub enum UnknownReason {
    Empty,
    NoMatch,
    QuotedSpeech,
    Negation,
    Question,
    ReportedSpeech,
    Hypothetical,
    Narrative,
    Compound,
    /// A destructive command with a wrapper other than "please" (e.g. a question
    /// form): it must be said exactly.
    DestructiveNeedsExactPhrase,
    InvalidParameter(String),
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub enum Resolution {
    Action(Resolved),
    Unknown {
        reason: UnknownReason,
        hint: Option<String>,
    },
    Ambiguous {
        command: CommandId,
        candidates: Vec<String>,
    },
}

impl Resolution {
    pub fn action(&self) -> Option<&Resolved> {
        match self {
            Self::Action(r) => Some(r),
            _ => None,
        }
    }

    fn unknown(reason: UnknownReason) -> Self {
        Self::Unknown { reason, hint: None }
    }
}

// ---------------------------------------------------------------- names

/// One spoken form of an app or routine name.
#[derive(Debug, Clone)]
struct Form {
    words: Vec<String>,
    joined: String,
    compact: String,
    is_alias: bool,
}

impl Form {
    fn new(text: &str, is_alias: bool) -> Option<Self> {
        let words: Vec<String> = tokenize(text).tokens.into_iter().map(|t| t.word).collect();
        if words.is_empty() {
            return None;
        }
        Some(Self {
            joined: words.join(" "),
            compact: words.concat(),
            words,
            is_alias,
        })
    }
}

#[derive(Debug, Clone)]
struct Target {
    /// App name as installed, or routine id.
    value: String,
    display: String,
    forms: Vec<Form>,
    has_script: bool,
}

enum SlotMatch {
    Found { target: usize, kind: MatchKind },
    Ambiguous(Vec<String>),
    None,
}

fn resolve_name(
    targets: &[Target],
    words: &[&str],
    aliases: AliasPolicy,
    fuzzy: bool,
) -> SlotMatch {
    let joined = words.join(" ");
    let compact = words.concat();
    let alias_ok = aliases != AliasPolicy::No;

    // Exact name, then alias (exact).
    let mut exact: Vec<(usize, MatchKind)> = Vec::new();
    for (i, t) in targets.iter().enumerate() {
        let hit = t
            .forms
            .iter()
            .filter(|f| alias_ok || !f.is_alias)
            .find(|f| f.joined == joined || f.compact == compact);
        if let Some(f) = hit {
            exact.push((
                i,
                if f.is_alias {
                    MatchKind::Alias
                } else {
                    MatchKind::Exact
                },
            ));
        }
    }
    // A real name beats an alias of a different app.
    if exact.iter().any(|(_, k)| *k == MatchKind::Exact) {
        exact.retain(|(_, k)| *k == MatchKind::Exact);
    }
    match exact.len() {
        1 => {
            return SlotMatch::Found {
                target: exact[0].0,
                kind: exact[0].1,
            }
        }
        n if n > 1 => {
            return SlotMatch::Ambiguous(
                exact
                    .iter()
                    .map(|(i, _)| targets[*i].display.clone())
                    .collect(),
            )
        }
        _ => {}
    }
    if !fuzzy {
        return SlotMatch::None;
    }

    // Restricted fuzzy: same number of words, scored word by word (the weakest word
    // decides, so a shared first word like "Microsoft" can't carry a different
    // second word), scripts never, and the best must be clearly ahead.
    let score = |f: &Form| {
        words
            .iter()
            .zip(&f.words)
            .map(|(a, b)| strsim::jaro_winkler(a, b))
            .fold(f64::INFINITY, f64::min)
    };
    let mut scored: Vec<(usize, f64)> = targets
        .iter()
        .enumerate()
        .filter(|(_, t)| !t.has_script)
        .filter_map(|(i, t)| {
            t.forms
                .iter()
                .filter(|f| (alias_ok || !f.is_alias) && f.words.len() == words.len())
                .map(score)
                .fold(None, |best: Option<f64>, s| {
                    Some(best.map_or(s, |b| b.max(s)))
                })
                .map(|s| (i, s))
        })
        .filter(|&(_, s)| s >= FUZZY_MIN_SCORE)
        .collect();
    scored.sort_by(|a, b| b.1.partial_cmp(&a.1).expect("finite scores"));
    match scored.as_slice() {
        [] => SlotMatch::None,
        [(best, score)] => SlotMatch::Found {
            target: *best,
            kind: MatchKind::Fuzzy { score: *score },
        },
        [(best, score), (_, second), ..] if score - second >= AMBIGUITY_MARGIN => {
            SlotMatch::Found {
                target: *best,
                kind: MatchKind::Fuzzy { score: *score },
            }
        }
        [(_, score), ..] => SlotMatch::Ambiguous(
            scored
                .iter()
                .filter(|(_, s)| score - s < AMBIGUITY_MARGIN)
                .map(|(i, _)| targets[*i].display.clone())
                .collect(),
        ),
    }
}

// ---------------------------------------------------------------- parameters

/// "0"–"999…" or number words up to "one hundred". `None` if not a number.
fn parse_number(words: &[&str]) -> Option<u32> {
    if let [w] = words {
        if !w.is_empty() && w.chars().all(|c| c.is_ascii_digit()) {
            return w.parse().ok().or(Some(u32::MAX));
        }
    }
    const ONES: [&str; 20] = [
        "zero",
        "one",
        "two",
        "three",
        "four",
        "five",
        "six",
        "seven",
        "eight",
        "nine",
        "ten",
        "eleven",
        "twelve",
        "thirteen",
        "fourteen",
        "fifteen",
        "sixteen",
        "seventeen",
        "eighteen",
        "nineteen",
    ];
    const TENS: [&str; 8] = [
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
    ];
    let one = |w: &str| ONES.iter().position(|o| *o == w).map(|n| n as u32);
    let ten = |w: &str| {
        TENS.iter()
            .position(|t| *t == w)
            .map(|n| 20 + 10 * n as u32)
    };
    match words {
        [w] if *w == "hundred" => Some(100),
        [w] => one(w).or_else(|| ten(w)),
        [a, b] if *b == "hundred" && (*a == "one" || *a == "a") => Some(100),
        [a, b] => match (ten(a), one(b)) {
            (Some(t), Some(o)) if (1..=9).contains(&o) => Some(t + o),
            _ => None,
        },
        _ => None,
    }
}

/// RFC 3986 percent-encoding: only unreserved characters stay as they are.
pub fn percent_encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len() * 3);
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

// ---------------------------------------------------------------- router

#[derive(Debug, Clone)]
pub struct Router {
    catalogue: Catalogue,
    apps: Vec<Target>,
    routines: Vec<Target>,
}

struct Candidate {
    resolved: Resolved,
    /// Index (in the filler-free word list) where a literal payload starts.
    payload_at: Option<usize>,
}

impl Router {
    /// A router for catalogue v1 over the user's installed apps and routines.
    pub fn v1(apps: &[String], routines: &[Routine]) -> Self {
        Self::with_catalogue(
            Catalogue::parse(CATALOGUE_V1).expect("catalogue v1 is valid"),
            apps,
            routines,
        )
    }

    pub fn catalogue_version(&self) -> u32 {
        self.catalogue.version
    }

    fn with_catalogue(catalogue: Catalogue, apps: &[String], routines: &[Routine]) -> Self {
        let apps = apps
            .iter()
            .map(|name| {
                let mut forms: Vec<Form> = Form::new(name, false).into_iter().collect();
                if let Some(aliases) = catalogue.app_aliases.get(name) {
                    forms.extend(aliases.iter().filter_map(|a| Form::new(a, true)));
                }
                Target {
                    value: name.clone(),
                    display: name.clone(),
                    forms,
                    has_script: false,
                }
            })
            .filter(|t| !t.forms.is_empty())
            .collect();
        let routines = routines
            .iter()
            .map(|r| {
                let mut forms: Vec<Form> = Form::new(&r.name, false).into_iter().collect();
                forms.extend(r.aliases.iter().filter_map(|a| Form::new(a, true)));
                Target {
                    value: r.id.clone(),
                    display: r.name.clone(),
                    forms,
                    has_script: r.has_script,
                }
            })
            .filter(|t| !t.forms.is_empty())
            .collect();
        Self {
            catalogue,
            apps,
            routines,
        }
    }

    fn strip(&self, words: &[&str]) -> (Vec<Vec<String>>, usize, Vec<Vec<String>>, usize) {
        let starts_with =
            |w: &[&str], p: &[String]| w.len() >= p.len() && w.iter().zip(p).all(|(a, b)| *a == b);
        let ends_with = |w: &[&str], p: &[String]| {
            w.len() >= p.len() && w[w.len() - p.len()..].iter().zip(p).all(|(a, b)| *a == b)
        };
        let (mut lead, mut i) = (Vec::new(), 0);
        while let Some(p) = self
            .catalogue
            .leading_wrappers
            .iter()
            .find(|p| starts_with(&words[i..], p))
        {
            lead.push(p.clone());
            i += p.len();
        }
        let (mut trail, mut j) = (Vec::new(), words.len());
        while let Some(p) = self
            .catalogue
            .trailing_wrappers
            .iter()
            .find(|p| ends_with(&words[i..j], p))
        {
            trail.push(p.clone());
            j -= p.len();
        }
        (lead, i, trail, words.len() - j)
    }

    /// The first guard that `words` trips, if any.
    fn guard(&self, words: &[&str]) -> Option<UnknownReason> {
        let g = &self.catalogue.guards;
        let contains = |list: &[Vec<String>]| {
            list.iter().any(|p| {
                words
                    .windows(p.len())
                    .any(|w| w.iter().zip(p).all(|(a, b)| *a == b))
            })
        };
        let starts = |list: &[Vec<String>]| {
            list.iter()
                .any(|p| words.len() >= p.len() && words.iter().zip(p).all(|(a, b)| *a == b))
        };
        if contains(&g.negation) {
            Some(UnknownReason::Negation)
        } else if starts(&g.question_starts) || contains(&g.question_anywhere) {
            Some(UnknownReason::Question)
        } else if contains(&g.hypothetical) {
            Some(UnknownReason::Hypothetical)
        } else if contains(&g.narrative) {
            Some(UnknownReason::Narrative)
        } else if contains(&g.reported_speech) {
            Some(UnknownReason::ReportedSpeech)
        } else if contains(&g.compound) {
            Some(UnknownReason::Compound)
        } else {
            None
        }
    }

    pub fn resolve(&self, utterance: &str) -> Resolution {
        let normalized = tokenize(utterance);
        let tokens: Vec<&Token> = normalized
            .tokens
            .iter()
            .filter(|t| !self.catalogue.fillers.contains(&t.word))
            .collect();
        let words: Vec<&str> = tokens.iter().map(|t| t.word.as_str()).collect();
        if words.is_empty() {
            return Resolution::unknown(UnknownReason::Empty);
        }
        let (lead, lead_n, trail, trail_n) = self.strip(&words);
        if lead_n >= words.len() {
            return Resolution::unknown(UnknownReason::Empty); // only wrappers ("please")
        }

        let mut candidates: Vec<Candidate> = Vec::new();
        let mut ambiguous: Vec<(CommandId, Vec<String>)> = Vec::new();
        let mut invalid: Option<String> = None;
        let mut rejected: Option<(UnknownReason, Option<String>)> = None;

        for command in &self.catalogue.commands {
            for pattern in &command.patterns {
                // Payload patterns keep everything after the leading wrappers, so
                // the payload stays literal to the end of the utterance.
                let (start, end) = if pattern.has_payload() {
                    (lead_n, words.len())
                } else {
                    (lead_n, words.len() - trail_n)
                };
                if start >= end {
                    continue;
                }
                let core = &words[start..end];
                for binding in catalogue::match_whole(&pattern.elements, core) {
                    match self.build(command, pattern, &binding, core, start, &tokens, utterance) {
                        Built::Candidate(c) => {
                            // Wrappers in force for this candidate.
                            let mut used: Vec<Vec<String>> = lead.clone();
                            if !pattern.has_payload() {
                                used.extend(trail.iter().cloned());
                            }
                            // Guards and quotes, outside any payload.
                            let frame_end = c.payload_at.unwrap_or(end);
                            let frame_byte_end = c
                                .payload_at
                                .map_or(utterance.len(), |i| payload_start(utterance, &tokens, i));
                            let quoted = normalized.quotes.iter().any(|&q| q < frame_byte_end);
                            if quoted {
                                rejected.get_or_insert((UnknownReason::QuotedSpeech, None));
                                continue;
                            }
                            if let Some(reason) = self.guard(&words[start..frame_end]) {
                                rejected.get_or_insert((reason, None));
                                continue;
                            }
                            if c.resolved.destructive {
                                let allowed = &self.catalogue.destructive_wrappers;
                                let exact =
                                    !matches!(c.resolved.matched_by, MatchKind::Fuzzy { .. });
                                if !exact || used.iter().any(|w| !allowed.contains(w)) {
                                    let hint = format!("Say '{}'", core.join(" "));
                                    rejected = Some((
                                        UnknownReason::DestructiveNeedsExactPhrase,
                                        Some(hint),
                                    ));
                                    continue;
                                }
                            }
                            candidates.push(c);
                        }
                        Built::Ambiguous(names) => ambiguous.push((command.id, names)),
                        Built::Invalid(why) => {
                            invalid.get_or_insert(why);
                        }
                        Built::NoMatch => {}
                    }
                }
            }
        }
        self.select(
            candidates,
            ambiguous,
            invalid,
            rejected,
            &words[lead_n..],
            &normalized.quotes,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn build(
        &self,
        command: &catalogue::Command,
        pattern: &Pattern,
        binding: &[(SlotKind, std::ops::Range<usize>)],
        core: &[&str],
        core_start: usize,
        tokens: &[&Token],
        utterance: &str,
    ) -> Built {
        let slot = |kind: SlotKind| {
            binding
                .iter()
                .find(|(k, _)| *k == kind)
                .map(|(_, r)| &core[r.clone()])
        };
        let payload_at = binding
            .iter()
            .find(|(k, _)| k.is_payload())
            .map(|(_, r)| core_start + r.start);
        let mut matched_by = MatchKind::Exact;
        let mut destructive = matches!(command.confirm, Confirm::Always);

        let action = match command.id {
            CommandId::OpenApp | CommandId::SwitchApp | CommandId::QuitApp => {
                let fuzzy = command.fuzzy == FuzzyPolicy::AppNameOnly;
                let name = match resolve_name(
                    &self.apps,
                    slot(SlotKind::App).unwrap_or(&[]),
                    command.aliases,
                    fuzzy,
                ) {
                    SlotMatch::Found { target, kind } => {
                        matched_by = kind;
                        self.apps[target].value.clone()
                    }
                    SlotMatch::Ambiguous(names) => return Built::Ambiguous(names),
                    SlotMatch::None => return Built::NoMatch,
                };
                match command.id {
                    CommandId::OpenApp => JarvisAction::OpenApp { name },
                    CommandId::SwitchApp => JarvisAction::SwitchApp { name },
                    _ => JarvisAction::QuitApp { name },
                }
            }
            CommandId::SetVolume => {
                let Some(level) = parse_number(slot(SlotKind::Level).unwrap_or(&[])) else {
                    return Built::NoMatch;
                };
                if level < self.catalogue.volume_min || level > self.catalogue.volume_max {
                    return Built::Invalid(format!(
                        "volume must be {}–{}",
                        self.catalogue.volume_min, self.catalogue.volume_max
                    ));
                }
                JarvisAction::SetVolume { level: level as u8 }
            }
            CommandId::ChangeVolume => {
                let direction = match slot(SlotKind::Direction) {
                    Some(["up"]) => VolumeDirection::Up,
                    Some(["down"]) => VolumeDirection::Down,
                    _ => return Built::NoMatch,
                };
                JarvisAction::ChangeVolume {
                    direction,
                    step: command.step.unwrap_or(10),
                }
            }
            CommandId::SearchWeb => {
                let said = slot(SlotKind::Provider).unwrap_or(&[]).join(" ");
                let Some(provider) = self
                    .catalogue
                    .providers
                    .iter()
                    .find(|p| p.names.contains(&said))
                else {
                    return Built::NoMatch;
                };
                let at = payload_at.expect("search has a query slot");
                let query = utterance[payload_start(utterance, tokens, at)..]
                    .trim_end()
                    .trim_end_matches(['.', '!', '?', '…'])
                    .trim_end()
                    .to_string();
                if query.is_empty() {
                    return Built::Invalid("empty search query".into());
                }
                if query.chars().count() > self.catalogue.max_query_chars {
                    return Built::Invalid(format!(
                        "search query over {} characters",
                        self.catalogue.max_query_chars
                    ));
                }
                let url = provider.url.replace("{q}", &percent_encode(&query));
                JarvisAction::SearchWeb {
                    provider: provider.id,
                    query,
                    url,
                }
            }
            CommandId::OpenFolder => {
                let said = slot(SlotKind::Folder).unwrap_or(&[]).join(" ");
                let Some((folder, _)) = self
                    .catalogue
                    .folders
                    .iter()
                    .find(|(_, names)| names.contains(&said))
                else {
                    return Built::NoMatch;
                };
                JarvisAction::OpenFolder { folder: *folder }
            }
            CommandId::RunRoutine => {
                let words = slot(SlotKind::Routine).unwrap_or(&[]);
                let fuzzy = command.fuzzy == FuzzyPolicy::UnlessScript;
                match resolve_name(&self.routines, words, command.aliases, fuzzy) {
                    SlotMatch::Found { target, kind } => {
                        matched_by = kind;
                        let r = &self.routines[target];
                        destructive = r.has_script;
                        JarvisAction::RunRoutine {
                            id: r.value.clone(),
                        }
                    }
                    SlotMatch::Ambiguous(names) => return Built::Ambiguous(names),
                    SlotMatch::None => return Built::NoMatch,
                }
            }
            CommandId::TypeText => {
                let at = payload_at.expect("type has a text slot");
                let text = utterance[payload_start(utterance, tokens, at)..]
                    .trim_end()
                    .to_string();
                if text.chars().count() > self.catalogue.max_text_chars {
                    return Built::Invalid(format!(
                        "text over {} characters",
                        self.catalogue.max_text_chars
                    ));
                }
                JarvisAction::TypeText { text }
            }
            CommandId::Power => {
                if let Some(device) = slot(SlotKind::Device) {
                    if !self.catalogue.devices.iter().any(|d| d == device[0]) {
                        return Built::NoMatch;
                    }
                }
                JarvisAction::Power {
                    action: pattern.power.unwrap_or(PowerAction::LogOut),
                }
            }
        };
        let requires_confirmation = match command.confirm {
            Confirm::Always => true,
            Confirm::Never => false,
            Confirm::IfScript => destructive,
        };
        Built::Candidate(Candidate {
            resolved: Resolved {
                command: command.id,
                action,
                requires_confirmation,
                destructive,
                matched_by,
            },
            payload_at,
        })
    }

    fn select(
        &self,
        candidates: Vec<Candidate>,
        ambiguous: Vec<(CommandId, Vec<String>)>,
        invalid: Option<String>,
        rejected: Option<(UnknownReason, Option<String>)>,
        after_wrappers: &[&str],
        quotes: &[usize],
    ) -> Resolution {
        // A destructive phrase said with a wrapper is refused outright, even if
        // some other reading would match.
        if let Some((UnknownReason::DestructiveNeedsExactPhrase, hint)) = &rejected {
            if candidates.iter().all(|c| !c.resolved.destructive) {
                return Resolution::Unknown {
                    reason: UnknownReason::DestructiveNeedsExactPhrase,
                    hint: hint.clone(),
                };
            }
        }
        let exact: Vec<&Candidate> = candidates
            .iter()
            .filter(|c| !matches!(c.resolved.matched_by, MatchKind::Fuzzy { .. }))
            .collect();
        let pool: Vec<&Candidate> = if exact.is_empty() {
            candidates.iter().collect()
        } else {
            exact
        };

        let mut distinct: Vec<&Candidate> = Vec::new();
        for c in pool {
            if !distinct
                .iter()
                .any(|d| d.resolved.action == c.resolved.action)
            {
                distinct.push(c);
            }
        }
        if distinct.len() == 1
            && (ambiguous.is_empty()
                || !matches!(distinct[0].resolved.matched_by, MatchKind::Fuzzy { .. }))
        {
            return Resolution::Action(distinct[0].resolved.clone());
        }
        if distinct.len() > 1 {
            // "open {x}": a folder wins over a fuzzy app; an exact app of the
            // same name makes it ambiguous (fuzzy ones were dropped above).
            let describe = |c: &&Candidate| match &c.resolved.action {
                JarvisAction::OpenApp { name } | JarvisAction::SwitchApp { name } => {
                    format!("app {name}")
                }
                JarvisAction::OpenFolder { folder } => format!("folder {folder:?}"),
                JarvisAction::RunRoutine { id } => format!("routine {id}"),
                other => format!("{other:?}"),
            };
            return Resolution::Ambiguous {
                command: distinct[0].resolved.command,
                candidates: distinct.iter().map(describe).collect(),
            };
        }
        if let Some((command, names)) = ambiguous.into_iter().next() {
            return Resolution::Ambiguous {
                command,
                candidates: names,
            };
        }
        if let Some(why) = invalid {
            return Resolution::unknown(UnknownReason::InvalidParameter(why));
        }
        if let Some((reason, hint)) = rejected {
            return Resolution::Unknown { reason, hint };
        }
        // No pattern matched: name the reason if a guard explains it.
        if !quotes.is_empty() {
            return Resolution::unknown(UnknownReason::QuotedSpeech);
        }
        Resolution::unknown(self.guard(after_wrappers).unwrap_or(UnknownReason::NoMatch))
    }
}

enum Built {
    Candidate(Candidate),
    Ambiguous(Vec<String>),
    Invalid(String),
    NoMatch,
}

/// Byte offset where a literal payload starts: right after the word before it,
/// skipping whitespace and one introducing separator (`type: …`, `type, …`).
/// Quote marks are kept: they belong to the payload.
fn payload_start(utterance: &str, tokens: &[&Token], payload_at: usize) -> usize {
    let after = tokens[payload_at - 1].end;
    after
        + utterance[after..]
            .char_indices()
            .find(|&(_, c)| !(jarvis_core::icu::is_space(c) || ":,;—–-".contains(c)))
            .map_or(utterance.len() - after, |(i, _)| i)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers() {
        assert_eq!(parse_number(&["50"]), Some(50));
        assert_eq!(parse_number(&["fifty"]), Some(50));
        assert_eq!(parse_number(&["twenty", "five"]), Some(25));
        assert_eq!(parse_number(&["one", "hundred"]), Some(100));
        assert_eq!(parse_number(&["500"]), Some(500));
        assert_eq!(parse_number(&["twenty", "zero"]), None);
        assert_eq!(parse_number(&["up"]), None);
    }

    #[test]
    fn encoding_keeps_only_unreserved() {
        assert_eq!(percent_encode("C++ & Rust?"), "C%2B%2B%20%26%20Rust%3F");
        assert_eq!(percent_encode("a/b#c"), "a%2Fb%23c");
        assert_eq!(percent_encode("café"), "caf%C3%A9");
    }
    // The named thresholds are tested on both sides of each boundary in
    // tests/router.rs (fuzzy_thresholds_hold_on_both_sides).
}
