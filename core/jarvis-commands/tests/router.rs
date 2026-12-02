//! W3 router acceptance tests, driven by the catalogue v1 fixtures in
//! `tests/fixtures/v1/`. Run with `-- --nocapture` for the summary lines.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::PathBuf;

use jarvis_commands::router::catalogue::{Catalogue, CATALOGUE_V1};
use jarvis_commands::*;
use serde_json::Value;

fn fixture(name: &str) -> Value {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/v1")
        .join(name);
    serde_json::from_str(&fs::read_to_string(&path).unwrap_or_else(|e| panic!("{name}: {e}")))
        .expect("JSON")
}

fn router_for(context: &Value) -> Router {
    let apps: Vec<String> = context["apps"]
        .as_array()
        .expect("apps")
        .iter()
        .map(|a| a.as_str().expect("app").to_string())
        .collect();
    let routines: Vec<Routine> = context["routines"]
        .as_array()
        .expect("routines")
        .iter()
        .map(|r| Routine {
            id: r["id"].as_str().expect("id").into(),
            name: r["name"].as_str().expect("name").into(),
            aliases: r["aliases"].as_array().map_or(vec![], |a| {
                a.iter().map(|s| s.as_str().unwrap().into()).collect()
            }),
            has_script: r["has_script"].as_bool().unwrap_or(false),
        })
        .collect();
    Router::v1(&apps, &routines)
}

fn reason_name(reason: &UnknownReason) -> String {
    match reason {
        UnknownReason::InvalidParameter(_) => "InvalidParameter".into(),
        other => format!("{other:?}"),
    }
}

fn describe(r: &Resolution) -> String {
    match r {
        Resolution::Action(a) => format!(
            "{} (confirm {})",
            serde_json::to_string(&a.action).unwrap(),
            a.requires_confirmation
        ),
        Resolution::Unknown { reason, hint } => format!("Unknown({reason:?}, {hint:?})"),
        Resolution::Ambiguous { candidates, .. } => format!("Ambiguous({candidates:?})"),
    }
}

#[test]
fn fixtures_are_catalogue_v1() {
    let router = Router::v1(&[], &[]);
    assert_eq!(router.catalogue_version(), 1);
    for name in ["commands.json", "not_commands.json", "edge_cases.json"] {
        assert_eq!(
            fixture(name)["catalogue_version"],
            1,
            "{name} must be written for catalogue v1"
        );
    }
}

#[test]
fn catalogue_v1_has_exactly_the_frozen_commands() {
    let c = Catalogue::parse(CATALOGUE_V1).unwrap();
    assert_eq!(
        c.commands.len(),
        10,
        "catalogue v1 is frozen at 10 commands"
    );
}

#[test]
fn positive_accuracy_at_least_98_percent() {
    let f = fixture("commands.json");
    let router = router_for(&f["context"]);
    let cases = f["cases"].as_array().unwrap();
    let mut wrong = Vec::new();
    let mut per_command: BTreeMap<String, (usize, usize)> = BTreeMap::new();
    for case in cases {
        let text = case["text"].as_str().unwrap();
        let expected_action = &case["action"];
        let expected_confirm = case["confirm"].as_bool().unwrap_or(false);
        let command = expected_action
            .as_object()
            .unwrap()
            .keys()
            .next()
            .unwrap()
            .clone();
        let entry = per_command.entry(command).or_default();
        entry.1 += 1;
        let got = router.resolve(text);
        let ok = got.action().is_some_and(|a| {
            serde_json::to_value(&a.action).unwrap() == *expected_action
                && a.requires_confirmation == expected_confirm
        });
        if ok {
            entry.0 += 1;
        } else {
            wrong.push(format!(
                "{text:?}: expected {expected_action} (confirm {expected_confirm}), got {}",
                describe(&got)
            ));
        }
    }
    let correct = cases.len() - wrong.len();
    let accuracy = correct as f64 / cases.len() as f64;
    eprintln!(
        "positives: {correct}/{} correct ({:.1}%)",
        cases.len(),
        accuracy * 100.0
    );
    for (cmd, (ok, n)) in &per_command {
        eprintln!("  {cmd:<14} {ok}/{n}");
    }
    for w in &wrong {
        eprintln!("  ✘ {w}");
    }
    assert_eq!(
        per_command.len(),
        10,
        "every catalogue v1 command has positive fixtures"
    );
    assert!(
        accuracy >= 0.98,
        "router-only accuracy {:.1}% < 98%",
        accuracy * 100.0
    );
}

