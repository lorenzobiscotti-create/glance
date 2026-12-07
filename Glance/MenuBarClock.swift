import AppKit

/// A menu bar item that shows the time like the system clock, and briefly
/// swaps to the latest answer. Clicking it shows the full answer.
@MainActor
final class MenuBarClock: NSObject, NSMenuDelegate {
    /// How long an answer stays in the menu bar before the time comes back.
    var answerSeconds: TimeInterval = 6
    /// Longest answer shown in the menu bar; longer ones are cut with "…".
    var maxChars = 28

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// The same clock on the Touch Bar, for MacBook Pros that have one.
    private let touchBar = TouchBarClock()
    private let formatter = DateFormatter()
    private let answerItem = NSMenuItem()
    private let copyItem = NSMenuItem(title: "Copy Answer", action: #selector(copyAnswer), keyEquivalent: "")
    private var modelItems: [NSMenuItem] = []
    private let onToggleWatching: (Bool) -> Void
    private let onCheckForUpdates: () -> Void
    private var timer: Timer?
    private var dismissTimer: Timer?
    private var optionWasDown = false
    private var answer: String?
    private var answerUntil: Date?
    /// Set while a multiple-choice letter is showing inside AM/PM.
    private var letterAnswer: String?
    private var isThinking = false
    private var isListening = false
    private var isRecording = false
    /// A long answer is waiting to be read: ✓ after the time until the menu is opened.
    private var hasLongAnswer = false
    /// The latest answer is a long one (an FRQ response): the menu shows only it.
    private var answerIsLong = false

    init(onToggleWatching: @escaping (Bool) -> Void, onCheckForUpdates: @escaping () -> Void) {
        self.onToggleWatching = onToggleWatching
        self.onCheckForUpdates = onCheckForUpdates
        super.init()
        // Same shape as the system clock, e.g. "Fri Oct 23 3:41 PM".
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d j:mm")
        item.button?.font = NSFont.menuBarFont(ofSize: 0)
        buildMenu()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func setThinking(_ thinking: Bool) {
        isThinking = thinking
        tick()
    }

    /// A small ✎ after the time while Glance is catching a typed question.
    func setListening(_ listening: Bool) {
        isListening = listening
        if listening { answerUntil = nil }
        tick()
    }

    /// A small ⋯ after the time while a double tap is screenshotting for 3 seconds.
    func setRecording(_ recording: Bool) {
        isRecording = recording
        if recording { answerUntil = nil }
        tick()
    }

    /// Shows a written FRQ response: the time stays, with a small ✓ after it,
    /// and clicking the time shows only the response. Other answers use `show`.
    func showFRQAnswer(_ text: String) {
        answer = text
        setAnswerView(text, small: true)
        hasLongAnswer = true
        answerIsLong = true
        answerUntil = nil
        letterAnswer = nil
        tick()
    }

    func show(_ text: String) {
        answer = text
        hasLongAnswer = false
        answerIsLong = false
        setAnswerView(text)
        answerUntil = Date().addingTimeInterval(answerSeconds)
        // A multiple-choice letter goes inside AM/PM ("7:51 PBM") so the time stays.
        letterAnswer = Self.choiceLetter(in: text)
        if let letterAnswer, let title = timeWithLetter(letterAnswer) {
            item.button?.title = title
            touchBar.setText(title)
        } else {
            letterAnswer = nil
            item.button?.title = shortVersion(of: text)
            // The Touch Bar has room for a few words.
            touchBar.setText(TouchBarClock.shortened(text))
        }
        watchForOption()
    }

    /// The letter if the answer is just a multiple-choice letter, like "B", "b)", "(C)" or "D.".
    static func choiceLetter(in text: String) -> String? {
        let bare = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[].:")))
        guard bare.count == 1, let c = bare.first, c.isASCII, c.isLetter else { return nil }
        return bare.uppercased()
    }

    /// The current time with the letter between the two letters of AM/PM,
    /// or nil if the clock has no AM/PM (24-hour time).
    private func timeWithLetter(_ letter: String) -> String? {
        let time = formatter.string(from: Date())
        let symbols: [String] = [formatter.pmSymbol ?? "", formatter.amSymbol ?? ""]
        for symbol in symbols {
            guard symbol.count >= 2, let range = time.range(of: symbol) else { continue }
            let afterFirst = time.index(after: range.lowerBound)
            return String(time[..<afterFirst]) + letter + String(time[afterFirst...])
        }
        return nil
    }

    /// Pressing ⌥ Option brings the time back straight away. Polling the key
    /// needs no permission, and only runs while an answer is showing.
    private func watchForOption() {
        dismissTimer?.invalidate()
        optionWasDown = Self.isOptionDown
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkOption() }
        }
    }

    private func checkOption() {
        guard let answerUntil, Date() < answerUntil else {
            dismissTimer?.invalidate()
            return
        }
        let isDown = Self.isOptionDown
        if isDown && !optionWasDown {
            dismissTimer?.invalidate()
            self.answerUntil = nil
            tick()
        }
        optionWasDown = isDown
    }

