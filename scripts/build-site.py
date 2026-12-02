#!/usr/bin/env python3
"""Builds the Jarvis Control website from website/page.html.

  python3 scripts/build-site.py

- docs/   GitHub Pages site: index.html (the Control page) and commands.html (the voice
          commands, from website/commands.json), with fonts and images next to them.
          website/page.html holds the one shared stylesheet. The landing page and the
          Dictate page live in the jarvis-dictate repo.
"""
import re
import json
import pathlib
import shutil

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "website"
DOCS = ROOT / "docs"
SITE_URL = "https://sai-preetham007.github.io/jarvis-control/"

FONTS = [  # (family, weight, file)
    ("Familjen Grotesk", 600, "familjen-grotesk-600.woff2"),
    ("Familjen Grotesk", 700, "familjen-grotesk-700.woff2"),
    ("Instrument Sans", 400, "instrument-sans-400.woff2"),
    ("Instrument Sans", 500, "instrument-sans-500.woff2"),
    ("Instrument Sans", 600, "instrument-sans-600.woff2"),
    ("IBM Plex Mono", 400, "ibm-plex-mono-400.woff2"),
    ("IBM Plex Mono", 500, "ibm-plex-mono-500.woff2"),
]
PRELOAD = ["instrument-sans-400.woff2", "familjen-grotesk-700.woff2"]  # hero text


def font_css(src_for):
    return "\n".join(
        f'@font-face {{ font-family: "{fam}"; font-style: normal; font-weight: {w}; '
        f'font-display: swap; src: url({src_for(f)}) format("woff2"); }}'
        for fam, w, f in FONTS
    )


def esc(t):
    return (t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))


COMMANDS_CSS = """<style>
.doc-hero { padding-block: clamp(6.5rem, 11vw, 9rem) 1rem; }
.doc-hero h1 { font-size: var(--step-3); }
.doc-hero .lede { margin-top: 1rem; }
.doc-meta { margin-top: .8rem; font: 500 0.78rem/1 var(--mono); letter-spacing: 0.08em; color: var(--muted); }
.doc-layout { display: grid; grid-template-columns: 270px minmax(0, 1fr); gap: clamp(1.5rem, 4vw, 3.5rem); padding-block: 1.5rem clamp(4rem, 8vw, 7rem); align-items: start; }
.doc-side { position: sticky; top: 5.5rem; max-height: calc(100vh - 7rem); overflow: auto; padding-right: .5rem; }
.doc-search { width: 100%; padding: .7rem .9rem; border-radius: 12px; border: 1px solid var(--edge); background: rgba(255,255,255,.06); color: var(--ink); font: inherit; margin-bottom: 1rem; }
.doc-search::placeholder { color: var(--muted); }
.doc-side h4 { margin: 1.1rem 0 .35rem; font: 500 .72rem/1 var(--mono); letter-spacing: .14em; text-transform: uppercase; color: var(--lilac); }
.doc-side a { display: block; text-decoration: none; padding: .45rem .7rem; border-radius: 10px; color: var(--muted); font-size: .95rem; }
.doc-side a:hover { color: var(--ink); background: rgba(255,255,255,.05); }
.doc-side a.on { color: var(--ink); background: rgba(182,143,246,.16); box-shadow: inset 2px 0 0 var(--lilac); }
.doc-main h2 { font-size: clamp(1.6rem, 3vw, 2.3rem); margin-bottom: 1.1rem; }
.doc-sec[hidden], #home[hidden], .doc-main [hidden] { display: none !important; }
.doc-card { background: var(--glass); border: 1px solid var(--edge); box-shadow: var(--shine); border-radius: 18px; padding: clamp(1rem, 2.4vw, 1.6rem); }
.doc-card table { width: 100%; border-collapse: collapse; }
.doc-card th { text-align: left; font: 500 0.72rem/1 var(--mono); letter-spacing: .12em; text-transform: uppercase; color: var(--lilac); padding: .4rem .8rem .8rem 0; }
.doc-card td { padding: .75rem .8rem .75rem 0; border-top: 1px solid var(--line); vertical-align: top; }
.doc-card td:first-child { color: var(--ink); font-weight: 500; width: 52%; }
.doc-card td:last-child { color: var(--muted); }
.doc-note { margin-top: 1rem; color: var(--muted); font-size: .98rem; max-width: 72ch; }
.doc-list { margin: 0; padding-left: 1.2rem; display: grid; gap: .7rem; }
.doc-list li::marker { color: var(--lilac); }
.doc-quote { margin: 0 0 .8rem; padding: .9rem 1.1rem; border-left: 3px solid var(--lilac); background: rgba(255,255,255,.04); border-radius: 0 12px 12px 0; font-size: 1.05rem; }
.doc-sec + .doc-sec { margin-top: 2.5rem; }
.news { display: grid; gap: .6rem; margin-bottom: 2rem; }
.news a { display: flex; gap: .8rem; align-items: baseline; text-decoration: none; padding: .8rem 1rem; border-radius: 14px; background: rgba(255,255,255,.05); border: 1px solid var(--edge); }
.news a:hover { border-color: var(--lilac); }
.news b { font: 500 .72rem/1 var(--mono); letter-spacing: .1em; color: var(--lilac); white-space: nowrap; }
.tiles { display: grid; grid-template-columns: repeat(auto-fill, minmax(230px, 1fr)); gap: 1rem; }
.tiles a { text-decoration: none; }
.tiles .doc-card h3 { margin-bottom: .4rem; }
.tiles .doc-card p { color: var(--muted); font-size: .95rem; }
.tiles .doc-card:hover { border-color: var(--lilac); }
.doc-empty { color: var(--muted); padding: 1rem 0; }
@media (max-width: 900px) {
  .doc-layout { grid-template-columns: 1fr; }
  .doc-side { position: static; max-height: none; }
}
@media (max-width: 720px) {
  .doc-card thead { display: none; }
  .doc-card tr, .doc-card td { display: block; width: 100% !important; }
  .doc-card td { padding: .2rem 0; border: 0; }
  .doc-card tr { padding: .75rem 0; border-top: 1px solid var(--line); }
}
</style>"""

