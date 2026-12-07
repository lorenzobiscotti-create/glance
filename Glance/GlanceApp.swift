import SwiftUI

@main
struct GlanceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // No windows: the app lives entirely in the menu bar.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var clock: MenuBarClock!
    private var watcher: ClipboardWatcher!
    private var commandTaps: CommandTapWatcher!
    private var typed: TypedQuestion!
    private var updater: Updater!

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        watcher = ClipboardWatcher { [weak self] input in
            guard let self else { return }
            Task { await self.answer(input) }
        }
        clock = MenuBarClock(
            onToggleWatching: { [weak self] on in self?.watcher.isEnabled = on },
            onCheckForUpdates: { [weak self] in
                guard let self else { return }
                Task { await self.updater.check(userAsked: true) }
            }
        )
        updater = Updater(onStatus: { [weak self] status in self?.clock.show(status) })
        typed = TypedQuestion(
            onQuestion: { [weak self] question in
                guard let self else { return }
                // Sent with a screenshot, in case the question is about something on screen.
                if !self.watcher.answerScreen(question: question) {
                    Task { await self.answer(.question(question, screen: nil)) }
                }
            },
            onListeningChanged: { [weak self] listening in self?.clock.setListening(listening) }
        )
        // Tapping ⌘ once answers whatever question is on screen; twice keeps
        // screenshotting for 3 seconds while you scroll a long question, then answers it;
        // three times answers what you type next.
        commandTaps = CommandTapWatcher(
            onSingleTap: { [weak self] in
                guard let self, self.watcher.isEnabled, !self.typed.isListening, !self.watcher.isRecording else { return }
                if !self.watcher.answerScreen() {
                    self.clock.show("⚠ Allow Glance in Accessibility")
                }
            },
            onDoubleTap: { [weak self] in
                guard let self, self.watcher.isEnabled, !self.typed.isListening, !self.watcher.isRecording else { return }
                if !self.watcher.recordScreen(seconds: 3) {
                    self.clock.show("⚠ Allow Glance in Accessibility")
                }
            },
            onTripleTap: { [weak self] in
                guard let self, self.watcher.isEnabled, !self.typed.isListening, !self.watcher.isRecording else { return }
                if !self.typed.start() {
                    self.clock.show("⚠ Allow Glance in Accessibility")
                }
            }
        )
        watcher.onRecordingChanged = { [weak self] recording in self?.clock.setRecording(recording) }
        watcher.onNoScreenshot = { [weak self] in self?.clock.show("⚠ Couldn't screenshot the screen") }
        // With no key saved yet, copying one is enough.
        watcher.onTextCopied = { [weak self] in
            guard let self, KeyStore.apiKey == nil else { return }
            self.clock.saveKeyFromClipboard()
        }
        if KeyStore.apiKey == nil && !clock.saveKeyFromClipboard() {
            clock.promptForAPIKey()
        }
    }

    private func answer(_ input: ClaudeClient.Input) async {
        guard let key = KeyStore.apiKey else {
            clock.promptForAPIKey()
            return
        }
        clock.setThinking(true)
        defer { clock.setThinking(false) }
        do {
            let reply = try await ClaudeClient(apiKey: key).answer(input)
            if reply.isFRQ {
                clock.showFRQAnswer(reply.text)
            } else {
                clock.show(reply.text)
            }
        } catch ClaudeClient.ClaudeError.http(401, _) {
            KeyStore.apiKey = nil
            clock.show("⚠ API key didn't work")
            clock.promptForAPIKey(problem: "That API key didn't work")
        } catch {
            clock.show("⚠ \(error.localizedDescription)")
        }
    }

    /// Menu bar apps have no Edit menu, so ⌘V/⌘C/⌘A don't reach text fields
    /// (like the API key box) without one. It's never shown.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
