import JarvisDictation
import AppKit
import Combine
import SwiftUI
import JarvisCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = AppSettings()
    private lazy var controlSettings = ControlSettings(app: settings)
    private lazy var controller: DictationController = {
        let c = DictationController(settings: settings, identity: .control)
        // Double-tap Right ⌥ (or ⌃⌥P) pauses and resumes listening.
        c.pauseGestureEnabled = true
        return c
    }()
    /// Voice commands on top of the engine. The controller holds its delegate weakly, so it lives here.
    private var session: ControlSession?
    private var statusItem: NSStatusItem!
    private var pauseItem: NSMenuItem!
    private var overlay: OverlayPanel!
    private var settingsWindow: NSWindow?
    private var welcomeWindow: OnboardingWindow?
    private var toggleItem: NSMenuItem!
    private var alwaysListenItem: NSMenuItem!
    private var bag = Set<AnyCancellable>()
    private lazy var menuBarLogo = MenuBarLogo { [weak self] image in self?.statusItem.button?.image = image }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostic: `Jarvis --list-videos` prints the videos Jarvis can see in the front browser.
        if CommandLine.arguments.contains("--list-videos") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                let items = await PageVideos.visible()
                print("front app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"); videos: \(items.count)")
                for (i, it) in items.enumerated() { print("\(i + 1). \(it.title.prefix(60))  @\(Int(it.frame.minX)),\(Int(it.frame.minY))") }
                exit(0)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            if CommandLine.arguments.contains("--fresh") { controller.hideVoiceProfileForSnapshot() }
            Snapshots.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), settings: settings,
                          control: controlSettings, controller: controller)
            exit(0)
        }
        // Before anything can start a session (the controller re-arms "Hey Jarvis" on its own timer).
        session = ControlSession(controller: controller, settings: controlSettings,
                                 commands: VoiceCommands(injector: controller.injector))
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        overlay = OverlayPanel(controller: controller)
        buildMenu()
        render(.idle)

        controller.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.render($0) }
            .store(in: &bag)
        // Command results ("Opening Spotify") keep the overlay up for a moment.
        controller.$feedback
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.feedback = $0; self?.updateOverlay() }
            .store(in: &bag)

        NotificationCenter.default.addObserver(forName: .jarvisNeedsPermissions, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.welcomeWindow?.isVisible == true { return }
                self.openSettings(tab: .permissions)
            }
        }
        NotificationCenter.default.addObserver(forName: .jarvisShowWelcome, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showWelcome() }
        }

        if !settings.onboardingDone {
            // First launch for this Mac user: the welcome guide explains Jarvis, asks for
            // permissions and records *their* voice. Nothing is preset for anyone.
            controller.warmUp()
            showWelcome()
        } else if Permissions.allGranted {
            controller.warmUp()
        } else {
            Task {
                await Permissions.requestAll()
                controller.restartHotkeyMonitor()
                openSettings(tab: .permissions)
                controller.warmUp()
            }
        }
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        let header = NSMenuItem(title: Brand.name, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        toggleItem = NSMenuItem(title: "Start Dictation", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        alwaysListenItem = NSMenuItem(title: "Always Listen for “Hey Jarvis”", action: #selector(toggleAlwaysListen), keyEquivalent: "")
        alwaysListenItem.target = self
        menu.addItem(alwaysListenItem)
        pauseItem = NSMenuItem(title: "Pause Listening  (double-tap Right ⌥)", action: #selector(togglePauseFromMenu), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        let s = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        s.target = self
        menu.addItem(s)
        let w = NSMenuItem(title: "Welcome Guide…", action: #selector(showWelcome), keyEquivalent: "")
        w.target = self
        menu.addItem(w)
        let a = NSMenuItem(title: "About Jarvis", action: #selector(openAbout), keyEquivalent: "")
        a.target = self
        menu.addItem(a)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Jarvis", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc private func togglePauseFromMenu() { controller.togglePause() }

    @objc private func toggleAlwaysListen() {
        settings.wakeWord.toggle()
        controller.wakeWordSettingChanged()
    }

    func menuWillOpen(_ menu: NSMenu) {
        alwaysListenItem.state = settings.wakeWord ? .on : .off
        pauseItem.title = controller.userPaused ? "Resume Listening  (double-tap Right ⌥)" : "Pause Listening  (double-tap Right ⌥)"
        controller.restartHotkeyMonitor()
        let hint = controller.hotkeyActive
            ? "Hold \(settings.hotkey.title) to talk · ⇧ Shift + it for a command" + (settings.wakeWord ? " · or say “Hey Jarvis”" : "")
            : "⚠️ Hotkey inactive: grant Accessibility in Settings…"
        menu.items.first?.title = controller.status.isEmpty ? hint : controller.status
    }

    private func render(_ state: DictationController.State) {
        // Use the `state` passed in: @Published fires before the property changes.
        let active = state == .starting || state == .listening || state == .finishing
        if menuBarLogo.isAvailable {
            // The 3D logo: still when idle, animated while listening for "Hey Jarvis"
            // or dictating, with a green dot while dictating.
            menuBarLogo.update(animating: active || state == .armed, recording: active)
        } else {
            let symbol = active ? "mic.fill" : (state == .armed ? "waveform" : "mic")
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Jarvis")
            if active {
                let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
                statusItem.button?.image = image?.withSymbolConfiguration(config)
            } else {
                image?.isTemplate = true
                statusItem.button?.image = image
            }
        }
        toggleItem?.title = active ? "Stop Dictation" : "Start Dictation"

        overlayActive = active
        updateOverlay()
    }

    private var overlayActive = false
    private var feedback = ""

    private func updateOverlay() {
        if (overlayActive && settings.showOverlay) || !feedback.isEmpty {
            if !overlay.isVisible { overlay.showAtBottomCenter() }
        } else {
            overlay.orderOut(nil)
        }
    }

    @objc private func toggle() { controller.toggleFromMenu() }

    @objc private func openSettingsFromMenu() { openSettings(tab: .general) }
    @objc private func openAbout() { openSettings(tab: .about) }

    func openSettings(tab: SettingsView.Tab) {
        // Rebuilt each time so it opens on the requested tab.
        let host = NSHostingController(rootView: SettingsView(settings: settings, control: controlSettings,
                                                              controller: controller, tab: tab))
        if let w = settingsWindow {
            w.contentViewController = host
        } else {
            let w = NSWindow(contentViewController: host)
            w.title = "Jarvis Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showWelcome() {
        if welcomeWindow == nil {
            let w = OnboardingWindow(settings: settings, controller: controller) { [weak self] in
                self?.welcomeWindow?.close()
            }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    // Closing the guide early counts as done: it's always in the menu.
                    self?.settings.onboardingDone = true
                    self?.welcomeWindow = nil
                }
            }
            w.center()
            welcomeWindow = w
        }
        settingsWindow?.close()
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }
}

// Debug mode: `Jarvis --voice-score enroll1.aiff,enroll2.aiff test1.aiff test2.aiff …`
// builds a voiceprint from the enroll clips and prints how closely each test clip matches.
if let i = CommandLine.arguments.firstIndex(of: "--voice-score"), i + 2 < CommandLine.arguments.count {
    guard let embedder = SpeakerEmbedder.shared else { print("ERROR: voice model not loaded"); exit(1) }
    func emb(_ path: String) -> [Float]? {
        guard let s = try? AudioFileReader.samples(URL(fileURLWithPath: path)) else { return nil }
        return embedder.embed(VoiceMatch.trimSilence(s, sampleRate: 16_000), sampleRate: 16_000)
    }
    let enroll = CommandLine.arguments[i + 1].split(separator: ",").compactMap { emb(String($0)) }
    let profile = VoiceProfile(embeddings: enroll)
    print("enrolled \(enroll.count) clips, dim \(embedder.dimension)")
    for path in CommandLine.arguments[(i + 2)...] {
        let t0 = Date()
        if let e = emb(path) {
            print(String(format: "%.3f  %@  (%.0f ms)", profile.score(e), (path as NSString).lastPathComponent, Date().timeIntervalSince(t0) * 1000))
        }
    }
    exit(0)
}

// Debug mode: `Jarvis --wake-eval <dir> [--strangers a.aiff,b.aiff]` re-scores the wake
// clips saved by `--debug-wake --debug-wake-save <dir>` against the saved voiceprint, with
// several clip lengths and scoring rules, so the voice check can be tuned on real audio.
if let i = CommandLine.arguments.firstIndex(of: "--wake-eval"), i + 1 < CommandLine.arguments.count {
    guard let embedder = SpeakerEmbedder.shared else { print("ERROR: voice model not loaded"); exit(1) }
    guard let profile = VoiceProfile.load(for: .control) else { print("ERROR: no voiceprint saved"); exit(1) }
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
    let centroid = profile.centroid
    /// centroid = the app's rule today; max = best single enrollment take; top2 = mean of the best two.
    func scores(_ e: [Float]) -> (centroid: Float, max: Float, top2: Float) {
        let each = profile.embeddings.map { VoiceMatch.cosine($0, e) }.sorted(by: >)
        return (VoiceMatch.cosine(centroid, e), each.first ?? 0, each.prefix(2).reduce(0, +) / Float(min(2, each.count)))
    }
    func row(_ label: String, _ clip: [Float], _ sr: Double) {
        guard let e = embedder.embed(clip, sampleRate: sr) else { print("  \(label): too short"); return }
        let s = scores(e)
        print(String(format: "  %-28@ %.2fs   centroid %.2f   max %.2f   top2 %.2f", label as NSString, Double(clip.count) / sr, s.centroid, s.max, s.top2))
    }
    print("voiceprint: \(profile.embeddings.count) takes")
    let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    for json in files {
        guard let data = try? Data(contentsOf: json),
              let meta = try? JSONDecoder().decode(WakeDebug.SavedWake.self, from: data),
              let raw = try? Data(contentsOf: json.deletingPathExtension().appendingPathExtension("f32")) else { continue }
        let samples = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let ring = AudioRing(sampleRate: meta.sampleRate, startTime: meta.ringStart, samples: samples)
        let words = meta.words.map { TimedWord(text: $0.text, start: $0.start, end: $0.end) }
        let range = WakePhrase.timeRange(in: words).map { String(format: "%.2f–%.2f", $0.start, $0.end) } ?? "no timing"
        print("\(json.deletingPathExtension().lastPathComponent)  (phrase at \(range)s)")
        for w in [1.1, 1.6, 2.2] {
            row(String(format: "phrase, window %.1fs", w), VoiceGate.wakeClip(ring: ring, words: words, window: w), meta.sampleRate)
        }
        if let r = WakePhrase.timeRange(in: words) {
            let clip = VoiceMatch.trimSilence(ring.slice(from: r.start - 0.15, to: r.end + 0.8), sampleRate: meta.sampleRate)
            row("phrase + 0.8s after", clip, meta.sampleRate)
        }
    }
    // --xval: would a voiceprint that also learned from real "Hey Jarvis" clips score better?
    // Each utterance is scored against the setup takes plus every *other* utterance.
    var realEmbeddings: [(key: Int, e: [Float])] = []
    let learn = CommandLine.arguments.contains("--learn")
    if CommandLine.arguments.contains("--xval") || learn {
        for json in files {
            guard let data = try? Data(contentsOf: json),
                  let meta = try? JSONDecoder().decode(WakeDebug.SavedWake.self, from: data),
                  let raw = try? Data(contentsOf: json.deletingPathExtension().appendingPathExtension("f32")) else { continue }
            let samples = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let ring = AudioRing(sampleRate: meta.sampleRate, startTime: meta.ringStart, samples: samples)
            let words = meta.words.map { TimedWord(text: $0.text, start: $0.start, end: $0.end) }
            guard let r = WakePhrase.timeRange(in: words),
                  let e = embedder.embed(VoiceGate.wakeClip(ring: ring, words: words), sampleRate: meta.sampleRate) else { continue }
            // Interim and final results of one utterance are (nearly) the same audio: keep one.
            _ = r
            if !realEmbeddings.contains(where: { VoiceMatch.cosine($0.e, e) > 0.9 }) { realEmbeddings.append((realEmbeddings.count, e)) }
        }
        print("\ncross-check: \(realEmbeddings.count) distinct real utterances")
        var plain: [Float] = [], learned: [Float] = [], learnedMax: [Float] = []
        for (k, e) in realEmbeddings {
            let others = realEmbeddings.filter { $0.key != k }.map(\.e)
            let p = VoiceProfile(embeddings: profile.embeddings + others)
            plain.append(profile.score(e))
            learned.append(p.score(e))
            learnedMax.append(p.embeddings.map { VoiceMatch.cosine($0, e) }.max() ?? 0)
        }
        func summary(_ name: String, _ v: [Float]) {
            let s = v.sorted()
            print(String(format: "  %-34@ min %.2f  median %.2f  max %.2f   ≥0.50: %d/%d   ≥0.40: %d/%d", name as NSString,
                         s.first ?? 0, s[s.count / 2], s.last ?? 0, s.filter { $0 >= 0.5 }.count, s.count, s.filter { $0 >= 0.4 }.count, s.count))
        }
        summary("setup takes only (today)", plain)
        summary("setup + real clips, centroid", learned)
        summary("setup + real clips, best single", learnedMax)
        // --learn: add these real clips to the saved voiceprint (the owner's own test session).
        if learn {
            var updated = profile
            for (_, e) in realEmbeddings { updated.learn(e) }
            do { try updated.save(for: .control); print("learned \(updated.learned?.count ?? 0) real clips into the voiceprint") }
            catch { print("ERROR saving voiceprint: \(error)") }
        }
    }
    if let s = CommandLine.arguments.firstIndex(of: "--strangers"), s + 1 < CommandLine.arguments.count {
        print("other voices (should stay low)")
        if !realEmbeddings.isEmpty {
            let p = VoiceProfile(embeddings: profile.embeddings + realEmbeddings.map(\.e))
            for path in CommandLine.arguments[s + 1].split(separator: ",") {
                guard let samples = try? AudioFileReader.samples(URL(fileURLWithPath: String(path))),
                      let e = embedder.embed(VoiceMatch.trimSilence(samples, sampleRate: 16_000), sampleRate: 16_000) else { continue }
                print(String(format: "  %-20@ vs learned voiceprint: centroid %.2f  best single %.2f",
                             (String(path) as NSString).lastPathComponent as NSString, p.score(e),
                             p.embeddings.map { VoiceMatch.cosine($0, e) }.max() ?? 0))
            }
        }
        for path in CommandLine.arguments[s + 1].split(separator: ",") {
            guard let samples = try? AudioFileReader.samples(URL(fileURLWithPath: String(path))) else { continue }
            row((String(path) as NSString).lastPathComponent, VoiceMatch.trimSilence(samples, sampleRate: 16_000), 16_000)
        }
    }
    exit(0)
}

// Debug mode: `Jarvis --transcribe-file speech.aiff [--enroll a.aiff,b.aiff]` streams a
// recording through the same on-device engine and prints interim (~) and final (✓)
// results as they arrive. With --enroll, the first "Hey Jarvis" is also checked
// against a voiceprint made from those clips, exactly as the app does.
if let i = CommandLine.arguments.firstIndex(of: "--transcribe-file"), i + 1 < CommandLine.arguments.count {
    let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    let localeID = CommandLine.arguments.firstIndex(of: "--locale").map { CommandLine.arguments[$0 + 1] } ?? "en_US"
    let engine = SpeechEngine()
    var transcript = Transcript()
    let t0 = Date()
    var profile: VoiceProfile?
    if let e = CommandLine.arguments.firstIndex(of: "--enroll"), e + 1 < CommandLine.arguments.count,
       let embedder = SpeakerEmbedder.shared {
        profile = VoiceProfile(embeddings: CommandLine.arguments[e + 1].split(separator: ",").compactMap {
            guard let s = try? AudioFileReader.samples(URL(fileURLWithPath: String($0))) else { return nil }
            return embedder.embed(VoiceMatch.trimSilence(s, sampleRate: 16_000), sampleRate: 16_000)
        })
    }
    var checked = false
    engine.onResult = { text, isFinal, words in
        transcript.apply(text, isFinal: isFinal)
        if CommandLine.arguments.contains("--words") {
            print("   words:", words.map { String(format: "[%@ %.2f-%.2f]", $0.text, $0.start, $0.end) }.joined(separator: " "))
        }
        if let profile, !checked, WakePhrase.contains(transcript.text) {
            checked = true
            let range = WakePhrase.timeRange(in: words).map { String(format: "%.2f–%.2fs", $0.start, $0.end) } ?? "no timing"
            let verdict = VoiceGate.check(ring: engine.recentAudio, words: words, profile: profile,
                                          threshold: VoiceStrictness.balanced.threshold)
            print("VOICE: wake audio \(range) → \(verdict)")
        }
        var line = String(format: "%5.2fs %@ %@", Date().timeIntervalSince(t0), isFinal ? "✓" : "~", transcript.text)
        if let typed = WakePhrase.textAfterWake(in: transcript.text) { line += "   ⟶ Hey Jarvis would type: “\(typed)”" }
        print(line)
    }
    Task {
        do {
            try await engine.start(locale: Locale(identifier: localeID), source: .file(url))
            try await Task.sleep(for: .seconds(FileFeeder.duration(url) + 0.5))
            await engine.stop()
            print("FINAL: \(transcript.text)")
            exit(0)
        } catch {
            print("ERROR: \(error.localizedDescription) (\(error))")
            exit(1)
        }
    }
    RunLoop.main.run()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

/// The animated logo in the menu bar. Frames are drawn once (18 pt, plus a copy with a
/// green "dictating" dot) and swapped on a 15 fps timer only while animating.
@MainActor
final class MenuBarLogo {
    private static let fps = 15.0
    private let plain: [NSImage]
    private let dotted: [NSImage]
    private let show: (NSImage) -> Void
    private var timer: Timer?
    private var index = 0
    private var recording = false

    var isAvailable: Bool { !plain.isEmpty }

    init(show: @escaping (NSImage) -> Void) {
        self.show = show
        let size = NSSize(width: 18, height: 18)
        let frames = LogoLoop.load(maxPixelSize: 54, step: 2) // 30 fps loop -> 15 fps
        plain = frames.map { NSImage(cgImage: $0, size: size) }
        dotted = frames.map { cg in
            NSImage(size: size, flipped: false) { rect in
                NSImage(cgImage: cg, size: size).draw(in: rect)
                let dot = NSRect(x: rect.maxX - 7.5, y: rect.minY, width: 7.5, height: 7.5)
                NSColor(Brand.success).setFill()
                NSBezierPath(ovalIn: dot).fill()
                return true
            }
        }
        plain.forEach { $0.accessibilityDescription = "Jarvis" }
        dotted.forEach { $0.accessibilityDescription = "Jarvis, dictating" }
    }

    func update(animating: Bool, recording: Bool) {
        self.recording = recording
        let animate = animating && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            if timer == nil {
                let t = Timer(timeInterval: 1 / Self.fps, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.advance() }
                }
                RunLoop.main.add(t, forMode: .common) // keeps going while the menu is open
                timer = t
            }
        } else {
            timer?.invalidate()
            timer = nil
            index = 0
        }
        draw()
    }

    private func advance() {
        index = (index + 1) % plain.count
        draw()
    }

    private func draw() {
        show((recording ? dotted : plain)[index])
    }

    /// For `--snapshot`: one frame, plain or with the dictating dot.
    func frame(_ i: Int, recording: Bool) -> NSImage? {
        let list = recording ? dotted : plain
        return list.isEmpty ? nil : list[i % list.count]
    }
}
