# GoobBar

The host for the MacBook Touch Bar: it owns the bar and shows plugins on it, with an SDK so anyone can write one. Users choose which plugins are shown. **Touch Bar only**: there is no version for machines without one.

**Status: the media plugin is at LyricsBar's level for what a media source can give it, including Up Next editing, like and volume, and has run on the real Touch Bar with GoobMusic (and, with the newest features, with the test source).** GoobBar has its own settings window in the suite's look. The host, the media plugin and a test source run as separate programs. Everything was driven in the development preview window with the test source; then the host ran on the real Touch Bar (LyricsBar stopped by the user) with the signed GoobMusic playing the user's library at 5 % volume, captured with `screencapture -b` and driven with the debug hooks. No real finger has touched it yet. See "LyricsBar and GoobBar side by side" for what is still missing before it can be the daily bar.

Screenshots from the preview window (black background setting, test data):

![The lyric line with word lighting, the visualiser behind it in the theme colour, the progress line](docs/screenshots/preview-line.png)

![The controls: previous, play/pause, next, times, seek bar, volume; like, speed, Up Next and source on the right](docs/screenshots/preview-controls.png)

![Up Next: the songs after this one; a tap plays one, a swipe flings it](docs/screenshots/preview-upnext.png)

![Up Next while a song is held: dragged to a new place, or onto the bin at the right end to remove it](docs/screenshots/preview-upnext-edit.png)

![The source chooser: Automatic, then two test sources](docs/screenshots/preview-sources.png)

![The compact visualiser beside the cover, during an instrumental break](docs/screenshots/preview-compact.png)

![A swipe under way: the line shows the title and artist, fading, and what letting go would land on follows the finger (here ⏭: the last song in the queue)](docs/screenshots/preview-swipe.png)

![Background: Album Art, the cover of what plays blurred behind the bar](docs/screenshots/preview-album-background.png)

