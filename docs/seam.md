# The seam: what in LyricsBar is host, and what is content

LyricsBar is the legacy app GoobBar grew out of: the author's earlier Touch Bar app, in a private repository. This note was read from its `Sources/`, mainly `main.swift`, `TouchQueue.swift`, `Visualizer.swift`, `Speed.swift` and `Chooser.swift`; line numbers are from the version read for this note and will drift.

LyricsBar has no internal boundary between "the thing that owns the Touch Bar" and "what is on it". One view, `BarView` (`main.swift`, about 1,750 lines), holds every control, and the `App` delegate feeds it from files on disk (`state.json`, `current.txt`, `words.json`, `artwork.jpg`) and from the built-in player. The host part is small; most of the code is content.

## Host: what GoobBar keeps

### 1. Keeping a custom bar up system-wide

An app's own `NSTouchBar` only shows while that app is frontmost. LyricsBar is an accessory app (`LSUIElement`), never frontmost, so it uses AppKit's private *system modal* bar instead: a bar that shows over every app's bar until it is minimised or dismissed. The sequence (`App.applicationDidFinishLaunching`, `main.swift` ~3500–3525):

1. Create an `NSTouchBar` with one item (`<app id>.main`) whose view is the 1000 × 30 pt `BarView`; the delegate's `makeItemForIdentifier` returns it.
2. Create a second item, the **tray item** (`<app id>.tray`): a 54 × 30 pt grey square with a ♪ (`ControlStripButton`), whose action brings the bar back.
3. `NSTouchBarItem.addSystemTrayItem(tray)` (private): registers that item with the Control Strip.
4. `DFRElementSetControlStripPresenceForIdentifier(trayId, true)` (private, DFRFoundation): makes the tray item actually appear in the Control Strip.
5. `DFRSystemModalShowsCloseBoxWhenFrontMost(false)` (private): no ✕ close box at the bar's left edge.
6. `NSTouchBar.presentSystemModalTouchBar(bar, placement: 1, systemTrayItemIdentifier: trayId)` (private): shows the bar system-wide. Placement 1 covers the whole Touch Bar, Control Strip included; the tray id ties the bar to the ♪ that brings it back.

**Re-presenting.** The system can push the modal bar aside (another app's system modal, some system UI). LyricsBar calls `present()` again on `NSWorkspace.didActivateApplicationNotification` and `didWakeNotification`, and after presenting lays the bar out again at +0.05 s and +0.4 s, because while off the Touch Bar the view had no room and labels collapsed to zero width (`App.present`, ~3813).

**Handing the bar back** ("regular Touch Bar", `App.setBarHidden`, ~3824): `NSTouchBar.minimizeSystemModalTouchBar(bar)` (private; falls back to `dismissSystemModalTouchBar:`), then `DFRElementSetControlStripPresenceForIdentifier(trayId, true)` again so the ♪ stays in the Control Strip to come back with. Minimise, not dismiss: a minimised bar folds into its tray item.

**Selector names.** Each private method is tried under its `…TouchBar:` name and then under the older `…FunctionBar:` name, and the first that exists is called through its IMP (`class_getClassMethod` + `method_getImplementation`, with a `@convention(c)` cast). Nothing fails loudly when none exists: the bar simply doesn't appear.

### 2. Layout

- **Size.** The bar view is 1000 × 30 pt, but the system-modal window is **1004 pt** wide. `BarView.layout()` (~1944) measures the view's position in its window and shifts the centring constraint so centred text is centred on the glass. A long line made that correction oscillate (2 pt back and forth on every pass); it now freezes for 15 s when asked to return to the value it just left.
- **Zones** are hand-built with Auto Layout in `BarView.init`: Esc (optional) and album art on the left; the lyric (or the media controls, or a picker row) in the middle; the button strip (`Capsule` of `PillButton`s) or a slider panel on the right. The middle yields to the right side. There is no general notion of "regions" or "plugins"; every mode (media, picker, panel, expanded strip) toggles subviews and constraints directly.
- **Animation must not cause layout.** Anything that moves every frame is a `CALayer` moved inside `CATransaction.setDisableActions(true)`, never a view frame or constraint: the progress line (`progressFill`), the visualiser bars (`VisualizerView.place`), the Up Next pills (`QueueStrip`), and the lyric following a swipe (`lyric.layer?.setAffineTransform`, `updateSwipe`, ~2246 and ~2285). Marking a view for layout 30 times a second made the Touch Bar measure the whole bar again each time, about a tenth of a CPU core (`Visualizer.swift:448`). GoobBar follows the same rule: its progress items move layers with actions off, and a dragged text item moves by its layer's transform (actions off while it follows the finger, an explicit transform animation back to rest), so its frame never changes during a drag (checked: the label's frame stayed put while the transform carried it −112 pt). Frames change only when a description or a region's size changes.
- **Long content draws lazily.** `QueueStrip` gives a layer a picture only near the visible part; drawing ~900 at once froze the bar.
- **Colour.** `NSButton.contentTintColor` is ignored on the Touch Bar: symbols are drawn with their colour baked in (`coloredSymbol`, `isTemplate = false`).

