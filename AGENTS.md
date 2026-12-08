# AGENTS.md: GoobBar

Briefing for coding agents (and humans who like a short version). `README.md` is the full account: what works, what was checked and what wasn't. Then read `docs/plugin-protocol.md` (the protocol, trust, grants, limits) and `docs/seam.md` (every private macOS call the host depends on).

## What this repository is

GoobBar is a macOS app that takes over the MacBook Pro's Touch Bar and shows **plugins** on it: separate programs, in any language, that talk to the host over a local Unix socket, so a plugin that crashes can't take the bar down. It ships with a first-party media plugin (now playing, synced lyrics with word lighting, controls, Up Next) fed by music players that speak GoobKit's media source contract. It is part of the Goob apps and uses [GoobKit](https://github.com/crispy-09/goobkit) for its settings window and its contracts.

- **Touch Bar only.** There is no on-screen version for Macs without one; don't add one.
- **The host is native Swift** (there is no other way to the Touch Bar). Only the settings window is GoobKit's web UI, in a `WKWebView` inside the host process.
- **It relies on private, undocumented Touch Bar calls** (listed in `docs/seam.md`), so it can't go on the App Store and a macOS update may break it.

## Layout

| Path | What it is |
| --- | --- |
| `Host/` | The app. `main.swift` (bar, menu, toasts, takeover layout, display sleep), `Plugins.swift` (sessions, trust, grants, launcher), `Limits.swift` (every check on what plugins and sources send), `Media.swift` (media source consumer), `Render.swift` (drawing, touches), `Strip.swift` (Up Next), `SystemStrip.swift` + `System.swift` (the buttons at the right end), `Ask.swift` (a reply typed on the bar), `Install.swift` (adding and removing plugin bundles), `SettingsWindow.swift`, `Theme.swift`, `Motion.swift`, `Debug.swift` (development hooks), `TouchBarSystem.swift` (the private calls). |
| `Plugins/Media/` | The media plugin, bundled as `Contents/PlugIns/Media.goobplugin`. |
| `SDK/Swift/` | The Swift plugin SDK. Other languages speak the JSON lines directly. |
| `Shared/` | JSON lines, rate limits, signature checks, compiled into every program. |
| `Settings/` | The settings page (Svelte + GoobKit). `node Settings/build.mjs` writes `Settings/settings.html`, which is committed. |
| `Tools/TestSource/`, `Tools/Probe/`, `Tools/check.sh` | Development tools: a media source with fixed data, a well-behaved and a hostile plugin, and the live security checks. Never shipped. |
| `build.sh` | Builds and signs everything with plain `swiftc` (no Xcode project, no SwiftPM). |
| `scripts/install.sh`, `scripts/update.sh` | Install a release build into `~/Applications`, and update it from git. |

## Build and test

```sh
GOOBBAR_SIGN_ID="<identity>" ./build.sh build/dev                     # development build: app, ad hoc probe
GOOBBAR_SIGN_ID="<identity>" GOOBBAR_TEST_TOOLS=1 ./build.sh build/dev  # also the identity-signed test tools
RELEASE=1 GOOBBAR_SIGN_ID="<identity>" ./build.sh build/out                # app only, no hooks, no tools
Tools/check.sh build/dev                                                # the live security checks: must stay all-PASS
```

