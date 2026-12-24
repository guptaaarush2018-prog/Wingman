# Wingman

Wingman is a macOS menu bar app that does what you say or type while you watch. It reads the front window through Accessibility, asks Claude for the steps, and runs them one at a time. It uses your Claude plan through the `claude` command, so there's no API key.

## The Gate

Wingman treats everything Claude sends back as untrusted. Each step passes through `Gate` (`Sources/WingmanCore/Gate.swift`) before it touches the Mac. The Gate is plain Swift with fixed rules and no model in it, so there's nothing for Claude, or for text on the screen, to argue with.

```
+------------------------------------------------------------------+
| UNTRUSTED: Claude's output                                       |
|                                                                  |
| Made from your request plus whatever is in the front window:     |
| web pages, emails, chat messages, file names. Any of that text   |
| can carry instructions aimed at Claude.                          |
|                                                                  |
| Out comes one JSON step per line, e.g. {"a":"click","id":4}      |
+--------------------------------+---------------------------------+
                                 |
                                 |  parsed into a fixed set of actions:
                                 |  click, type, key, menu, scroll,
                                 |  open app, open link, volume
                                 v
+------------------------------------------------------------------+
| DETERMINISTIC: Gate.judge(action, live context)                  |
|                                                                  |
| Re-reads the front app, window title, target element, focus and  |
| default button right before the step, not from the older         |
| snapshot Claude saw.                                             |
|                                                                  |
|   deny     the step is dropped and Claude is told why            |
|   confirm  you say yes or no (Always or Auto mode may answer)    |
|   allow    the step runs                                         |
+--------------------------------+---------------------------------+
                                 |
                                 v
+------------------------------------------------------------------+
| OS: macOS                                                        |
|                                                                  |
| Accessibility actions, synthetic key and mouse events, opening   |
| apps and http(s) links. Bounded by the permissions you gave      |
| Wingman in Privacy & Security.                                   |
+------------------------------------------------------------------+
```

The Gate asks before anything that looks like sending, deleting, buying, installing or approving, and before pressing Return where that might send a message. In a terminal or code editor it asks before Return every time. If it can't tell what a button does, it may ask anyway.

### Threat model

The Gate is a set of rules about labels, apps and keys. It doesn't know what you asked for, so it can't tell whether a step serves your request or someone else's. Here's what that means for three kinds of attack.

**Prompt injection.** The element list Claude gets includes the visible text of the front window, so a web page or an email can tell Claude to do something you didn't ask for. The Gate doesn't try to spot injected text. What it does is judge every step the same way no matter why Claude chose it, so an injected "click Send" still stops at the same question a real one would. What it doesn't stop is a step that looks harmless by its label. A page can name a button "Continue" that actually submits a form, and that click runs without asking. Typing into ordinary fields, opening apps, and opening any https link under 300 characters also run without a question. In Auto mode sending, posting and moving things to the Trash are accepted for you, so an injected instruction can send a message with nobody looking.

**Credential exfiltration.** Wingman won't type or press keys in password fields, and their contents are never read into the element list. Links other than http and https are refused, links to the Mac itself ask, and links over 300 characters ask because they can carry data. That still leaves gaps. Anything visible on screen or sitting in an ordinary field, such as an API key printed in a terminal, a token on a settings page, an open `.env` file or a code in Messages, goes to Claude with the rest of the window. From there Claude could put it in a short https link, which opens without asking, or paste or type it into a message. Sending that message asks unless Auto mode is on, and the question shows up to 160 characters of what was typed, which is your chance to catch it. The Gate doesn't look at the clipboard.

**Destructive shell operations.** Claude has no shell. The only way it can run a command is by typing into a terminal app, and the Gate doesn't parse what it types, so `ls` and `rm -rf ~` get the same treatment. In Terminal, iTerm2, Ghostty, Warp, kitty, Alacritty, Script Editor, Shortcuts, Automator, VS Code and Cursor, pressing Return or typing a newline always asks and shows the typed text, and neither Always nor Auto mode can skip that question. Clicks in terminals and script apps ask too, as do items in a Shell menu and Control-C, D and Z in a terminal. The weak point is the question itself. It shows the first 160 characters on one line, so the end of a long command can be cut off, and it's only as good as your reading of it. Look at the command in the terminal before saying yes. A terminal app not in that list, or a terminal built into some other IDE, still asks before Return, but Always and Auto mode can answer for it. Double-clicking a script or an app in Finder runs it, and the Gate treats that as clicking a file name, which it allows.

What the Gate does stop outright: typing into password fields, force quitting apps, links other than http and https, controlling Wingman's own window, and anything you fence off in `protected.json` (see [What it refuses](#what-it-refuses)).

### Test results

These are the Gate's unit tests, run on 24 December 2026 at commit `892ad8f`:

    $ ./test.sh --filter 'GateTests|SimilarTests|AutoTests|ProtectedTests'
    ◇ Test run started.
    ✔ Suite SimilarTests passed after 0.003 seconds.
    ✔ Suite AutoTests passed after 0.003 seconds.
    ✔ Suite GateTests passed after 0.003 seconds.
    ✔ Suite ProtectedTests passed after 0.003 seconds.
    ✔ Test run with 40 tests in 4 suites passed after 0.003 seconds.

