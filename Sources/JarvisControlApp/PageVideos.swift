import AppKit
import ApplicationServices

/// The videos visible on the page in front, in reading order (left→right, top→bottom), read from the
/// browser's accessibility tree: every link to a YouTube watch page / short whose box is on screen.
/// "Play video 2" = click the 2nd one. Needs Accessibility (already required for the hotkey).
enum PageVideos {
    struct Item { let id: String; let frame: CGRect; let title: String }

    private static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    /// "watch?v=ID" → ID, "/shorts/ID" → ID, else nil.
    private static func videoID(_ url: URL) -> String? {
        let s = url.absoluteString
        if let c = URLComponents(string: s), let v = c.queryItems?.first(where: { $0.name == "v" })?.value, s.contains("/watch") { return v }
        if let r = s.range(of: "/shorts/") { return String(s[r.upperBound...].prefix { $0 != "?" && $0 != "/" }) }
        return nil
    }

    /// Visible videos in reading order. Empty if the page has none (or the tree isn't available).
    nonisolated static func visible() async -> [Item] {
        guard let app = NSWorkspace.shared.frontmostApplication else { return [] }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1.0)
        // Chromium browsers build their accessibility tree only when asked.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        for attempt in 0..<5 {
            let items = collect(root)
            if !items.isEmpty || attempt == 4 { return items }
            try? await Task.sleep(for: .seconds(1.0)) // the tree may still be building
        }
        return []
    }

    /// Ask a browser to build its accessibility tree now (it only does so on request), so a later
    /// "play video 2" finds it ready. Called when a browser comes to the front.
    nonisolated static func warmUp(pid: pid_t) {
        DispatchQueue.global(qos: .utility).async {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 1.0)
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            _ = collect(root)
        }
    }

    fileprivate static func collect(_ root: AXUIElement) -> [Item] {
        guard let win = attr(root, kAXFocusedWindowAttribute), let winFrame = frame(win as! AXUIElement) else { return [] }
        var queue: [AXUIElement] = [win as! AXUIElement]
        var best: [String: Item] = [:]
        var visited = 0
        let deadline = Date().addingTimeInterval(2.0)
        while !queue.isEmpty, visited < 8000, Date() < deadline {
            let e = queue.removeFirst()
            visited += 1
            if let role = attr(e, kAXRoleAttribute) as? String, role == "AXLink",
               let url = attr(e, kAXURLAttribute) as? URL, let id = videoID(url),
               let f = frame(e), winFrame.contains(CGPoint(x: f.midX, y: f.midY)), f.width >= 40, f.height >= 20 {
                let title = (attr(e, kAXTitleAttribute) as? String) ?? (attr(e, kAXDescriptionAttribute) as? String) ?? ""
                // One video has several links (thumbnail, title…): keep the biggest box.
                if let old = best[id], old.frame.width * old.frame.height >= f.width * f.height { continue }
                best[id] = Item(id: id, frame: f, title: title)
            }
            if let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: kids) }
        }
        // Reading order: rows by top edge (30 pt tolerance), then left→right.
        let sorted = best.values.sorted { $0.frame.minY < $1.frame.minY }
        var rows: [[Item]] = []
        for it in sorted {
            if let top = rows.last?.first?.frame.minY, it.frame.minY - top <= 30 { rows[rows.count - 1].append(it) }
            else { rows.append([it]) }
        }
        return rows.flatMap { $0.sorted { $0.frame.minX < $1.frame.minX } }
    }
}