- **Signing decides what works.** Every connection is checked against code signatures: the host admits first-party plugins and media sources only when signed by its own team (team mode) or, for a host signed with a certificate without a Team ID (the builder's own, README "No Apple developer account?"), with exactly its own certificate (own-certificate mode); plugins check the host against a Team ID or certificate SHA-1 pinned in the SDK. `build.sh` prints the mode. **An ad hoc build runs but admits nothing**, not even its own media plugin. Don't "fix" that by loosening a check. `build/dev/GoobProbe signer` runs the trust mode tests (requirement strings, mode selection).
- **Build into another folder** (`./build.sh build/dev`), never over a copy that may be running. A program whose code changes on disk while it runs fails the other side's signature check until it is restarted.
- **Identity-signed test tools** (`GOOBBAR_TEST_TOOLS=1`) pass the checks a first-party plugin or the host would. Build them only into a scratch folder, delete them after testing, never hand them out.
- `Settings/settings.html` is rebuilt by `build.sh` when node and `../GoobKit/node_modules` exist; commit the rebuilt file with the change that needed it. `GOOBBAR_SETTINGS_PAGE=committed` uses the committed copy.

## Testing without disturbing the user's Touch Bar

- **Test a preview copy, not the real bar.** Run a development build with its own folder and in a window: `GOOBBAR_HOME=/tmp/some-dir GOOBBAR_PREVIEW=1 build/dev/GoobBar.app/Contents/MacOS/GoobBar` (plugins reach it with `GOOBBAR_SOCKET`). `GOOBBAR_PREVIEW=1` shows the bar in a borderless window and never touches the Touch Bar; `GOOBBAR_HOME` gives it its own config, socket, lock and hook files. `Tools/check.sh` works exactly this way.
- **Never stop a running GoobBar by name** (`pkill -x GoobBar`, `killall GoobBar`): that hits the copy someone is using on their bar. Signal your own copy by its pid (`kill -HUP <pid>`). Never kill or restart the user's copy to make room for yours.
- **Debug hooks** (development builds only): write a command to `<GOOBBAR_HOME>/debug.cmd`, `kill -HUP <pid>`, read `debug.out` (delete it first and wait for it to reappear). The list is in `Host/Debug.swift` and the README. Don't send `SIGHUP` right after a start. Some hooks (`strip slide`, `strip set`) change the Mac's real volume or brightness: note the values first and put them back.
- `Tools/check.sh` takes the keyboard for a moment in a few sections and opens the settings window; nobody should type meanwhile.
- **Clean up**: stop your host, the test source and probes by pid, delete scratch folders, `debug.cmd`/`debug.out`, and the `dev.goob.bar.media` `pinnedSource` default if a test set it. If a test turns on Open at Login, turn it off again (it registers whatever copy is running).
- Measure CPU from cumulative CPU time over 30 s (`ps -o time=`), not one `ps %cpu` sample.

## Settled design rules

These are decided; raise them in an issue rather than changing them in a pull request.

- **Plugins are separate programs**; the host draws what they describe and runs the clocks (progress, word lighting) itself. Only first-party plugins draw under the strip.
- **Trust as in `docs/plugin-protocol.md`**: same user, signature on every connection, third-party plugins approved by the user with their designated requirement recorded, then limited by **grants**, each its own switch. A third-party plugin is always named by who signed it and its signing identifier, never only by the name it gives itself. Anything a plugin or source sends is data: plain text, SF Symbol names, decoded images, never markup or code. Limits in `Host/Limits.swift` cut, they don't trust.
- **Every feature gets its own switch**, in the pane it belongs to; plugins declare their settings and the host shows them.
- **Tokens only** in the settings page: GoobKit's tokens and components, no local colours. One look everywhere, no Liquid Glass. Icons are one colour; on the bar icons and text are white at fixed opacities, the accent comes from the suite theme.
- **The visualiser shows only levels a source sends**; GoobBar doesn't record audio.
- **GoobBar reads the suite theme and never writes it.**
- **Nothing that wouldn't ship**: no debug wording in the UI; hooks, `GOOBBAR_HOME` and the test source are compiled out of `RELEASE=1` builds.

## Working rules

- **Edit documents in place.** The README says how things are now; quirks and limits get a line in "Quirks and limits". A protocol change updates `docs/plugin-protocol.md` in the same commit, and the SDK with it.
- **Report honestly.** Say what ran where: preview window or real Touch Bar, driven by hooks or by a finger, which macOS. "Builds" is not "works", and the hooks are not a finger.
- **No personal data in the repository**: no names, addresses, tokens, device or network names, notification or message content, song lists, also not in screenshots (use the black background setting and the test source's made-up songs).
- Third-party code or assets need a licence that allows redistribution, and an entry in `THIRD_PARTY.md`.