### 3. Touch routing

AppKit delivers Touch Bar touches as `NSTouch` (`.direct`) to the view under the finger, by ordinary hit testing. LyricsBar adds:

- Views that take touches set `allowedTouchTypes = [.direct]` and implement `touchesBegan/Moved/Ended/Cancelled` (`ArtView`, `LyricTouchArea`, `SlideOverlay`, `QueueStrip`, `ScrubBar`).
- **Only x moves.** A touch's y is meaningless; gestures are tap, hold, horizontal drag and fling.
- **Hold timers** run in `RunLoop.Mode.common`: while a touch is tracked the default mode is paused, so a plain `Timer` wouldn't fire (`ArtView`, `LyricTouchArea`: hold at 0.5–0.6 s).
- **Thresholds:** a drag starts after 8–10 pt of movement; a tap is < 10 pt and < 0.5 s.
- **Pass-through:** the lyric label returns `nil` from `hitTest` so touches reach the `LyricTouchArea` under it; the area itself ignores touches while the label is hidden (a menu is open).
- **Fling** uses a display link (`CADisplayLink` on the view) with frame-rate-independent friction (`QueueStrip.frame`).
- `NSButton` targets for plain buttons; `NSScrubber` for the picker (`TBPicker`).

### 4. Other host duties

- **Single process, accessory app, launch agent** with `KeepAlive`. Never quits on its own.
- **The bar can't be kept awake.** TouchBarServer (root) turns it off about 75 s after the last *hardware* input; nothing an app can do changes that (tried and listed in the legacy app's notes). The host has to expect its view to be off-glass and come back.
- **Signals and debug hooks** (`SIGHUP` + `debug.cmd`, `SIGUSR1/2`): test machinery, not something GoobBar copies into the shipped app. GoobBar has the same `SIGHUP` + `debug.cmd` hooks only in development builds (`Host/Debug.swift` is compiled with `GOOB_DEBUG_HOOKS`, which `build.sh` leaves out when `RELEASE=1`; checked: none of its strings are in a release binary).
- **A `SIGHUP` that arrives before the handler is installed kills the process** (the default action; exit 129), and under a launch agent with `KeepAlive` launchd then restarts it, so a loop of `pkill -HUP` during start-up crash-loops LyricsBar (its `AGENTS.md`, "Gotchas"). GoobBar will have a launch agent one day, so its host ignores `SIGHUP` as the very first statement of `main.swift`, before anything else runs, in every build; development builds hand it to the debug hooks later. Checked: a release build survived two `SIGHUP`s and wrote nothing. The window before that first statement (process start-up, before `main`) can't be closed from Swift; a launch agent's plist should not send signals, and test scripts shouldn't send `SIGHUP` until the host has been up for a moment.
- **Toasts** (`BarView.toast`, `phoneToast`): a short message that takes over the lyric line for N seconds. Today this is how GoobLink's notifications and transfer progress appear. In GoobBar a toast is a host feature any plugin can ask for.

## Content: what becomes plugins (or stays in GoobMusic)

