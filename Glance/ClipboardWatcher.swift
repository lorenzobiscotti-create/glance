import AppKit
import ApplicationServices

/// Watches the clipboard. A new image (such as a ⌃⇧⌘4 screenshot) is handed over
/// to be answered, and so is the whole-screen screenshot `answerScreen()` takes.
@MainActor
final class ClipboardWatcher {
    var isEnabled = true
    /// Called whenever new text lands on the clipboard.
    var onTextCopied: (() -> Void)?
    /// Called when `answerScreen()` got no screenshot back.
    var onNoScreenshot: (() -> Void)?

    /// Longest side sent to Claude; bigger images are downscaled by the API anyway.
    private static let maxSide: CGFloat = 1568
    /// How long macOS gets to put the screenshot on the clipboard.
    private static let screenshotWindow: TimeInterval = 3
    private static let threeKey: CGKeyCode = 20

    private let onInput: (ClaudeClient.Input) -> Void
    private var lastChange = NSPasteboard.general.changeCount
    private var screenshotUntil: Date?
    /// A typed question waiting for its screenshot.
    private var question: String?
    private var timer: Timer?

    /// Called when a double-tap recording starts and stops.
    var onRecordingChanged: ((Bool) -> Void)?
    /// Shortest time between screenshots while recording.
    private static let recordingInterval: TimeInterval = 0.5
    /// Screenshots so far while recording; nil when not recording.
    private var recording: [Data]?
    private var recordingEnds = Date.distantPast
    private var shotTakenAt = Date.distantPast
    private var shotPending = false
    var isRecording: Bool { recording != nil }

    init(onInput: @escaping (ClaudeClient.Input) -> Void) {
        self.onInput = onInput
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// Answers whatever question is on screen, or `question` with the screen attached
    /// in case it's about something on it. Glance presses macOS's own ⌃⇧⌘3, which
    /// copies the whole screen, so it needs no screen recording permission.
    /// Returns false until Glance is allowed in Accessibility, which macOS asks for here.
    func answerScreen(question: String? = nil) -> Bool {
        guard recording == nil, Self.isTrusted else { return false }
        self.question = question
        Self.pressScreenshotKeys()
        screenshotUntil = Date().addingTimeInterval(Self.screenshotWindow)
        return true
    }

    /// Keeps screenshotting the screen for `seconds` while you scroll through a long
    /// question, then sends every different shot together to be answered as one question.
    func recordScreen(seconds: TimeInterval = 3) -> Bool {
        guard recording == nil, Self.isTrusted else { return false }
        question = nil
        screenshotUntil = nil
        recording = []
        recordingEnds = Date().addingTimeInterval(seconds)
        onRecordingChanged?(true)
        takeRecordingShot()
        return true
    }

    /// Glance needs Accessibility to press keys; macOS asks for it here.
    private static var isTrusted: Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    private static func pressScreenshotKeys() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: Self.threeKey, keyDown: keyDown)
            event?.flags = [.maskControl, .maskShift, .maskCommand]
            event?.post(tap: .cghidEventTap)
        }
    }

    private func takeRecordingShot() {
        Self.pressScreenshotKeys()
        shotTakenAt = Date()
        shotPending = true
    }

    /// One screenshot at a time, a new one as soon as the last has landed (at most
    /// every `recordingInterval`), then a wait for the last one before sending.
    private func checkRecording() {
        let pasteboard = NSPasteboard.general
        let now = Date()
        if pasteboard.changeCount != lastChange {
            lastChange = pasteboard.changeCount
            shotPending = false
            if pasteboard.availableType(from: [.fileURL]) == nil,
               let image = NSImage(pasteboard: pasteboard), let png = Self.png(from: image),
               png != recording?.last {
                recording?.append(png)
            }
        }
        if now < recordingEnds {
            if !shotPending && now.timeIntervalSince(shotTakenAt) >= Self.recordingInterval {
                takeRecordingShot()
            }
            return
        }
        guard !shotPending || now.timeIntervalSince(shotTakenAt) > Self.screenshotWindow else { return }
        let shots = recording ?? []
        recording = nil
        onRecordingChanged?(false)
        switch shots.count {
        case 0: onNoScreenshot?()
        case 1: onInput(.screen(shots[0]))
        default: onInput(.screens(shots))
        }
    }

    private func check() {
        if recording != nil {
            checkRecording()
            return
        }
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChange else {
            if let until = screenshotUntil, Date() > until {
                screenshotUntil = nil
                if let question {
                    // No screenshot, but the typed question can still be answered.
                    self.question = nil
                    onInput(.question(question, screen: nil))
                } else {
                    onNoScreenshot?()
                }
            }
            return
        }
        lastChange = pasteboard.changeCount
        let isScreen = screenshotUntil.map { Date() < $0 } ?? false
        let question = isScreen ? question : nil
        screenshotUntil = nil
        self.question = nil

        // Skip files copied in Finder; they carry a name and an icon image too.
        let isFile = pasteboard.availableType(from: [.fileURL]) != nil
        let hasImage = !isFile && pasteboard.availableType(from: [.png, .tiff]) != nil
        if let question {
            // Whatever landed on the clipboard, the typed question still gets answered.
            let png = hasImage ? NSImage(pasteboard: pasteboard).flatMap(Self.png(from:)) : nil
            onInput(.question(question, screen: png))
            return
        }
        guard !isFile else { return }

        if hasImage {
            guard isEnabled, let image = NSImage(pasteboard: pasteboard), let png = Self.png(from: image) else { return }
            onInput(isScreen ? .screen(png) : .image(png))
        } else if pasteboard.string(forType: .string) != nil {
            onTextCopied?()
        }
    }

    private static func png(from image: NSImage) -> Data? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxSide / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale))
        let height = max(1, Int(CGFloat(source.height) * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }
}
