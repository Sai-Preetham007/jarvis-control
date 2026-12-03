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
    ("Instrument Sans", 400, "instrument-sans-400.woff2"),
    ("Instrument Sans", 500, "instrument-sans-500.woff2"),
    ("Instrument Sans", 600, "instrument-sans-600.woff2"),
    ("IBM Plex Mono", 400, "ibm-plex-mono-400.woff2"),
    ("IBM Plex Mono", 500, "ibm-plex-mono-500.woff2"),
]
PRELOAD = ["instrument-sans-400.woff2", "instrument-sans-500.woff2"]  # hero text


NAV_JS = """<script>
// Mobile menu (.nav-toggle in the stylesheet): copies the nav links and the download button into a
// panel under the bar. It closes on a link tap, on Escape and on a second tap of the button.
(function () {
  var nav = document.querySelector(".nav"), btn = nav && nav.querySelector(".nav-toggle");
  if (!btn) return;
  var panel = document.createElement("div"), inner = document.createElement("div");
  panel.className = "nav-panel"; panel.id = "nav-panel"; panel.hidden = true; inner.className = "wrap";
  nav.querySelectorAll(".nav-links a, .wrap > .btn").forEach(function (a) { inner.appendChild(a.cloneNode(true)); });
  panel.appendChild(inner); nav.appendChild(panel);
  function set(open) { btn.setAttribute("aria-expanded", String(open)); panel.hidden = !open; }
  btn.hidden = false;
  btn.addEventListener("click", function () { set(btn.getAttribute("aria-expanded") !== "true"); });
  panel.addEventListener("click", function (e) { if (e.target.closest("a")) set(false); });
  document.addEventListener("keydown", function (e) { if (e.key === "Escape" && !panel.hidden) { set(false); btn.focus(); } });
  window.matchMedia("(min-width: 901px)").addEventListener("change", function (e) { if (e.matches) set(false); });
})();
</script>"""


def font_css(src_for):
    return "\n".join(
        f'@font-face {{ font-family: "{fam}"; font-style: normal; font-weight: {w}; '
        f'font-display: swap; src: url({src_for(f)}) format("woff2"); }}'
        for fam, w, f in FONTS
    )


def esc(t):
    return (t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))