Seven of the 40 tests run over a list of inputs, so 99 cases ran in all. For example, `riskyButtonsAsk` checks 17 labels such as "Send", "Don’t Save" and "Pay $4.99", and `leaves` checks 13 labels that Auto mode must still ask about. The tests build the screen state by hand and call `Gate.judge` and `Gate.autoAccepts` directly, so they check the rules and not the code that reads real windows. The cases are in `Tests/WingmanCoreTests/GateTests.swift`.

### Always

Pressing Always skips the question for the same button or key in the same app. In a browser, it only counts on pages with the same title. "Take Back Every Always" in the menu bar undoes it. Wingman doesn't offer it for purchases, permissions, installs, signing out, permanent deletes or unnamed buttons, or anywhere in System Settings, terminals and code editors.

### Auto mode

Auto mode says yes for you, which includes sending messages, posting, and moving things to the Trash. An orange "Auto" shows in the command bar and the menu bar icon changes while it's on, and it stays on after a restart until you turn it off.

It still asks about these:

- buying, paying, and anything on a page whose title mentions checkout, payment or billing
- giving permissions, installing, signing out, and buttons that only say "Confirm"
- deletes that can't be undone
- System Settings, terminals, script editors, and the terminal inside a code editor
- links to pages run by your Mac, and very long links

The refusals below apply in auto mode too. Web pages and messages can contain text written to trick Claude, and in auto mode there's no question to catch it before something is sent, so turn it off when you're working with things from people you don't trust.

### What it refuses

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
| Never be asked | Turn on Auto Mode in the menu bar, or say or type "auto mode on". See [Auto mode](#auto-mode) for what it still asks about. |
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

Claude can click, type, press keys, choose menu items, scroll, open apps and web links, and change the volume. It can also ask you a question or ask for a fresh look at the screen.

A task runs until Claude says it's done, however long that takes. Wingman gives up if Claude goes 14 turns without a step or does the same thing on the same screen six times, and there's a cap of 120 turns or 400 steps in case neither of those catches it. If the `claude` process crashes or a reply fails, Wingman tries again up to twice and carries on from where it was.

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

Wingman keeps a `claude` process running for each model so later requests start faster, and drops it after 15 idle minutes. "Clear Context" drops them all at once, along with the recent requests Wingman sends for reference and anything you pressed Always for.

### Handing off long tasks

Every look at the screen adds a list of up to 260 elements to the conversation, and Claude reads the whole conversation again on each turn. So Wingman borrows the handoff from [relay](https://github.com/guptaaarush2018-prog/claude-relay), my Claude Code plugin. Once the context passes 20,000 tokens, Claude writes a note with what it has found so far and what's left, and a fresh Claude carries on with that note, the steps already taken and anything you've answered. The replacement starts in the background while the note is being written, so there's hardly any wait.

Relay itself hands off at 100,000 tokens because a new Claude Code session has a lot to load. Here a new session starts at about 1,500 tokens, so it pays to do it much sooner. The number is `handOffAt` in `ClaudeSession.swift`.

## Design Decisions & Key Technical Takeaways

The code is split into two targets in `Package.swift`. `WingmanCore` holds the prompt, step parsing, the run loop and the Gate, and it imports only Foundation and CoreGraphics. Everything that touches the real Mac lives in the `Wingman` app target behind the `Hands` protocol in `Runner.swift`, which `MacHands` implements. Because of that split the tests can drive the whole run loop with a fake `Hands` and never click anything real.

Claude never touches the Mac directly. `ClaudeSession.swift` starts `claude` with `--tools ""`, so it has no shell and no file access, and all it can do is print JSON steps. Those steps become a fixed set of `Action` cases, and `Gate.judge` returns `allow`, `confirm` or `deny` for each one using plain Swift rules. There's no model in that check, so text on a web page has nothing to argue with.

The Gate judges what's on screen now, not what Claude saw. `step` in `Runner.swift` asks `hands.context` for the front app, focus and target right before each action. If you say yes to a question, it reads the context again and runs the step only if the Gate would still ask the same question, since the screen may have changed while the question was up.

Steps run while Claude is still writing. `claude` streams its reply with `--output-format stream-json`, and `feed` in `Action.swift` counts braces, skipping over quoted strings, to pull out each complete `{...}` step as soon as it arrives. That's faster than waiting for the full reply.

The command-line test driver in `DevDriver.swift` is only compiled when `WINGMAN_DEV=1` is set. The comment in `Package.swift` gives the reason: a normal build leaves it out so another program can't use it to borrow Wingman's Accessibility permission.

## Development

    ./test.sh               # unit tests
    ./build.sh --dev        # adds a command-line test driver
    WINGMAN_LIVE=1 ./test.sh --filter LiveTests     # long tasks with the real Claude on a made-up app; uses your plan

Rebuild without `--dev` when you're done, since the driver would let other programs use Wingman's Accessibility permission. With the driver in, you can run a request from the shell:

    open -n ~/Applications/Wingman.app --args --run "open Notes" --log /tmp/wingman.log --idle 20

It answers every question with no, and `--idle 20` waits until nobody has touched the Mac for 20 seconds. The other flags are listed at the top of `DevDriver.swift`.

| Path | What's in it |
|---|---|
| `Sources/WingmanCore` | Prompt, step parsing, the run loop, `Gate`, instant commands and the Claude sessions |
| `Sources/Wingman` | The app: menu bar, command bar, speech, screen reading, mouse and keyboard |
| `Tests/WingmanCoreTests` | Tests for the core and the gate |
