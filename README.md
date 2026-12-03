# GoobBar

The host for the MacBook Touch Bar: it owns the bar and shows plugins on it, with an SDK so anyone can write one. Users choose which plugins are shown. **Touch Bar only**: there is no version for machines without one.

**Status: not started.** Today this lives inside LyricsBar.

## What exists

LyricsBar is one Swift app (built with plain `swiftc`, see its `build.sh`) that is three things at once:

- the Touch Bar host (the private-API code that keeps a custom bar up system-wide, the strip of buttons, layout and touch handling),
- what is shown on it (lyrics, now playing, visualiser, queue, and, from GoobLink, phone notifications and file progress),
- a music library and player with its own window.

The code is in `the legacy LyricsBar checkout/Sources` (the build in use; `the legacy LyricsBar checkout` is main). `main.swift` is about 4,100 lines and holds the bar, the built-in player and the app together; `TouchQueue.swift`, `Visualizer.swift`, `Speed.swift` and `Chooser.swift` are bar features; `scripts/lyricsd.py` is the daemon that finds lyrics and follows the player's clock. `AGENTS.md` there documents all of it, including the hard-won Touch Bar details (layout must not be triggered by animation, the bar sleeps after about 75 s without hardware input, touches carry horizontal movement only).

## What GoobBar becomes

- **Host:** a small Mac app that keeps the bar up, lays out the plugins the user has chosen, routes touches to them, and offers a settings window (GoobKit) to pick and arrange plugins.
- **Plugin SDK:** what a plugin can do: say what it wants to show (text, symbols, a progress line, buttons, a custom-drawn region), receive touches, ask for attention (a toast), and declare its size and priority. Versioned, documented, with an example plugin.
- **First plugins:** the lyrics/now-playing bar (which moves to GoobMusic's repo once that exists), the visualiser (the test of the fast drawing path), and GoobLink's phone notifications and transfer progress.

## Plugin model (decided)

Plugins are **separate programs** that connect to the host over a local socket, the way GoobLink already talks to LyricsBar (`PrivateChannel.swift`: a Unix socket where each side checks the other's code signature). The user asked for whichever gives the most freedom while staying stable and fast; this does:

- **Freedom:** a plugin can be written in any language and shipped by anyone, on its own schedule.
- **Stability:** a plugin that crashes or hangs can't take the bar down; the host drops it and carries on.
- **Speed:** two ways to draw. Most plugins *describe* what to show (text, symbols, a progress line, buttons) and the host draws it. A plugin that needs its own graphics at speed (the visualiser) sends frames over a shared surface (IOSurface), not through messages, so it draws as fast as built-in code would.

Trust still needs designing: today's channel only admits apps signed by the same developer team, which rules out other people's plugins. An SDK for others needs the user to approve each plugin, and limits on what an approved plugin can ask the host to do.

## First milestone

1. Read LyricsBar's bar code and write down the seam: which parts are host, which are content.
2. Define the plugin protocol (messages, sizes, touch events) and write it up.
3. Build the host with one plugin: today's lyrics bar, behaviour unchanged, running as a separate program.
4. Run it in place of LyricsBar's bar for a few days of normal use before anything else is moved.

## Open questions

- **Plugin trust:** how the user approves a plugin, and what an approved one may do.
- **Lyrics for other apps' music:** LyricsBar shows lyrics for whatever plays on the Mac (browsers, other players). GoobMusic's plugin will cover GoobMusic itself. Is following other players dropped, or does it become a plugin of its own?
- **Layout:** how plugins share 1,000 points of width: fixed zones, priorities, or one plugin at a time with the others as toasts?
- **Private APIs:** the host depends on undocumented Touch Bar calls. Note which, and what breaks on a macOS update.
- **Name and bundle id**, and whether LyricsBar keeps running alongside during the move.