    private static var isOptionDown: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
    }

    /// Asks for the key without a text box: you copy it, then click one button.
    /// (Glance also picks up a copied key by itself while it has none.)
    func promptForAPIKey(problem: String? = nil) {
        let alert = NSAlert()
        alert.messageText = problem ?? "Anthropic API key"
        alert.informativeText = """
        1. Copy your key from console.anthropic.com → API Keys (it starts with sk-ant-api).
        2. Click Use Copied Key.
        """
        alert.addButton(withTitle: "Use Copied Key")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            if !saveKeyFromClipboard() {
                promptForAPIKey(problem: "No API key on the clipboard")
            }
        }
    }

    /// Saves an API key from the clipboard. Returns false if there isn't one.
    @discardableResult
    func saveKeyFromClipboard() -> Bool {
        guard let key = Self.apiKey(in: NSPasteboard.general) else { return false }
        KeyStore.apiKey = key
        show("Checking key…")
        Task {
            switch await ClaudeClient(apiKey: key).checkKey() {
            case .some(true):
                show("✓ API key works")
            case .some(false):
                KeyStore.apiKey = nil
                show("⚠ That key didn't work")
            case .none:
                show("✓ API key saved")
            }
        }
        return true
    }

    static func apiKey(in pasteboard: NSPasteboard) -> String? {
        guard let text = pasteboard.string(forType: .string)?.filter({ !$0.isWhitespace }),
              text.hasPrefix("sk-ant-")
        else { return nil }
        return text
    }

    private func tick() {
        if let answerUntil, Date() < answerUntil {
            // Keep the clock running while a letter sits in AM/PM.
            if let letterAnswer, let title = timeWithLetter(letterAnswer) {
                item.button?.title = title
                touchBar.setText(title)
            }
            return
        }
        answerUntil = nil
        letterAnswer = nil
        let time = formatter.string(from: Date())
        // The Touch Bar shows just the time: no ✎ ⋯ · ✓ marks.
        touchBar.setText(time)
        item.button?.title = isListening ? time + " ✎" : isRecording ? time + " ⋯" : isThinking ? time + " ·"
            : hasLongAnswer ? time + " ✓" : time
    }

    /// The first line of the answer, cut to fit the menu bar.
    private func shortVersion(of text: String) -> String {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.count > maxChars ? String(trimmed.prefix(maxChars - 1)) + "…" : trimmed
    }

    private func buildMenu() {
        let menu = NSMenu()
        answerItem.isHidden = true
        copyItem.target = self
        copyItem.isHidden = true
        menu.addItem(answerItem)
        menu.addItem(copyItem)
        menu.addItem(.separator())

        let watch = NSMenuItem(title: "Answer Screenshots", action: #selector(toggleWatching(_:)), keyEquivalent: "")
        watch.target = self
        watch.state = .on
        menu.addItem(watch)
        menu.addItem(.separator())
        for model in ClaudeClient.Model.allCases {
            let choice = NSMenuItem(title: model.menuTitle, action: #selector(chooseModel(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = model.rawValue
            choice.state = model == .chosen ? .on : .off
            menu.addItem(choice)
            modelItems.append(choice)
        }
        menu.addItem(.separator())
        let key = NSMenuItem(title: "Use Copied API Key", action: #selector(setKey), keyEquivalent: "")
        key.target = self
        menu.addItem(key)
        let forget = NSMenuItem(title: "Remove API Key", action: #selector(forgetKey), keyEquivalent: "")
        forget.target = self
        menu.addItem(forget)
        menu.addItem(.separator())

        let version = NSMenuItem(title: "Glance build \(Updater.currentBuild)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        let update = NSMenuItem(title: "Check for Updates", action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        menu.addItem(update)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Glance", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        item.menu = menu
    }

    /// Opening the menu counts as reading the answer, so the ✓ goes away.
    nonisolated func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            self.hasLongAnswer = false
            self.tick()
            // A long answer opens on its own, with nothing under it;
            // holding ⌥ Option while clicking brings back the whole menu.
            let onlyAnswer = self.answerIsLong && !Self.isOptionDown
            for item in menu.items where item !== self.answerItem {
                item.isHidden = onlyAnswer || (item === self.copyItem && self.answer == nil)
            }
        }
    }

    /// Shows the full answer as small wrapping text at the top of the menu.
    private func setAnswerView(_ text: String, small: Bool = false) {
        let width: CGFloat = small ? 280 : 300
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = small ? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize) : NSFont.menuFont(ofSize: 0)
        label.isSelectable = true
        let height = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 20
        label.frame = NSRect(x: 14, y: 4, width: width, height: height)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width + 28, height: height + 8))
        container.addSubview(label)
        answerItem.view = container
        answerItem.isHidden = false
        copyItem.isHidden = false
    }

    @objc private func checkForUpdates() { onCheckForUpdates() }

    @objc private func chooseModel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let model = ClaudeClient.Model(rawValue: raw) else { return }
        ClaudeClient.Model.chosen = model
        for item in modelItems {
            item.state = item === sender ? .on : .off
        }
        show("Using \(model.shortName)")
    }

    @objc private func forgetKey() {
        KeyStore.apiKey = nil
        show("API key removed")
    }

    @objc private func toggleWatching(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        onToggleWatching(sender.state == .on)
    }
    @objc private func setKey() {
        if !saveKeyFromClipboard() { promptForAPIKey(problem: "No API key on the clipboard") }
    }

    @objc private func copyAnswer() {
        guard let answer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
    }
}
