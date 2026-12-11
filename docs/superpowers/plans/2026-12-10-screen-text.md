# Screen Text Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Glance answers from the visible on-screen text (macOS Accessibility), never screenshots.

**Architecture:** New `ScreenText` reads the front window's accessibility tree into ordered text lines (pointer line marked). `ClaudeClient` sends text only and returns `answer` + `all`. `MenuBarClock` puts a lone letter in AM/PM and keeps everything else in the menu.

**Tech Stack:** Swift 5, AppKit, ApplicationServices (AXUIElement), swiftc via build.sh on GitHub Actions macos-15.

**Spec:** `docs/superpowers/specs/2026-12-10-screen-text-design.md`

## Global Constraints
- Zero screenshots, zero screen recording: no ⌃⇧⌘3/⌃⇧⌘4, no clipboard images, no ScreenCaptureKit/Vision.
- macOS 14+, single swiftc invocation over `Glance/*.swift` (no packages).
- Non-letter answers and status text never replace the time.
- Keep "·" (thinking) and "✎" (typing) marks.
- No Swift toolchain on the Windows PC: verification is CI build + Zo's Mac.

## Review Focus
- Chrome/Electron tree empty on first read → retry once after ~0.3 s after setting AXManualAccessibility/AXEnhancedUserInterface.
- Huge pages (long docs) → cap nodes (~4000), depth (~40), text (~12k chars), time (~1.5 s).
- Duplicate text (AXStaticText inside AXLink/AXButton titles) → drop consecutive duplicates.
- Nothing readable → menu-only "Couldn't find any text on screen", no API call.
- Glance itself frontmost (menu open) → read the previously active app instead — skip if frontmost is Glance.

---

### Task 1: ScreenText reader
**Files:** Create `Glance/ScreenText.swift`
**Produces:** `enum ScreenText { static func read() async -> String? }` — lines top-to-bottom, the line under/nearest the mouse prefixed `>>> `; nil when nothing readable or not trusted.
- [ ] Implement walk over `kAXFocusedWindowAttribute` (fallback `kAXMainWindowAttribute`), children via `kAXChildrenAttribute`, text from AXValue (strings only)/AXTitle/AXDescription, frame from AXPosition/AXSize, keep frames intersecting window ∩ screen.
- [ ] Commit.

### Task 2: Remove screenshot paths and FRQ; wire text
**Files:** Delete `Glance/ClipboardWatcher.swift`; modify `GlanceApp.swift`, `ClaudeClient.swift`, `CommandTapWatcher.swift` (drop double tap), `MenuBarClock.swift`, `SETUP.md`.
**Interfaces:** `ClaudeClient.Input = .screenText(String) | .question(String, screenText: String?)`; `ClaudeClient.answer(_:) -> (answer: String, all: String)`; `MenuBarClock.showAnswer(_ answer: String, all: String)`, `MenuBarClock.show(_ status: String)` (menu only).
- [ ] Clipboard API-key pickup kept via a small pasteboard poll in AppDelegate (text only).
- [ ] Commit.

### Task 3: Verify
- [ ] Grep for leftover `screenshot|pressScreenshotKeys|frq|isRecording|imageBlock`.
- [ ] Push only with Zo's OK; watch the CI build compile; fix errors.
