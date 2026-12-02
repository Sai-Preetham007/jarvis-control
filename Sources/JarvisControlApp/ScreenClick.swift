import AppKit
import JarvisDictation
import ScreenCaptureKit
import Vision

/// "Click Dada Dhamaka": screenshot the display under the mouse, read its text with the Mac's
/// on-device text recognition (Vision), find the words you said and click there once.
/// Needs Screen Recording (to see) and Accessibility (to click). Nothing leaves this Mac.
enum ScreenClick {
    enum Outcome {
        case clicked(String)
        case notFound
        case failed(String)
    }

    /// Words that must never be clicked by voice, whatever the screen says.
    static let blockedWords: Set<String> = [
        "delete", "remove", "erase", "buy", "purchase", "pay", "checkout", "send", "submit", "confirm",
        "uninstall", "format", "reset", "restart", "shutdown", "quit", "logout", "unsubscribe", "install",
        "transfer", "withdraw", "donate", "subscribe",
    ]

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    static func requestPermission() { _ = CGRequestScreenCaptureAccess() }

    private static func words(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    static func isBlocked(_ target: String) -> Bool {
        words(target).contains { blockedWords.contains($0) }
    }

    @MainActor
    static func click(_ target: String) async -> Outcome {
        guard hasPermission else { return .failed("Screen Recording not allowed") }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return .failed("No display")
        }
        let displayID = CGDirectDisplayID(number.uint32Value)
        let scale = screen.backingScaleFactor
        let image: CGImage
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                return .failed("No display")
            }
            let me = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.width = Int(Double(display.width) * scale)
            cfg.height = Int(Double(display.height) * scale)
            cfg.showsCursor = false
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        } catch {
            return .failed("Couldn't capture the screen: \(error.localizedDescription)")
        }

        guard let box = await Task.detached(priority: .userInitiated, operation: { find(target, in: image) }).value else {
            return .notFound
        }
        let bounds = CGDisplayBounds(displayID) // points, origin top-left
        let point = CGPoint(x: bounds.minX + box.midX * bounds.width, y: bounds.minY + (1 - box.midY) * bounds.height)
        post(clickAt: point)
        return .clicked(target)
    }

    /// The best on-screen text line for `target`: it must contain most of the spoken words.
    private nonisolated static func find(_ target: String, in image: CGImage) -> CGRect? {
        let want = words(target)
        guard !want.isEmpty else { return nil }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([req])) != nil else { return nil }
        let need = want.count == 1 ? 1 : max(2, Int((Double(want.count) * 0.7).rounded(.up)))
        var best: (score: Int, rect: CGRect)?
        for obs in req.results ?? [] {
            guard let text = obs.topCandidates(1).first?.string else { continue }
            // The words you said are checked above; the text on screen must be safe too.
            // A line that says "Delete" / "Send" / "Confirm"… is never clicked by voice.
            guard !isBlocked(text) else { continue }
            let have = Set(words(text))
            let score = want.filter { have.contains($0) }.count
            guard score >= need else { continue }
            // Higher score wins; ties go to the line higher on the screen (larger y in Vision's space).
            if best == nil || score > best!.score || (score == best!.score && obs.boundingBox.midY > best!.rect.midY) {
                best = (score, obs.boundingBox)
            }
        }
        return best?.rect
    }

    @MainActor
    static func post(clickAt p: CGPoint) {
        let src = CGEventSource(stateID: .privateState)
        let saved = CGEvent(source: nil)?.location
        func send(_ type: CGEventType) {
            let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.setIntegerValueField(.eventSourceUserData, value: TextInjector.eventMarker)
            e?.post(tap: .cghidEventTap)
        }
        CGWarpMouseCursorPosition(p)
        send(.mouseMoved)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            send(.leftMouseDown)
            send(.leftMouseUp)
            // Put the pointer back where it was.
            if let saved { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { CGWarpMouseCursorPosition(saved) } }
        }
    }
}