![A plugin taking the whole bar for a moment (the probe's banner)](docs/screenshots/preview-takeover.png)

The strip at the right end (brightness, volume, the media plugin's Library), with ‹ open, and the volume slider:

![The strip: brightness, volume, Library](docs/screenshots/preview-strip.png)

![‹ open: Regular Touch Bar, Siri, Screenshot, Keyboard Brightness](docs/screenshots/preview-strip-more.png)

![The volume slider in the strip's place](docs/screenshots/preview-strip-slider.png)

A reply being typed on the bar for a plugin's `ask` (the probe; nothing is on screen meanwhile):

![A reply typed on the bar](docs/screenshots/preview-ask.png)

The settings window (test data; the accent is a test theme's):

![Settings, General](docs/screenshots/settings-general.png)

![Settings, Plugins: every plugin in one list, with Add Plugin…](docs/screenshots/settings-plugins.png)

![A plugin's page: the media plugin (Now Playing) with its own settings](docs/screenshots/settings-plugin-now-playing.png)

![A third-party plugin's page: its settings, permissions, place on the bar, Revoke and Remove](docs/screenshots/settings-plugin-probe.png)

![A plugin waiting to be allowed, named by its signing identifier until it is](docs/screenshots/settings-plugin-waiting.png)

## What's here

| Path | What it is |
| --- | --- |
| [`docs/seam.md`](docs/seam.md) | Step 1: which parts of LyricsBar are host and which are content, and every undocumented call the host depends on. |
| [`docs/plugin-protocol.md`](docs/plugin-protocol.md) | Step 2: the plugin protocol (socket, trust and grants, space, described content, touches, fast path, topics). |
| [`docs/contract-feedback.md`](docs/contract-feedback.md) | What building against GoobKit's media source contract showed to be wrong or missing, and where the contract (now at GoobKit c3c7807) settled each point; what was learned about when macOS refuses a program changed on disk; the proposed `levels` capability; the theme contract from Swift. |
| [`docs/feedback.md`](docs/feedback.md) | Needs in other apps' code (GoobMusic). |
| `Host/` | The host, `GoobBar.app` (native Swift, accessory app). |
| `Settings/` | The settings window's page: Svelte with GoobKit's components, built with GoobKit's own toolchain into one file, `Settings/settings.html` (committed, so a build without node still has it). |
| `Plugins/Media/` | The first-party media plugin, a separate program bundled inside the app as `Contents/PlugIns/Media.goobplugin`. |
| `SDK/Swift/GoobBarPlugin.swift` | The Swift side of the protocol, for plugins written in Swift. Other languages speak the JSON lines directly. |
| `Shared/` | JSON-lines connections and the signature checks, compiled into every program. |
| `Tools/TestSource/` | `GoobTestSource`, a media source (GoobKit contract) that plays back fixed data. A development tool, not shipped. |
| `Tools/Probe/` | `GoobProbe`, a test plugin, not shipped (also built as the bundle `Probe.goobplugin`): a well-behaved third-party plugin for the trust path (`trust`, with two settings), and a hostile one that sends broken numbers, oversized descriptions and floods (`hostile <case>`). |
| `build.sh` | Builds and signs the host with the media plugin, and the tools. |

## How it fits together

```
GoobTestSource ──(media source contract, Unix socket in the Goob runtime folder)──▶ GoobBar host
                                                                                     │  topic "media"
GoobBar host ◀──(plugin protocol, ~/Library/Application Support/GoobBar/plugins.sock)── media plugin
```

- **Host:** keeps a system modal bar up with the private calls listed in `docs/seam.md`, puts its tray item in the Control Strip, draws the background (blurred wallpaper or black), shares the width among plugins, draws what they describe, runs the clocks (progress, times, word lighting) itself, turns touches into gestures, draws and moves the Up Next strip, shows toasts, lends the whole bar to one plugin at a time (`takeover`, with priorities), asks the user for a typed reply on a plugin's behalf (`ask`), draws the strip of buttons at the right end (the system's brightness, volume and keyboard brightness with their sliders, Siri, Screenshot, the regular Touch Bar, and the buttons its own plugins add) over the plugins' regions, so its own plugins' pictures behind the row (the visualiser) reach under it, draws every button as a bare symbol or text with nothing behind it, animates ‹, the sliders, the regions' width, the controls folding and takeovers (0.22 s, ease-out; fades only with Reduce Motion; touches never wait for them), shows its settings window, and starts, watches and restarts bundled plugins. While the display sleeps it tells plugins they aren't seen; when it wakes or the screen is unlocked it presents the bar again and asks every source for its state.
- **The host is the media source consumer.** It finds sources in the runtime folder, checks their signatures, speaks the contract, and passes their messages unchanged to plugins subscribed to the `media` topic; commands go back the same way. Plugins never talk to sources or to each other.
- **Media plugin:** follows the source the user picked in the chooser (remembered across restarts, a setting), else a playing music player (a source of kind `library` or `streaming`, before `system` ones: "Music Players Before Others", a setting), else the one playing with the newest `lastActive`. In its line mode it shows the cover (or a dim note), a title card for 3 s on a song change, then the synced line for the audible position (`position − outputLatency × rate`, shown 0.35 s early by default as LyricsBar does) with **word lighting** when the source has word timings and isn't coarse, and **♪ whenever there are no words**: before the first line, on a line that is empty or only a note (servers mark instrumental parts that way; GoobMusic's own lyrics panel draws such a line as ♪), and after a line's `end` when the next line is more than 1.5 s away. Every change pushes up from below, as in LyricsBar. Without synced lyrics the title stays at full brightness. In the last 8 s the song's title and "NEXT" with the next song (the title alone when the next isn't known) slide in from the right, and the next song's title follows from the right. The **visualiser** draws through the fast path, behind the line or beside the cover, **only from levels the source sends** (the contract's `levels`, shown at `at + outputLatency`, with any state but `playing` treated as silence and levels unsubscribed while the bar isn't seen; GoobMusic doesn't send them yet, so it stays hidden there). A **tap on the line** plays or pauses; a **hold** or a tap on the cover opens the **controls** (previous, play/pause, next, times, seek bar, a **volume** slider when the source has `volume`, and on the right a **like** button (heart, filled in the accent when liked; `setLiked` with the `trackId`) when it has `like`, speed when it has `rate`, Up Next when it has `queue`, the source when more than one is connected), which fold away after 8 s. An optional like button beside the line too (off by default). **Up Next** is LyricsBar's strip, drawn by the host: every song after this one (up to 200) in one row that flings with momentum; a tap plays one (`playQueueItem`). With `queueEdit`: hold a song 0.45 s to lift it, drag it to move it (`moveQueueItem`; the strip scrolls by itself near the edges), drop it on the bin at the right end to remove it (`removeQueueItem`), pull the row right past its start for **Clear** (`clearQueue`). A failed edit (`stale`, `invalid`) puts the cells back, refetches the queue and says so in a toast. The **source chooser** has **Automatic** first, then the connected sources with "Playing"/"Paused"; a pick holds until that source goes away or Automatic is chosen. **Speed** steps 1×, 1.25×, 1.5×, 1.75×, 2× and back to 1× (`setRate`). While paused the line stays (or the title and artist, or the controls: a setting), the cover dims after 10 s (**Cover While Paused**: after 10 s, after a minute, or stays), the progress line fades out. With a source connected and nothing loaded, a dim note (tap: play); with no source, nothing. **Swipe** as in LyricsBar: while the finger is down the line shows the title and artist, and the song a swipe would land on follows the finger beside it (the next song to the left; to the right ↶ "from the top" when more than 3 s have played, then the song before); letting go past 60 pt lands it, and the song's title card follows without moving. ↶ seeks to 0; the song before is a seek to 0 and `previous` 0.3 s later, so it is the song before even when the source's `previous` would restart this one. With General → Background → **Album Art**, the cover, blurred, is the bar's background while a song plays (and while the cover stays bright after a pause).
- **Colours** (see "Colours"): the progress line, seek bar and visualiser use the suite theme's accent, or the cover's colour with "Colour From the Artwork"; icons and text are white at fixed opacities.
- **Test source:** three made-up songs (72, 48 and 40 s), a position that advances and moves on to the next song, lyrics with word timings (one line too long for the bar, one in Japanese, an instrumental break, a song with no lyrics), generated artwork, a queue (`getQueue`, `playQueueItem`, and `queueEdit`: `moveQueueItem`, `removeQueueItem`, `clearQueue`, `stale` when the item id doesn't match, `invalid` for a `to` outside the queue), `setRate` (0.5–3), `volume` (`setVolume`), `like` (`liked` on the track, `setLiked`, `stale` for another `trackId`), made-up `levels` (16 bands, 30 a second: a kick, a hat and a wash, only while subscribed and playing) and a `playItems` that matches items against its three songs. Silent. Its files in the runtime folder are named by its id's key (`66142996c677.lock`, `.sock`, `.json`), as the contract says. Flags: `--paused`, `--stopped` (nothing loaded), `--no-levels`, `--id-suffix X` (serves `dev.goob.testsource.X`, "Test source X", for a second source), `--kind library|streaming|system` (its kind, default `library`), `--latency S`, `--no-words`, `--quiet`, `--queue N` (a queue N items long, the three songs over and over, for the 200-item window and paging), and for testing the host: `--claim-id ID` (names another id in `welcome`; the host must refuse it), `--speaks N` (speaks only protocol N while its descriptor says `[1]`; the host must show the refusal and not reconnect until the descriptor changes), `--hostile` (out-of-range numbers, over-long text, words that add up only once cut; the host must clean them), `--live` (`duration` and the queue's `current` `null`, as for a live stream) and `--flood-lyrics N` (N `lyrics` of about 1 MB a second on top of the normal ones).
- **Probe:** `build/GoobProbe` is signed ad hoc as `dev.goob.probe` (a plugin from another developer); `build/GoobProbeFirstParty` is the same program signed with the team's identity as `dev.goob.bar.visualizer` (a first-party id nothing uses yet), so the host admits it with every grant for the hostile cases. Run either while a host is running; it prints what happens. `build/GoobProbeConsumer` is the same program signed as `dev.goob.bar` with the App Group: `GoobProbeConsumer consumer <case>` plays a media source consumer against the running test source (`noprotocols`, `noconsumer`, `wrongid`: `hello`s the source must refuse; `queue`: queue paging, `playQueueItem` and `playItems`). `GoobProbeFirstParty banner [normal|high] [seconds] [ask]` plays a notification plugin with no region of its own: it takes the bar over, optionally asks for a reply, and releases the bar. `GoobProbeFirstParty hostile bomb|artwork|zerogroup` sends decompression-bomb PNGs, a `getArtwork` flood and a zero-width group; `GoobProbe connflood [seconds]` opens connections to the host as fast as it can, as an unsigned program would.

## Build and run

```sh
GOOBBAR_SIGN_ID="<identity>" ./build.sh       # build/GoobBar.app, GoobTestSource, GoobProbe, GoobProbeFirstParty, GoobProbeConsumer
build/GoobTestSource &                        # a source to show
build/GoobBar.app/Contents/MacOS/GoobBar      # the host; it starts the media plugin itself
```

- **Signing is required for anything to connect.** `GOOBBAR_SIGN_ID` is a code-signing identity (SHA-1 or name) of the Goob team; the build reads the Team ID from it, gives the host, the media plugin and the test source the App Group entitlement `<TeamID>.dev.goob`, and pins the same Team ID into the plugin SDK (`build/GoobBarPin.swift`); both are written into `build/`, never into the repo. An ad hoc build runs but admits no plugin and connects to no source, by design. The Apple Development certificate LyricsBar is signed with works (`the legacy LyricsBar data folder/sign-id`).
- **After a rebuild, restart whatever was running.** A running program whose code changed on disk (a new code directory hash: changed code, signing options or entitlements) fails the other side's signature check; one merely re-signed the same way doesn't (`docs/contract-feedback.md`, "When macOS refuses a program changed on disk").
- `./build.sh build/dev` builds a development copy elsewhere, so `build/GoobBar.app` (the one on the Touch Bar) isn't replaced under a running host. `Tools/check.sh build/dev` runs the security checks against a second, preview-only host (`GOOBBAR_HOME`, development builds only), beside the real one.
- The development build also makes `Probe.goobplugin`, the probe as an ad hoc plugin bundle (`dev.goob.probe`, with two settings of its own), for trying Add Plugin… and Remove.
- `RELEASE=1 ./build.sh` builds `GoobBar.app` only: the test source is left off the host's list of known sources, the debug hooks are compiled out of the host, and neither the test source nor the probes are built.
- GoobBar is not installed anywhere and has no launch agent; **Open at Login** (General, off by default) registers the app itself as a login item with `SMAppService.mainApp`, the way a signed app does it, and turning it off unregisters it.
- The settings page is rebuilt by `build.sh` when node and GoobKit's packages (`../GoobKit/node_modules`) are there (`node Settings/build.mjs`; `Settings/node_modules` is a link to GoobKit's); otherwise the committed `Settings/settings.html` is copied as it is.
- **While LyricsBar runs, GoobBar leaves the Touch Bar to it** and its menu bar menu and settings say so, with "Take the Touch Bar" to override. Two system modal bars take the bar from each other on every app switch.
- Quitting (menu, or `SIGTERM`) takes the bar and the tray item away and stops the bundled plugins.

### Testing without a finger, and without the Touch Bar

- **`GOOBBAR_PREVIEW=1` is a supported way to run GoobBar without the Touch Bar**, in development and release builds alike: the bar is shown in a borderless window on screen instead of on the Touch Bar, and the Touch Bar is never touched, so it is safe while LyricsBar runs. Touches can't reach the window; a development build can be driven with the hooks below.
- Debug hooks, as in LyricsBar, **in development builds only** (a release build has none and ignores `SIGHUP`): write a command to `~/Library/Application Support/GoobBar/debug.cmd`, then `pkill -HUP -x GoobBar`. Output goes to `debug.out` there. `tap <plugin> <item>`, `hold …`, `drag <plugin> <item> <dx>`, `seek <plugin> <item> <fraction>`, `toast <text>`, `dump` (regions, items, frames, grants, sources, each plugin's launcher status), `stamp` (the main thread's clock, for measuring its latency), `approve|deny|revoke <id>`, `grant <id> <grant> on|off`, `startagain <id>` (what the settings window's buttons do), `clockjump` (`getState` to every source), `touch <plugin> <strip> <x1> <x2> <holdMs> <moveMs>` (a finger on the Up Next strip: down at x1, held, moved to x2, lifted), `theme` (the theme as read), `settings` (opens the settings window), `settingsjs <script>` (runs a line in the settings page, to press its controls), `answer [text]` (answers or cancels the open question outright), `askopen|askdismiss|asksend` (Reply, ✕ and send on the bar), `type <text>` and `key return|escape|delete|left|right|selectall|optreturn` (key presses into the reply line, sent through the application to the hidden window that has the keyboard), `askforget` (forgets the pauses between questions), `addplugin <path>` (adds a plugin bundle as Add Plugin… and a drop do), `removeplugin <id>` (Remove, without the confirmation), `screens sleep|wake` (what the display sleeping and waking runs, without sleeping it). `finger <x> [look]` (a tap at x points along the bar, its target found by the bar's hit test as a real touch's is; answers the plugin and item hit, or what took the touch instead), `takeoverclose` (✕ during a takeover), `takeoverforget` (forgets the pauses between takeovers). `<plugin>` may be `media`. None of this appears in the UI. `debug.cmd` and `debug.out` are the only files the hooks leave; they are test leftovers, safe to delete, and a release build never writes them. Don't send `SIGHUP` while the host is starting (see `docs/seam.md`).
- `GOOBBAR_SLOW_MOTION=10` (development builds) makes every animation ten times longer, so `screencapture` can catch one half way.
- **A development build on the real Touch Bar sees the test source** (a release build doesn't know it): while one runs on the bar, a test source started for the preview shows up on the real bar too, playing. Keep the bar on a release build while testing in the preview.
- To wait for a hook's answer, delete `debug.out` before sending and wait for it to reappear; its modification time has only one-second resolution in `stat -f %m`.
- Touch Bar screenshot: `screencapture -b out.png`. It comes out **black while the bar is asleep** (about 75 s after the last keyboard or trackpad input).

## Settings

**The settings window** (menu bar "g" → Settings…, ⌘,, or opening GoobBar again from Finder) is GoobKit's shared web UI in a thin native window: GoobKit's own Svelte components (AppWindow, Sidebar, SettingsPane, SettingsGroup, SettingsRow, Switch, Segmented, Picker, Button, Notice), its tokens and lucide icons in one colour, built with GoobKit's toolchain into one HTML file in the app (`Settings/`), shown in a `WKWebView`. It is GoobBar's one exception to "Wails everywhere": the host has to be native for the Touch Bar, so the page lives in the same process and talks to it through one message handler (`window.webkit.messageHandlers.goobbar`); the host sends the whole state on every change (`window.goobbarUpdate`). The page follows the suite theme with GoobKit's own palette code (`followSuiteTheme`, fed what the host read; read only, `locked`), so it matches the other apps exactly, light or dark.

- **General:** Show GoobBar on the Touch Bar (off: the system's own bar; while LyricsBar runs it says so and turning it on takes the bar); Background (Wallpaper, Album Art, Black); Show in the menu bar; **Open at login** (off by default; when macOS wants approval it says so, with a button to Login Items); Suite colour (shows the colour in force; it is chosen in any Goob app's Appearance settings).
- **General → Buttons:** the strip at the right end of the bar, a row per button with **On the Bar**, **Behind ‹** or **Off**: Volume and Brightness (on the bar by default), Keyboard Brightness, Screenshot, Siri and Regular Touch Bar (off by default; Keyboard Brightness can't be chosen on a Mac without a keyboard light). The Library button's switch is the media plugin's (*Bar:* Library Button, on).
- **Plugins** (the sidebar's "Plugins" heading: **All Plugins**, then every plugin by name). **All Plugins** is one plain list of every plugin GoobBar knows (built in, installed, connected by itself, waiting, denied): its one-colour icon, name (a third-party plugin not yet allowed goes by its signing identifier, never by its own name for itself), who signed it ("Goob, built in", "Goob", the developer and Team ID from the certificate, or "Not signed by a developer"), its status ("Running", "Off", "Waiting to be allowed", "Denied", "Restarting in 3 s (exited 2 times in a row)", "Stopped after 5 crashes in a row", "Changed since you allowed it", …), an on/off switch (Allow and Deny instead while it waits; nothing while denied) and a chevron into its page; the sidebar badge counts the waiting ones. **Add Plugin…** (top right) opens a file chooser for a `.goobplugin`; dropping one on the window does the same. The bundle is checked before anything is copied (a real folder, not a link, ending in `.goobplugin`, with an `Info.plist` naming a reverse-DNS id and a program in `Contents/MacOS`; validly signed as that id, strictly and with nested code; not Apple's own code; not a copy of a built-in plugin; a first-party id only when signed by Goob; at most 256 MB and 4,000 files; no link that is absolute or leads out of it), copied into `Plugins/` under a hidden name, checked again where it lies, and moved into place as `<id>.goobplugin` (named from its checked id, never from the folder's own name; an older copy of the same id is stopped and replaced). Then the usual trust path runs: a third-party plugin lands in "Waiting to be allowed", never approved by adding it. Anything refused gets one plain sentence ("That isn't a GoobBar plugin. Plugins end in .goobplugin.", "Probe isn't signed, or was changed after it was signed.", …) above the list.
- **A page per plugin:** **On** with its status (and **Start Again** after repeated crashes), or **Allow**/**Deny** while it waits (**Allow**/**Forget** once denied); **Signed by** with its id; its own settings, drawn from what it declared (`docs/plugin-protocol.md`, "Settings a plugin declares"; kept from its last run while it isn't running); **Permissions**, a switch per grant (Show messages, Take the whole bar for a moment, Ask you to type a reply, Read what is playing, Control playback, Draw its own pictures); **On the bar**, its position ("First of 2, from the left") with move left and right, when more than one plugin has a place on the bar (the whole order is stored in `order`); **Revoke** for an approved third-party plugin; and for a plugin installed in `Plugins/` **Remove…**, which after one confirmation stops it, deletes its copy (a link there is removed, never followed) and forgets its approval, grants, settings and place. Plugins built into the app can be turned off but not removed. The media plugin's page ("Now Playing") has, each its own switch or choice:
  - *Lyrics:* Light Up Each Word (on); Show Lines (On Time, 0.2 s Early, **0.35 s Early**); Line Position (**Centred**, Left); Title When a Song Starts (on); Next Song Near the End (on).
  - *Bar:* Progress Line (on); Visualiser (Off, **Behind the Line**, Beside the Cover); Colour From the Artwork (off); While Paused (**The Line**, Title and Artist, Controls); Cover While Paused (**Dims After 10 s**, Dims After a Minute, Stays); Tap on the Line (**Play or Pause**, Show Controls, Nothing); Hold on the Line (**Show Controls**, Play or Pause, Nothing); Swipe for Next and Previous (on); Like Button Beside the Line (off); Library Button (on: a button in the strip at the right that brings the source's window to the front, or hides it when it is already in front, shown when a connected source has `show`).
  - *Controls:* Up Next (on); Edit Up Next (on); Like Button (on); Player Volume in the Controls (off: the strip's Volume is the Mac's); Playback Speed in the Controls (off); Choose the Source (on). In a narrow region (‹ open) the controls leave out the player's volume, then speed, then the times and seek bar, rather than squeeze anything.
  - *Sources:* Music Players Before Others (on); Remember the Chosen Source (on).
- **Music Sources:** a switch per source found, with its state or the reason it can't connect.
- **The menu bar menu** is now short: show GoobBar or the regular Touch Bar (or take it from LyricsBar), how many plugins are waiting to be allowed, Settings…, Quit GoobBar. The app also has a minimal main menu while the window is in front (⌘, ⌘W ⌘Q, copy and paste).
- Everything else is in `~/Library/Application Support/GoobBar/config.json`: the user's source choices (`sourceChoices`, only the switches the user changed; a known source without one is on; a file from before this, with the list `sourcesOn`, is converted on start), plugin order, grants turned on or off per plugin (`grantsOn`, `grantsOff`), approved and denied third-party plugins, plugin settings (`pluginSettings`), whether the menu bar item shows. Next to it: `plugins.sock` while the host runs (removed on quit; after a crash it stays until the next start replaces it), `plugins.lock` (an empty file whose lock the running host holds; kept, since removing it on quit would let two starting copies each lock a different file), `Plugins/` for installed plugins, and in development builds `debug.cmd` and `debug.out`.

## Colours

The bar follows the suite theme (GoobKit's `contracts/theme.md`). The host reads `theme.json` from the Goob App Group's `config/` folder (or `GOOB_CONFIG_DIR`), watches it (file events plus a 2 s check) and sends plugins a `theme` event with one accent: the dark scheme's `accent-text`, since the bar is always dark. GoobBar never writes the file.

- **GoobBar can't run GoobKit's palette code** (there is no Swift `paletteFromSeed`), so it follows the contract's "Apps that can't run the palette code": it uses the `derived` block in `theme.json` (its `dark.accentText`) only when `derived.for` is the seed in force and `derived.tint` matches `tint`; otherwise its own accent, `#58a6ff`, until a writer catches up. It never approximates: the earlier CIE LCh approximation and the wallpaper sampling are gone.
- The seed in force: `custom` for `custom`; for `wallpaper` and `system`, the file's `seed` only when `seedFrom` names that source; for `external`, `external.json`'s seed, and its own `dark.accent-text` is used directly (when it has 4.5:1 contrast on black; otherwise `derived`, made from that seed). `app` is always GoobBar's own accent.
- Plugins get `derived: true` in the `theme` event when the colour came from the block.
- The settings window is a web page, so it runs GoobKit's own palette code and matches the other apps exactly.
- **Colour From the Artwork** (media plugin, off by default) uses the cover's colour instead, worked out as LyricsBar does (the average, saturation capped, brightness lifted).
- Icons and text are white (dimmed by opacity), never coloured one by one.

## What has been checked

On macOS 27.2.1, Apple Silicon, all three programs signed with an Apple Development certificate:

- **The private calls exist** (probe): every `…TouchBar:` selector, `addSystemTrayItem:`/`removeSystemTrayItem:` and both DFRFoundation functions; the older `…FunctionBar:` names are gone.
- **On the real Touch Bar with GoobMusic** (LyricsBar and its lyrics service stopped by the user; the signed GoobMusic playing an album from the user's library, its volume and the system's at 5 %, scrobbling off; captures kept out of the repo):
  - GoobMusic connected as a source (capabilities incl. `rate`, no `levels`); the line showed the title, then the synced lyric lines; cover, progress line, controls (times, seek bar, speed "1×", Up Next) and the Up Next strip (five songs, "1/3") drawn on the bar (`screencapture -b`; it captured even with the bar dark after 17 minutes without input).
  - **Lyric timing against GoobMusic's clock:** the line changed **0.27 s and 0.31 s before** the lines' times (setting 0.35 s early; sampled every ~0.15 s through `dump`). GoobMusic's own clock is within 12–16 ms of mpv's (its README); against the sound itself it wasn't measured (no microphone test).
  - Driven with the hooks: tap on the line paused and played (GoobMusic's state followed), next moved to the next song, an Up Next tap played that song (`current` 1 → 2).
  - That song had **line-synced lyrics only** (no word timings, no line ends), so word lighting and the ♪ for breaks weren't seen with real music; both were seen with the test source.
  - Load (60 s playing, line mode): **host 0.90 %, media plugin 0.48 %** CPU; paused with the controls folded (30 s): host 0.13 %, plugin 0.00 %.
- **On the real Touch Bar with the test source** (development build, not the preview; LyricsBar not running; GoobMusic wasn't started because another agent was working on it at the time): the controls with volume and like in the theme's `derived` accent; tap like (the source set `liked`, the heart filled in the accent); the volume slider set to 0.25; Up Next flung (offset 0 → 752 after 0.25 s → 1103 at rest, starting at 1506 pt/s); a song held 0.6 s and dragged onto the bin (the source removed it); a held song moved (source: "moved item 7 to 6"). Load with the visualiser behind the line, 30 s: host 4.6 %, media plugin 3.1 %, test source 0.7 %.
- **Earlier on the real Touch Bar** (LyricsBar stopped for about 20 s while nothing played, then started again): the host presented its bar. Its view was hosted in the system modal window, 1004 × 30 pt (as LyricsBar's notes say), with the media plugin's region laid out at 988 pt. **Not seen**: the bar was asleep (no input for 25 minutes), so every capture was black. Not checked there: real touches, re-presenting after another app takes the bar, the tray item bringing the bar back, wake from sleep.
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
    - a plugin of the same team that isn't on the list (listed in All Plugins as waiting; it received the "waiting for you to allow" reply);
    - a program of the same team posing as the test source;
    - by the host, against the contract's revised rules: a descriptor under the old name (`dev.goob.testsource.json`, `protocol` as a number) was ignored; a descriptor speaking only protocols 2 and 3 was listed as "GoobBar needs updating to use Future source" and not connected; a test source naming another id in `welcome` was shown as "Calls itself dev.goob.music, not dev.goob.testsource"; a test source refusing `hello` with `protocol` was shown with its message and not tried again until it was restarted (new descriptor), then connected; a test source whose file was re-signed while it ran was shown as "Test source was updated while it was running; quit and reopen it";
    - by the test source, through `GoobProbeConsumer`: a `hello` without `protocols` or without `consumer` got `invalid` and was closed; a `hello` naming `dev.gooblink.mac` from a program signed as `dev.goob.bar` got `denied` and was closed.
  - **Queue and hand-over at the test source** (`--queue 300`, through `GoobProbeConsumer consumer queue`): `getQueue` pages (5 items from 0; 52 from 248 of 300), `playQueueItem` (`ok`; `stale` with another item's id), `playItems` with four items of which three matched (`found 3, missing 1, pending 0, started 1`, the start item not found, so the next found one began, paused at 0) and with none matched (`notFound`). No consumer uses the queue or `playItems` yet.
  - **Recovery:**
    - A killed plugin was restarted in about 1 s; a host killed by a crash left `plugins.sock` behind, and the next start replaced it.
    - A frozen plugin (`SIGSTOP`) was killed and replaced after about 30 s.
    - A source that quit removed its files, and the region went empty; when it came back the host reconnected by itself.
- **This round, in the preview window, driven with the hooks** (test source; a second one `--id-suffix b --kind system`):
  - **Theme** with a test config folder (`GOOB_CONFIG_DIR`): no file → `#58a6ff`; `derived` matching seed and tint → its `accentText` (`derived: true`); `tint` different → own accent; `for` different → own accent; `source: app` → own; `custom` with a matching block → the block's.
  - **♪ when there are no words** (`GoobTestSource --breaks`: line-synced lyrics with an intro, an empty line and a "♪" line, as GoobMusic sends them): reproduced with the previous build first (the line was blank on the empty line and showed the title through the intro), then with this one: ♪ through the intro, on the empty line and on the ♪ line, never blank. In `Tools/check.sh` (section 12).
  - **Swipe** (the `drag` hook): left −150 pt: the next song's title followed the finger, the line faded to 0, letting go landed it, and the title card that followed didn't move; right 110 pt with 10 s played: ↶, a seek to 0 (position 0.29 → 0.03 of the song); right 220 pt: the song before (seek to 0, then `previous`). Left −55 pt: back to the line, nothing sent. **Album Art background:** the cover blurred behind the bar while playing; paused, the wallpaper came back after 10 s; with "Stays" the cover stayed the background. (The cover's dimming itself wasn't measured; the dump doesn't show alpha.)
  - **Like:** toggled on and off (`setLiked` with the track id; the heart filled in the accent). **Volume:** a seek to 0.3 → `setVolume` 0.3, the speaker symbol followed.
  - **Up Next strip:** a fling coasted and slowed (734 → 22 pt/s over 0.4 s); hold and drag moved a song ("moved item 3 to 6"); a drop on the bin removed one; pulling right showed Clear (pull 70 pt) and a tap on it cleared the queue ("Nothing after this song").
  - **Sources:** with "Music Players Before Others" on, the playing library source was shown over a newer playing system source; off, the newer one. A pick in the chooser was stored and held after a host restart; Automatic cleared it.
  - **Levels** with `--latency 0.5`: frames about 32 a second, shown half a second after `at`; they stopped after a pause.
  - **Settings window:** every pane drawn (screenshots above); a plugin setting switched off and on from the page (the plugin got the values); **Open at Login** switched on (status `enabled`) and off again (`notRegistered`) once, from the page.
  - **Plugins list and pages** (a scratch `GOOBBAR_HOME`, driven with `settingsjs`; adding through the `addplugin` hook, which runs what the file chooser and a drop run): `build/dev/Probe.goobplugin` added (listed "Not signed by a developer · Waiting to be allowed", nothing approved), allowed from the page, its own settings changed from its page (stored, the probe got them), moved left (the bar's regions swapped: probe at 6 pt, media plugin at 114 pt), removed through the confirmation dialog (its folder gone, process ended, `approved`, `pluginSettings` and `order` cleaned); a waiting plugin denied from the list ("Denied", no switch); removing the built-in media plugin refused, from the hook and from a message posted by the page. Refused with their sentence: a bare program, an empty bundle, a bundle that is a link to `/etc`, a bundle changed after signing, one with a link to `/etc/hosts` inside, a path with `..`, and a copy of the media plugin. These are in `Tools/check.sh` (section 11). **Not tried:** the file chooser itself and a real drag and drop (both need a pointer); they call the same function as the hook.
  - **Takeover and ask** (`GoobProbeFirstParty banner`, and a scratch copy of the probe signed as `dev.goob.link.bar`): a plugin with no region took the whole bar (988 pt; the media plugin got `shown: false`), asked for a reply (answered through the hook: 11 bytes arrived), released the bar (`takeoverEnded: released`; the media plugin back). A second plugin's `normal` takeover while the first held one got `busy`; a `high` one took the bar and the first got `takeoverEnded: preempted`. A cancelled `ask` answered `cancelled`.
  - **Display sleep and wake** through the `screens` hook (the same code the system notifications run): the media plugin got `visible: false` and unsubscribed from levels (host 1.7 → 1.0 %, plugin 1.2 → 0.5 %, test source 0.4 → 0.1 %, 15 s each, 1-second resolution); on wake it subscribed again and the host asked the source for its state.
- **The media plugin's views in the preview window** (test source; second source with `--id-suffix b`): controls; speed stepping 1× → 1.5× (the test source's clock followed); Up Next with subtitles, swiped to the next page, a tap playing that song; the chooser with both sources, a tap switching the bar to the paused one; "NEXT" in the last 8 s; the title card; the dim note with nothing loaded (`--stopped`) and its tap starting playback; While Paused set to Controls; the compact visualiser; Colour From the Artwork; settings changed through the `set` hook reaching the plugin. The menu itself wasn't clicked.
- **Load in the preview window, test source playing** (CPU averaged over 30 s from cumulative CPU time):

  | | Host | Media plugin | Test source |
  | --- | --- | --- | --- |
  | Word-lit lyrics, visualiser behind the line (30 frames a second) | 4.1–4.4 % | 2.5–2.7 % | 0.8 % |
  | Word-lit lyrics, visualiser off | 1.0 % | 0.4–0.6 % | 0.2 % |
  | Paused, controls folded | 0.17 % | 0.00 % | 0.2 % |

  The first version of the fast path cost host 8.1 % / plugin 6.4 % with the visualiser on (`docs/plugin-protocol.md`, "The fast path"). **LyricsBar's own figures weren't measured**: it had been stopped by the user for this test, and starting it again was ruled out.

- **The review's attacks, live** (`Tools/check.sh build/dev`: a second host in the preview with its own `GOOBBAR_HOME`, beside the one on the Touch Bar; every check passes when nobody uses the Mac meanwhile. The checks open the settings window on screen and take the keyboard for the typed reply, so someone at the Mac can fail them: one run had the settings page gone when its checks ran, and another had one character too many in the typed line (which, if it was a key the user pressed, is the only time a real key press was seen to reach the hidden window; neither was confirmed), and a run during which another app was opened failed the check that the hidden window has the keyboard. The settings checks now wait for the page):
  - fast path: `ftruncate(fd, 0)` on the shared memory fails (`EINVAL`, size unchanged), and growing it fails too; out-of-range buffers, an unknown item and garbage in `frame` are ignored; 1,373 frames in 4 s with the memory rewritten throughout by another thread: the host kept answering, every frame came back, 228 shown and 1,141 coalesced (display rate at most); with "Draw its own pictures" turned off no frame was taken and no new surface given;
  - 1,500 descriptors sent with `SCM_RIGHTS` (500 messages with one, 10 with 100): the host's open files went from 73 to 61, and it kept answering;
  - a third-party plugin: no `high` takeover (`denied`), re-asking every 2 s couldn't hold the bar past 30.1 s, `busy` for 15 s afterwards, the host's ✕ and the plugin's signed identifier drawn during its takeover, revoking `takeover` ended one in progress; no sound levels with `topic:media` (`denied`);
  - `ask`: the question waited on the bar (nothing had the keyboard) under the plugin's signed identifier; a second ask at once `busy`; ✕ on the bar answered `cancelled`; asking within 30 s after that `busy`; revoking `ask` took an open question away;
  - a reply typed on the bar: a touch on a third-party plugin's own Reply button left its question waiting (nothing could be typed); the host's Reply turned the bar into the line under the plugin's signed name with the hidden window key and GoobBar frontmost; Escape cancelled and let go of the keyboard; a first-party plugin's Reply button went straight to typing; keys sent to the hidden window were mirrored (typing, arrows, delete: "Hello there", caret at 9); a 160-byte line scrolled with the caret in view; Return sent it, the keyboard was let go and nothing typed was kept; locking the screen while typing cancelled. The first-party case was also run on the real Touch Bar (the probe's Reply found by `finger`, 16 bytes typed through the hooks and sent, `key=true front=true`, the line as in the picture above);
  - the strip: brightness, volume and the media plugin's Library on the bar; touches found by the hit test reached each button and the media plugin beside them; Library sent the test source `show`; the plugin's Library Button switch took it away; the settings page's message put Siri behind ‹ (an unknown button and an unknown place were refused, nothing stored) and the page lists the buttons; ‹ showed what is behind it; a touch on Brightness opened its slider and ✕ closed it; a third-party plugin's `stripButtons` was `denied`; during a takeover the strip was hidden and took no touch; a first-party plugin's button came after the system's and went with the plugin.
  - settings window: navigating the page away and a frame to another origin were refused (the page stayed `settings.html`), a setting with an undeclared key and an invalid choice were refused and nothing was stored;
  - lock screen (through the `screens lock|wake|unlock` hook): locking took the bar down and stopped the sources' levels, the display waking behind the lock didn't bring it back, unlocking did;
  - theme files: a FIFO named `theme.json` didn't hang the host, a symbolic link to 5 MB wasn't followed, and only `#rrggbb` colours from `external.json` reached the settings page;
  - adding plugins: a bare program, an empty bundle, a bundle that is a link, one changed after signing, one with a link out of itself and a copy of a built-in plugin refused with nothing left in `Plugins/`; a signed bundle added as `<id>.goobplugin` and left waiting; allowed, it ran; Remove deleted it, its approval and settings and ended it; the built-in plugin can't be removed;
  - touches after a takeover: the `finger` hook finds its target with the bar's own hit test, as a touch does. Before the fix a faded-out toast stayed over the region it had covered and took every touch there (a banner tapped on the bar ends with a toast, so the music couldn't be touched afterwards): reproduced (`nothing (NSTextField)`), then fixed. Now the media region is hit before, during and after a toast, and after a takeover ended by a tap on the banner (released, then a toast), its Clear button, ✕, the time running out, a higher priority taking the bar (the banner that lost it is hidden meanwhile), the grant revoked and the plugin going away. The tap-then-toast case was also run on the real Touch Bar with the first-party probe.
- **The strip's levels, by hand through the hooks** (they change the Mac's real levels, so they aren't in `check.sh`; every value was put back): the volume slider set to 3 % (system volume 0.03), its icon muted and unmuted, a slide across Volume moved it by 2 % with the toast, slides across Brightness and Keyboard Brightness moved each by 5 % and back, and the slider closed by itself after 5 s. On the real Touch Bar with GoobMusic (signed, paused): the strip as on LyricsBar (`screencapture -b`), the volume slider, and **Library brought GoobMusic's window to the front** from behind another app.

- **Buttons without backgrounds, animations, the strip over the visualiser, the Library toggle** (preview with the test source, then the real Touch Bar with GoobMusic and the test source, development build driven by the hooks, `GOOBBAR_SLOW_MOTION=10` for captures half way): every button is a bare symbol or text (strip, controls, Up Next cells, Clear in red, the bin, the source chooser with Automatic in the accent, the banner's Reply and Clear, the host's ✕ and the question's Reply); ‹ opening caught half way: Brightness, Volume and Library stayed where they were, ‹ slid left, the other buttons faded in out of it, the line glided to the left edge clipped at its item; closing the same backwards; the volume slider crossfading with the buttons; a probe banner fading in over the media region and out again, with the media plugin hit by `finger` at once after ✕ (during the slowed fade); the visualiser (test source levels) spanning the whole bar under the strip on the real Touch Bar, with ‹ open and with the slider up; with ‹ open the controls kept their 44-point buttons, leaving out the times (and, when switched on, the player's volume and speed) instead of squeezing them; the player's volume and speed off by default and there when switched on (settings page: "Player Volume in the Controls", "Playback Speed in the Controls", both off); the Library button with GoobMusic on the real bar: the first press brought its window to the front, the second (window in front) hid the app, a third brought it back; with the test source `show toggle` alternated shown/hidden. `Tools/check.sh` covers the toggle, the visualiser's width under the strip, touches on the strip and between its buttons, a touch mid-animation, nothing squeezed with ‹ open and the line starting at the left edge.

**Not checked:**

- Anything with a finger: taps, holds and swipes were all driven with the hooks. For the strip that leaves the real slide across a button and the drag of the slider's handle (the hooks call what a touch calls, with made-up distances), and Siri, Screenshot and Regular Touch Bar, which were not pressed at all (each would have opened on the user's screen or taken the bar down).
- The look on the glass by eye (only `screencapture -b` captures), including whether the animations feel calm at full speed and the pressed state (a press dims a button: no hook presses and holds, `finger` taps outright).
- Reduce Motion (the system setting wasn't changed): with it on nothing should slide and things should only fade.
- The visualiser with real music (no real source sends `levels` yet) and word lighting with the user's library (its lyrics had no word timings).
- Like, volume and queue edits against GoobMusic (it has none of `like`, `queueEdit` yet; by design nothing was liked or edited on the real library). `stale` and `invalid` answers to queue edits and `setLiked` were not provoked (the refetch-and-toast path is untested).
- **Real display sleep and wake:** `pmset displaysleepnow` wasn't run, because this Mac locks the screen at once when the display sleeps and nobody could unlock it during the night (other agents were using the screen). The `screens` hook runs the same handlers; the system's notifications themselves weren't seen.
- **A reply typed by hand on the real keyboard.** The hooks' key presses go through the application to the hidden window (`NSApp.sendEvent`), not through the window server, so they show that the window is key with GoobBar frontmost (`key=true front=true`) and that what reaches it is mirrored on the bar, not that the hardware keyboard's keys arrive (they go to the key window of the frontmost app, which is what the dump shows). Not tried at all: an input method composing (the underline, where its candidates open), paste (⌘V was left alone so the user's clipboard wasn't used; ⌘A went through the same path), a click elsewhere or ⌘Tab while typing, typing in a full-screen space, and typing while another app holds secure input (a password field).
- The suite theme changing while running (there is no `theme.json` on this Mac; the wallpaper path was used).
- Clicking approval, grants, revoke and Start Again by hand (driven through the debug hooks, which call the same functions).
- A plugin signed by another developer's certificate, and a host signed with a Developer ID: only one Apple Development certificate is available, so the third-party path was tried with an ad hoc plugin.
- `getState` after a real wake or a real clock change (only through the `clockjump` and `screens` hooks).
- Hiding by priority when plugins' minimums don't fit. With two plugins (the media plugin and a probe asking for 120–200 pt at priority 10) the width was shared as described: 860 and 120 pt, or 880 and 100.
- The menu bar menu and the settings window by hand (the window was driven by running script in its page).
- The real lock screen and its notifications (`com.apple.screenIsLocked`/`Unlocked`, `CGSSessionScreenIsLocked`): only through the hook, since this Mac couldn't be locked during testing. The host's ✕ and the ask strip's buttons on the real glass (driven through hooks in the preview).

## Quirks and limits

- **The visualiser needs a source that sends `levels`**; GoobBar doesn't tap the Mac's audio itself (that would need the screen and audio recording permission).
- **A row that doesn't fit drops items from the right end** instead of squeezing them (an item gets its whole width or none); a plugin should leave out what matters least itself when it is told it is narrow.
- **Only GoobBar's own plugins draw under the strip**, and only a `behind` surface; each item clips itself to its own frame (the region beside the strip doesn't clip, so its picture can reach under it).
- **One takeover at a time**; an equal priority waits (`busy`), and nothing is queued for the plugin. At most 30 s (`normal`) or 120 s (`high`, first-party only) at a stretch, then 15 s before the same plugin may again (two minutes after the user's ✕).
- **The bar goes down while the screen is locked** and comes back on unlock; nothing of the plugins' shows on a locked Mac. There is no setting for it.
- **The reply line takes no touches**: the caret is moved with the arrow keys, not by touching the text on the bar. While a reply is typed GoobBar is the active app (the app behind looks inactive until it is sent or cancelled).
- **The settings page is one 128 KB file** (scripts and styles inlined), because a page loaded from disk in WKWebView can't load module scripts from other files.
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

## LyricsBar and GoobBar side by side

The Touch Bar parts of LyricsBar (its library window, own player, scrobbling and Discord belong to GoobMusic or nowhere, not to the bar).

| LyricsBar on the bar | GoobBar | Notes |
| --- | --- | --- |
| Lyric line, centred on the glass, word lighting, ♪ in breaks | **Have** | Lines shown 0.35 s early by default (a setting). ♪ before the first line and on empty or ♪ lines, as LyricsBar; after a line's end only when the source sends `end` times. |
| Lyrics for any song (its own lyrics service: LRCLIB, YouTube captions) | **Partly** | Only what the source sends; GoobMusic sends the server's lyrics. Lyrics for other apps' music is the job of a future source. |
| Title card, title when no lyrics, NEXT at the end | **Have** | Pushed up as LyricsBar does; the end-of-song card and the next title come in from the right. |
| Swipe between songs with a preview | **Have** | LyricsBar's preview, ↶ and thresholds, drawn by the host (`swipe` on a text item). |
| Album art as the bar's background | **Have** | General → Background → Album Art. |
| Cover; hold opens the library | **Partly** | Cover yes; a tap or hold opens the controls. The Library button in the strip opens the source's window and, pressed again while it is in front, hides it (`show` with `toggle`). |
| Controls, times, seek bar | **Have** | |
| Up Next strip | **Have** | LyricsBar's strip in the host: fling, hold to lift, drag to move with edge scrolling, bin to remove, pull for Clear. Needs `queueEdit` from the source (GoobMusic: not yet). No covers on the cells. |
| Visualiser (background and compact) | **Partly** | Both styles, through the fast path. Needs `levels` from the source; GoobMusic has none yet, LyricsBar taps the audio itself. |
| Speed | **Have** | Where the source has `rate`, when switched on (off by default). |
| Source picking (music before browsers) | **Have** | Music players (`library`, `streaming`) before `system` sources, a setting; the pick remembered; Automatic. No "whatever plays" source exists yet. |
| Cover-coloured tint | **Have** | As a setting; the suite theme by default. |
| Like button | **Have** | In the controls, optionally beside the line. Needs `like` from the source (GoobMusic: not yet). |
| Cast / AirPlay picker | **Missing** | Not in the contract; LyricsBar used Control Center through Accessibility. |
| Volume | **Have** | The system's volume in the strip at the right (below); the source's own as a slider in the controls when switched on (off by default). |
| The strip at the right: ‹, brightness, volume, library (keyboard brightness, Siri, Screenshot, the regular Touch Bar behind ‹) | **Have** | The host's strip, LyricsBar's sizes and order, bare symbols with no plates, drawn over the media plugin's visualiser; ‹ opens and closes with a glide; a tap opens a slider with mute, a slide across the button changes the level. Library is the media plugin's button and needs `show` from the source (GoobMusic has it). The buttons keep LyricsBar's order (it could be rearranged there). No Esc key, no Cast, and Playback Speed stays in the controls. |
| Phone notifications, transfer progress, hand-over (GoobLink's private channel) | **Partly** | The host has what such a plugin needs (toasts, takeover with priorities for banners and calls, `ask` for a quick reply, `dev.goob.link` on the first-party list); the GoobLink plugin is being written elsewhere. |
| Spotify and other apps | **Missing** | Sources planned last. |
| Settings | **Have** | A settings window in the suite's look; Open at Login. |
| Sleep and wake | **Partly** | Display sleep, wake and unlock handled (bar presented again, states refreshed, levels paused); seen only through a hook. |
| Tested with a finger, daily use | **Missing** | |

### Differences from LyricsBar

The bar part of LyricsBar was compared behaviour by behaviour (its `BarView` and the line logic in `lyricsd.py`) and ported into the media plugin, with small host additions (the swipe preview, the album-art background, fades). What still differs, and why:

- **The NEXT card glides.** In LyricsBar, after the end-of-song card the next song's title glides from where it sat after "NEXT" to the centre; here it slides in from the right. The host draws one line per text item and has no way to move a piece of it to another place.
- **♪ after a sung line needs `end` times.** LyricsBar's own lyrics service finds and times lyrics itself; GoobBar shows what the source sends. With line-synced lyrics that have no `end` times (GoobMusic's), ♪ shows before the first line and on empty or ♪ lines, and a sung line otherwise stays up until the next, as it does in LyricsBar with plain LRC lyrics.
- **Paused quotes and phrases.** LyricsBar can show a quote or a phrase while paused; GoobBar offers the line, the title and artist, or the controls. Quotes need a text source the plugin doesn't have.
- **Hold on the cover opens the library.** Here a hold opens the controls; the Library button in the strip brings the source's window forward.
- **Cast / AirPlay** isn't in the contract; LyricsBar reached Control Center through Accessibility. **The Esc key** needs the Accessibility permission to send a key, which GoobBar doesn't ask for. **The strip's order** is fixed (LyricsBar's default); LyricsBar let the user rearrange it. With ‹ open the lyric moves to the left edge of the narrower region, as LyricsBar's does.
- **Spotify hand-over and phone notifications** belong to future sources and GoobLink's plugin, not to the media plugin.
- **The visualiser** follows only the levels a source sends; LyricsBar taps the system's audio itself.

**What stands between GoobBar and daily use:** a finger on the glass for a day (touch feel, swipes, holding and dragging in the strip), a real display sleep and wake on the bar, GoobMusic offering `like`, `queueEdit` and `levels` (being added), GoobLink's plugin (notifications, transfers, calls, hand-over) on the host's takeover and ask, a source for music outside GoobMusic (Spotify, browsers) with lyrics, and installing it (copying the app somewhere and turning on Open at Login).

## Ideas

Built (small): the "NEXT" card in the last 8 s, the cover dimming after 10 s paused, the dim note to start playback when nothing is loaded, the source's state under each source, Automatic in the chooser, a like button beside the line (off by default).

Not built, for the user to pick from:

- Covers on the Up Next cells (the contract has `artwork` on queue items; the host would need images per cell).
- A tap on the speaker icon to mute and unmute (the source's volume).
- Takeover requests that wait their turn instead of `busy` (a short queue in the host), and a ✕ on a banner the user can press to give the bar back.
- A per-song lyric offset (nudge ±0.1 s from the controls) when a source's timing is off.
- Show the next lyric line dimmed after the current one when there's room (the bar is 1004 pt wide and most lines use under half).
- A "now playing on" hint (the source's name) on the title card when more than one source is connected.

## Decided in this milestone (to confirm)

- **The host is the media consumer** and carries the contract's messages on the `media` topic; the media plugin is written against the contract's messages but never connects to a source itself.
- **Clocks run in the host.** Progress, times and word lighting move without messages; a plugin sends a new description only when the line changes.
- **Plugin socket in Application Support, not the App Group folder**, so third-party plugins (which can't hold the Goob team's App Group entitlement) can reach it.
- **Width sharing:** the user's order, `min` for everyone, lowest priority hidden first, then towards `ideal` by priority, then `max` equally. Toasts take the widest region's place for a few seconds.
- **Plugin settings are declared by the plugin and shown by the host** in the settings window, a pane per plugin; values in GoobBar's `config.json`.
- **The settings window is GoobKit's web UI inside the host process** (a `WKWebView`, not a separate Wails app), so there is one GoobBar process and no second channel to secure.
- **Open at Login is off by default** and uses `SMAppService.mainApp`.
- **`takeover` has two priorities** (`normal` up to 30 s, `high` up to 120 s for calls); equal priority gets `busy`. **`ask` is a separate grant**, off for third-party plugins.
- **The visualiser shows only honest levels from the source** (proposed `levels`), and nothing otherwise; GoobBar doesn't ask for audio recording rights.
- **The theme accent for the dark bar is the dark `accentText` from `derived`**, or GoobBar's own accent; no approximation. GoobBar reads the theme file and never writes it.
- **Grants** for what a plugin may do (`region`, `toast`, `takeover`, `ask`, `topic:<name>`, `topic:<name>:command`, `surface`), all on for first-party plugins and only `region` and `surface` for approved third-party ones until the user turns more on, each a switch in the plugin's submenu; a change reaches a connected plugin at once as a `grants` event.
- **Plugins check the host against a Team ID pinned in the SDK**, not against their own team, so plugins of other developers and ad hoc builds can connect; a fork sets its own.
- **Duplicate plugin ids: the one already connected stays**, the newer is refused.
- **Identifiers:** host `dev.goob.bar`, media plugin `dev.goob.bar.media`, test source `dev.goob.testsource`. First-party plugin ids also include `dev.goob.link`, `dev.goob.link.bar` (a GoobLink plugin for the bar) and the earlier `dev.gooblink.mac`.
- **First-party sources start switched on**, as the contract now says ("First run, and sources added later"); only the user's choices are stored.
- **GoobBar yields the Touch Bar to LyricsBar while LyricsBar runs.**

## Plugin model (decided)

Plugins are **separate programs** that connect to the host over a local socket, the way GoobLink talks to LyricsBar (`PrivateChannel.swift`: a Unix socket where each side checks the other's code signature). A plugin can be written in any language and shipped by anyone; one that crashes or hangs can't take the bar down; most describe what to show and the host draws it, and a plugin that needs its own graphics at speed (the visualiser) sends frames over shared memory. Trust is designed (`docs/plugin-protocol.md`, "Trust"): first-party plugins by the team's signature, third-party ones approved by the user in settings with their designated requirement recorded, and grants limiting what an approved plugin may do.

## The media plugin and its sources

One plugin shows now playing and rolls the lyrics, for whichever player the user has chosen; the players are **media sources** that feed it (GoobKit's contract). GoobMusic is a source, Spotify is a source, "whatever else plays on this Mac" is a source. The hard parts are written once in the media plugin (lyric rolling, word timing, the controls, which source is shown), a new player needs only a small source, and a source may bring its own lyrics.

Decided: the media plugin **ships with GoobBar**; the contract is defined in **GoobKit**; the Spotify and "whatever else plays" sources come **last** in the whole plan. Until GoobMusic exists, GoobBar is developed against the test source.

Still to get right: which source wins when two play at once (the user's pick in the chooser first, held until that source goes away; then the newest `lastActive` that is playing; "music before browsers" needs the `system` source); a source disappearing mid-song (handled: the region goes empty); lyric timing for sources whose position arrives late (the contract's position rules; exercised with the test source and GoobMusic, both with exact clocks).

## First milestone

1. ~~Read LyricsBar's bar code and write down the seam~~ (`docs/seam.md`).
2. ~~Define the plugin protocol~~ (`docs/plugin-protocol.md`).
3. ~~Build the host with the media plugin and a test source, each a separate program~~. Built and checked as above.
4. LyricsBar stays the user's daily Touch Bar until GoobBar can take its place (see the side-by-side above). GoobMusic now feeds GoobBar, and GoobBar has run on the real bar with it; **still to do: a finger, and the missing pieces above.**

## Open questions

- **Name and bundle id:** `dev.goob.bar` (and `dev.goob.bar.media`) are in use now; LyricsBar is `com.crispy.lyricsbar`. Fine to keep?
- **Third-party sources and plugins outside the team** can't hold the App Group entitlement, so they can't reach the media sources' folder (plugins can reach GoobBar's socket). Settled for plugins; for sources it's GoobKit's question.
