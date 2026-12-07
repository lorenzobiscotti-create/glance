import AppKit

/// A small slot in the Touch Bar's Control Strip on MacBook Pros that have one.
/// It's blank, and only shows tiny answers (3 characters at most): "B", "AC", "42".
/// Longer answers leave it blank. (The slot is only about 3 characters wide.)
/// An app can only stay on the Touch Bar from the background through Apple's private
/// DFRFoundation calls, so each one is looked up first and skipped quietly if missing.
@MainActor
final class TouchBarClock {
    private static let identifier = NSTouchBarItem.Identifier("app.glance.menubar.clock")
    private static let maxWidth: CGFloat = 160
    private static let maxAnswerLength = 3

    private let label = NSTextField(labelWithString: "")
    private let item = NSCustomTouchBarItem(identifier: TouchBarClock.identifier)
    private var shownWidth: CGFloat = 0
    /// The answer being shown, already cut down; nil shows just the time.
    private var answer: (text: String, isLetters: Bool)?

    init() {
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        item.view = label
        Self.addSystemTrayItem(item)
        Self.setControlStripPresence(true)
        update()
        // The Touch Bar can forget the item after sleep; put it back on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.setControlStripPresence(true) }
        }
    }

    /// Shows the answer if it's 3 characters or less; otherwise just the time.
    func showAnswer(_ text: String) {
        answer = Self.tiny(text)
        update()
    }

    func clearAnswer() {
        answer = nil
        update()
    }

    /// Shows the tiny answer, or nothing.
    func update() {
        setText(answer?.text ?? "")
    }

    /// "B", "b)", "(C)", "A, C", "ACD" count as choice letters; "42", "x=3" or "yes"
    /// are shown as they are. Nil for anything longer than 3 characters.
    private static func tiny(_ text: String) -> (text: String, isLetters: Bool)? {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;/&()[].:"))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = String(trimmed.unicodeScalars.filter { !separators.contains($0) }.map(Character.init))
        guard (1...maxAnswerLength).contains(bare.count) else { return nil }
        let allLetters = bare.allSatisfy { $0.isASCII && $0.isLetter }
        // A single letter, or capitals like "AC": choice letters. A word like "yes" isn't.
        if allLetters && (bare.count == 1 || bare == bare.uppercased()) {
            return (bare.uppercased(), true)
        }
        return (trimmed.count <= maxAnswerLength ? trimmed : bare, false)
    }

    private func setText(_ text: String) {
        guard label.stringValue != text else { return }
        label.stringValue = text
        let width = min(label.intrinsicContentSize.width + 12, Self.maxWidth)
        label.frame.size.width = width
        // A big change in length needs the strip to lay out again.
        if abs(width - shownWidth) > 20 {
            shownWidth = width
            Self.setControlStripPresence(false)
            Self.setControlStripPresence(true)
        }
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