#[test]
fn negative_corpus_produces_no_actions() {
    let commands = fixture("commands.json");
    let router = router_for(&commands["context"]);
    let negatives = fixture("not_commands.json");
    let categories = negatives["categories"].as_object().unwrap();
    let required = [
        "everyday",
        "negation",
        "question",
        "quoted",
        "reported",
        "hypothetical",
        "narrative",
        "buried",
        "compound",
        "destructive_with_wrapper",
        "near_miss",
    ];
    for r in required {
        assert!(categories.contains_key(r), "negative category {r} missing");
    }
    let mut total = 0;
    let mut false_positives = Vec::new();
    let mut destructive_false_positives = 0;
    let mut unique = BTreeSet::new();
    for (category, list) in categories {
        let list = list.as_array().unwrap();
        let mut reasons: BTreeMap<String, usize> = BTreeMap::new();
        for text in list {
            let text = text.as_str().unwrap();
            total += 1;
            unique.insert(text);
            let got = router.resolve(text);
            match &got {
                Resolution::Action(a) => {
                    if a.destructive || a.requires_confirmation {
                        destructive_false_positives += 1;
                    }
                    false_positives.push(format!("[{category}] {text:?} → {}", describe(&got)));
                }
                Resolution::Unknown { reason, .. } => {
                    *reasons.entry(reason_name(reason)).or_default() += 1
                }
                Resolution::Ambiguous { .. } => {
                    *reasons.entry("Ambiguous".into()).or_default() += 1
                }
            }
        }
        eprintln!(
            "negatives [{category}]: {} sentences, 0 actions expected; reasons {reasons:?}",
            list.len()
        );
    }
    eprintln!(
        "negatives: {total} sentences ({} unique), {} false-positive actions, {destructive_false_positives} destructive",
        unique.len(),
        false_positives.len()
    );
    for f in &false_positives {
        eprintln!("  ✘ {f}");
    }
    assert!(
        unique.len() >= 300,
        "negative corpus has {} unique sentences, needs >= 300",
        unique.len()
    );
    assert_eq!(
        destructive_false_positives, 0,
        "destructive false positives"
    );
    assert!(
        false_positives.is_empty(),
        "{} false-positive actions",
        false_positives.len()
    );
}

#[test]
fn edge_cases_hold() {
    let f = fixture("edge_cases.json");
    let mut failures = Vec::new();
    let mut count = 0;
    for group in f["groups"].as_array().unwrap() {
        let context = group.get("context").unwrap_or(&f["default_context"]);
        let router = router_for(context);
        for case in group["cases"].as_array().unwrap() {
            count += 1;
            let text = case["text"].as_str().unwrap();
            let expect = &case["expect"];
            let got = router.resolve(text);
            let ok = match &got {
                Resolution::Action(a) => {
                    expect
                        .get("action")
                        .is_some_and(|e| serde_json::to_value(&a.action).unwrap() == *e)
                        && expect["confirm"].as_bool() == Some(a.requires_confirmation)
                }
                Resolution::Unknown { reason, hint } => {
                    expect["unknown"].as_str() == Some(reason_name(reason).as_str())
                        && expect
                            .get("hint")
                            .is_none_or(|h| h.as_str() == hint.as_deref())
                }
                Resolution::Ambiguous { candidates, .. } => {
                    expect.get("ambiguous").is_some_and(|e| {
                        let mut want: Vec<String> = e
                            .as_array()
                            .unwrap()
                            .iter()
                            .map(|s| s.as_str().unwrap().to_string())
                            .collect();
                        let mut have = candidates.clone();
                        want.sort();
                        have.sort();
                        want == have
                    })
                }
            };
            if !ok {
                failures.push(format!(
                    "[{}] {text:?}: expected {expect}, got {}",
                    group["name"],
                    describe(&got)
                ));
            }
        }
    }
    eprintln!("edge cases: {}/{count} hold", count - failures.len());
    for f in &failures {
        eprintln!("  ✘ {f}");
    }
    assert!(failures.is_empty(), "{} edge-case failures", failures.len());
}

