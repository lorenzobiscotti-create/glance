import AppKit
import ApplicationServices

/// Reads the text you can see in the front window through macOS Accessibility (the
/// same way screen readers do). No screenshot, no screen recording: only text that's
/// on screen right now, top to bottom, with the line nearest the mouse marked ">>> ".
enum ScreenText {
    /// Limits so a giant page can't stall Glance.
    private static let maxNodes = 6000
    private static let maxDepth = 60
    private static let maxSeconds: TimeInterval = 1.5
    private static let maxChars = 12_000

    /// Browsers only build their page's accessibility tree once a reader asks for it.
    private static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "org.chromium.Chromium", "org.mozilla.firefox",
    ]
    @MainActor private static var readyApps = Set<pid_t>()

    /// One piece of text and where it sits on screen (top-left origin, like Accessibility).
    private struct Piece {
        let text: String
        let frame: CGRect
    }

    /// Where things are on screen, gathered on the main thread.
    private struct Geometry: Sendable {
        let screens: [CGRect]
        let mouse: CGPoint
    }

    /// The visible text of the front window, or nil if there's none (or no permission).
    @MainActor
    static func read() async -> String? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        let pid = app.processIdentifier
        let isBrowser = browsers.contains(app.bundleIdentifier ?? "")
        let element = AXUIElementCreateApplication(pid)
        // Chrome, Electron apps and Firefox expose their pages only when asked.
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if isBrowser {
            AXUIElementSetAttributeValue(element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        if !readyApps.contains(pid) {
            readyApps.insert(pid)
            try? await Task.sleep(nanoseconds: 400_000_000)
        }

        let geometry = currentGeometry()
        let name = app.localizedName ?? "App"
        if let text = await readDetached(pid: pid, appName: name, geometry: geometry) {
            return text
        }
        // A page can take a moment to appear the first time; try once more.
        guard isBrowser else { return nil }
        try? await Task.sleep(nanoseconds: 600_000_000)
        return await readDetached(pid: pid, appName: name, geometry: geometry)
    }

    /// Screens and the mouse, in Accessibility's top-left coordinates.
    @MainActor
    private static func currentGeometry() -> Geometry {
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let screens = NSScreen.screens.map {
            CGRect(x: $0.frame.minX, y: primaryTop - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
        }
        let mouse = NSEvent.mouseLocation
        return Geometry(screens: screens, mouse: CGPoint(x: mouse.x, y: primaryTop - mouse.y))
    }

    /// Accessibility calls block, so the reading happens off the main thread.
    private static func readDetached(pid: pid_t, appName: String, geometry: Geometry) async -> String? {
        await Task.detached(priority: .userInitiated) {
            ScreenText.readNow(pid: pid, appName: appName, geometry: geometry)
        }.value
    }

    private static func readNow(pid: pid_t, appName: String, geometry: Geometry) -> String? {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
        let app = AXUIElementCreateApplication(pid)
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else {
            return nil
        }
        let values = attributes(of: window)
        guard let windowFrame = frame(values), !windowFrame.isEmpty else { return nil }
        let visible = geometry.screens.map { $0.intersection(windowFrame) }.filter { !$0.isNull && !$0.isEmpty }
        guard !visible.isEmpty else { return nil }

        let pieces = collect(from: window, visible: visible)
        let lines = arrange(pieces)
        guard !lines.isEmpty else { return nil }

        let title = values[Attr.title] as? String ?? ""
        let pointer = nearestLine(to: geometry.mouse, in: lines)
        let text = trimmed(lines.map(\.text), around: pointer)
        let header = "App: \(appName)" + (title.isEmpty ? "" : "\nWindow: \(title)")
        return header + "\n---\n" + text
    }

    // MARK: - Walking the tree

    private enum Attr {
        static let names = [
            kAXRoleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
            kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
        ] as CFArray
        static let role = 0, value = 1, title = 2, description = 3, position = 4, size = 5, children = 6
    }

    /// Every on-screen piece of text under `root`. Subtrees that sit entirely off screen are skipped.
    private static func collect(from root: AXUIElement, visible: [CGRect]) -> [Piece] {
        var pieces: [Piece] = []
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        let deadline = Date().addingTimeInterval(maxSeconds)
        while let next = stack.popLast(), visited < maxNodes, Date() < deadline {
            let (node, depth) = next
            visited += 1
            let values = attributes(of: node)
            let nodeFrame = frame(values)
            if let nodeFrame, !nodeFrame.isEmpty, !visible.contains(where: { $0.intersects(nodeFrame) }) {
                continue
            }
            let children = values[Attr.children] as? [AXUIElement] ?? []
            if let nodeFrame, let text = readableText(of: values, hasChildren: !children.isEmpty) {
                pieces.append(Piece(text: text, frame: nodeFrame))
            }
            guard depth < maxDepth else { continue }
            // Reversed so the first child is read first.
            for child in children.reversed() {
                stack.append((child, depth + 1))
            }
        }
        return pieces
    }

    /// The readable words of one element, if it carries any.
    private static func readableText(of values: [AnyObject?], hasChildren: Bool) -> String? {
        let role = values[Attr.role] as? String ?? ""
        let value = values[Attr.value] as? String
        let title = values[Attr.title] as? String
        let description = values[Attr.description] as? String
        let candidate: String?
        switch role {
        case "AXStaticText", "AXTextField", "AXTextArea", "AXComboBox":
            candidate = value ?? title
        case "AXImage":
            // Alt text, when the page gives one.
            candidate = description ?? title
        case "AXButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton",
             "AXLink", "AXHeading", "AXCell", "AXMenuItem", "AXTab":
            // With children, the words come from the children instead.
            candidate = hasChildren ? nil : (title ?? description)
        default:
            candidate = nil
        }
        let cleaned = candidate?
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cleaned, !cleaned.isEmpty else { return nil }
        return cleaned
    }

    // MARK: - Lines

    private struct Line {
        var text: String
        var frame: CGRect
    }

    /// Pieces in reading order, with pieces on the same row joined into one line.
    private static func arrange(_ pieces: [Piece]) -> [Line] {
        var seen = Set<String>()
        let unique = pieces.filter { seen.insert("\($0.text)|\(Int($0.frame.minY))").inserted }
        let sorted = unique.sorted {
            abs($0.frame.minY - $1.frame.minY) > 2 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX
        }
        var lines: [Line] = []
        for piece in sorted {
            if var last = lines.last {
                let rowHeight = max(4, min(last.frame.height, piece.frame.height))
                let sameRow = abs(piece.frame.midY - last.frame.midY) < rowHeight / 2
                if sameRow && piece.frame.minX >= last.frame.maxX - 2 {
                    last.text += " " + piece.text
                    last.frame = last.frame.union(piece.frame)
                    lines[lines.count - 1] = last
                    continue
                }
            }
            lines.append(Line(text: piece.text, frame: piece.frame))
        }
        return lines
    }

    /// The line under the mouse, or the one closest to it.
    private static func nearestLine(to mouse: CGPoint, in lines: [Line]) -> Int {
        func distance(_ frame: CGRect) -> CGFloat {
            let dx = max(frame.minX - mouse.x, 0, mouse.x - frame.maxX)
            let dy = max(frame.minY - mouse.y, 0, mouse.y - frame.maxY)
            // Rows matter more than columns when picking the question you're on.
            return dy * 3 + dx
        }
        return lines.indices.min { distance(lines[$0].frame) < distance(lines[$1].frame) } ?? 0
    }

    /// All lines with the pointer's marked; if too long, the lines around the pointer.
    private static func trimmed(_ texts: [String], around pointer: Int) -> String {
        var marked = texts
        marked[pointer] = ">>> " + marked[pointer]
        var low = pointer, high = pointer
        var total = marked[pointer].count
        while true {
            var grew = false
            if low > 0, total + marked[low - 1].count + 1 <= maxChars {
                low -= 1
                total += marked[low].count + 1
                grew = true
            }
            if high < marked.count - 1, total + marked[high + 1].count + 1 <= maxChars {
                high += 1
                total += marked[high].count + 1
                grew = true
            }
            if !grew { break }
        }
        return marked[low...high].joined(separator: "\n")
    }

    // MARK: - Accessibility helpers

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID()
        else { return nil }
        return (ref as! AXUIElement)
    }

    /// The attributes in `Attr.names`, nil where an element doesn't have one.
    private static func attributes(of element: AXUIElement) -> [AnyObject?] {
        var result: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element, Attr.names, AXCopyMultipleAttributeOptions(rawValue: 0), &result)
        guard error == .success, let array = result as? [AnyObject], array.count == CFArrayGetCount(Attr.names) else {
            return Array(repeating: nil, count: CFArrayGetCount(Attr.names))
        }
        return array.map { value -> AnyObject? in
            // Missing attributes come back as an error value.
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
    }

    private static func frame(_ values: [AnyObject?]) -> CGRect? {
        guard let position = values[Attr.position], CFGetTypeID(position) == AXValueGetTypeID(),
              let size = values[Attr.size], CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: point, size: extent)
    }
}