COMMANDS_CSS = """<style>
/* Voice commands guide: a reference document, so the craft is information design.
   Quiet sidebar, sentence-case group labels, hairline tables, spoken phrases in quotation marks.
   Uses the tokens from website/page.html. Design pass with unslop by @heydamir (CC BY 4.0) */
.doc-hero { padding-block: var(--space-12) var(--space-8); }
@media (min-width: 768px) { .doc-hero { padding-block: var(--space-16) var(--space-10); } }
.doc-hero h1 { margin-top: var(--space-3); font-size: clamp(2.5rem, 2rem + 1.6vw, 3rem); line-height: 1.08; letter-spacing: -0.02em; }
.doc-hero .lede { margin-top: var(--space-4); }
.doc-hero .meta { margin-top: var(--space-4); }
.doc-layout { display: grid; grid-template-columns: 240px minmax(0, 1fr); gap: var(--space-12); padding-block: var(--space-4) var(--space-16); align-items: start; }
.doc-side { position: sticky; top: calc(var(--nav-h) + var(--space-6)); max-height: calc(100vh - var(--nav-h) - var(--space-12)); overflow: auto; padding-right: var(--space-2); }
.doc-side :focus-visible { outline-offset: -2px; }
.doc-search { display: block; width: 100%; height: 36px; padding: 0 var(--space-3); margin-bottom: var(--space-3); border-radius: 8px; border: 1px solid var(--hairline-strong); background: var(--card); color: var(--text);
  font: 400 0.875rem/1 var(--font); transition: border-color var(--dur-fast) var(--ease); }
.doc-search::placeholder { color: var(--text-3); }
.doc-search:hover { border-color: var(--text-3); }
.doc-side h4 { margin: var(--space-6) 0 var(--space-2); padding-inline: var(--space-3); font: 500 0.8125rem/1.25rem var(--font); color: var(--text-2); }
.doc-side a { display: flex; align-items: center; min-height: 32px; padding: 6px var(--space-3); border-radius: 8px; border: 1px solid transparent; color: var(--text-2);
  font-size: 0.875rem; line-height: 1.25rem; text-decoration: none; transition: color var(--dur-fast) var(--ease), background-color var(--dur-fast) var(--ease); }
.doc-side a + a { margin-top: 2px; }
.doc-side a:hover { color: var(--text); background: var(--raised); }
.doc-side a.on { color: var(--text); background: var(--raised); border-color: var(--hairline-strong); box-shadow: var(--highlight); }
.doc-main h2 { font-size: clamp(1.5rem, 1.25rem + 0.8vw, 1.75rem); line-height: 1.2; margin-bottom: var(--space-5); }
.doc-sec[hidden], #home[hidden], .doc-main [hidden] { display: none !important; }
.doc-card { background: var(--card); border: 1px solid var(--hairline); border-radius: var(--radius-card); padding: var(--space-6); }
.doc-card:has(table) { padding: var(--space-1) var(--space-6) var(--space-2); }
.doc-card table { width: 100%; border-collapse: collapse; font-size: 0.9375rem; line-height: 1.5rem; }
.doc-card th { text-align: left; font: 500 0.8125rem/1.25rem var(--font); color: var(--text-2); padding: var(--space-4) var(--space-4) var(--space-3) 0; }
.doc-card td { padding: var(--space-3) var(--space-4) var(--space-3) 0; border-top: 1px solid var(--hairline); vertical-align: top; }
.doc-card td:first-child { color: var(--text); width: 52%; }
.doc-card td:last-child, .doc-card th:last-child { color: var(--text-2); padding-right: 0; }
.doc-card .keycap { font-size: 0.8125rem; }
.doc-note { margin-top: var(--space-4); color: var(--text-2); font-size: 0.9375rem; max-width: 72ch; }
.doc-list { margin: 0; padding-left: var(--space-5); display: grid; gap: var(--space-3); color: var(--text); }
.doc-list li { padding-left: var(--space-1); }
.doc-list li::marker { color: var(--text-3); font-family: var(--mono); font-size: 0.875rem; }
.doc-quote { margin: 0 0 var(--space-3); padding: var(--space-4) var(--space-5); background: var(--card); border: 1px solid var(--hairline); border-radius: 12px; font-size: 1.0625rem; line-height: 1.6; }
.doc-sec + .doc-sec { margin-top: var(--space-12); }
.news { margin-bottom: var(--space-12); background: var(--card); border: 1px solid var(--hairline); border-radius: var(--radius-card); overflow: hidden; }
.news a { display: grid; grid-template-columns: 80px minmax(0, 1fr); gap: var(--space-4); padding: var(--space-3) var(--space-6); text-decoration: none; font-size: 0.9375rem; line-height: 1.5rem;
  transition: background-color var(--dur-fast) var(--ease); }
.news a + a { border-top: 1px solid var(--hairline); }
.news a:hover { background: var(--raised); }
.news-date { font: 400 0.8125rem/1.5rem var(--mono); color: var(--text-2); white-space: nowrap; }
.tiles { display: grid; grid-template-columns: repeat(auto-fill, minmax(240px, 1fr)); gap: var(--space-4); }
.tiles a { display: grid; text-decoration: none; }
.tiles .doc-card { padding: var(--space-5) var(--space-6); transition: border-color var(--dur-fast) var(--ease); }
.tiles .doc-card h3 { margin-bottom: var(--space-1); }
.tiles .doc-card p { color: var(--text-2); font-size: 0.9375rem; }
.tiles a:hover .doc-card { border-color: var(--hairline-strong); }
.doc-empty { color: var(--text-2); padding: var(--space-4) 0; }
@media (max-width: 900px) {
  .doc-layout { grid-template-columns: minmax(0, 1fr); gap: var(--space-8); }
  .doc-side { position: static; max-height: none; padding: 0; }
}
@media (max-width: 720px) {
  .doc-card:has(table) { padding: var(--space-1) var(--space-5); }
  .doc-card thead { display: none; }
  .doc-card tr, .doc-card td { display: block; width: 100% !important; }
  .doc-card td { padding: 2px 0; border: 0; }
  .doc-card tr { padding: var(--space-3) 0; }
  .doc-card tr + tr { border-top: 1px solid var(--hairline); }
  .news a { padding-inline: var(--space-5); }
}
</style>"""

