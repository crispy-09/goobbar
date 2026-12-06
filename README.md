# GoobBar

The host for the MacBook Touch Bar: it owns the bar and shows plugins on it, with an SDK so anyone can write one. Users choose which plugins are shown. **Touch Bar only**: there is no version for machines without one.

**Status: first milestone steps 1–3 built and run, but not yet seen on the Touch Bar's glass.** The host, the media plugin and a test source run as three separate programs. They were driven and checked in a development preview window on screen, then run on the real Touch Bar with LyricsBar stopped. The bar was asleep during that run, so the screenshots of it are black (details under "What has been checked"). No real finger has touched it yet. Since then the host has been hardened after an independent review (limits on what plugins and sources send, clipping, rate limits, a third-party trust path that works, restarts that recover, one session per plugin id); that round was checked only in the preview window, not on the Touch Bar. LyricsBar stays the daily Touch Bar (step 4).

Screenshots from the preview window (black background setting, test data):

![The media plugin in the preview window: lyric line with word lighting, artwork, progress line](docs/screenshots/preview-line.png)

![The media plugin's controls](docs/screenshots/preview-controls.png)

## What's here

| Path | What it is |
| --- | --- |
| [`docs/seam.md`](docs/seam.md) | Step 1: which parts of LyricsBar are host and which are content, and every undocumented call the host depends on. |
| [`docs/plugin-protocol.md`](docs/plugin-protocol.md) | Step 2: the plugin protocol (socket, trust and grants, space, described content, touches, fast path, topics). |
| [`docs/contract-feedback.md`](docs/contract-feedback.md) | What building against GoobKit's media source contract showed to be wrong or missing, and where the contract (now at GoobKit c3c7807) settled each point; also what was learned about when macOS refuses a program changed on disk. |
| `Host/` | The host, `GoobBar.app` (native Swift, accessory app). |
| `Plugins/Media/` | The first-party media plugin, a separate program bundled inside the app as `Contents/PlugIns/Media.goobplugin`. |
| `SDK/Swift/GoobBarPlugin.swift` | The Swift side of the protocol, for plugins written in Swift. Other languages speak the JSON lines directly. |
| `Shared/` | JSON-lines connections and the signature checks, compiled into every program. |
| `Tools/TestSource/` | `GoobTestSource`, a media source (GoobKit contract) that plays back fixed data. A development tool, not shipped. |
| `Tools/Probe/` | `GoobProbe`, a test plugin, not shipped: a well-behaved third-party plugin for the trust path (`trust`), and a hostile one that sends broken numbers, oversized descriptions and floods (`hostile <case>`). |
| `build.sh` | Builds and signs the host with the media plugin, and the tools. |

## How it fits together

```
GoobTestSource ──(media source contract, Unix socket in the Goob runtime folder)──▶ GoobBar host
                                                                                     │  topic "media"
GoobBar host ◀──(plugin protocol, ~/Library/Application Support/GoobBar/plugins.sock)── media plugin
```

- **Host:** keeps a system modal bar up with the private calls listed in `docs/seam.md`, puts its tray item in the Control Strip, draws the background (blurred wallpaper or black), shares the width among plugins, draws what they describe, runs the clocks (progress, times, word lighting) itself, turns touches into gestures, shows toasts, and starts, watches and restarts bundled plugins.
- **The host is the media source consumer.** It finds sources in the runtime folder, checks their signatures, speaks the contract, and passes their messages unchanged to plugins subscribed to the `media` topic; commands go back the same way. Plugins never talk to sources or to each other.
- **Media plugin:** follows the source that is playing with the newest `lastActive`; shows the artwork, a title card for 3 s on a song change, then the synced line for the audible position (with word lighting when the source has word timings and isn't coarse), ♪ in instrumental breaks longer than 1.5 s, and the title when there are no synced lyrics. Tap the art or the line for the controls (previous, play/pause, next, times, seek bar), which fold away after 6 s. Swipe the line left for the next song and right for the previous one.
- **Test source:** three made-up songs (72, 48 and 40 s), a position that advances and moves on to the next song, lyrics with word timings (one line too long for the bar, one in Japanese, an instrumental break, a song with no lyrics), generated artwork, a queue (`getQueue`, `playQueueItem`) and a `playItems` that matches items against its three songs. Silent. Its files in the runtime folder are named by its id's key (`66142996c677.lock`, `.sock`, `.json`), as the contract says. Flags: `--paused`, `--latency S`, `--no-words`, `--quiet`, `--queue N` (a queue N items long, the three songs over and over, for the 200-item window and paging), and for testing the host: `--claim-id ID` (names another id in `welcome`; the host must refuse it), `--speaks N` (speaks only protocol N while its descriptor says `[1]`; the host must show the refusal and not reconnect until the descriptor changes), `--hostile` (out-of-range numbers, over-long text, words that add up only once cut; the host must clean them), `--live` (`duration` and the queue's `current` `null`, as for a live stream) and `--flood-lyrics N` (N `lyrics` of about 1 MB a second on top of the normal ones).
- **Probe:** `build/GoobProbe` is signed ad hoc as `dev.goob.probe` (a plugin from another developer); `build/GoobProbeFirstParty` is the same program signed with the team's identity as `dev.goob.bar.visualizer` (a first-party id nothing uses yet), so the host admits it with every grant for the hostile cases. Run either while a host is running; it prints what happens. `build/GoobProbeConsumer` is the same program signed as `dev.goob.bar` with the App Group: `GoobProbeConsumer consumer <case>` plays a media source consumer against the running test source (`noprotocols`, `noconsumer`, `wrongid`: `hello`s the source must refuse; `queue`: queue paging, `playQueueItem` and `playItems`). `GoobProbeFirstParty hostile bomb|artwork|zerogroup` sends decompression-bomb PNGs, a `getArtwork` flood and a zero-width group; `GoobProbe connflood [seconds]` opens connections to the host as fast as it can, as an unsigned program would.

## Build and run

```sh
GOOBBAR_SIGN_ID="<identity>" ./build.sh       # build/GoobBar.app, GoobTestSource, GoobProbe, GoobProbeFirstParty, GoobProbeConsumer
build/GoobTestSource &                        # a source to show
build/GoobBar.app/Contents/MacOS/GoobBar      # the host; it starts the media plugin itself
```

- **Signing is required for anything to connect.** `GOOBBAR_SIGN_ID` is a code-signing identity (SHA-1 or name) of the Goob team; the build reads the Team ID from it, gives the host, the media plugin and the test source the App Group entitlement `<TeamID>.dev.goob`, and pins the same Team ID into the plugin SDK (`build/GoobBarPin.swift`); both are written into `build/`, never into the repo. An ad hoc build runs but admits no plugin and connects to no source, by design. The Apple Development certificate LyricsBar is signed with works (`the legacy LyricsBar data folder/sign-id`).
- **After a rebuild, restart whatever was running.** A running program whose code changed on disk (a new code directory hash: changed code, signing options or entitlements) fails the other side's signature check; one merely re-signed the same way doesn't (`docs/contract-feedback.md`, "When macOS refuses a program changed on disk").
- `RELEASE=1 ./build.sh` builds `GoobBar.app` only: the test source is left off the host's list of known sources, the debug hooks are compiled out of the host, and neither the test source nor the probes are built.
- GoobBar is not installed anywhere and has no launch agent or login item: it runs only when started.
- **While LyricsBar runs, GoobBar leaves the Touch Bar to it** and its menu bar menu says so, with "Take the Touch Bar" to override. Two system modal bars take the bar from each other on every app switch.
- Quitting (menu, or `SIGTERM`) takes the bar and the tray item away and stops the bundled plugins.

### Testing without a finger, and without the Touch Bar

- **`GOOBBAR_PREVIEW=1` is a supported way to run GoobBar without the Touch Bar**, in development and release builds alike: the bar is shown in a borderless window on screen instead of on the Touch Bar, and the Touch Bar is never touched, so it is safe while LyricsBar runs. Touches can't reach the window; a development build can be driven with the hooks below.
- Debug hooks, as in LyricsBar, **in development builds only** (a release build has none and ignores `SIGHUP`): write a command to `~/Library/Application Support/GoobBar/debug.cmd`, then `pkill -HUP -x GoobBar`. Output goes to `debug.out` there. `tap <plugin> <item>`, `hold …`, `drag <plugin> <item> <dx>`, `seek <plugin> <item> <fraction>`, `toast <text>`, `dump` (regions, items, frames, grants, sources, each plugin's launcher status), `stamp` (the main thread's clock, for measuring its latency), `approve|deny|revoke <id>`, `grant <id> <grant> on|off`, `startagain <id>` (what the menu items do), `clockjump` (what a wake does: `getState` to every source). `<plugin>` may be `media`. None of this appears in the UI. `debug.cmd` and `debug.out` are the only files the hooks leave; they are test leftovers, safe to delete, and a release build never writes them. Don't send `SIGHUP` while the host is starting (see `docs/seam.md`).
- To wait for a hook's answer, delete `debug.out` before sending and wait for it to reappear; its modification time has only one-second resolution in `stat -f %m`.
- Touch Bar screenshot: `screencapture -b out.png`. It comes out **black while the bar is asleep** (about 75 s after the last keyboard or trackpad input).

## Settings

**The settings window isn't built.** GoobKit's template is a Wails app (Go and Svelte) with its own packaging. Using it for GoobBar means a second process that talks to the host, which isn't quick, so it waits. Until then:

- The menu bar item (a "g" in a circle) has: use the regular Touch Bar / show GoobBar, **Plugins**, **Music Sources** (a switch per source found, with the reason when one can't connect), **Background** (blurred wallpaper or black), Quit.
- **Plugins** lists each plugin with its status ("Now Playing: Running", "Restarting in 3 s (exited 2 times in a row)", "Stopped after 5 crashes in a row", "Off", "Waiting for you to allow it"). Its submenu has **On**, the status, **Start Again** after repeated crashes, the grants under "Allowed to" (Show messages, Read what is playing, Control playback, Take the whole bar, Draw its own pictures), and **Revoke Approval** for an approved third-party plugin. Under "Other plugins": third-party plugins waiting for approval (**Allow**, **Deny**) and denied ones (**Allow**, **Forget**).
- Everything else is in `~/Library/Application Support/GoobBar/config.json`: the user's source choices (`sourceChoices`, only the switches the user changed; a known source without one is on; a file from before this, with the list `sourcesOn`, is converted on start), plugin order, grants turned on or off per plugin (`grantsOn`, `grantsOff`), approved and denied third-party plugins, whether the menu bar item shows. Next to it: `plugins.sock` while the host runs (removed on quit; after a crash it stays until the next start replaces it), `plugins.lock` (an empty file whose lock the running host holds; kept, since removing it on quit would let two starting copies each lock a different file), `Plugins/` for installed plugins, and in development builds `debug.cmd` and `debug.out`.
- Switches the media plugin should have and doesn't yet: word lighting, the title card, which source to prefer, what a tap on the line does.

## What has been checked

On macOS 27.2.1, Apple Silicon, all three programs signed with an Apple Development certificate:

- **The private calls exist** (probe): every `…TouchBar:` selector, `addSystemTrayItem:`/`removeSystemTrayItem:` and both DFRFoundation functions; the older `…FunctionBar:` names are gone.
- **On the real Touch Bar** (LyricsBar stopped for about 20 s while nothing played, then started again): the host presented its bar. Its view was hosted in the system modal window, 1004 × 30 pt (as LyricsBar's notes say), with the media plugin's region laid out at 988 pt. **Not seen**: the bar was asleep (no input for 25 minutes), so every capture was black. Not checked there: real touches, re-presenting after another app takes the bar, the tray item bringing the bar back, wake from sleep.
- **In the preview window, driven with the hooks:**
  - **Drawing:** artwork from the source, the title card, the lyric line centred on the glass, word lighting, the ♪ in a break, a line too long to centre moved aside, a Japanese line, the progress line, the controls with live times and seek bar, a toast in place of the line.
  - **Commands:** pause (the clocks stop), seek, play, swipe left (next song, title card, its lyrics), swipe right (restart when more than 3 s in).
- **Hostile plugins and sources** (`Tools/Probe`, `GoobTestSource --hostile`, numbers in `docs/plugin-protocol.md`, "Limits"): broken numbers (the old host died of SIGTRAP on a `1e300` clock; reproduced), 64 × 64 items, a 900 KB text, 20,000 timed runs, groups 200 deep, a flood of `update`s, a region trying to draw over its neighbour, a second media plugin, a source sending a 30 KB title and 1e300 positions. The host survived all of them, its main thread answered within 12–18 ms throughout, and the media plugin kept drawing. Screenshots, test data only: `docs/screenshots/before-overdraw.png` / `after-overdraw.png` (the probe's red symbol and star now stay in its 120 pt region on the right), `before-duplicate-id.png` / `after-duplicate-id.png` (a second "Now Playing" got its own region before; now it is refused).
- **Third-party plugins and grants** with an ad hoc probe, attached and installed: refused while waiting, denied, allowed, grants turned on and off while connected, approval revoked (details in `docs/plugin-protocol.md`, "Trust"). Through the debug hooks, which call what the menu items call; the menu itself wasn't clicked.
- **Hostile input, second review** (numbers in `docs/plugin-protocol.md`, "Limits", "Transport" and "The media topic"; each run against the build before the fix and after it, the media plugin drawing beside it):
  - a PNG decompression bomb (forty 20000 × 20000 PNGs of 48 KB, four a second): before 6.1 GB and 652 ms main-thread latency; now refused from the header, host 21 MB;
  - an unsigned shell-script bundle with `CFBundleIdentifier` `dev.gooblink.mac` in `Plugins/`: before it was run ("GoobLink: Starting…"); now it isn't ("Not signed as GoobBar's own plugin");
  - `lyrics` of about 1 MB, 7 and 40 a second (`GoobTestSource --flood-lyrics`): before the host at 74–130 % CPU and the media plugin at 84 % growing to 165 MB; now 11–12 % and a steady 7.7 MB, no restarts;
  - 169,000 connections in 12 s from an unsigned program, with the media plugin killed in the middle: host at 13 threads and 7 % CPU, the plugin back and drawing;
  - a different program approved under an already approved id: before it kept the old one's `toast` grant; now the grants are reset and the menu says the approval replaces an earlier one;
  - 60 ad hoc plugins with made-up ids, one signed as "GoobBar Media - verified by Apple", and `python3` connecting: before 62 entries including those two; now 10, neither of them;
  - `getArtwork` topic requests as fast as the probe could: before 61–87 % CPU and 180 MB; now under 5 % and 21 MB, answered from the host's cache or `busy`;
  - a 15-minute run playing the test source's three songs: host 17 MB at the start and the end, under 1 % CPU, latency 13–15 ms; media plugin 3,472 → 3,649 → 3,697 → 3,713 KB at 0, 5, 10 and 15 minutes (levelling off), no restarts;
  - also `null` durations and queue positions passed on as `null` (`--live`), lyric words that only add up after cutting dropped (`--hostile`), and a zero-width group laid out without `CGRect.null`.
- **Runtime folder and source problems shown in Music Sources:** an ad hoc host ("This copy isn't signed by a developer, …"), the runtime folder replaced by a symbolic link ("The Goob runtime folder isn't usable …"), a source refusing with `protocol` and `supported: [2]` ("GoobBar needs updating to use Test source"). Not tried: a socket path too long (it needs a user name over 29 bytes).
- **Restarts:** the media plugin killed five times in a row came back after 1, 3, 10 and 30 s and then stayed stopped ("Stopped after 5 crashes in a row"); "Start Again" brought it back; killed again after 66 s of running, it was restarted after 1 s with the count starting afresh.
- **The swipe** (driven by the `drag` hook): the line moved by its layer's transform (−112 pt half-way) while its frame stayed put, and a swipe left moved to the next song.
- **Idle:** with the source paused and the controls folded, the media plugin's idle wakeups didn't move over 10 s (its timer now stops when nothing moves).
- **Trust and stability:**
  - **Every connection is checked:** host and source check each other, and plugin and host check each other.
  - **Refused, with the reasons shown:**
    - an ad hoc plugin claiming the media plugin's identifier (not listed for approval, since it poses as a first-party plugin);
    - a plugin of the same team that isn't on the list (listed under "Other plugins"; it received the "waiting for you to allow" reply);
    - a program of the same team posing as the test source;
    - by the host, against the contract's revised rules: a descriptor under the old name (`dev.goob.testsource.json`, `protocol` as a number) was ignored; a descriptor speaking only protocols 2 and 3 was listed as "GoobBar needs updating to use Future source" and not connected; a test source naming another id in `welcome` was shown as "Calls itself dev.goob.music, not dev.goob.testsource"; a test source refusing `hello` with `protocol` was shown with its message and not tried again until it was restarted (new descriptor), then connected; a test source whose file was re-signed while it ran was shown as "Test source was updated while it was running; quit and reopen it";
    - by the test source, through `GoobProbeConsumer`: a `hello` without `protocols` or without `consumer` got `invalid` and was closed; a `hello` naming `dev.gooblink.mac` from a program signed as `dev.goob.bar` got `denied` and was closed.
  - **Queue and hand-over at the test source** (`--queue 300`, through `GoobProbeConsumer consumer queue`): `getQueue` pages (5 items from 0; 52 from 248 of 300), `playQueueItem` (`ok`; `stale` with another item's id), `playItems` with four items of which three matched (`found 3, missing 1, pending 0, started 1`, the start item not found, so the next found one began, paused at 0) and with none matched (`notFound`). No consumer uses the queue or `playItems` yet.
  - **Recovery:**
    - A killed plugin was restarted in about 1 s; a host killed by a crash left `plugins.sock` behind, and the next start replaced it.
    - A frozen plugin (`SIGSTOP`) was killed and replaced after about 30 s.
    - A source that quit removed its files, and the region went empty; when it came back the host reconnected by itself.
- **Load while playing:** host about 1.4 % CPU, media plugin 0.3 %, test source under 0.1 %.

**Not checked:**

- Anything with a finger.
- The look on the glass.
- Clicking the menu by hand (approval, grants, revoke and Start Again were driven through the debug hooks).
- A plugin signed by another developer's certificate, and a host signed with a Developer ID: only one Apple Development certificate is available, so the third-party path was tried with an ad hoc plugin.
- `getState` after a real wake or a real clock change (only through the `clockjump` hook).
- Hiding by priority when plugins' minimums don't fit. With two plugins (the media plugin and a probe asking for 120–200 pt at priority 10) the width was shared as described: 860 and 120 pt, or 880 and 100.
- The menu bar menu by hand.
- Sleep and wake.

## Quirks and limits

- **No settings window**, see above.
- **The fast path and `takeover` aren't implemented in the host**; they come with the visualiser. The fast path is designed as shared memory passed with `SCM_RIGHTS`, not IOSurface, because a Unix socket can't carry the Mach port an IOSurface needs (`docs/plugin-protocol.md`).
- **A frozen plugin takes about 30 s to be replaced** (15 s quiet before the host pings, 5 s for the answer, then the stop and restart). Its region keeps its last picture meanwhile.
- **Limits on what plugins send** (`docs/plugin-protocol.md`, "Limits"): 64 items across all levels, 3 levels, 300 bytes of text per item, 200 runs per region, 240 messages a second. Over them content is cut, not refused; a flood is dropped and then disconnected after 2 s.
- **A plugin that keeps exiting is left stopped** after five quick exits in a row; one that runs a minute between crashes is always restarted.
- **One copy of a plugin at a time:** a second connection with the same id is refused (`busy`).
- **An ad hoc third-party plugin needs approving again after every rebuild** (its approval is its code hash).
- **Ad hoc builds connect to nothing**, and a program rebuilt while running is refused until restarted.
- **The bar can't be kept awake or woken by an app**; screenshots of a sleeping bar are black.
- Sources are found by rescanning the runtime folder every 2 s, so a new source appears within about 2 s.
- **What a source sends is coalesced:** at most 10 `state`s and one `queue` and one `lyrics` a second reach the plugins; a long `queue` or `lyrics` line replaced before its turn is never parsed, so a broken one of those can go unnoticed (the contract would have the connection closed).
- **Plugins waiting for approval:** at most 10 are listed, and one that connected by itself is forgotten after 15 minutes (not tried: the expiry).
- **Connection pacing is per process and shared:** a flood from many processes at once can make a plugin that starts at that moment wait (the SDK tries for about 10 s).

## Decided in this milestone (to confirm)

- **The host is the media consumer** and carries the contract's messages on the `media` topic; the media plugin is written against the contract's messages but never connects to a source itself.
- **Clocks run in the host.** Progress, times and word lighting move without messages; a plugin sends a new description only when the line changes.
- **Plugin socket in Application Support, not the App Group folder**, so third-party plugins (which can't hold the Goob team's App Group entitlement) can reach it.
- **Width sharing:** the user's order, `min` for everyone, lowest priority hidden first, then towards `ideal` by priority, then `max` equally. Toasts take the widest region's place for a few seconds.
- **Grants** for what a plugin may do (`region`, `toast`, `takeover`, `topic:<name>`, `topic:<name>:command`, `surface`), all on for first-party plugins and only `region` and `surface` for approved third-party ones until the user turns more on, each a switch in the plugin's submenu; a change reaches a connected plugin at once as a `grants` event.
- **Plugins check the host against a Team ID pinned in the SDK**, not against their own team, so plugins of other developers and ad hoc builds can connect; a fork sets its own.
- **Duplicate plugin ids: the one already connected stays**, the newer is refused.
- **Identifiers:** host `dev.goob.bar`, media plugin `dev.goob.bar.media`, test source `dev.goob.testsource`.
- **First-party sources start switched on**, as the contract now says ("First run, and sources added later"); only the user's choices are stored.
- **GoobBar yields the Touch Bar to LyricsBar while LyricsBar runs.**

## Plugin model (decided)

Plugins are **separate programs** that connect to the host over a local socket, the way GoobLink talks to LyricsBar (`PrivateChannel.swift`: a Unix socket where each side checks the other's code signature). A plugin can be written in any language and shipped by anyone; one that crashes or hangs can't take the bar down; most describe what to show and the host draws it, and a plugin that needs its own graphics at speed (the visualiser) sends frames over shared memory. Trust is designed (`docs/plugin-protocol.md`, "Trust"): first-party plugins by the team's signature, third-party ones approved by the user in settings with their designated requirement recorded, and grants limiting what an approved plugin may do.

## The media plugin and its sources

One plugin shows now playing and rolls the lyrics, for whichever player the user has chosen; the players are **media sources** that feed it (GoobKit's contract). GoobMusic is a source, Spotify is a source, "whatever else plays on this Mac" is a source. The hard parts are written once in the media plugin (lyric rolling, word timing, the controls, which source is shown), a new player needs only a small source, and a source may bring its own lyrics.

Decided: the media plugin **ships with GoobBar**; the contract is defined in **GoobKit**; the Spotify and "whatever else plays" sources come **last** in the whole plan. Until GoobMusic exists, GoobBar is developed against the test source.

Still to get right: which source wins when two play at once (the user's choice first: not in settings yet; then "music before browsers", which needs the `system` source); a source disappearing mid-song (handled: the region goes empty); lyric timing for sources whose position arrives late (the contract's position rules; only exercised with the test source, whose clock is exact).

## First milestone

1. ~~Read LyricsBar's bar code and write down the seam~~ (`docs/seam.md`).
2. ~~Define the plugin protocol~~ (`docs/plugin-protocol.md`).
3. ~~Build the host with the media plugin and a test source, each a separate program~~. Built and checked as above; **still to do: see it on the Touch Bar and use it with a finger.**
4. LyricsBar stays the user's daily Touch Bar until GoobMusic can feed GoobBar; only then is GoobBar tried in its place.

## Open questions

- **Name and bundle id:** `dev.goob.bar` (and `dev.goob.bar.media`) are in use now; LyricsBar is `com.crispy.lyricsbar`. Fine to keep?
- **The settings window:** GoobKit's Wails template as a separate process talking to the host, or a thin native window holding the web view inside the host?
- **Third-party sources and plugins outside the team** can't hold the App Group entitlement, so they can't reach the media sources' folder (plugins can reach GoobBar's socket). Settled for plugins; for sources it's GoobKit's question.
