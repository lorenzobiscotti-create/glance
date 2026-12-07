import AppKit

/// Puts a plain clock ("7:51 PM", no date) in the Touch Bar's Control Strip on
/// MacBook Pros that have one. Only tiny answers (3 characters at most) ever show
/// there: choice letters go inside AM/PM ("7:51 PBM", "7:51 PACM"), anything else
/// that short ("42") replaces the time. Longer answers leave the time alone.
/// An app can only stay on the Touch Bar from the background through Apple's private
/// DFRFoundation calls, so each one is looked up first and skipped quietly if missing.
@MainActor
final class TouchBarClock {
    private static let identifier = NSTouchBarItem.Identifier("app.glance.menubar.clock")
    private static let maxWidth: CGFloat = 160
    private static let maxAnswerLength = 3

    private let label = NSTextField(labelWithString: "")
    private let item = NSCustomTouchBarItem(identifier: TouchBarClock.identifier)
    private let formatter = DateFormatter()
    private var shownWidth: CGFloat = 0
    /// The answer being shown, already cut down; nil shows just the time.
    private var answer: (text: String, isLetters: Bool)?

    init() {
        formatter.setLocalizedDateFormatFromTemplate("j:mm")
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

    /// Redraws with the current time (called every second).
    func update() {
        let time = formatter.string(from: Date())
        guard let answer else {
            setText(time)
            return
        }
        if answer.isLetters, let withLetters = insert(answer.text, intoAMPMOf: time) {
            setText(withLetters)
        } else {
            setText(answer.text)
        }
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

    /// "7:51 PM" + "B" → "7:51 PBM". Nil on a 24-hour clock.
    private func insert(_ letters: String, intoAMPMOf time: String) -> String? {
        for symbol in [formatter.pmSymbol ?? "", formatter.amSymbol ?? ""] {
            guard symbol.count >= 2, let range = time.range(of: symbol) else { continue }
            let afterFirst = time.index(after: range.lowerBound)
            return String(time[..<afterFirst]) + letters + String(time[afterFirst...])
        }
        return nil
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
