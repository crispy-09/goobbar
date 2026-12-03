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
- **First plugins:** a general **media plugin** (below), the visualiser (the test of the fast drawing path), and GoobLink's phone notifications and transfer progress.

## The media plugin and its sources

One plugin shows now playing and rolls the lyrics, for whichever player the user has chosen; the players themselves are **media sources** that feed it (the contract is described in the root README). GoobMusic is a source, Spotify is a source, "whatever else plays on this Mac" is a source. This was the user's idea and it is the right shape:

- The hard parts are written once: lyric rolling and word timing, layout on the bar, the controls, and the rule for which source is shown when several are playing (today the most intricate code in LyricsBar).
- A new player needs only a small source, not a bar plugin of its own.
- A source may bring its own lyrics; when it doesn't, the media plugin looks them up from the song's name, as `lyricsd.py` does today.

What it asks of the SDK: plugins don't talk to each other directly. The **host carries named topics** (for instance "media"), sources publish to a topic, and a plugin subscribes to it. That keeps one place where the user can see and switch off who feeds what, and a source that misbehaves can be dropped by the host like any plugin. Commands (play, pause, seek) travel back the same way to the source that is shown.

Decided: the media plugin **ships with GoobBar** as a first-party plugin; the contract it speaks is defined in **GoobKit**; and the Spotify and "whatever else plays" sources come **last**, after the rest of the ecosystem works and is polished.

Things to get right: which source wins when two play at once (the user's choice first, then "music before browsers" as today); a source disappearing mid-song; and lyric timing for sources whose position arrives late or without seek notices (LyricsBar's `seek.json` and `clock.json` tricks exist for exactly this).

## Plugin model (decided)

Plugins are **separate programs** that connect to the host over a local socket, the way GoobLink already talks to LyricsBar (`PrivateChannel.swift`: a Unix socket where each side checks the other's code signature). The user asked for whichever gives the most freedom while staying stable and fast; this does:

- **Freedom:** a plugin can be written in any language and shipped by anyone, on its own schedule.
- **Stability:** a plugin that crashes or hangs can't take the bar down; the host drops it and carries on.
- **Speed:** two ways to draw. Most plugins *describe* what to show (text, symbols, a progress line, buttons) and the host draws it. A plugin that needs its own graphics at speed (the visualiser) sends frames over a shared surface (IOSurface), not through messages, so it draws as fast as built-in code would.

Trust still needs designing: today's channel only admits apps signed by the same developer team, which rules out other people's plugins. An SDK for others needs the user to approve each plugin, and limits on what an approved plugin can ask the host to do.

## First milestone

1. Read LyricsBar's bar code and write down the seam: which parts are host, which are content.
2. Define the plugin protocol (messages, sizes, touch events) and write it up.
3. Build the host with the media plugin and a **test source** that plays back fixed data (a song, a position that advances, lyrics), each running as a separate program. GoobMusic doesn't exist yet at this point and the real sources for other players come last, so the bar is developed against the test source.
4. LyricsBar stays the user's daily Touch Bar until GoobMusic can feed GoobBar; only then is GoobBar tried in its place.

## Open questions

- **Plugin trust:** how the user approves a plugin, and what an approved one may do.
- **Layout:** how plugins share 1,000 points of width: fixed zones, priorities, or one plugin at a time with the others as toasts?
- **Private APIs:** the host depends on undocumented Touch Bar calls. Note which, and what breaks on a macOS update.
- **Name and bundle id**, and whether LyricsBar keeps running alongside during the move.