COMMANDS_JS = """<script>
(function () {
  var secs = [].slice.call(document.querySelectorAll(".doc-sec"));
  var home = document.getElementById("home");
  var links = [].slice.call(document.querySelectorAll(".doc-side a[data-sec]"));
  var box = document.getElementById("docSearch");
  var empty = document.getElementById("docEmpty");
  function show(id) {
    var found = secs.some(function (s) { return s.id === id; });
    secs.forEach(function (s) { s.hidden = !(found && s.id === id); });
    home.hidden = found;
    links.forEach(function (a) { a.classList.toggle("on", a.dataset.sec === (found ? id : "home")); });
    empty.hidden = true;
    window.scrollTo({ top: document.querySelector(".doc-layout").offsetTop - 80 });
  }
  function route() { show(decodeURIComponent(location.hash.slice(1))); }
  function search() {
    var q = box.value.trim().toLowerCase();
    if (!q) { route(); return; }
    home.hidden = true;
    var any = false;
    secs.forEach(function (s) {
      var titleHit = s.querySelector("h2").textContent.toLowerCase().indexOf(q) >= 0;
      var rows = [].slice.call(s.querySelectorAll("tbody tr, li, .doc-quote"));
      var hits = 0;
      rows.forEach(function (r) {
        var ok = titleHit || r.textContent.toLowerCase().indexOf(q) >= 0;
        r.hidden = !ok; if (ok) hits++;
      });
      s.hidden = hits === 0 && !titleHit;
      if (!s.hidden) any = true;
    });
    links.forEach(function (a) { a.classList.remove("on"); });
    empty.hidden = any;
  }
  window.addEventListener("hashchange", function () { box.value = ""; secs.forEach(function (s) { [].forEach.call(s.querySelectorAll("[hidden]"), function (r) { r.hidden = false; }); }); route(); });
  box.addEventListener("input", search);
  [].forEach.call(document.querySelectorAll("[data-nojs]"), function (e) { e.remove(); });
  route();
})();
</script>"""


