# Glance: read screen text instead of screenshots (design)

Approved by Zo on 2026-12-10. Small change.

## Intent
Glance answers multiple-choice questions on screen with zero screenshots and zero screen
recording. It reads the visible text through macOS Accessibility (the permission Glance
already has) and sends text to Claude. Cheaper and faster than images.

## Goals
- 1 tap ⌘: read the text visible in the front window, send it, answer.
- Letter answers go inside AM/PM ("7:51 PBM") as today.
- Several questions visible: the one nearest the mouse pointer goes in the clock; the menu
  lists all of them ("3. B  4. D  5. A").
- Any non-letter answer never replaces the time; it is only shown when the time is clicked.
- 3 taps ⌘ (typed question) stays; it carries the screen text instead of a screenshot.
- Nothing readable on screen: the time stays; the menu says "Couldn't find any text on screen".

## Non-goals / removed
- All screenshot paths: ⌃⇧⌘4 clipboard images, Glance posting ⌃⇧⌘3, 2-tap recording and ⋯.
- FRQ mode: prompt section, `frq` JSON field, ✓ mark, answer-only menu.
- No special handling for exam or lockdown apps.

## Kept
Opus/Sonnet switch, updater, Touch Bar (≤3-char answers), API-key menu, the "·" mark while
thinking and the ✎ mark while typing (Claude's call: visible working marks stay).

## Approaches
1. **Accessibility text (picked)**: walk the front app's AX tree, keep text whose frame is on
   screen and inside the window. No new permission; works in native apps, Safari, Chrome.
2. OCR (Vision): needs a screen image, so it breaks "zero screenshots". Rejected.
3. Browser extension: browser-only and a second install. Rejected.

## How (builder's calls)
- New `ScreenText.swift`: front app via `NSWorkspace.frontmostApplication`, set
  `AXManualAccessibility` and `AXEnhancedUserInterface` on Chromium/Electron apps so web content
  is exposed, walk the focused window (depth/node/time limits), collect `AXValue`/`AXTitle`/
  `AXDescription` of text-bearing roles whose `AXPosition`/`AXSize` intersects the window and
  the screen, sort top-to-bottom, left-to-right. Mark the line nearest the mouse with `>>>`
  so Claude knows which question the pointer is on. If Chrome returns nothing on first try,
  wait briefly and read again.
- `ClaudeClient`: inputs become `.screenText(String)` and `.question(String, screenText:)`.
  JSON schema: `answer` (the one nearest the pointer) and `all` (every visible question with
  its number, e.g. "3. B  4. D"). No FRQ.
- `MenuBarClock`: `show` only puts a single letter in AM/PM; anything else leaves the time and
  fills the menu. Status messages (key checks, errors) go to the menu only.
- Untestable on Windows: needs Zo's Mac and API key.
