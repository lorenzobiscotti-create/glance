import AppKit

/// Puts the same clock (and short answers) in the Touch Bar's Control Strip on
/// MacBook Pros that have one: plain text, nothing else. An app can only stay on
/// the Touch Bar from the background through Apple's private DFRFoundation calls,
/// so each one is looked up first and skipped quietly if it isn't there.
@MainActor
final class TouchBarClock {
    private static let identifier = NSTouchBarItem.Identifier("app.glance.menubar.clock")
    private static let maxWidth: CGFloat = 320

    private let label = NSTextField(labelWithString: "")
    private let item = NSCustomTouchBarItem(identifier: TouchBarClock.identifier)
    private var shownWidth: CGFloat = 0

    init() {
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        item.view = label
        Self.addSystemTrayItem(item)
        Self.setControlStripPresence(true)
        // The Touch Bar can forget the item after sleep; put it back on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.setControlStripPresence(true) }
        }
    }

    func setText(_ text: String) {
        guard label.stringValue != text else { return }
        label.stringValue = text
        let width = min(label.intrinsicContentSize.width + 12, Self.maxWidth)
        label.frame.size.width = width
        // A big change in length (time ↔ a few words) needs the strip to lay out again.
        if abs(width - shownWidth) > 20 {
            shownWidth = width
            Self.setControlStripPresence(false)
            Self.setControlStripPresence(true)
        }
    }

    /// At most `maxWords` words of the answer's first line, with "…" if cut.
    static func shortened(_ text: String, maxWords: Int = 6) -> String {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        let words = firstLine.split(whereSeparator: \.isWhitespace)
        let kept = words.prefix(maxWords).joined(separator: " ")
        return words.count > maxWords ? kept + "…" : kept
    }

    // MARK: Private Touch Bar calls

    /// +[NSTouchBarItem addSystemTrayItem:]
    private static func addSystemTrayItem(_ item: NSTouchBarItem) {
        let selector = NSSelectorFromString("addSystemTrayItem:")
        guard let method = class_getClassMethod(NSTouchBarItem.self, selector) else { return }
        typealias Function = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(method_getImplementation(method), to: Function.self)(NSTouchBarItem.self, selector, item)
    }

    /// DFRElementSetControlStripPresenceForIdentifier(identifier, shown)
    private static func setControlStripPresence(_ shown: Bool) {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY),
              let symbol = dlsym(handle, "DFRElementSetControlStripPresenceForIdentifier")
        else { return }
        typealias Function = @convention(c) (CFString, Bool) -> Void
        unsafeBitCast(symbol, to: Function.self)(identifier.rawValue as CFString, shown)
    }
}
