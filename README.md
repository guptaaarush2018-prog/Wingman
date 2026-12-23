# Wingman

Say or type a request and Claude does it on this Mac while you watch. It runs on the Claude plan through the `claude` command, with no API key.

Hold Right Option, talk, and let go. Pressing another key while you hold it cancels. To type instead, press ⌃⌥Space. An orange cursor shows where Claude is about to click, and your own pointer goes back to where it was.

Pressing Esc twice stops everything. If you move the mouse, click or type, the task pauses until you press Continue, and then it carries on from whatever is on screen. You can also talk over a running task: "stop", "continue", "yes" and "no" do what they say, and anything else replaces the task.

## How it works

1. `Listener` turns speech into text on this Mac with Apple's speech model. No audio is saved or sent anywhere.
2. `ScreenReader` lists the buttons, fields and text in the front window through macOS Accessibility.
3. Claude gets that list and the request, and answers with steps. Each step runs as soon as it arrives.
4. `Gate` checks every step against the live screen. It asks before sending, deleting or buying, and refuses passwords. Claude can't skip it.

Commands like "scroll down" and "open Safari" don't go to Claude at all. If a request starts with "open" and an app's name, the app opens while you're still talking (`Early`). Nothing else starts before you let go of the key. Sonnet does most requests and hands hard ones to Opus.

Clearing text in a document with Select All and Delete doesn't count as deleting, so it won't ask first. Undo brings the text back.

## Build and test

    ./build.sh --run        # installs ~/Applications/Wingman.app
    ./test.sh
    ./build.sh --dev        # adds a test driver; rebuild without it afterwards
    open -n ~/Applications/Wingman.app --args --run "open Notes" --log /tmp/wingman.log --idle 20

The driver's other flags are listed at the top of `DevDriver.swift`. It answers every question with no, and `--idle 20` makes it wait until nobody has touched the Mac for 20 seconds.

The app is signed with the "Nimbus Dev" certificate so its permissions survive rebuilds. It needs Accessibility and the microphone, plus Screen Recording if it is to use pictures.