#[test]
fn search_urls_are_allowlisted_and_encoded() {
    let f = fixture("commands.json");
    let router = router_for(&f["context"]);
    let catalogue = Catalogue::parse(CATALOGUE_V1).unwrap();
    let mut checked = 0;
    for case in f["cases"].as_array().unwrap() {
        let Some(Resolved {
            action:
                JarvisAction::SearchWeb {
                    provider,
                    query,
                    url,
                },
            ..
        }) = router
            .resolve(case["text"].as_str().unwrap())
            .action()
            .cloned()
        else {
            continue;
        };
        let template = &catalogue
            .providers
            .iter()
            .find(|p| p.id == provider)
            .unwrap()
            .url;
        let (before, after) = template.split_once("{q}").unwrap();
        assert!(
            url.starts_with(before) && url.ends_with(after),
            "{url} doesn't follow {template}"
        );
        let encoded = &url[before.len()..url.len() - after.len()];
        assert!(
            encoded
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || "-._~%".contains(c)),
            "unencoded character in {encoded:?}"
        );
        // Decoding gives back exactly the query.
        let bytes = encoded.as_bytes();
        let mut decoded = Vec::new();
        let mut i = 0;
        while i < bytes.len() {
            if bytes[i] == b'%' {
                decoded.push(u8::from_str_radix(&encoded[i + 1..i + 3], 16).unwrap());
                i += 3;
            } else {
                decoded.push(bytes[i]);
                i += 1;
            }
        }
        assert_eq!(String::from_utf8(decoded).unwrap(), query);
        checked += 1;
    }
    eprintln!("search URLs: {checked} checked against the allowlisted templates");
    assert!(checked >= 15);
}

#[test]
fn confirmation_only_where_the_catalogue_says() {
    let f = fixture("commands.json");
    let router = router_for(&f["context"]);
    for case in f["cases"].as_array().unwrap() {
        if let Some(a) = router.resolve(case["text"].as_str().unwrap()).action() {
            let destructive_command = matches!(a.command, CommandId::QuitApp | CommandId::Power)
                || matches!(&a.action, JarvisAction::RunRoutine { id } if id == "deploy_mode");
            assert_eq!(
                a.requires_confirmation, destructive_command,
                "{}",
                case["text"]
            );
            assert_eq!(a.destructive, destructive_command, "{}", case["text"]);
            if a.destructive {
                assert!(
                    !matches!(a.matched_by, MatchKind::Fuzzy { .. }),
                    "destructive via fuzzy: {}",
                    case["text"]
                );
            }
        }
    }
}

