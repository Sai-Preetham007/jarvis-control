import JarvisDictation
import AppKit
import Combine
import SwiftUI

/// The first-launch welcome guide: what Jarvis does → permissions → teach it your
/// voice → try it → done. Shown once per Mac user; reopen from the menu.
@MainActor
final class OnboardingWindow: NSWindow {
    static let size = NSSize(width: 780, height: 600)

    init(settings: AppSettings, controller: DictationController, page: OnboardingView.Page = .welcome,
         onFinish: @escaping () -> Void) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.titled, .closable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        title = "Welcome to Jarvis"
        contentView = NSHostingView(rootView: OnboardingView(settings: settings, controller: controller,
                                                             page: page, onFinish: onFinish))
    }
}

struct OnboardingView: View {
    enum Page: Int, CaseIterable { case welcome, permissions, voice, tryIt, done }

    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @StateObject private var nav: ViewState<Page>
    private var page: Page { nav.value }
    let onFinish: () -> Void

    @StateObject private var perms = PermissionStatus()
    @StateObject private var enrollment: VoiceEnrollment
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(settings: AppSettings, controller: DictationController, page: Page = .welcome, onFinish: @escaping () -> Void) {
        self.settings = settings
        self.controller = controller
        _nav = StateObject(wrappedValue: ViewState(page))
        self.onFinish = onFinish
        _enrollment = StateObject(wrappedValue: VoiceEnrollment(controller: controller))
    }