def render_section(sec):
    out = [f'<section class="doc-sec" id="{sec["id"]}"><h2>{esc(sec["title"])}</h2>']
    kind = sec["kind"]
    if kind == "table":
        out.append('<div class="doc-card"><table><thead><tr>'
                   + "".join(f"<th>{esc(c)}</th>" for c in sec["cols"]) + "</tr></thead><tbody>")
        for row in sec["rows"]:
            out.append("<tr>" + "".join(f"<td>{esc(c)}</td>" for c in row) + "</tr>")
        out.append("</tbody></table></div>")
    elif kind in ("steps", "bullets"):
        tag = "ol" if kind == "steps" else "ul"
        out.append(f'<div class="doc-card"><{tag} class="doc-list">'
                   + "".join(f"<li>{esc(i)}</li>" for i in sec["items"]) + f"</{tag}></div>")
    elif kind == "quotes":
        out.append("".join(f'<p class="doc-quote">{esc(i)}</p>' for i in sec["items"]))
    if sec.get("note"):
        out.append(f'<p class="doc-note">{esc(sec["note"])}</p>')
    out.append("</section>")
    return "".join(out)


def rooted(html, root):
    """Point img/ and fonts/ references at the site root (pages in subfolders)."""
    return re.sub(r'(["(])(img|fonts)/', lambda m: f"{m.group(1)}{root}{m.group(2)}/", html)