COMMANDS_JS = """<script>
(function () {
  var secs = [].slice.call(document.querySelectorAll(".doc-sec"));
  var home = document.getElementById("home");
  var links = [].slice.call(document.querySelectorAll(".doc-side a[data-sec]"));
  var box = document.getElementById("docSearch");
  var empty = document.getElementById("docEmpty");
  function show(id, scroll) {
    var found = secs.some(function (s) { return s.id === id; });
    secs.forEach(function (s) { s.hidden = !(found && s.id === id); });
    home.hidden = found;
    links.forEach(function (a) { a.classList.toggle("on", a.dataset.sec === (found ? id : "home")); });
    empty.hidden = true;
    if (scroll) window.scrollTo({ top: document.querySelector(".doc-layout").offsetTop - 72 });
  }
  function route(scroll) { show(decodeURIComponent(location.hash.slice(1)), scroll); }
  function search() {
    var q = box.value.trim().toLowerCase();
    if (!q) { route(false); return; }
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
  window.addEventListener("hashchange", function () { box.value = ""; secs.forEach(function (s) { [].forEach.call(s.querySelectorAll("[hidden]"), function (r) { r.hidden = false; }); }); route(true); });
  box.addEventListener("input", search);
  [].forEach.call(document.querySelectorAll("[data-nojs]"), function (e) { e.remove(); });
  route(!!location.hash);
})();
</script>"""


def keycap(label, glyph="", hidden=""):
    g = f'<span class="key-glyph">{glyph}</span>' if glyph else ""
    h = f'<span class="vh">{hidden}</span>' if hidden else ""
    return f'<kbd class="keycap">{label}{g}{h}</kbd>'


KEYS = [  # (text in commands.json, keycaps) — the visible text stays the same for search
    ("⇧ Shift + Right ⌥ Option", '<kbd class="keycap"><span class="key-glyph">⇧</span> Shift</kbd> + ' + keycap("Right ", "⌥", " Option")),
    ("Right ⌥ Option", keycap("Right ", "⌥", " Option")),
    ("Control + Option + P", " + ".join(keycap(k) for k in ("Control", "Option", "P"))),
]


def keys(html):
    """The signature keycap where the guide talks about holding a key."""
    for text, caps in KEYS:
        html = html.replace(text, caps)
    return html


def render_section(sec):
    out = [f'<section class="doc-sec" id="{sec["id"]}"><h2>{esc(sec["title"])}</h2>']
    kind = sec["kind"]
    if kind == "table":
        out.append('<div class="doc-card"><table><thead><tr>'
                   + "".join(f"<th>{esc(c)}</th>" for c in sec["cols"]) + "</tr></thead><tbody>")
        for row in sec["rows"]:
            out.append("<tr>" + "".join(f"<td>{keys(esc(c))}</td>" for c in row) + "</tr>")
        out.append("</tbody></table></div>")
    elif kind in ("steps", "bullets"):
        tag = "ol" if kind == "steps" else "ul"
        out.append(f'<div class="doc-card"><{tag} class="doc-list">'
                   + "".join(f"<li>{keys(esc(i))}</li>" for i in sec["items"]) + f"</{tag}></div>")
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
<meta name="theme-color" content="#0b0d14" media="(prefers-color-scheme: dark)">
<meta name="theme-color" content="#f5f7fa" media="(prefers-color-scheme: light)">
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
{NAV_JS}
</body>
</html>
""", root)


def write_commands_page(head_part, dictate_page, home_url):
    data = json.loads((SRC / "commands.json").read_text())
    head = re.sub(r"<title>.*?</title>", lambda m: f"<title>{esc(data['title'])} · Jarvis Control</title>", head_part, count=1)
    cats = data["categories"]
    secs = data["sections"]
    by_cat = {c["name"]: [s for s in secs if s["category"] == c["name"]] for c in cats}
    titles = {s["id"]: s["title"] for s in secs}
    side = ['<input id="docSearch" class="doc-search" type="search" placeholder="Search commands" aria-label="Search commands">',
            '<a href="#" data-sec="home" class="on">Home</a>']
    for c in cats:
        side.append(f'<h4>{esc(c["name"])}</h4>')
        side += [f'<a href="#{s["id"]}" data-sec="{s["id"]}">{esc(s["title"])}</a>' for s in by_cat[c["name"]]]
    news = "".join(f'<a href="#{n["section"]}"><span class="news-date">{esc(n["date"])}</span><span>{esc(n["text"])}</span></a>'
                   for n in data.get("whats_new", []))
    tiles = "".join(
        f'<a href="#{by_cat[c["name"]][0]["id"]}"><div class="doc-card"><h3>{esc(c["name"])}</h3><p>{esc(c["blurb"])}</p></div></a>'
        for c in cats if by_cat[c["name"]])
    home = (f'<div id="home"><h2>What\'s new</h2><div class="news">{news}</div><h2>Browse by topic</h2><div class="tiles">{tiles}</div></div>')
    body = f"""<nav class="nav" aria-label="Main"><div class="wrap">
