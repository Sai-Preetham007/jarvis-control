//! Catalogue v1 (`catalogue/v1.json`), parsed into patterns and policies.
//! The JSON file is the single source of the command set; nothing here adds to it.

use std::collections::HashMap;

use serde::Deserialize;

use crate::commands::{CommandId, Folder, PowerAction, SearchProvider};

pub const CATALOGUE_V1: &str = include_str!("../../catalogue/v1.json");

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SlotKind {
    App,
    Routine,
    Level,
    Direction,
    Provider,
    Folder,
    Device,
    /// Literal payload to the end of the utterance (original text).
    Query,
    /// Literal payload to the end of the utterance (original text).
    Text,
}

impl SlotKind {
    fn parse(name: &str) -> Result<Self, String> {
        Ok(match name {
            "app" => Self::App,
            "routine" => Self::Routine,
            "level" => Self::Level,
            "direction" => Self::Direction,
            "provider" => Self::Provider,
            "folder" => Self::Folder,
            "device" => Self::Device,
            "query" => Self::Query,
            "text" => Self::Text,
            other => return Err(format!("unknown slot {{{other}}}")),
        })
    }

    pub fn is_payload(self) -> bool {
        matches!(self, Self::Query | Self::Text)
    }

    /// How many words the slot may take (payloads take the rest of the utterance).
    pub fn word_range(self) -> (usize, usize) {
        match self {
            Self::App | Self::Routine => (1, 6),
            Self::Level => (1, 3),
            Self::Provider => (1, 2),
            Self::Direction | Self::Folder | Self::Device => (1, 1),
            Self::Query | Self::Text => (1, usize::MAX),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Element {
    Word(String),
    Optional(Vec<String>),
    Slot(SlotKind),
}

#[derive(Debug, Clone)]
pub struct Pattern {
    pub text: String,
    pub elements: Vec<Element>,
    pub power: Option<PowerAction>,
}

impl Pattern {
    pub fn has_payload(&self) -> bool {
        self.elements
            .iter()
            .any(|e| matches!(e, Element::Slot(k) if k.is_payload()))
    }
}

fn parse_pattern(text: &str) -> Result<Vec<Element>, String> {
    let mut elements = Vec::new();
    let mut optional: Option<Vec<String>> = None;
    for raw in text.split_whitespace() {
        let (opens, closes) = (raw.starts_with('['), raw.ends_with(']'));
        let word = raw.trim_start_matches('[').trim_end_matches(']');
        if opens {
            if optional.is_some() {
                return Err(format!("nested [ in {text:?}"));
            }
            optional = Some(Vec::new());
        }
        if let Some(group) = optional.as_mut() {
            if word.starts_with('{') {
                return Err(format!("slots can't be optional in {text:?}"));
            }
            group.push(word.to_string());
            if closes {
                elements.push(Element::Optional(optional.take().expect("open group")));
            }
        } else if let Some(name) = word.strip_prefix('{').and_then(|w| w.strip_suffix('}')) {
            elements.push(Element::Slot(SlotKind::parse(name)?));
        } else {
            elements.push(Element::Word(word.to_string()));
        }
    }
    if optional.is_some() {
        return Err(format!("unclosed [ in {text:?}"));
    }
    let payloads = elements
        .iter()
        .filter(|e| matches!(e, Element::Slot(k) if k.is_payload()))
        .count();
    if payloads > 1
        || (payloads == 1 && !matches!(elements.last(), Some(Element::Slot(k)) if k.is_payload()))
    {
        return Err(format!(
            "a payload slot must be the last element in {text:?}"
        ));
    }
    Ok(elements)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Confirm {
    Never,
    Always,
    IfScript,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AliasPolicy {
    Yes,
    ExactOnly,
    No,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FuzzyPolicy {
    AppNameOnly,
    UnlessScript,
    No,
}

#[derive(Debug, Clone)]
pub struct Command {
    pub id: CommandId,
    pub patterns: Vec<Pattern>,
    pub confirm: Confirm,
    pub aliases: AliasPolicy,
    pub fuzzy: FuzzyPolicy,
    pub step: Option<u8>,
}

#[derive(Debug, Clone)]
pub struct Provider {
    pub id: SearchProvider,
    pub names: Vec<String>,
    pub url: String,
}

#[derive(Debug, Clone)]
pub struct Catalogue {
    pub version: u32,
    pub commands: Vec<Command>,
    pub leading_wrappers: Vec<Vec<String>>,
    pub trailing_wrappers: Vec<Vec<String>>,
    pub destructive_wrappers: Vec<Vec<String>>,
    pub fillers: Vec<String>,
    pub guards: Guards,
    pub app_aliases: HashMap<String, Vec<String>>,
    pub providers: Vec<Provider>,
    pub folders: Vec<(Folder, Vec<String>)>,
    pub devices: Vec<String>,
    pub volume_min: u32,
    pub volume_max: u32,
    pub max_query_chars: usize,
    pub max_text_chars: usize,
}

#[derive(Debug, Clone, Default)]
pub struct Guards {
    pub negation: Vec<Vec<String>>,
    pub question_starts: Vec<Vec<String>>,
    pub question_anywhere: Vec<Vec<String>>,
    pub reported_speech: Vec<Vec<String>>,
    pub hypothetical: Vec<Vec<String>>,
    pub narrative: Vec<Vec<String>>,
    pub compound: Vec<Vec<String>>,
}

// ---------------------------------------------------------------- raw JSON

#[derive(Deserialize)]
struct RawCatalogue {
    catalogue_version: u32,
    commands: Vec<RawCommand>,
    wrappers: RawWrappers,
    fillers: Vec<String>,
    guards: RawGuards,
    app_aliases: HashMap<String, serde_json::Value>,
    providers: Vec<RawProvider>,
    folders: Vec<RawFolder>,
    devices: Vec<String>,
    parameters: RawParameters,
}

#[derive(Deserialize)]
struct RawCommand {
    id: String,
    patterns: Vec<RawPattern>,
    confirm: String,
    aliases: String,
    fuzzy: String,
    step: Option<u8>,
}

#[derive(Deserialize)]
struct RawPattern {
    pattern: String,
    kind: Option<String>,
}

#[derive(Deserialize)]
struct RawWrappers {
    leading: Vec<Vec<String>>,
    trailing: Vec<Vec<String>>,
    allowed_with_destructive: Vec<Vec<String>>,
}

#[derive(Deserialize)]
struct RawGuards {
    negation: Vec<String>,
    question_starts: Vec<String>,
    question_anywhere: Vec<String>,
    reported_speech: Vec<String>,
    hypothetical: Vec<String>,
    narrative: Vec<String>,
    compound: Vec<String>,
}

#[derive(Deserialize)]
struct RawProvider {
    id: String,
    names: Vec<String>,
    url: String,
}

#[derive(Deserialize)]
struct RawFolder {
    id: String,
    names: Vec<String>,
}

#[derive(Deserialize)]
struct RawParameters {
    volume_min: u32,
    volume_max: u32,
    max_query_chars: usize,
    max_text_chars: usize,
}

fn phrases(list: Vec<String>) -> Vec<Vec<String>> {
    list.into_iter()
        .map(|p| p.split_whitespace().map(str::to_string).collect())
        .collect()
}

impl Catalogue {
    pub fn parse(json: &str) -> Result<Self, String> {
        let raw: RawCatalogue =
            serde_json::from_str(json).map_err(|e| format!("catalogue JSON: {e}"))?;
        let mut commands = Vec::new();
        for c in raw.commands {
            let id = CommandId::from_catalogue_id(&c.id)
                .ok_or_else(|| format!("unknown command id {}", c.id))?;
            let mut patterns = Vec::new();
            for p in c.patterns {
                let power = match p.kind.as_deref() {
                    None => None,
                    Some(k) => Some(
                        PowerAction::from_catalogue_kind(k)
                            .ok_or_else(|| format!("unknown kind {k}"))?,
                    ),
                };
                patterns.push(Pattern {
                    elements: parse_pattern(&p.pattern)?,
                    text: p.pattern,
                    power,
                });
            }
            commands.push(Command {
                id,
                patterns,
                confirm: match c.confirm.as_str() {
                    "never" => Confirm::Never,
                    "always" => Confirm::Always,
                    "if_script" => Confirm::IfScript,
                    other => return Err(format!("{}: confirm {other}", c.id)),
                },
                aliases: match c.aliases.as_str() {
                    "yes" | "provider_aliases" => AliasPolicy::Yes,
                    "exact_only" => AliasPolicy::ExactOnly,
                    "no" | "n/a" => AliasPolicy::No,
                    other => return Err(format!("{}: aliases {other}", c.id)),
                },
                fuzzy: match c.fuzzy.as_str() {
                    "app_name_only" => FuzzyPolicy::AppNameOnly,
                    "unless_script" => FuzzyPolicy::UnlessScript,
                    "no" | "n/a" => FuzzyPolicy::No,
                    other => return Err(format!("{}: fuzzy {other}", c.id)),
                },
                step: c.step,
            });
        }
        let app_aliases = raw
            .app_aliases
            .into_iter()
            .filter(|(k, _)| k != "note")
            .map(|(k, v)| {
                let list: Vec<String> =
                    serde_json::from_value(v).map_err(|e| format!("alias {k}: {e}"))?;
                Ok((k, list))
            })
            .collect::<Result<HashMap<_, _>, String>>()?;
        let providers = raw
            .providers
            .into_iter()
            .map(|p| {
                let id = SearchProvider::from_catalogue_id(&p.id)
                    .ok_or_else(|| format!("unknown provider {}", p.id))?;
                if !p.url.starts_with("https://") || p.url.matches("{q}").count() != 1 {
                    return Err(format!(
                        "provider {}: URL template must be https with one {{q}}",
                        p.id
                    ));
                }
                Ok(Provider {
                    id,
                    names: p.names,
                    url: p.url,
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        let folders = raw
            .folders
            .into_iter()
            .map(|f| {
                Ok((
                    Folder::from_catalogue_id(&f.id)
                        .ok_or_else(|| format!("unknown folder {}", f.id))?,
                    f.names,
                ))
            })
            .collect::<Result<Vec<_>, String>>()?;
        Ok(Self {
            version: raw.catalogue_version,
            commands,
            leading_wrappers: raw.wrappers.leading,
            trailing_wrappers: raw.wrappers.trailing,
            destructive_wrappers: raw.wrappers.allowed_with_destructive,
            fillers: raw.fillers,
            guards: Guards {
                negation: phrases(raw.guards.negation),
                question_starts: phrases(raw.guards.question_starts),
                question_anywhere: phrases(raw.guards.question_anywhere),
                reported_speech: phrases(raw.guards.reported_speech),
                hypothetical: phrases(raw.guards.hypothetical),
                narrative: phrases(raw.guards.narrative),
                compound: phrases(raw.guards.compound),
            },
            app_aliases,
            providers,
            folders,
            devices: raw.devices,
            volume_min: raw.parameters.volume_min,
            volume_max: raw.parameters.volume_max,
            max_query_chars: raw.parameters.max_query_chars,
            max_text_chars: raw.parameters.max_text_chars,
        })
    }
}

/// All ways `elements` can match the whole of `words`: one slot binding list
/// (slot kind, word range) per way, in pattern-preference order.
pub fn match_whole(
    elements: &[Element],
    words: &[&str],
) -> Vec<Vec<(SlotKind, std::ops::Range<usize>)>> {
    fn go(
        elements: &[Element],
        words: &[&str],
        at: usize,
        bound: &mut Vec<(SlotKind, std::ops::Range<usize>)>,
        out: &mut Vec<Vec<(SlotKind, std::ops::Range<usize>)>>,
    ) {
        let Some((first, rest)) = elements.split_first() else {
            if at == words.len() {
                out.push(bound.clone());
            }
            return;
        };
        match first {
            Element::Word(w) => {
                if words.get(at) == Some(&w.as_str()) {
                    go(rest, words, at + 1, bound, out);
                }
            }
            Element::Optional(group) => {
                let n = group.len();
                if words.len() >= at + n
                    && words[at..at + n].iter().zip(group).all(|(a, b)| *a == b)
                {
                    go(rest, words, at + n, bound, out);
                }
                go(rest, words, at, bound, out);
            }
            Element::Slot(kind) => {
                let (min, max) = kind.word_range();
                let available = words.len() - at;
                let lengths: Vec<usize> = if kind.is_payload() {
                    vec![available]
                } else {
                    (min..=max.min(available)).collect()
                };
                for len in lengths.into_iter().filter(|&l| l >= min && l > 0) {
                    bound.push((*kind, at..at + len));
                    go(rest, words, at + len, bound, out);
                    bound.pop();
                }
            }
        }
    }
    let mut out = Vec::new();
    go(elements, words, 0, &mut Vec::new(), &mut out);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn v1_parses_with_exactly_ten_commands() {
        let c = Catalogue::parse(CATALOGUE_V1).expect("catalogue v1");
        assert_eq!(c.version, 1);
        let ids: Vec<&str> = c.commands.iter().map(|c| c.id.catalogue_id()).collect();
        assert_eq!(
            ids,
            [
                "open_app",
                "switch_app",
                "quit_app",
                "set_volume",
                "change_volume",
                "search_web",
                "open_folder",
                "run_routine",
                "type_text",
                "power"
            ]
        );
    }

    #[test]
    fn patterns_match_whole_utterances_only() {
        let el = parse_pattern("set [the] volume to {level} [percent]").unwrap();
        // Two readings: level "50" + optional "percent", or level "50 percent"
        // (the second fails number parsing later).
        assert_eq!(
            match_whole(&el, &["set", "the", "volume", "to", "50", "percent"]),
            vec![vec![(SlotKind::Level, 4..5)], vec![(SlotKind::Level, 4..6)]]
        );
        assert_eq!(match_whole(&el, &["set", "volume", "to", "fifty"]).len(), 1);
        assert!(match_whole(&el, &["please", "set", "volume", "to", "5"]).is_empty());
        let el = parse_pattern("type {text}").unwrap();
        assert_eq!(
            match_whole(&el, &["type", "a", "b"]),
            vec![vec![(SlotKind::Text, 1..3)]]
        );
        assert!(match_whole(&el, &["type"]).is_empty());
    }

    #[test]
    fn rejects_bad_patterns() {
        assert!(parse_pattern("open [{app}]").is_err());
        assert!(parse_pattern("type {text} now").is_err());
        assert!(parse_pattern("open {thing}").is_err());
    }
}
