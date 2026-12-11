# Glance

A menu bar clock that reads the question on screen (as text, never a screenshot) and answers it.
Needs macOS 14 (Sonoma) or newer.

**Download:** https://github.com/lorenzobiscotti-create/glance/releases/latest/download/Glance.zip

## Install (once)

1. Download the zip above, double-click it, and drag **Glance** into **Applications**.
2. Open Glance. macOS says it can't check it. Click **Done**, go to
   **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
3. Copy your API key (from console.anthropic.com → API Keys). Glance saves it by itself;
   click the time to see **✓ API key works**.
4. **System Settings → Control Center → Clock Options → Style: Analog.**
   Hold ⌘ and drag Glance's time where you want it.

Glance updates itself after that. It checks every 30 minutes and when the Mac wakes; click the time →
**Check for Updates** to check now.

## Use

1. Tap **⌘ once**. Glance reads the text you can see in the front window (no screenshot,
   no screen recording) and Claude answers the question nearest your mouse pointer.
   The first time, macOS asks to let Glance use Accessibility (so it can read the screen's text):
   click **Open System Settings** and turn **Glance** on.
   **Tap ⌘ three times** to ask anything: type your question (nothing shows, a small ✎ appears
   after the time) and press **Return**. The screen's text goes along, in case you mean something on it.
   **Esc** or a click cancels.
2. A small `·` after the time means it's thinking.
3. A multiple-choice letter sits inside AM/PM for 6 seconds: `7:51 PBM` (press **⌥ Option** to hide it sooner).
   Any other answer leaves the time alone: click the time to read it. With several questions on
   screen, the menu lists them all (`3. B  4. D  5. A`).
   Pictures, diagrams and games drawn as pictures have no text to read; clicking the time then
   says **Couldn't find any text on screen**. In Chrome, the first tap on a new page can come back
   empty: tap again.

Turn **Answer on ⌘ Tap** off in Glance's menu to pause it.
To change the key, copy the new one and click **Use Copied API Key**.
Glance uses **Opus 5.5** (smarter, about 1–2 cents per answer). Pick **Sonnet 5.5** in Glance's menu
for faster answers at about half the cost.