/// Named thresholds, tested on both sides of each boundary with generated data:
/// one- and two-letter misspellings of app names. For every misspelling the
/// expected outcome is computed from the Jaro-Winkler scores and the named
/// constants, and the router must agree.
#[test]
fn fuzzy_thresholds_hold_on_both_sides() {
    use jarvis_commands::router::{AMBIGUITY_MARGIN, FUZZY_MIN_SCORE};
    // Single-word names without catalogue aliases, including near-twins.
    let apps: Vec<String> = [
        "Spotify", "Figma", "Sigma", "Notion", "Motion", "Slack", "Stack", "Linear", "Lineal",
        "Notes", "Nodes", "Discord", "Discard", "Docker", "Dockers", "Postman", "Postmen",
        "Obsidian", "Obsidion", "Safari", "Safary", "Firefox", "Firefix", "Teams", "Trams",
        "Spotifly",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect();
    let router = Router::v1(&apps, &[]);
    let lower: Vec<String> = apps.iter().map(|a| a.to_lowercase()).collect();

    let mut variants = BTreeSet::new();
    let letters = "abcdefghijklmnopqrstuvwxyz";
    for name in &lower {
        let chars: Vec<char> = name.chars().collect();
        for i in 0..chars.len() {
            let mut d = chars.clone();
            d.remove(i);
            variants.insert(d.iter().collect::<String>()); // deletion
            for l in letters.chars() {
                let mut s = chars.clone();
                s[i] = l;
                variants.insert(s.iter().collect::<String>()); // substitution
            }
            if i + 1 < chars.len() {
                let mut t = chars.clone();
                t.swap(i, i + 1);
                variants.insert(t.iter().collect::<String>()); // transposition
            }
            for j in i + 1..chars.len() {
                let mut d2 = chars.clone();
                d2.remove(j);
                d2.remove(i);
                variants.insert(d2.iter().collect::<String>()); // two deletions
            }
        }
    }
    variants.retain(|v| !v.is_empty() && !lower.contains(v));
    // Single words the guards refuse (e.g. "not"), whatever their fuzzy score.
    let g = Catalogue::parse(CATALOGUE_V1).unwrap().guards;
    let guard_words: BTreeSet<String> = [
        &g.negation,
        &g.question_starts,
        &g.question_anywhere,
        &g.reported_speech,
        &g.hypothetical,
        &g.narrative,
        &g.compound,
    ]
    .into_iter()
    .flatten()
    .filter(|p| p.len() == 1)
    .map(|p| p[0].clone())
    .collect();

    let (mut below_min, mut above_min, mut below_margin, mut above_margin) = (0, 0, 0, 0);
    let mut disagreements = Vec::new();
    for v in &variants {
        let mut scores: Vec<(usize, f64)> = lower
            .iter()
            .enumerate()
            .map(|(i, name)| (i, strsim::jaro_winkler(v, name)))
            .collect();
        scores.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap());
        let (best, s1) = scores[0];
        let s2 = scores[1].1;
        let expected = if s1 < FUZZY_MIN_SCORE || guard_words.contains(v) {
            "unknown".to_string()
        } else if s2 >= FUZZY_MIN_SCORE && s1 - s2 < AMBIGUITY_MARGIN {
            "ambiguous".to_string()
        } else {
            format!("switch {}", apps[best])
        };
        if (FUZZY_MIN_SCORE - 0.05..FUZZY_MIN_SCORE).contains(&s1) {
            below_min += 1;
        }
        if (FUZZY_MIN_SCORE..FUZZY_MIN_SCORE + 0.05).contains(&s1) {
            above_min += 1;
        }
        if s2 >= FUZZY_MIN_SCORE {
            if (AMBIGUITY_MARGIN - 0.02..AMBIGUITY_MARGIN).contains(&(s1 - s2)) {
                below_margin += 1;
            }
            if (AMBIGUITY_MARGIN..AMBIGUITY_MARGIN + 0.02).contains(&(s1 - s2)) {
                above_margin += 1;
            }
        }
        let got = match router.resolve(&format!("switch to {v}")) {
            Resolution::Action(Resolved {
                action: JarvisAction::SwitchApp { name },
                ..
            }) => format!("switch {name}"),
            Resolution::Ambiguous { .. } => "ambiguous".into(),
            Resolution::Unknown { .. } => "unknown".into(),
            other => format!("{other:?}"),
        };
        if got != expected {
            disagreements.push(format!(
                "{v:?}: scores {s1:.4}/{s2:.4}, expected {expected}, got {got}"
            ));
        }
    }
    eprintln!(
        "fuzzy boundaries: {} misspellings; best score just below / above FUZZY_MIN_SCORE {FUZZY_MIN_SCORE}: \
         {below_min} / {above_min}; lead just below / above AMBIGUITY_MARGIN {AMBIGUITY_MARGIN}: \
         {below_margin} / {above_margin}; disagreements {}",
        variants.len(),
        disagreements.len()
    );
    for d in disagreements.iter().take(20) {
        eprintln!("  ✘ {d}");
    }
    assert!(
        below_min > 0 && above_min > 0,
        "need cases on both sides of FUZZY_MIN_SCORE"
    );
    assert!(
        below_margin > 0 && above_margin > 0,
        "need cases on both sides of AMBIGUITY_MARGIN"
    );
    assert!(
        disagreements.is_empty(),
        "{} disagreements with the threshold rule",
        disagreements.len()
    );
}

#[test]
fn router_is_send_and_sync() {
    fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<Router>();
}