def shell(head_part, title, desc, path, body, root):
    """A full page around a body fragment, sharing the one stylesheet in website/page.html."""
    head = re.sub(r"<title>.*?</title>", lambda m: f"<title>{esc(title)}</title>", head_part, count=1)
    preloads = "\n".join(
        f'<link rel="preload" href="{root}fonts/{f}" as="font" type="font/woff2" crossorigin>' for f in PRELOAD)
    return rooted(f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="description" content="{esc(desc)}">
<meta name="theme-color" content="#0E0D24">
<meta property="og:type" content="website">
<meta property="og:title" content="{esc(title)}">
<meta property="og:description" content="{esc(desc)}">
<meta property="og:url" content="{SITE_URL}{path}">
<meta property="og:image" content="{SITE_URL}img/og.jpg">
<meta name="twitter:card" content="summary_large_image">
<link rel="canonical" href="{SITE_URL}{path}">
<link rel="icon" type="image/png" sizes="32x32" href="img/favicon-32.png">
<link rel="apple-touch-icon" href="img/apple-touch-icon.png">
{preloads}
<style>html{{-webkit-text-size-adjust:100%}} body{{margin:0}} [hidden]{{display:none!important}}</style>
{head}</head>
<body>
{body}
</body>
</html>
""", root)


def write_commands_page(head_part, dictate_page):
    data = json.loads((SRC / "commands.json").read_text())
    head = re.sub(r"<title>.*?</title>", lambda m: f"<title>{esc(data['title'])} · Jarvis Control</title>", head_part, count=1)
    cats = data["categories"]
    secs = data["sections"]
    by_cat = {c["name"]: [s for s in secs if s["category"] == c["name"]] for c in cats}
    titles = {s["id"]: s["title"] for s in secs}
    side = ['<input id="docSearch" class="doc-search" type="search" placeholder="Search commands…" aria-label="Search commands">',
            '<a href="#" data-sec="home" class="on">Home</a>']
    for c in cats:
        side.append(f'<h4>{esc(c["name"])}</h4>')
        side += [f'<a href="#{s["id"]}" data-sec="{s["id"]}">{esc(s["title"])}</a>' for s in by_cat[c["name"]]]
    news = "".join(f'<a href="#{n["section"]}"><b>{esc(n["date"].upper())}</b><span>{esc(n["text"])}</span></a>'
                   for n in data.get("whats_new", []))
    tiles = "".join(
        f'<a href="#{by_cat[c["name"]][0]["id"]}"><div class="doc-card"><h3>{esc(c["name"])}</h3><p>{esc(c["blurb"])}</p></div></a>'
        for c in cats if by_cat[c["name"]])
    home = (f'<div id="home"><h2>What\'s new</h2><div class="news">{news}</div><h2>Browse by topic</h2><div class="tiles">{tiles}</div></div>')
    body = f"""<nav class="nav" aria-label="Main"><div class="wrap">
<a class="brand" href="index.html"><img src="img/icon-64.png" alt="" width="30" height="30">Jarvis Control</a>
<div class="nav-links"><a href="{dictate_page}">Jarvis Dictate</a><a href="index.html">Overview</a><a href="commands.html">Voice commands</a><a href="index.html#faq">FAQ</a></div>
<a class="btn btn-primary" href="index.html#download">Download</a></div></nav>
<div class="bg" aria-hidden="true"><i class="blob b1"></i><i class="blob b2"></i><i class="blob b3"></i><i class="dots"></i></div>
<main>
<header class="doc-hero"><div class="wrap">
<span class="eyebrow">Guide</span>
<h1>{esc(data['title'])}</h1>
<p class="lede">{esc(data['intro'])}</p>
<p class="doc-meta">GUIDE VERSION {esc(data['guide_version'])} · JARVIS CONTROL</p>
</div></header>
<div class="wrap doc-layout">
<aside class="doc-side" aria-label="Topics">{"".join(side)}</aside>
<div class="doc-main">
{home}
{"".join(render_section(s) for s in secs)}
<p class="doc-empty" id="docEmpty" hidden>No commands match your search.</p>
</div></div>
</main>
<footer><div class="wrap"><a class="brand" href="index.html"><img src="img/icon-64.png" alt="" width="30" height="30">Jarvis Control</a>
<span>© 2026 Jarvis. Speech recognition by Apple, on-device.</span></div></footer>
{COMMANDS_JS}"""
    desc = "Everything you can say to Jarvis Control on your Mac: open apps, search, play videos and music, control the volume and more."
    doc = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="description" content="{desc}">
<meta name="theme-color" content="#0E0D24">
<link rel="canonical" href="{SITE_URL}commands.html">
<link rel="icon" type="image/png" sizes="32x32" href="img/favicon-32.png">
<style>html{{-webkit-text-size-adjust:100%}} body{{margin:0}} [hidden]{{display:none!important}}</style>
{head}{COMMANDS_CSS}</head>
<body>
{body}
</body>
</html>
"""
    (DOCS / "commands.html").write_text(doc)
    print(f"docs/commands.html: {len(secs)} sections in {len(cats)} categories")


def fill(text, apps):
    """Swap {{DICTATE_*}} / {{CONTROL_*}} placeholders for the values in website/apps.json."""
    for key in ("dictate", "control"):
        a, K = apps[key], key.upper()
        repo = a["repo"]
        for ph, val in {
            "VERSION": a["version"], "DMG": a["dmg"], "SIZE": a["size"],
            "DMG_URL": f"{repo}/releases/download/{a['tag']}/{a['dmg']}",
            "NOTES_URL": f"{repo}/releases/tag/{a['tag']}",
            "PAGE": a.get("page", ""),
        }.items():
            text = text.replace("{{" + f"{K}_{ph}" + "}}", val)
    assert "{{" not in text, "unfilled placeholder"
    return text


def main():
    apps = json.loads((SRC / "apps.json").read_text())
    page = fill((SRC / "page.html").read_text(), apps)
    assert "/*FONTS*/" in page

    # page.html is only the shared head (title + stylesheet); every page's body is built here.
    head_part = page.replace("/*FONTS*/", font_css(lambda f: f"fonts/{f}"))
    head_part = head_part.replace('<meta name="claude:viewport-fit-sides" content="cover">\n', "")

    if DOCS.exists():
        shutil.rmtree(DOCS)
    (DOCS / "img").mkdir(parents=True)
    (DOCS / "fonts").mkdir()
    (DOCS / ".nojekyll").write_text("")  # serve files as-is, no Jekyll build step

    # --- Jarvis Control: docs/index.html (voice control of the Mac) --------------------
    control = fill((SRC / "control.html").read_text(), apps)
    (DOCS / "index.html").write_text(shell(
        head_part, "Jarvis Control for Mac: Say it. Your Mac does it.",
        "Voice control for Mac. Open apps, search, play music and video, and set the volume by voice. "
        "Private, offline, and it answers only to your voice.", "", control, ""))

    for f in (SRC / "img").iterdir():
        shutil.copy(f, DOCS / "img" / f.name)
    for f in (SRC / "fonts").iterdir():
        shutil.copy(f, DOCS / "fonts" / f.name)
    total = sum(p.stat().st_size for p in DOCS.rglob("*") if p.is_file())
    print(f"docs/: {len(list(DOCS.rglob('*.*')))} files, {total / 1024:.0f} KB")

    # --- Voice commands page (docs/commands.html), from website/commands.json ----------
    write_commands_page(head_part, apps["dictate"]["page"])


if __name__ == "__main__":
    main()