    var body: some View {
        ZStack {
            Brand.background.ignoresSafeArea()
            RadialGradient(colors: [Brand.lavender.opacity(0.18), .clear], center: .init(x: 0.5, y: 0.25),
                           startRadius: 0, endRadius: 420)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                ProgressDots(count: Page.allCases.count, current: page.rawValue)
                    .padding(.top, 22)
                Group {
                    switch page {
                    case .welcome: welcome
                    case .permissions: permissions
                    case .voice: voice
                    case .tryIt: tryIt
                    case .done: done
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 48)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .opacity))
                bottomBar
            }
        }
        .foregroundStyle(.white)
        .frame(width: OnboardingWindow.size.width, height: OnboardingWindow.size.height)
        .onReceive(timer) { _ in
            if perms.refresh() { controller.restartHotkeyMonitor() }
        }
    }

    // MARK: Pages

    private var welcome: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            AppIconView(size: 108)
                .shadow(color: Brand.lavender.opacity(0.35), radius: 24)
            Text("Meet Jarvis").font(.system(size: 40, weight: .bold))
            GradientText(Brand.tagline, font: .system(size: 22, weight: .semibold))
            Text(Brand.pitch)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560)
            HStack(alignment: .top, spacing: 14) {
                ForEach(Brand.features, id: \.title) { f in
                    Card(fill: true) {
                        VStack(alignment: .leading, spacing: 10) {
                            IconTile(symbol: f.icon)
                            Text(f.title).font(.system(size: 14, weight: .semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Text(f.detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)
            Spacer(minLength: 0)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 18) {
            header("Give Jarvis three permissions",
                   "macOS asks you to approve these once. Jarvis only uses them to hear you and type for you, and everything stays on this Mac.")
            VStack(spacing: 12) {
                PermissionCard(symbol: "mic.fill", title: "Microphone", detail: "So Jarvis can hear you.",
                               granted: perms.mic) {
                    Task { if await !Permissions.requestMicrophone() { Permissions.openSettings("Privacy_Microphone") } }
                }
                PermissionCard(symbol: "text.bubble.fill", title: "Speech Recognition",
                               detail: "Turns your speech into text, on-device.", granted: perms.speech) {
                    Task { if await !Permissions.requestSpeech() { Permissions.openSettings("Privacy_SpeechRecognition") } }
                }
                PermissionCard(symbol: "keyboard.fill", title: "Accessibility",
                               detail: "Lets Jarvis type into other apps and notice your shortcut key.", granted: perms.ax) {
                    Permissions.requestAccessibility()
                    Permissions.openSettings("Privacy_Accessibility")
                }
            }
            Text(perms.allGranted
                 ? "All set. Jarvis has everything it needs."
                 : "For Accessibility, switch Jarvis on in System Settings, then come back here. This page updates by itself.")
                .font(.system(size: 12))
                .foregroundStyle(perms.allGranted ? Brand.success : .white.opacity(0.6))
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
    }

    private var voice: some View {
        let saved = controller.voiceProfile != nil
        let recording = enrollment.isBusy
        return VStack(spacing: 16) {
            header("Teach Jarvis your voice",
                   "Say “Hey Jarvis” five times. After that, Jarvis wakes up only for you, not for colleagues, the TV or a video call.",
                   centered: true)
            MicOrb(level: CGFloat(enrollment.level), active: recording, done: saved && !recording)
                .frame(width: 150, height: 150)
                .padding(.vertical, 4)
            TakeDots(total: VoiceEnrollment.takes,
                     done: recording || enrollment.justSaved ? enrollment.completedTakes : (saved ? VoiceEnrollment.takes : 0))
            Text(voiceMessage(saved: saved))
                .font(.system(size: 15, weight: recording ? .semibold : .regular))
                .foregroundStyle(recording ? .white : .white.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520, minHeight: 40)
            HStack(spacing: 12) {
                if saved && !recording {
                    Button("Record again") { enrollment.enroll() }.buttonStyle(SecondaryButtonStyle())
                    Button("Test my voice") { enrollment.test() }.buttonStyle(SecondaryButtonStyle())
                } else {
                    Button(recording ? "Listening…" : "Start") { enrollment.enroll() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(recording || !perms.mic)
                }
            }
            Text(perms.mic ? "Your voiceprint is stored only on this Mac. Change it anytime in Settings → Voice."
                           : "Allow the Microphone first (previous step).")
                .font(.system(size: 11))
                .foregroundStyle(perms.mic ? .white.opacity(0.5) : .orange)
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
    }

    private func voiceMessage(saved: Bool) -> String {
        if !enrollment.message.isEmpty { return enrollment.message }
        return saved ? "Your voice is set up. Only you can say “Hey Jarvis”."
                     : "Press Start, then say “Hey Jarvis” each time the circle lights up."
    }

    private var tryIt: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 16) {
                header("Try it now", "Click the box on the right, then use either way to dictate.")
                HowTo(step: "1") {
                    HStack(spacing: 6) { Text("Hold"); Keycap(label: settings.hotkey.keycap); Text("and talk") }
                } detail: { Text("Let go to finish. Or tap once to start and tap again to stop.") }
                HowTo(step: "2") {
                    Text("Say “Hey Jarvis, …”")
                } detail: { Text("Hands-free. Everything after “Hey Jarvis” is typed.") }
                HowTo(step: "3") {
                    Text("Say “Thanks Jarvis”")
                } detail: { Text("Finishes right away. Or just stop talking for \(Int(settings.silenceSeconds)) seconds.") }
                HStack {
                    Text("Shortcut key").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                    Picker("", selection: $settings.hotkey) {
                        ForEach(HotkeyChoice.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                    .onChange(of: settings.hotkey) { _, new in controller.setHotkey(new) }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 330)
            VStack(alignment: .leading, spacing: 8) {
                TryBox()
                Text(tryStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(controller.hotkeyActive ? .white.opacity(0.55) : .orange)
            }
        }
        .padding(.top, 24)
    }

    private var tryStatus: String {
        if !controller.status.isEmpty { return controller.status }
        if !controller.hotkeyActive { return "Shortcut key not active yet: allow Accessibility (step 2)." }
        if controller.isActive { return "Listening… your words appear in the box." }
        return settings.wakeWord ? "Ready. Hold the key, or say “Hey Jarvis”." : "Ready. Hold the key to talk."
    }

    private var done: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            ZStack {
                Circle().fill(Brand.accent).frame(width: 88, height: 88)
                    .shadow(color: Brand.lavender.opacity(0.5), radius: 24)
                Image(systemName: "checkmark").font(.system(size: 40, weight: .bold)).foregroundStyle(Brand.night)
            }
            Text("You’re all set").font(.system(size: 34, weight: .bold))
            Text("Jarvis lives in your menu bar. Use it in any app, any time.")
                .font(.system(size: 15)).foregroundStyle(.white.opacity(0.75))
            MenuBarPreview().padding(.top, 6).padding(.bottom, 26)
            Card {
                VStack(spacing: 12) {
                    SwitchRow(title: "Open Jarvis automatically when I log in", isOn: $settings.launchAtLogin)
                    Divider().overlay(.white.opacity(0.08))
                    SwitchRow(title: "Listen for “Hey Jarvis”", isOn: $settings.wakeWord)
                        .onChange(of: settings.wakeWord) { _, _ in controller.wakeWordSettingChanged() }
                }
            }
            .frame(width: 460)
            Spacer(minLength: 0)
        }
    }

    // MARK: Pieces

    private func header(_ title: String, _ subtitle: String, centered: Bool = false) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 8) {
            Text(title).font(.system(size: 28, weight: .bold))
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: centered ? 560 : .infinity, alignment: centered ? .center : .leading)
    }

    private var bottomBar: some View {
        HStack {
            if page != .welcome && page != .done {
                Button("Back") { go(-1) }.buttonStyle(SecondaryButtonStyle())
            }
            Spacer()
            switch page {
            case .welcome:
                Button("Get started") { go(1) }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            case .permissions:
                if !perms.allGranted { Button("Skip for now") { go(1) }.buttonStyle(SecondaryButtonStyle()) }
                Button("Continue") { go(1) }.buttonStyle(PrimaryButtonStyle()).disabled(!perms.allGranted)
            case .voice:
                if controller.voiceProfile == nil {
                    Button("Skip: anyone can say “Hey Jarvis”") { go(1) }
                        .buttonStyle(SecondaryButtonStyle()).disabled(enrollment.isBusy)
                }
                Button("Continue") { go(1) }.buttonStyle(PrimaryButtonStyle())
                    .disabled(controller.voiceProfile == nil || enrollment.isBusy)
            case .tryIt:
                Button("Continue") { go(1) }.buttonStyle(PrimaryButtonStyle())
            case .done:
                Button("Start using Jarvis") { onFinish() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 22)
        .background(Color.black.opacity(0.18))
    }

    private func go(_ delta: Int) {
        guard let next = Page(rawValue: page.rawValue + delta) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { nav.value = next }
    }
}

// MARK: - Components

private struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(Brand.lavender)
        }
    }
}

private struct ProgressDots: View {
    let count: Int
    let current: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.white.opacity(i < current ? 0.5 : 0.18)))
                    .frame(width: i == current ? 28 : 8, height: 8)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: current)
    }
}

