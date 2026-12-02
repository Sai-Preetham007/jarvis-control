import JarvisDictation
import Combine
import SwiftUI

/// Settings window: General · Voice · Permissions · About.
struct SettingsView: View {
    enum Tab: String, CaseIterable {
        case general, voice, permissions, about
        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        var icon: String {
            switch self {
            case .general: return "gearshape.fill"
            case .voice: return "person.wave.2.fill"
            case .permissions: return "lock.shield.fill"
            case .about: return "info.circle.fill"
            }
        }
    }

    @ObservedObject var settings: AppSettings
    /// Jarvis Control's own settings (commands, music, follow-ups).
    @ObservedObject var control: ControlSettings
    @ObservedObject var controller: DictationController
    @StateObject private var tab: ViewState<Tab>
    @StateObject private var perms = PermissionStatus()
    @StateObject private var enrollment: VoiceEnrollment
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(settings: AppSettings, control: ControlSettings, controller: DictationController, tab: Tab = .general) {
        self.settings = settings
        self.control = control
        self.controller = controller
        _tab = StateObject(wrappedValue: ViewState(tab))
        _enrollment = StateObject(wrappedValue: VoiceEnrollment(controller: controller))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Tab.allCases, id: \.self) { t in
                    TabButton(tab: t, selected: tab.value == t) { tab.value = t }
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            Divider()
            Group {
                switch tab.value {
                case .general: general
                case .voice: voice
                case .permissions: permissions
                case .about: about
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 560)
        .onReceive(timer) { _ in
            if perms.refresh() { controller.restartHotkeyMonitor() }
        }
        .onChange(of: settings.hotkey) { _, new in controller.setHotkey(new) }
        .onChange(of: settings.wakeWord) { _, _ in controller.wakeWordSettingChanged() }
        .onChange(of: settings.localeID) { _, _ in controller.warmUp() }
    }

    // MARK: General

    private var general: some View {
        Form {
            Section {
                Picker("Shortcut key", selection: $settings.hotkey) {
                    ForEach(HotkeyChoice.allCases) { Text($0.title).tag($0) }
                }
                Text("Hold to talk and let go to finish. Or tap once to start and tap again to stop.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Dictation") }
            Section {
                Picker("Insert text", selection: $settings.insertMode) {
                    ForEach(InsertMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Language", selection: $settings.localeID) {
                    ForEach(Self.languages(including: settings.localeID), id: \.self) { id in
                        Text(Self.languageName(id)).tag(id)
                    }
                }
            } header: { Text("Text") }
            Section {
                Toggle("Play start and stop sounds", isOn: $settings.playSounds)
                Toggle("Show live transcript while dictating", isOn: $settings.showOverlay)
                Toggle("Open at login", isOn: $settings.launchAtLogin)
            } header: { Text("App") }
            statusFooter
        }
        .formStyle(.grouped)
    }

    // MARK: Voice

    private var voice: some View {
        Form {
            Section {
                Toggle("Always listen for “Hey Jarvis”", isOn: $settings.wakeWord)
                Toggle("“Hey Jarvis” runs commands (instead of typing)", isOn: $control.wakeRunsCommands)
                    .disabled(!settings.wakeWord)
                Toggle("Hear me over music (experimental: cancel the Mac’s own sound)", isOn: $settings.echoCancellation)
                Toggle("Lower the music while I give a command", isOn: $control.duckWhileListening)
                Picker("Keep listening after a command", selection: $control.followUpSeconds) {
                    Text("Off (say “Hey Jarvis” each time)").tag(0.0)
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                    Text("2 minutes").tag(120.0)
                    Text("5 minutes").tag(300.0)
                }
                .disabled(!settings.wakeWord || !control.wakeRunsCommands)
                Picker("Stop after silence", selection: $settings.silenceSeconds) {
                    ForEach([2.0, 3.0, 5.0, 8.0, 12.0], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                }
                .disabled(!settings.wakeWord)
                Text("Say “Hey Jarvis”, then speak. Say “Stop Jarvis” or “Thanks Jarvis” to finish; those words aren't typed. While this is on, the mic stays open to listen (audio never leaves this Mac). When off, the mic stays closed until you press the hotkey.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Commands: “open Spotify”, “switch to Chrome”, “set volume to 40”, “volume up”, “search Google for …”, “open Downloads”, “new tab”, “new window”, “type …”. Quitting apps, restart, shut down and log out always ask first. With the hotkey: hold Shift, then hold the hotkey and speak a command.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Wake word") }

            Section {
                HStack(spacing: 12) {
                    Image(systemName: controller.voiceProfile == nil ? "person.crop.circle.badge.questionmark" : "person.crop.circle.badge.checkmark")
                        .font(.system(size: 28))
                        .foregroundStyle(controller.voiceProfile == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(Brand.accent))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(controller.voiceProfile == nil ? "Voice not set up" : "Your voice is set up")
                            .font(.headline)
                        Text(voiceSummary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                Toggle("Respond only to my voice", isOn: $settings.voiceLock)
                    .disabled(controller.voiceProfile == nil || !settings.wakeWord)
                Picker("Strictness", selection: $settings.voiceStrictness) {
                    ForEach(VoiceStrictness.allCases) { Text($0.title).tag($0) }
                }
                .disabled(controller.voiceProfile == nil || !settings.voiceLock || !settings.wakeWord)
                HStack {
                    if controller.voiceProfile == nil {
                        Button("Set Up My Voice…") { enrollment.enroll() }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Record Again…") { enrollment.enroll() }
                    }
                    Button("Test") { enrollment.test() }
                        .disabled(controller.voiceProfile == nil)
                    Spacer()
                    if controller.voiceProfile != nil {
                        Button("Remove", role: .destructive) { enrollment.remove() }
                    }
                }
                .disabled(enrollment.isBusy || controller.isActive)
                if enrollment.isBusy {
                    HStack(spacing: 10) {
                        Image(systemName: "mic.fill").foregroundStyle(.red)
                            .scaleEffect(1 + CGFloat(enrollment.level) * 0.4)
                            .animation(.easeOut(duration: 0.1), value: enrollment.level)
                        Text(enrollment.message).bold()
                    }
                } else if !enrollment.message.isEmpty {
                    Text(enrollment.message).font(.caption)
                }
                if !controller.lastVoiceCheck.isEmpty {
                    Text(controller.lastVoiceCheck).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Only my voice") }
        }
        .formStyle(.grouped)
    }

    private var voiceSummary: String {
        guard controller.voiceProfile != nil else {
            return "Anyone who says “Hey Jarvis” near this Mac can start dictation. Set up your voice so only you can."
        }
        guard settings.voiceLock else { return "Saved, but anyone can say “Hey Jarvis” while the switch below is off." }
        return "Only you can start dictation with “Hey Jarvis”. Each time you use it, Jarvis tunes itself a little more to your voice. The shortcut key always works."
    }

    // MARK: Permissions

    private var permissions: some View {
        Form {
            Section {
                PermissionRow(symbol: "mic.fill", name: "Microphone", detail: "To hear you.", granted: perms.mic) {
                    Task { _ = await Permissions.requestMicrophone(); Permissions.openSettings("Privacy_Microphone") }
                }
                PermissionRow(symbol: "text.bubble.fill", name: "Speech Recognition", detail: "To turn speech into text, on-device.",
                              granted: perms.speech) {
                    Task { _ = await Permissions.requestSpeech(); Permissions.openSettings("Privacy_SpeechRecognition") }
                }
                PermissionRow(symbol: "keyboard.fill", name: "Accessibility", detail: "To type into apps and notice the shortcut key.",
                              granted: perms.ax) {
                    Permissions.requestAccessibility()
                    Permissions.openSettings("Privacy_Accessibility")
                }
            } header: {
                Text("Jarvis needs")
            } footer: {
                Text("Everything is processed on this Mac. Jarvis has no servers and sends nothing anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            statusFooter
        }
        .formStyle(.grouped)
    }

    // MARK: About

    private var about: some View {
        VStack(spacing: 14) {
            AppIconView(size: 96).padding(.top, 18)
            VStack(spacing: 4) {
                Text(Brand.name).font(.system(size: 26, weight: .bold))
                Text("Version \(Brand.version)").font(.caption).foregroundStyle(.secondary)
            }
            GradientText(Brand.tagline, font: .system(size: 16, weight: .semibold))
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Brand.features, id: \.title) { f in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: f.icon).font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Brand.accent).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.title).font(.system(size: 13, weight: .semibold))
                            Text(f.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxWidth: 400)
            .padding(.vertical, 6)
            Button("Open Welcome Guide…") {
                NotificationCenter.default.post(name: .jarvisShowWelcome, object: nil)
            }
            Spacer(minLength: 0)
            Text("Speech recognition by Apple (on-device). Voice ID by sherpa-onnx and 3D-Speaker CAM++ (Apache-2.0).")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var statusFooter: some View {
        if !controller.status.isEmpty {
            Text(controller.status).font(.caption).foregroundStyle(.orange)
        }
    }

    // MARK: Languages

    private static let commonLanguages = ["en_US", "en_GB", "en_IN", "en_AU", "en_CA", "es_ES", "es_MX", "fr_FR",
                                          "de_DE", "it_IT", "pt_BR", "ja_JP", "ko_KR", "zh_CN"]

    static func languages(including current: String) -> [String] {
        commonLanguages.contains(current) ? commonLanguages : [current] + commonLanguages
    }

    static func languageName(_ id: String) -> String {
        Locale.current.localizedString(forIdentifier: id) ?? id
    }
}

/// Toolbar-style tab: icon over label, accent-colored when selected.
private struct TabButton: View {
    let tab: SettingsView.Tab
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: tab.icon).font(.system(size: 18, weight: .medium))
                Text(tab.title).font(.system(size: 11, weight: .medium))
            }
            .frame(width: 92, height: 50)
            .foregroundStyle(selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary))
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color.primary.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PermissionRow: View {
    let symbol: String
    let name: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Brand.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            } else {
                Button("Allow…", action: action)
            }
        }
    }
}

/// Live permission state (polled once a second by the views that show it).
final class PermissionStatus: ObservableObject {
    @Published var mic = Permissions.microphone
    @Published var speech = Permissions.speech
    @Published var ax = Permissions.accessibility

    var allGranted: Bool { mic && speech && ax }

    /// Returns true when Accessibility was just granted.
    func refresh() -> Bool {
        let wasAX = ax
        if mic != Permissions.microphone { mic.toggle() }
        if speech != Permissions.speech { speech.toggle() }
        if ax != Permissions.accessibility { ax.toggle() }
        return ax && !wasAX
    }
}

extension Notification.Name {
    static let jarvisShowWelcome = Notification.Name("jarvisShowWelcome")
}
