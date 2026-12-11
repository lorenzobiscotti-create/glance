import AppKit

/// A menu bar item that shows the time like the system clock. A multiple-choice
/// letter briefly sits inside AM/PM ("7:51 PBM"); anything else only shows
/// when the time is clicked.
@MainActor
final class MenuBarClock: NSObject, NSMenuDelegate {
    /// How long a letter stays inside AM/PM before the plain time comes back.
    var answerSeconds: TimeInterval = 6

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
    /// Set while multiple-choice letters are showing inside AM/PM.
    private var letterAnswer: String?
    private var isThinking = false
    private var isListening = false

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

    /// Shows an answer. Multiple-choice letters go inside AM/PM ("7:51 PBM") for a few
    /// seconds; anything else leaves the time alone and is only shown in the menu.
    /// `all` lists every visible question's answer ("3. B\n4. D") for the menu.
    func showAnswer(_ text: String, all: String) {
        let full = all.isEmpty ? text : all
        answer = full
        setAnswerView(full)
        answerUntil = Date().addingTimeInterval(answerSeconds)
        letterAnswer = Self.choiceLetters(in: text)
        // The Touch Bar only ever shows answers of 3 characters or less.
        touchBar.showAnswer(text)
        tick()
        watchForOption()
    }

    /// A status message (key checks, errors, updates): only in the menu, never over the time.
    func show(_ text: String) {
        answer = text
        setAnswerView(text)
    }

    /// The letters if the answer is just multiple-choice letters, like "B", "b)", "(C)", "D.",
    /// "AC" or "A, C". Several letters must be different, in order, and between A and H.
    static func choiceLetters(in text: String) -> String? {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[].:,;&/"))
        let bare = String(text.unicodeScalars.filter { !separators.contains($0) }.map(Character.init))
        guard let first = bare.first, bare.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        if bare.count == 1 { return String(first).uppercased() }
        let letters = Array(bare)
        guard letters.count <= 5,
              letters.allSatisfy({ $0 >= "A" && $0 <= "H" }),
              zip(letters, letters.dropFirst()).allSatisfy({ $0 < $1 })
        else { return nil }
        return bare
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
            touchBar.update()
        } else {
            answerUntil = nil
            letterAnswer = nil
            // The Touch Bar goes back to blank: no ✎ · marks.
            touchBar.clearAnswer()
        }
        let time = formatter.string(from: Date())
        if let letterAnswer {
            // The clock keeps running while the letters sit in AM/PM
            // (a 24-hour clock has no AM/PM, so the letters show on their own).
            item.button?.title = timeWithLetter(letterAnswer) ?? letterAnswer
        } else {
            item.button?.title = isListening ? time + " ✎" : isThinking ? time + " ·" : time
        }
    }

    private func buildMenu() {
        let menu = NSMenu()
        answerItem.isHidden = true
        copyItem.target = self
        copyItem.isHidden = true
        menu.addItem(answerItem)
        menu.addItem(copyItem)
        menu.addItem(.separator())

        let watch = NSMenuItem(title: "Answer on ⌘ Tap", action: #selector(toggleWatching(_:)), keyEquivalent: "")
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

    nonisolated func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            self.copyItem.isHidden = self.answer == nil
        }
    }

    /// Shows the full answer as wrapping text at the top of the menu.
    private func setAnswerView(_ text: String) {
        let width: CGFloat = 300
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.menuFont(ofSize: 0)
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