private struct PermissionCard: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let grant: () -> Void
    var body: some View {
        Card {
            HStack(spacing: 14) {
                IconTile(symbol: symbol, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                if granted {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Brand.success)
                } else {
                    Button("Allow", action: grant).buttonStyle(PrimaryButtonStyle())
                }
            }
        }
    }
}

/// Big microphone that glows with your voice while recording.
private struct MicOrb: View {
    var level: CGFloat
    var active: Bool
    var done: Bool
    var body: some View {
        ZStack {
            Circle()
                .fill(Brand.lavender.opacity(active ? 0.10 + 0.25 * level : 0.06))
                .scaleEffect(active ? 1 + 0.25 * level : 1)
            Circle()
                .strokeBorder(Brand.accent, lineWidth: active ? 4 : 2)
                .padding(18)
                .shadow(color: Brand.lavender.opacity(active ? 0.7 : 0.2), radius: active ? 18 : 6)
            Circle().fill(Brand.night.opacity(0.6)).padding(22)
            Image(systemName: done ? "checkmark" : "mic.fill")
                .font(.system(size: 46, weight: .semibold))
                .foregroundStyle(done ? AnyShapeStyle(Brand.success) : AnyShapeStyle(Brand.accent))
        }
        .animation(.easeOut(duration: 0.1), value: level)
        .animation(.easeInOut(duration: 0.3), value: active)
    }
}

private struct TakeDots: View {
    let total: Int
    let done: Int
    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<total, id: \.self) { i in
                Circle()
                    .fill(i < done ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.white.opacity(0.15)))
                    .frame(width: 12, height: 12)
            }
        }
        .animation(.easeInOut, value: done)
    }
}

private struct HowTo<Title: View, Detail: View>: View {
    let step: String
    @ViewBuilder var title: Title
    @ViewBuilder var detail: Detail
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(step)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Brand.night)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Brand.accent))
            VStack(alignment: .leading, spacing: 4) {
                title.font(.system(size: 15, weight: .semibold))
                detail.font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A text box to dictate into during the welcome guide.
private struct TryBox: View {
    @StateObject private var box = ViewState("")
    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $box.value)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(12)
            if box.value.isEmpty {
                Text("Click here, then try:\n“Hey Jarvis, remind me to send the report on Friday.”")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.horizontal, 17)
                    .padding(.vertical, 12)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300, maxHeight: 300)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Brand.accent.opacity(0.6), lineWidth: 1.5))
    }
}

/// A sketch of the menu bar showing where Jarvis lives.
private struct MenuBarPreview: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Brand.accent.opacity(0.35)).frame(width: 30, height: 22)
                Image(systemName: "waveform").foregroundStyle(.white)
            }
            Text("Wed 9:41").font(.system(size: 12, weight: .medium))
        }
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Capsule().fill(.white.opacity(0.08)))
        .overlay(alignment: .bottom) {
            Text("↑ Jarvis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.lavender)
                .offset(x: 18, y: 22)
        }
    }
}
