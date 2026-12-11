import SwiftUI
import AppKit
import ApplicationServices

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
    private var commandTaps: CommandTapWatcher!
    private var typed: TypedQuestion!
    private var updater: Updater!
    private var isEnabled = true
    /// Watches for a copied API key while none is saved.
    private var keyTimer: Timer?
    private var lastPasteboardChange = NSPasteboard.general.changeCount

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        clock = MenuBarClock(
            onToggleWatching: { [weak self] on in self?.isEnabled = on },
            onCheckForUpdates: { [weak self] in
                guard let self else { return }
                Task { await self.updater.check(userAsked: true) }
            }
        )
        updater = Updater(onStatus: { [weak self] status in self?.clock.show(status) })
        typed = TypedQuestion(
            onQuestion: { [weak self] question in
                guard let self else { return }
                // Sent with the screen's text, in case the question is about something on screen.
                Task { await self.answerScreen(question: question) }
            },
            onListeningChanged: { [weak self] listening in self?.clock.setListening(listening) }
        )
        // Tapping ⌘ once answers the question on screen; three times answers what you type next.
        commandTaps = CommandTapWatcher(
            onSingleTap: { [weak self] in
                guard let self, self.isEnabled, !self.typed.isListening else { return }
                Task { await self.answerScreen() }
            },
            onTripleTap: { [weak self] in
                guard let self, self.isEnabled, !self.typed.isListening else { return }
                if !self.typed.start() {
                    self.clock.show("⚠ Allow Glance in Accessibility")
                }
            }
        )
        // With no key saved yet, copying one is enough.
        keyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForCopiedKey() }
        }
        if KeyStore.apiKey == nil && !clock.saveKeyFromClipboard() {
            clock.promptForAPIKey()
        }
    }

    private func checkForCopiedKey() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastPasteboardChange else { return }
        lastPasteboardChange = pasteboard.changeCount
        guard KeyStore.apiKey == nil, MenuBarClock.apiKey(in: pasteboard) != nil else { return }
        clock.saveKeyFromClipboard()
    }

    /// Reads the text on screen (no screenshot) and answers the question on it,
    /// or `question` with the screen's text in case it's about something there.
    private func answerScreen(question: String? = nil) async {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            clock.show("⚠ Allow Glance in Accessibility")
            return
        }
        clock.setThinking(true)
        let screen = await ScreenText.read()
        if let question {
            await answer(.question(question, screenText: screen))
        } else if let screen {
            await answer(.screenText(screen))
        } else {
            clock.setThinking(false)
            clock.show("Couldn't find any text on screen")
        }
    }

    private func answer(_ input: ClaudeClient.Input) async {
        guard let key = KeyStore.apiKey else {
            clock.setThinking(false)
            clock.promptForAPIKey()
            return
        }
        clock.setThinking(true)
        defer { clock.setThinking(false) }
        do {
            let reply = try await ClaudeClient(apiKey: key).answer(input)
            clock.showAnswer(reply.text, all: reply.all)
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
