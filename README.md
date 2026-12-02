<p align="center"><img src="website/img/logo-loop.webp" width="160" alt="Jarvis logo"></p>

# Jarvis Control

Jarvis Control: run your Mac by voice. Includes everything in Jarvis Dictate. Typing and listening live in [jarvis-dictate](https://github.com/Sai-Preetham007/jarvis-dictate) (the engine); commands, clicking and the command router live here.

Say "Hey Jarvis", then say what you want: open apps, switch windows, search the web, play videos and music, set the volume, click what's on screen. It also types what you dictate. Everything runs on your Mac, and it answers only to your voice.

Website and voice-commands guide: <https://sai-preetham007.github.io/jarvis-control/>

## Download

**[Download Jarvis Control for Mac (free)](https://github.com/Sai-Preetham007/jarvis-control/releases/latest/download/JarvisControl.dmg)**
· [Release notes](https://github.com/Sai-Preetham007/jarvis-control/releases/latest)

Requires a Mac with Apple silicon (M1 or later) and macOS 26 or later.

1. Open **JarvisControl.dmg** and drag **Jarvis Control** into **Applications**.
2. The first time, macOS may say "Apple could not verify Jarvis Control". Jarvis isn't registered with Apple yet, so confirm once: click **Done**, open **System Settings > Privacy & Security**, scroll down, click **Open Anyway** and confirm.
3. The welcome guide walks you through permissions, teaching Jarvis your voice, and a quick test.

Only want voice typing? [Jarvis Dictate](https://sai-preetham007.github.io/jarvis-dictate/) is a separate, smaller app.

## Build from source

Requirements: macOS 26 (Tahoe) or later on Apple silicon, the Xcode Command Line Tools (`xcode-select --install`), and a Rust toolchain (`cargo`).

```sh
git clone https://github.com/Sai-Preetham007/jarvis-control && cd jarvis-control
make cert      # optional, one time: local code-signing cert so macOS remembers permissions
make app       # builds build/Jarvis Control.app
make test      # swift run JarvisControlChecks + cargo test (core/)
make install   # builds, copies to /Applications, launches
make dmg       # build/JarvisControl.dmg installer, as published in Releases
```

The first build needs network access: SwiftPM fetches `jarvis-dictate` (the engine) and the voice-ID XCFramework from its release, cargo fetches `jarvis-core`, and `make voiceid` downloads the 28 MB speaker model into `vendor/` once.

### Trying an engine change locally

Jarvis Control depends on `jarvis-dictate` as a SwiftPM package. To build against a local checkout next to this one:

```sh
swift package edit jarvis-dictate --path ../jarvis-dictate
# ...change the engine, run make test / make app...
swift package unedit jarvis-dictate    # before committing
```

## Layout

```
Sources/
  ControlLogic/          pure Control logic (tested)
  JarvisControlApp/      the app: command handling, clicking, music ducking, settings, welcome guide
  JarvisControlChecks/   the `make test` runner
core/
  jarvis-commands/       Rust command router (jarvis-route), built into the app
Resources/               Info.plist, icons, DMG notes
scripts/                 build-site.py, fetch-voiceid.sh, make-cert.sh, make-icon-from-video.py
website/                 sources for the website (page.html, control.html, commands.json, apps.json)
docs/                    the built website, served by GitHub Pages (python3 scripts/build-site.py)
```

## Troubleshooting

- **Hotkey or clicking does nothing:** check Accessibility in System Settings > Privacy & Security. After a rebuild without `make cert`, remove Jarvis Control there and add it again.
- **Reset all permissions:** `make uninstall`.

## License

MIT
