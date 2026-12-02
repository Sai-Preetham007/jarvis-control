//! `jarvis-route`: resolve utterances with the catalogue v1 router and print one
//! JSON line per utterance. Resolution only: nothing is ever executed.
//!
//! ```text
//! jarvis-route [--apps "Chrome,Spotify"] [--routines "study_mode=study mode,deploy_mode=deploy mode!"] [TEXT…]
//! jarvis-route --context fixtures/v1/commands.json [TEXT…]
//! ```
//! - Without TEXT, reads one utterance per line from stdin (for the W5 benchmark).
//! - Routines: `id=name`; a trailing `!` marks a routine with a script step.
//! - `--context FILE`: apps and routines (with aliases) from a JSON file's
//!   `context` object, as in the W3 fixtures (used by the W5 benchmark).
//! - Defaults: a small demo app list and two routines.

use std::io::{self, BufRead};

use jarvis_commands::{Router, Routine};

const DEFAULT_APPS: &str =
    "Visual Studio Code,Chrome,Safari,Spotify,Notion,Slack,Discord,Zoom,Terminal,\
Calculator,WhatsApp,Microsoft Word,System Settings,Notes,Mail";
const DEFAULT_ROUTINES: &str = "study_mode=study mode,coding_mode=coding mode";

fn parse_routines(spec: &str) -> Vec<Routine> {
    spec.split(',')
        .filter(|s| !s.trim().is_empty())
        .map(|entry| {
            let (id, name) = entry.split_once('=').unwrap_or((entry, entry));
            let has_script = name.ends_with('!');
            Routine {
                id: id.trim().to_string(),
                name: name.trim().trim_end_matches('!').to_string(),
                aliases: Vec::new(),
                has_script,
            }
        })
        .collect()
}

/// Apps and routines from a JSON file's `context` object (the W3 fixture format).
fn load_context(path: &str) -> (Vec<String>, Vec<Routine>) {
    let text = std::fs::read_to_string(path).unwrap_or_else(|e| panic!("{path}: {e}"));
    let json: serde_json::Value =
        serde_json::from_str(&text).unwrap_or_else(|e| panic!("{path}: {e}"));
    let ctx = &json["context"];
    let strings = |v: &serde_json::Value| -> Vec<String> {
        v.as_array()
            .map(|a| {
                a.iter()
                    .filter_map(|s| s.as_str().map(str::to_string))
                    .collect()
            })
            .unwrap_or_default()
    };
    let routines = ctx["routines"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|r| Routine {
                    id: r["id"].as_str().unwrap_or_default().to_string(),
                    name: r["name"].as_str().unwrap_or_default().to_string(),
                    aliases: strings(&r["aliases"]),
                    has_script: r["has_script"].as_bool().unwrap_or(false),
                })
                .collect()
        })
        .unwrap_or_default();
    (strings(&ctx["apps"]), routines)
}

fn main() {
    let mut args = std::env::args().skip(1).peekable();
    let (mut apps, mut routines) = (DEFAULT_APPS.to_string(), DEFAULT_ROUTINES.to_string());
    let mut context = None;
    let mut texts = Vec::new();
    while let Some(a) = args.next() {
        match a.as_str() {
            "--apps" => apps = args.next().unwrap_or_default(),
            "--routines" => routines = args.next().unwrap_or_default(),
            "--context" => context = args.next(),
            "-h" | "--help" => {
                eprintln!("usage: jarvis-route [--apps LIST] [--routines id=name[!],…] [--context FILE] [TEXT…]");
                return;
            }
            _ => texts.push(a),
        }
    }
    let (apps, routines) = match context {
        Some(path) => load_context(&path),
        None => (
            apps.split(',')
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect(),
            parse_routines(&routines),
        ),
    };
    let router = Router::v1(&apps, &routines);

    let print = |text: &str| {
        let line = serde_json::json!({ "utterance": text, "resolution": router.resolve(text) });
        println!("{line}");
    };
    if texts.is_empty() {
        for line in io::stdin().lock().lines().map_while(Result::ok) {
            print(&line);
        }
    } else {
        texts.iter().for_each(|t| print(t));
    }
}