<a class="brand" href="index.html"><span class="brand-mark" aria-hidden="true"></span>Jarvis Control</a>
<div class="nav-links"><a href="{home_url}">All apps</a><a href="{dictate_page}">Jarvis Dictate</a><a href="index.html">Overview</a><a href="commands.html" aria-current="page">Voice commands</a><a href="index.html#faq">FAQ</a></div>
<a class="btn btn-secondary btn-sm" href="index.html#download">Download</a>
<button class="nav-toggle" type="button" aria-expanded="false" aria-controls="nav-panel" aria-label="Menu" hidden><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path class="ico-open" d="M4 7h16M4 12h16M4 17h16"/><path class="ico-close" d="m6 6 12 12M18 6 6 18"/></svg></button></div></nav>
<main>
<header class="doc-hero"><div class="wrap">
<p class="section-label">Guide</p>
<h1>{esc(data['title'])}</h1>
<p class="lede">{esc(data['intro'])}</p>
<p class="meta">Guide version {esc(data['guide_version'])} · Jarvis Control</p>
</div></header>
<div class="wrap doc-layout">
<aside class="doc-side" aria-label="Topics">{"".join(side)}</aside>
<div class="doc-main">
{home}
{"".join(render_section(s) for s in secs)}
<p class="doc-empty" id="docEmpty" hidden>No commands match your search.</p>
</div></div>
</main>
<footer><div class="wrap"><a class="brand" href="index.html"><span class="brand-mark" aria-hidden="true"></span>Jarvis Control</a>
<span>© 2026 Jarvis. Speech recognition by Apple, on-device.</span></div></footer>
{COMMANDS_JS}
{NAV_JS}"""
    desc = "Everything you can say to Jarvis Control on your Mac: open apps, search, play videos and music, control the volume and more."
    doc = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="description" content="{desc}">
<meta name="theme-color" content="#0b0d14" media="(prefers-color-scheme: dark)">
<meta name="theme-color" content="#f5f7fa" media="(prefers-color-scheme: light)">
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
    text = text.replace("{{HOME_URL}}", apps["home"])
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
        head_part, "Jarvis Control for Mac: say it, and your Mac does it",
        "Voice control for Mac. Open apps, search, play music and video, and set the volume by voice. "
        "Private, offline, and it answers only to your voice.", "", control, ""))

    for f in (SRC / "img").iterdir():
        shutil.copy(f, DOCS / "img" / f.name)
    for f in (SRC / "fonts").iterdir():
        shutil.copy(f, DOCS / "fonts" / f.name)
    total = sum(p.stat().st_size for p in DOCS.rglob("*") if p.is_file())
    print(f"docs/: {len(list(DOCS.rglob('*.*')))} files, {total / 1024:.0f} KB")

    # --- Voice commands page (docs/commands.html), from website/commands.json ----------
    write_commands_page(head_part, apps["dictate"]["page"], apps["home"])


if __name__ == "__main__":
    main()
