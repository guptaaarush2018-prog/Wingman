# Wingman

Wingman is a macOS menu bar app that does what you say or type while you watch. It reads the front window through Accessibility, asks Claude for the steps, and runs them one at a time. It uses your Claude plan through the `claude` command, so there's no API key.

## Setup

You need macOS 27, a Swift toolchain, and Claude Code installed and logged in.

`build.sh` signs the app with a self-signed certificate named "Nimbus Dev", so that macOS keeps its permissions across rebuilds. Use your own certificate by setting `WINGMAN_SIGN` to its name.

    ./build.sh --run        # builds, installs ~/Applications/Wingman.app and opens it

Then turn on these permissions in System Settings > Privacy & Security:

| Permission | Needed for |
|---|---|
| Accessibility | Everything |
| Microphone | Talking |
| Screen Recording | Optional, lets Claude ask for a picture of a window |

## Using it

| To | Do this |
|---|---|
| Talk | Hold Right Option, speak, let go. Pressing another key while holding it cancels. |
| Type | Press ⌃⌥Space, or pick "Ask Wingman" in the menu bar. |
| Stop | Press Esc twice, or say "stop". |
| Pause | Move the mouse, click or type. Press Continue or say "continue" to go on. |
| Answer a question | Use the command bar, or hold Right Option and say the answer. |
| Stop being asked | Press Always, or say "always". It covers the same button or key in that app until you clear context or quit. |
| Change the task | Talk over it. Anything that isn't a control word replaces it. |
| Start fresh | Pick "Clear Context" in the menu bar. It's greyed out while a task is running. |
| Force Opus | Start with "opus:", "opus," or "think hard:". |

An orange cursor shows where Claude is about to click. If a step has to move your real pointer, it goes back afterwards.

Some requests you might try:

- "open Notes"
- "scroll down a little"
- "make a new folder called Receipts"
- "compare the two prices on this page"

## How it works

```mermaid
flowchart TD
    A[Voice or typed request] --> B{Plain command?}
    B -- yes --> G
    B -- no --> C[Read the front window]
    C --> D[Claude replies with one JSON step per line]
    D --> G{Gate checks the step}
    G -- allow --> H[Run it on the Mac]
    G -- ask first --> I{You say yes?}
    I -- yes --> H
    I -- no --> C
    G -- refuse --> C
    H -- needs a new view, or a step failed --> C
    H -- finished --> J[Done]
```

Speech is turned into text on your Mac with Apple's speech model, and no audio is saved or sent. `ScreenReader` lists the buttons, fields and text in the front window as numbered elements. Claude gets that list with your request and answers with steps such as `{"a":"click","id":4}`. Each step runs as soon as its line arrives, without waiting for the rest of the reply.

Claude can click, type, press keys, choose menu items, scroll, open apps and web links, and change the volume. It can also ask you a question or ask for a fresh look at the screen. A request is cut off after 14 turns or 80 steps.

Plain commands such as "scroll down", "new tab", "volume 40" or "open Safari" never reach Claude. If a request starts with "open" and an app's name, the app opens while you're still talking.

### Models

```mermaid
flowchart LR
    R[Request] --> P{"Asks for Opus, sounds hard,<br>or over 45 words?"}
    P -- no --> S[Sonnet]
    P -- yes --> O[Opus]
    S -- escalate --> O
```

"Sounds hard" means the request has a phrase such as "compare", "research", "summarize" or "figure out". The full list is in `Model.pick` in `Instant.swift`. Both models run at low effort.

Wingman keeps a `claude` process running for each model so later requests start faster. It drops one after 15 idle minutes, and replaces it after 30 requests or 60,000 tokens of context. "Clear Context" drops them all at once, along with the recent requests Wingman sends for reference and anything you pressed Always for.

## Safety

`Gate` checks each step against what's on screen at that moment, using fixed rules that Claude can't skip.

It asks before anything that looks like sending, deleting, buying, installing or approving, and before pressing Return where that might send a message. In a terminal or code editor it asks before Return every time. If it can't tell what a button does, it may ask anyway.

Pressing Always skips the question for the same button or key in the same app. In a browser, it only counts on pages with the same title. "Take Back Every Always" in the menu bar undoes it. Wingman doesn't offer it for purchases, permissions, installs, signing out, permanent deletes or unnamed buttons, or anywhere in System Settings, terminals and code editors.

It won't type into password fields, force quit apps, open links other than http and https, or control its own window.

You can also fence off things of your own, such as a parental control or a focus tool, in `~/Library/Application Support/Wingman/protected.json`:

    {
      "name": "Study Guard",
      "bundles": ["com.example.studyguard"],
      "terms": ["studyguard"],
      "windows": ["Login Items"]
    }

Wingman stays out of apps whose bundle ID starts with one of `bundles`, won't type, open or click anything containing one of `terms`, and only scrolls in System Settings windows named in `windows`. `Protected.swift` lists the other keys, which block apps while a status file says so. If the file exists but can't be read, Wingman won't change anything.

Clearing a document with Select All and Delete doesn't count as deleting, so it won't ask. Undo brings the text back.

These rules mostly read labels, so they can miss a button with a harmless-looking name. Watch what it does, especially in apps you haven't tried.

### What leaves your Mac

The text of your request and the list of elements in the front window go to Claude. That list includes visible text and field values, but not the contents of password fields. If Claude asks for a picture, a screenshot of the window goes too. Don't use Wingman over something you wouldn't paste into Claude.

## Development

    ./test.sh               # unit tests
    ./build.sh --dev        # adds a command-line test driver

Rebuild without `--dev` when you're done, since the driver would let other programs use Wingman's Accessibility permission. With the driver in, you can run a request from the shell:

    open -n ~/Applications/Wingman.app --args --run "open Notes" --log /tmp/wingman.log --idle 20

It answers every question with no, and `--idle 20` waits until nobody has touched the Mac for 20 seconds. The other flags are listed at the top of `DevDriver.swift`.

| Path | What's in it |
|---|---|
| `Sources/WingmanCore` | Prompt, step parsing, the run loop, `Gate`, instant commands and the Claude sessions |
| `Sources/Wingman` | The app: menu bar, command bar, speech, screen reading, mouse and keyboard |
| `Tests/WingmanCoreTests` | Tests for the core and the gate |
