import JarvisDictation
import AppKit
import SwiftUI

/// `Jarvis --snapshot <dir>` renders every welcome page, Settings tab and the
/// overlay to PNGs, for design review and store/website screenshots.
/// Add `--fresh` to render them as a new user sees them (no voice set up yet).
@MainActor
enum Snapshots {
    static func run(into dir: URL, settings: AppSettings, control: ControlSettings, controller: DictationController) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for page in OnboardingView.Page.allCases {
            let w = OnboardingWindow(settings: settings, controller: controller, page: page) {}
            capture(w, dir.appendingPathComponent("welcome-\(page.rawValue + 1)-\(page).png"))
        }
        for tab in SettingsView.Tab.allCases {
            let w = NSWindow(contentViewController: NSHostingController(
                rootView: SettingsView(settings: settings, control: control, controller: controller, tab: tab)))
            w.title = "Jarvis Settings"
            w.styleMask = [.titled, .closable]
            capture(w, dir.appendingPathComponent("settings-\(tab).png"))
        }
        let overlay = OverlayPanel(controller: controller)
        capture(overlay, dir.appendingPathComponent("overlay.png"))
        let logo = MenuBarLogo { _ in }
        for (name, i, rec) in [("idle", 0, false), ("active", 20, false), ("dictating", 40, true)] {
            guard let img = logo.frame(i, recording: rec),
                  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = img.size // 18 pt at 2x
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            img.draw(in: NSRect(origin: .zero, size: img.size))
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("menubar-\(name).png"))
        }
        print("Wrote snapshots to \(dir.path)")
    }

    private static func capture(_ window: NSWindow, _ url: URL) {
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)) // off-screen
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }
}
