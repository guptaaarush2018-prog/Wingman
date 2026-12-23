# Wingman

Type a request and Claude does it on this Mac, live. It runs on the Claude plan through the `claude` command, with no API key.

Press ⌃⌥Space, type, press Return. Esc twice stops. Moving the mouse, clicking or typing pauses, and Continue picks up from the current screen.

## How it works

1. `ScreenReader` lists the buttons, fields and text in the front window through macOS Accessibility.
2. Claude gets that list and the request, and answers with steps. Each step runs as soon as it arrives.
3. `Gate` checks every step against the live screen. It asks before sending, deleting or buying, and refuses passwords. Claude can't skip it.

Commands like "scroll down" and "open Safari" don't go to Claude at all. Sonnet does most requests and hands hard ones to Opus.

## Build and test

    ./build.sh --run                              # installs ~/Applications/Wingman.app
    swift test --scratch-path .build/test
    ./build.sh --dev                              # adds the test driver below; rebuild without it afterwards
    open -n ~/Applications/Wingman.app --args --run "open Notes" --log /tmp/wingman.log [--dry] [--dump]

The dev driver answers every question with no. The app is signed with the "Nimbus Dev" certificate so permissions survive rebuilds. It needs Accessibility, and Screen Recording if it is to use pictures.