| LyricsBar today | Where it goes |
| --- | --- |
| Lyric line: line changes with push/fade, word lighting (`lightWords`, 0.05 s timer), title card on song change, "NEXT" outro card, paused screen (quotes / controls / title) | **Media plugin** |
| Album art button (tap = media controls, hold = settings) | Media plugin (hold = the host's settings) |
| Media controls: prev / play / next, scrub bar with times, like, menu, Up Next | Media plugin; like and Up Next need source capabilities |
| Swipe on the lyric = next / previous with a preview of the other song | Media plugin |
| Progress line along the bottom edge | Media plugin |
| Up Next strip (`QueueStrip`: fling, hold-drag reorder, drop on 🗑) | Media plugin, later (needs queue editing in the contract) |
| Picker (`TBPicker`: providers → playlists) | GoobMusic-specific; later, if at all |
| Visualiser (`AudioTap` + `VisualizerView`) | **Visualiser plugin**, the test of the fast drawing path |
| Which source is shown (`NowPlayingFilter`, `RecentPlayers`, `Chooser.swift` "which one?", music before browsers) | Media plugin's source choice; Chooser's question becomes a picker the plugin shows |
| Playback speed button (`Speed.swift`) | Media plugin, from the contract's `rate` capability; the Spotify/Accessibility tricks belong to the Spotify source |
| Cast button (`AirPlay.swift`) | Later; Spotify Connect part belongs to the Spotify source |
| Brightness, volume, keyboard light panels with slide-to-adjust (`Sys`, `KeyboardLight`, `SlideOverlay`) | **Host** (`SystemStrip.swift`, `System.swift`): a strip at the right end that the host draws and handles. Not a plugin: the levels are the Mac's, not a source's, the strip is always there whatever plugins run, the slider and the slide across a button aren't things a plugin's description can express, and the private calls stay in the one program that already lists its own. Plugins of GoobBar's add buttons to it (`stripButtons`: the media plugin's Library). |
| Esc, Siri, Screenshot buttons | **Host**, in the same strip (Siri and Screenshot; no Esc: it needs Accessibility) |
| "Regular Touch Bar" button and the ♪ in the Control Strip | **Host** (it is the host's bar being handed back) |
| Background: blurred wallpaper / album art / solid colour (`blurredStrip`, `refreshWallpaper`) | **Host** draws the background; a plugin may ask for a tint |
| Phone notifications, transfer progress (`PhoneHandoff`) | GoobLink's plugin, through host toasts |
| Built-in player, Subsonic, scrobbling, Discord, Spotify queue, offline files, Library window | **GoobMusic** (and sources), not GoobBar |

## Every undocumented call the host depends on

LyricsBar uses all but `removeSystemTrayItem:`; GoobBar uses all seven. All are looked up at run time, so a missing one fails silently (the bar doesn't show) rather than crashing.

| Call | Where | What it does | Without it |
| --- | --- | --- | --- |
| `+[NSTouchBar presentSystemModalTouchBar:placement:systemTrayItemIdentifier:]` (older: `presentSystemModalFunctionBar:…`) | AppKit, private class method | Shows a bar system-wide, over every app's bar. Placement 1 = covers the Control Strip too. | Nothing to show: the host can't exist. |
| `+[NSTouchBar minimizeSystemModalTouchBar:]` (older: `minimizeSystemModalFunctionBar:`) | AppKit | Folds the bar into its tray item, so macOS shows the app's own bar and the Control Strip again. | Can't hand the bar back except by quitting. |
| `+[NSTouchBar dismissSystemModalTouchBar:]` (older: `…FunctionBar:`) | AppKit | Removes the bar altogether (fallback for minimise; also for quitting cleanly). | Same. |
| `+[NSTouchBarItem addSystemTrayItem:]` | AppKit | Registers an item for the Control Strip (the ♪ that brings the bar back). | No way back from the regular bar except the menu bar. |
| `+[NSTouchBarItem removeSystemTrayItem:]` | AppKit | Unregisters the tray item. LyricsBar never calls it; GoobBar does when it quits, so its item doesn't linger in the Control Strip. | A dead item may stay in the Control Strip until logout (not observed; GoobBar just calls it). |
| `DFRElementSetControlStripPresenceForIdentifier(NSString *, BOOL)` | `DFRFoundation.framework` (C function, `dlsym`) | Shows or hides a registered tray item in the Control Strip. | The ♪ isn't visible. |
| `DFRSystemModalShowsCloseBoxWhenFrontMost(BOOL)` | `DFRFoundation.framework` | Whether a system modal bar has a ✕ at its left edge. | A ✕ eats ~20 pt and dismisses the bar when touched. |

The strip's private calls (`Host/System.swift`, looked up by name at run time): `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness(CGDirectDisplayID, float)` (`DisplayServices.framework`; missing: the Brightness button does nothing) and `KeyboardBrightnessClient` (`CoreBrightness.framework`: `copyKeyboardBacklightIDs`, `brightnessForKeyboard:`, `setBrightness:forKeyboard:`; missing, or no backlight: the Keyboard Brightness button isn't offered). The volume and mute use Core Audio's public properties of the default output device. Content-side: `AVPlayer.outputContext` (GoobMusic's AirPlay routing).

**What breaks on a macOS update.** These are the calls MTMR, Pock and BetterTouchTool use, and they have been stable since 10.12.2 apart from the `FunctionBar` → `TouchBar` renaming (hence both names). Apple stopped shipping Touch Bar Macs in 2023; the risk is less a change than removal. Checked on this Mac (macOS 27.2.1) with a small probe: all of the `…TouchBar:` names, `addSystemTrayItem:` (and `removeSystemTrayItem:`) and both DFRFoundation functions exist; the older `…FunctionBar:` names no longer do. Signs of breakage: the bar doesn't appear, or the ♪ doesn't appear, with no error.

## What this means for GoobBar's host

- The host owns: the system modal bar and the tray ♪, re-presenting it, the 1004/1000 pt correction, the background, region layout among plugins, hit testing and touch routing, toasts, and handing the bar back.
- Plugins never get an `NSView`. They describe content (or send frames), and the host draws it with the rules above: layers moved without layout, colours baked into symbols, `.common` timers for holds.
- A touch reaches a plugin as an event with x only (in the plugin's own coordinates), plus the host's reading of it (tap, hold, drag, end), so every plugin gets the same thresholds.
