# GoobBar plugin protocol

**Protocol 1.** How a plugin puts something on the Touch Bar through GoobBar. A plugin is a separate program. It says what to show and the host draws it, or it draws its own frames into shared memory that the host puts on the bar. It gets touches back and can read named topics, such as what is playing, that the host carries for it.

This follows GoobKit's [media source contract](../../GoobKit/contracts/media-source.md) wherever the two meet: the same framing, error codes, version rules and trust model, and the `media` topic carries that contract's messages unchanged.

## In one paragraph

GoobBar listens on a Unix socket only this user can reach. A plugin connects (or the host starts it and tells it where to connect), both sides check each other's code signature, the plugin says hello and declares the space it would like, and the host tells it how wide its region is. The plugin then sends a description of its region (text, symbols, images, buttons, progress, time labels) whenever it changes, and the host draws it, runs the clock-driven parts (progress, times, word lighting) itself, and sends back taps, holds and drags. A plugin that subscribes to a topic gets every message the host receives on it, and can send requests back along it.

## Where plugins come from

| Kind | Started by | Example |
| --- | --- | --- |
| **Bundled** | The host, at launch | The media plugin, inside `GoobBar.app/Contents/PlugIns/` |
| **Installed** | The host, at launch | A third-party plugin in `~/Library/Application Support/GoobBar/Plugins/` |
| **Attached** | Itself | An app that is running anyway (GoobLink) connects when it likes |

**Adding a plugin** (settings window, **Add Plugin…** or a drop on the window) copies a bundle into `Plugins/` after checking it: a real folder (not a link) ending in `.goobplugin`, `Contents/Info.plist` (under 256 KB) naming a reverse-DNS `CFBundleIdentifier` and a plain `CFBundleExecutable` that is a regular file in `Contents/MacOS/`; signed as that identifier (`SecStaticCodeCheckValidity` with strict validation, nested code and every architecture); not Apple's own code; not the id of a plugin built into the app; a first-party id only when signed as that plugin by the host's team; at most 256 MB and 4,000 files; no symbolic link that is absolute or leads out of the bundle. The copy goes to a hidden name in `Plugins/` (which the launcher skips), is checked again where it lies with every check above but the size (which the copy is walked for again: no link out of it), and is moved into place as `<id>.goobplugin`, named from the checked identifier, never from the chosen folder's name. A copy of the same id already there is stopped and replaced. Nothing is approved: a third-party plugin then waits for the user like any installed one. **Removing** (an installed plugin's page, after one confirmation) stops it and deletes its copies in `Plugins/` (a link is removed, not followed) and its approval, denial, grants, settings and place in the order; plugins inside the app can't be removed. The launcher reads every bundle's `Info.plist` itself (not through `Bundle`, which caches by path), skips hidden names, and doesn't follow links for the bundle, `Contents`, the plist or the program.

A bundled or installed plugin is a folder named `<name>.goobplugin` laid out like an app bundle: `Contents/Info.plist` with `CFBundleIdentifier` (the plugin id), `CFBundleName` and `CFBundleExecutable`, and the program in `Contents/MacOS/`. The host starts it with the environment variable `GOOBBAR_SOCKET` set to the socket path. A plugin the user has switched off is not started. **Nothing outside the host's own bundle is started before its signature is checked on disk** (`SecStaticCodeCheckValidity`, nested code included): an installed plugin with a first-party id must be signed as that id by the host's team (else its status is "Not signed as GoobBar's own plugin" and it isn't run), and a third-party plugin must match the designated requirement the user approved (else it isn't run, its status is "Changed since you allowed it", and it is listed for approval again). An installed third-party plugin that hasn't been approved is listed for approval from its bundle's signature (see "Trust") and not started. **The start is tied to what was checked, as far as macOS allows.** Before the check the launcher opens the program file itself (`O_NOFOLLOW`) and requires a regular file owned by this user that neither group nor others can write, with one link; it then checks the signature; and immediately before starting it, it compares the open file's device, inode, size, change and modification times with both its state at the check and what is at the path now (`lstat`), and doesn't start it if anything differs. `Plugins/` is kept at mode `0700` (set again whenever plugins are started) and an added bundle has group and others' write taken off every file in it before its second check. **The residual limit:** macOS can't start a program from an open descriptor (there is no `fexecve`), so it is started by path, and a program of the same user that swaps the file in the microseconds between the last comparison and `exec` can still get its own code started. It gains nothing from that: the started program has no grant, no approval and no access the host gave it. **The real gate is the socket's own check** (below, "Trust"), which checks the running process's code signature on every connection, so a swapped program can't connect as the plugin. Attached plugins find the socket at the path below.

**Restarts.** A plugin the host started that exits on its own (crash, kill, or dropped for not answering or for flooding) is started again after 1 s, 3 s, 10 s, then 30 s. A plugin that had run for at least 60 s before it exited starts that count afresh, so occasional crashes are always recovered. After the fifth exit in a row without a healthy minute between, it is left stopped; the menu shows "Stopped after 5 crashes in a row" with **Start Again**, which resets the count (so does switching it off and on). The menu shows each plugin's status: Running, Starting…, Restarting in N s (exited N times in a row), Stopped after 5 crashes in a row, Off, Waiting for you to allow it, Not signed as GoobBar's own plugin, or Changed since you allowed it. **Not counted** as an exit: a plugin the host disconnected because it fell more than 256 messages behind what the host sent it (the host's or a source's doing, not the plugin's) is restarted after 1 s with its count unchanged; and the 5-second ping check judges no one in a round where the host's own main thread was held up (the check's timer more than 2 s late). The Swift SDK, in a plugin the host started, tries to connect again 5 times over about 10 s (0.5, 1, 2, 3, 4 s) before it exits, so a host that couldn't take the connection for a moment doesn't cost it a restart; it exits at once when the host refuses it. The host doesn't start a plugin whose id is already connected (an attached copy holds it).

The host stops a plugin it started by sending `bye` and closing the connection, then `SIGTERM` after 2 s, then `SIGKILL` after 2 more; when the host quits it sends `bye` and `SIGTERM` at once. A plugin the host started exits on `bye` (the Swift SDK does).

## Transport

- Socket: `~/Library/Application Support/GoobBar/plugins.sock`, a Unix stream socket, mode `0600`, in a folder of mode `0700`, with a listen backlog of 128. (Not the media sources' App Group folder: a plugin from another developer can't hold the Goob team's App Group entitlement, and every plugin can reach Application Support.)
- Messages are UTF-8 JSON, one object per line, at most 1 MiB per line, exactly as in the media source contract: every message has a `type`; a **request** has an `id` and gets a **reply** with `re`; anything else is an **event**. Broken input is handled as there (a line over 1 MiB or that isn't a JSON object with `type` closes the connection; a bad field gets `invalid` if the message has an `id`).
- Errors use the contract's shape and codes: `{"type": "error", "re": 4, "code": "denied", "message": "…"}` with `unsupported`, `invalid`, `notFound`, `stale`, `denied`, `busy`, `protocol`, `internal`.
- The host answers every request within 5 s, except `topicRequest`, which waits for the media source and is answered within the contract's time for that request plus 1 s (6 s; 11 s for `getArtwork`; 16 s for `playItems`). It pings a plugin it hasn't heard from for 15 s, and drops one that doesn't answer within 5 s (a bundled or installed one is then stopped, with `SIGKILL` if `SIGTERM` doesn't do it, and started again), or that falls more than 256 messages behind on what the host sends it. A plugin therefore answers `ping` with `ok` (the Swift SDK does). Measured: a frozen plugin is replaced about 30 s after it froze.
- **Rate.** A plugin may send 240 messages a second sustained, 480 at once, and 4 MiB a second (8 MiB at once). Lines over that are **dropped unread** on the host's reading thread (a request among them gets no reply), so a flood costs the host almost nothing and never reaches its main thread. A plugin that keeps going over (drops with no drop-free second between them) for **2 s is disconnected**; one the host started is then restarted as above. Measured: a plugin writing as fast as it could sent 2.66 million `update`s in 2 s; all but about 980 were dropped, it was disconnected at 2 s, the host's main thread kept answering within 13–15 ms, the media plugin kept drawing, and the host was back to 0.7 % CPU at once.
- **Connections are paced at accept**, on the accepting thread, before any signature work: each peer process may open 5 a second (10 at once), all together 50 a second (100 at once); over that a connection is closed unread. At most 16 refused connections are kept open at once (to answer their `hello` with the reason); more are closed at once. One thread accepts; each admitted connection has one reading thread. Measured with `GoobProbe connflood` (an unsigned program opening connections as fast as it could for 12 s) while the media plugin was killed and restarted in the middle: before, 3,977 connections were accepted, 23 refused for a full backlog, and the host reached 328 threads; now 168,978 were accepted and 168,909 of them closed at once, the host stayed at 13 threads, 7 % CPU and 13–16 ms main-thread latency, and the restarted media plugin connected and drew. A flood from many processes at once is held only by the shared 50 a second.
- **One host.** The running host holds a lock on `plugins.lock` next to the socket for as long as it runs (the system releases it when the process ends, crash included). A second copy that can't take the lock quits; one that can removes whatever socket file was left and listens. A host that crashed leaves `plugins.sock` behind; the next start replaces it (tried: a host killed by SIGTRAP, then started again).
- Files are passed with `SCM_RIGHTS` on the fast path only (below), and only from the host to a plugin. Every socket is read with `recvmsg`, on both sides: on Darwin a descriptor sent with `SCM_RIGHTS` lands in the receiver's table even if it reads with plain `read()`, so the host closes every descriptor a plugin or source sends it, and the SDK keeps at most 4 waiting (the fast path's) and closes the rest. A message whose control data was cut short (`MSG_CTRUNC`) ends the connection.
- **A second host for testing:** a development build takes `GOOBBAR_HOME` (an absolute path) as its folder instead (config, socket, lock, hook files), so it can run in the preview beside the GoobBar on the Touch Bar; plugins reach it through `GOOBBAR_SOCKET`. Release builds ignore it. `Tools/check.sh` uses it.

## Trust

Run on every connection by both sides, before a message is read.

1. **Same user.** `getpeereid` on the socket; anything else is closed.
2. **The host checks the plugin.** As in GoobLink's private channel (`PrivateChannel.swift`) and the media source contract: the host reads how it is signed from its own signature, gets the peer's audit token (`LOCAL_PEERTOKEN`), and checks the peer's running code (`SecCodeCheckValidity`, so a program changed on disk while it runs fails) for each first-party plugin (`dev.goob.bar.media`, the visualiser `dev.goob.bar.visualizer`, GoobLink's `dev.goob.link` and `dev.goob.link.bar`, and the earlier GoobLink's `dev.gooblink.mac`) against the requirement of the host's **trust mode**, then against the designated requirement of each third-party plugin the user approved:
   - **Team** (the host's certificate carries a Team ID): `anchor apple generic and identifier "<id>" and certificate leaf[subject.OU] = "<own Team ID>"`.
   - **Own certificate** (a certificate without a Team ID, such as one made in Keychain Access; README, "No Apple developer account?"): `identifier "<id>" and certificate leaf = H"<SHA-1 of the host's own leaf certificate>"`. Only code signed with that certificate's private key satisfies it; a certificate someone else made, even with the same name, has another hash. A host in team mode never admits a first-party plugin signed this way, and the other way round.
   - **Ad hoc** (no certificate): **admits no plugins at all.**
3. **The plugin checks the host** against a requirement **pinned in the SDK**, not against the plugin's own team: `anchor apple generic and identifier "dev.goob.bar" and certificate leaf[subject.OU] = "<GoobBar's Team ID>"`, or for a GoobBar signed with its builder's own certificate `identifier "dev.goob.bar" and certificate leaf = H"<that certificate's SHA-1>"`. So the check is the same for a first-party plugin, a plugin of another developer and an ad hoc build. In the Swift SDK the pin comes from `GoobBarPin.swift` (`let goobBarHostTeam: String? = "…"` and `let goobBarHostCertificate: String? = "…"`, one of them set), which `build.sh` writes from the identity it signs the host with and which is compiled into every SDK plugin; the published SDK carries the Goob team's Team ID there. A fork of GoobBar sets `GoobBarPlugin.hostTeam` or `hostCertificate`, or `hostRequirementOverride` for a host with another identifier, before `start()`. With no pin the SDK trusts no host and never connects. A plugin in another language does the same check with its platform's code-signing calls (`SecCodeCopyGuestWithAttributes` on the audit token, then `SecCodeCheckValidity` with the requirement).
4. **The user's switch.** Every plugin has an on/off switch. A plugin that is off isn't started, and one that connects gets `denied` ("Switched off in GoobBar's settings") and is closed.

### Third-party plugins

A plugin signed by another developer, or ad hoc, fails check 2's first-party list. Unless the user has approved it, the host:

1. Reads what its signature says (identifier, developer name and Team ID from the certificate when Apple issued it, "self-signed" with the start of the certificate's SHA-1 when it didn't, or "not signed by a developer") and its designated requirement (`SecCodeCopyDesignatedRequirement`), answers `hello` with `{"type": "error", "re": 1, "code": "denied", "message": "Waiting for you to allow this plugin in GoobBar's settings"}` and closes. That is all an unapproved plugin ever sees: no `welcome`, no size, no topics. The Swift SDK reports it through `onRefused(code, message)` and then knocks again every 10 s (every 3 s after any other disconnection); a plugin the host started exits and waits to be started.
2. Lists it in the settings window's **All Plugins** as "Waiting to be allowed", with **Allow** and **Deny** on its row and on its own page (the sidebar and the menu bar menu say how many are waiting), named by its **signing identifier** with **who signed it** beside it, from the certificate ("`<developer>` (`<Team ID>`)" for a certificate issued through Apple; for a self-signed one "Self-signed “`<name>`” (`<first 8 of its SHA-1>`), not this GoobBar's certificate", or "Signed with this GoobBar's own certificate" when it is the host's; or "Not signed by a developer"). A self-signed certificate's name is whatever its maker typed, so it is never shown as a developer's name on its own, never by the plugin's own name for itself. Once allowed it is still listed and titled by its signing identifier, with who signed it beside it; the name it gives itself is shown only next to those ("calls itself …"), never alone (the sidebar, its page's title and the Remove dialog use the identifier). Only signing identifiers that are reverse-DNS (labels of `A–Z a–z 0–9 -` joined by dots, at least two) of at most 128 bytes are listed, and never Apple's own code (`anchor apple`: an interpreter such as `python3`, which would let every script in). At most 10 are listed; one that connected by itself is forgotten 15 minutes after it last tried (it is listed again if it comes back), and over 10 the oldest of those goes first. An installed plugin (in `Plugins/`) that has never run is listed from its bundle's signature (`SecStaticCodeCreateWithPath`), since it isn't started before approval, and stays listed while it is installed.
3. **Allow** records the designated requirement in `config.json` (`approved`: for a developer-signed plugin, "this identifier, this certificate chain", so updates keep working; for an ad hoc build, its code hash, so every rebuild needs approving again) and starts it (installed) or accepts it the next time it connects (attached). **Approvals belong to the approved code, not to the id:** a different program under an id approved before is refused like any unknown plugin and listed again, and its submenu says "A different program was allowed under this name before" with **Allow Instead (replaces that approval and its permissions)**. Allowing it replaces the recorded requirement, disconnects the old one, and resets the grants the user had given to the old one.
4. **Deny** keeps it out of the waiting list (`denied` in `config.json`). It then gets `denied` with "You turned this plugin down in GoobBar's settings". The settings window lists it as "denied", with **Allow** (when its signature has been seen in this run) and **Forget**, which asks again next time.
5. **Revoke** (under the plugin in the Plugins pane) removes the recorded requirement and every grant the user gave it, disconnects it, stops it if the host started it, and lists it as waiting again.

A plugin that claims a first-party identifier but isn't signed the way the host is (its team, or its own certificate) is refused ("Not signed as GoobBar's own plugin") and never listed for approval.

**What an approved plugin may do** is a set of **grants**, each a switch under the plugin in the settings window's Plugins pane, and listed in `welcome`:

| Grant | Allows | Menu | First-party | Third-party, when approved |
| --- | --- | --- | --- | --- |
| `region` | Draw in its own region and get its touches | (always on while connected) | on | on (it is what approving means) |
| `toast` | Show a short message over the main region | Show messages | on | off |
| `takeover` | Take the whole bar for a while (a banner, a ringing call) | Take the whole bar for a moment | on for GoobLink's plugins only | off |
| `ask` | Ask the user to type a line of text (a quick reply) | Ask you to type a reply | on for GoobLink's plugins only | off |
| `topic:<name>` | Read a topic | Read what is playing | on | off, per topic |
| `topic:<name>:command` | Send requests along a topic (pause, seek) | Control playback | on | off, per topic |
| `surface` | The fast drawing path | Draw its own pictures | on | on |

Of the first-party plugins only GoobLink's (`dev.goob.link`, `dev.goob.link.bar`, `dev.gooblink.mac`) show banners and ask for replies, so only they have `takeover` and `ask` by default; the media plugin and the visualiser don't (the user can turn them on). A grant turned on beyond a plugin's defaults is kept in `config.json` under `grantsOn`, one turned off under `grantsOff`. When the user changes one while the plugin is connected, the host applies it at once and sends `{"type": "grants", "grants": [...]}` (the Swift SDK calls `onGrants`); a topic the plugin may no longer read is unsubscribed. A request without its grant gets `denied`. Nothing a plugin sends is ever run or treated as markup: text is plain text, symbol names are looked up in SF Symbols, images are decoded as images.

**Tested with the identities available** (one Apple Development certificate; no second team): an ad hoc probe plugin (`Tools/Probe`, identifier `dev.goob.probe`, no Team ID) verified the host through the pinned Team ID and was refused while waiting; denied; allowed (welcome with `region`, `surface`; a toast was `denied`); given `toast` and then `topic:media` (each arrived as a `grants` event; the toast was then `ok`, the subscription brought the test source's messages); had `toast` taken away; revoked (disconnected, waiting again). The same probe installed as `Plugins/Probe.goobplugin` was listed before it had ever run, started by **Allow**, and stopped by **Revoke Approval**. With a wrong pinned Team ID the probe refused the host. A copy signed with the team's certificate under the media plugin's id was refused as a duplicate. **Own certificate**, tested with throwaway self-signed certificates (end to end, preview host): see the README's "No Apple developer account?" for what ran. **Not tested:** a plugin signed by a different developer's Apple certificate (its designated requirement then names that certificate rather than a code hash), and a host signed with a Developer ID; the menu items themselves were driven through the debug hooks that call the same functions, not clicked.

## Opening

Plugin:

```json
{"type": "hello", "id": 1, "protocols": [1],
 "plugin": {"id": "dev.goob.bar.media", "name": "Now Playing", "version": "1.0"}}
```

`plugin.id` must equal the identifier the signature check matched (for a third-party plugin, its signature's identifier).

**One session per plugin id.** If a plugin with the same id is already connected, the newer connection gets `{"type": "error", "code": "busy", "message": "Another copy of this plugin is already connected"}` and is closed; the one already there keeps its region. (Replacing the older one instead would make a bundled copy and an attached copy throw each other out forever, each restarting.) A copy that froze is dropped by the ping rule within about 20 s, after which a new one is accepted.

Host:

```json
{"type": "welcome", "re": 1, "protocol": 1,
 "host": {"id": "dev.goob.bar", "version": "0.1"},
 "bar": {"height": 30, "scale": 2},
 "grants": ["region", "toast", "takeover", "ask", "topic:media", "topic:media:command", "surface"]}
```

Version rules are the contract's: the host picks the highest protocol both speak; fields may be added at any time and unknown ones are ignored; an unknown request type gets `unsupported`, an unknown event is ignored, and an unknown item kind is drawn as empty space of its width. Breaking changes need a new protocol number.

Nothing but `hello` may come first; anything else gets `protocol` and the connection is closed.

## Space on the bar

The bar is 1000 × 30 pt at 2 px per point. The host keeps 6 pt at each end (the glass has rounded corners) and 8 pt between regions.

### Declaring

```json
{"type": "declare", "id": 2, "region": {"min": 300, "ideal": 1000, "max": 1000, "priority": 80}}
```

- `min`, `ideal`, `max` in points (`min` at least 30, `max` at most 1000).
- `priority` 0–100: how much the plugin should keep its space when there isn't enough. A suggestion; the user's order in settings wins (below).
- A plugin may declare again when its needs change (at most twice a second; more gets `busy`). The reply is `ok`, then a `size` event.

### How the width is shared

The user puts the switched-on plugins in an order (left to right) in settings. Then:

1. Every plugin gets its `min`. If the total is more than there is, the plugin with the lowest `priority` (on a tie, the one the user put last) is hidden, until the rest fit.
2. What is left goes towards each plugin's `ideal`, highest priority first.
3. What is still left goes towards `max`, shared equally among those that can grow.
4. Any remainder is empty space after the last plugin.

The host tells each plugin its size, and whether it is shown:

```json
{"type": "size", "width": 752, "height": 30, "shown": true, "behindWidth": 1000}
```

`behindWidth` is how wide a `surface` with `place: "behind"` is drawn: the region's width, except for GoobBar's own plugins, whose picture behind the row reaches past the region (below, "Behind the strip").

A hidden plugin keeps its connection and its topics, and may still send `toast`.

### The strip

The right end of the bar belongs to the host's **strip**: buttons that are always there, in LyricsBar's order: ‹ (when something is behind it), then what it shows while open, Brightness, Volume, and after those the buttons plugins added. The user puts each of the host's buttons on the bar, behind ‹ or off (settings, General → Buttons; Brightness and Volume are on the bar by default; Keyboard Brightness, Screenshot, Siri and Regular Touch Bar off). The plugins share the width left of the strip (the rules above); when ‹ opens or a slider is up the strip is wider and the plugins get a new `size`: the region beside it gives up the width, and the strip's buttons keep their size and spacing. During a takeover the strip is hidden with everything else.

- **Behind the strip.** The strip is drawn over the plugins' regions, with nothing behind its buttons. For GoobBar's own plugins (first-party) a `surface` with `place: "behind"` reaches past the region: the first region on the bar out to its left edge, the last one out to its right edge, under the strip and the margins, so the media plugin's visualiser spans the whole bar with the buttons over it. The row itself, its text and its touches stay inside the region; a touch on the strip, or between its buttons, is the strip's. Anyone else's picture stays inside its region. `size` says how wide that picture is drawn (`behindWidth`), so the plugin can make it that many pixels wide (the media plugin: one pixel a point); it doesn't change while ‹ opens and closes.
- **While ‹ is open or a slider is up** the region beside the strip is narrower for a few seconds: a centred `text` item (`align: "center"`) is then laid out from its item's left edge rather than towards the glass's middle, so a lyric stays by the cover and is cut short at the right like any line that doesn't fit.
- **Motion.** ‹ opening: the buttons behind it fade in and slide out of ‹, the ones on the bar keep their place, ‹ moves left, and the region's items glide to their narrower places (the line is clipped at its item's edge as it moves); closing is the same backwards. A slider crossfades with the buttons. A plugin's strip button fades in. Everything takes 0.22 s, ease-out; with Reduce Motion nothing slides and things only fade. Only the drawing moves: what a touch hits is where things are going from the first moment, so no animation delays a touch.

- **Brightness, Volume, Keyboard Brightness:** a touch replaces the strip with ✕, an icon and a slider for 5 s after the last touch (the icon mutes and unmutes, dims the display to 5 %, or turns the keyboard light off); a finger slid across the button changes the level directly (160 points for the whole range) and a toast says where it is. Brightness is the built-in display's, also while an external display is the main one, and never goes below 5 % from the strip (at 0 the built-in display is black). Volume and mute are the default output device's, read through Core Audio on a queue of its own (never on the main thread) and kept, and read again when Core Audio says the device, its volume or its mute changed. **Siri** and **Screenshot** open the system's. **Regular Touch Bar** hands the bar back (GoobBar's item in the Control Strip brings it back).
- **A plugin's buttons:** `{"type": "stripButtons", "id": 4, "items": [{"id": "library", "symbol": "books.vertical.fill"}]}` puts up to two buttons after the host's (an SF Symbol each, drawn by the host in the strip's one colour with nothing behind it, dimmed while pressed; an empty list takes them away; they go when the plugin disconnects). A touch arrives as `{"type": "press", "item": "library", "strip": true}`. **GoobBar's own plugins only**: anyone else gets `denied`. The Swift SDK: `stripButtons(_:)`, and `onPress` gets the id. The media plugin's Library button is one: it sends the source `show` with `toggle: true` (media source contract), which brings the source's own window to the front, or hides it when it is already in front (a source from before `toggle` just shows it); it is there while a connected source has the `show` capability and the plugin's Library Button setting is on.

### Toasts and takeover

- `toast` (request, grant `toast`): `{"type": "toast", "id": 7, "text": "Copied to the phone", "symbol": "iphone", "seconds": 3}`. The host shows it over the **main region** (the widest shown one) for `seconds` (1–15, default 3). A toast from **one of GoobBar's own plugins without a region of its own** (a notification plugin: a banner that couldn't have the bar, GoobLink's "Sent" after a reply) takes the **whole bar** instead, edge to edge, as its banner would: the strip fades out for the while (taking no touches from the first moment) and comes back after; the regions beneath keep their places. A third-party plugin's toast never takes the whole bar (with no region it goes over the main region) and is shown as "<signer> · <identifier>: <text>", from its signature as in a takeover (below, "How the host names a plugin"). During a takeover a toast goes over the holder's region, beside the host's ✕ and signed name and drawn under them, never over them. Each plugin has its own budget: GoobBar's own plugins 6 at once and then one a second, others 2 at once and then one every 10 s; past it the reply is `busy`. A newer toast replaces an older one. A toast is only looked at: touches on it go to the region beneath, during it and afterwards. Reply `ok`.
- `takeover` (request, grant `takeover`): `{"type": "takeover", "id": 8, "seconds": 8, "priority": "normal"}`. For a moment the plugin has the whole bar: its region (what it last rendered) is laid across the full width as the bar is drawn (on the Touch Bar a few points wider than 1000), from beside the host's ✕ to the right edge, over the strip, which is hidden meanwhile (it fades out and takes no touches; a touch where it was goes to the holder) and comes back after, and every other plugin gets `size` with `shown: false`, then its own size back afterwards. A plugin doesn't need a region of its own for this: one that never sends `declare` is hidden except while it holds the bar (a notification plugin that only shows banners). `seconds`: 1–30 for `normal`, 1–120 for `high` (a ringing call), default 8. Reply `{"type": "ok", "seconds": 8}`.
  - **One at a time, by priority.** If another plugin holds the bar with the same or a higher priority, the reply is `busy`; a plugin can show a `toast` instead or try again later. A `high` request takes the bar from a `normal` holder, which is sent `{"type": "takeoverEnded", "reason": "preempted"}`. **`high` is for GoobBar's own plugins** (first-party); from anyone else it is `denied`.
  - **Limits.** Asking again while holding the bar extends it, but never past 30 s (`normal`) or 120 s (`high`) from when it was first taken. After the bar goes back, the same plugin gets `busy` for 15 s (two minutes when the user closed it).
  - **Coming and going.** The holder's region fades in over the bar (and the regions it covers fade out) over 0.22 s, and back when it ends; touches go to the holder from the first moment, and to the regions beneath again as soon as it ends.
  - **The user's way out.** While a takeover is up the host draws its own ✕ at the left edge, which the plugin's region can't cover (the region starts after it); for a third-party plugin the host also shows who signed it and its identifier, from its signature, beside it (below). ✕ ends the takeover with reason `user`. Turning the `takeover` grant off ends one in progress (`revoked`).
  - **Giving it back.** `{"type": "release"}` (an event) gives the bar back at once; otherwise it goes back when `seconds` pass. Either way the holder gets `takeoverEnded` with `reason` `released`, `timeout`, `preempted`, `user` or `revoked`, and its own size again (or `shown: false` when it has no region). A plugin that disconnects loses the bar.
  - During a takeover the holder's items get their touches as usual, so a banner can carry buttons (Answer, Decline, Open).
  - The Swift SDK: `takeover(seconds:priority:)`, `release()`, `onTakeoverEnded`; leave `region` nil for a plugin without a region of its own.
- **How the host names a plugin** (the takeover's ✕, a third-party toast, a question): GoobBar's own plugins by their name ("GoobLink", "Now Playing"); any other plugin by who signed it **first**, then its signed identifier: "Not signed by a developer · dev.example.plugin", "Team ABCDE12345 · com.example.plugin", "Self-signed 0123ABCD · com.example.plugin", or "Your certificate · com.example.plugin" for an approved plugin signed with the host's own certificate. The signer's mark is drawn in amber, a colour nothing else the host draws uses, and is never cut: when space is short the identifier is shortened in its middle ("dev.example…from-contact"), and with very little room the mark becomes "Unsigned", "Self-signed", "Yours" or the bare Team ID, still whole. Text after it (a toast's, a prompt) is cut at its end. So an identifier chosen to look like one of GoobBar's own banners (`GoobLink.incoming-call.from-contact`) neither starts the line nor pushes the mark off it. The name a plugin gives itself in `hello` is never used on the bar.

### Asking for text

The Touch Bar has no keyboard, so a plugin that needs a line of text from the user (a quick reply to a message) asks the host, and the reply is typed on the bar itself:

`{"type": "ask", "id": 9, "prompt": "Reply to Sam", "placeholder": "Message", "text": "", "seconds": 120, "after": "reply"}` (grant `ask`, off for third-party plugins until the user turns it on).

1. **The keyboard moves only after the user's own touch on the bar.** The question goes on the bar first: a host-drawn strip across it with "<plugin>: <prompt>", **Reply** and ✕. `<plugin>` is the name from its signature (the first-party name, or a third-party plugin's signer and identifier, as in "How the host names a plugin" above), never the name it gave itself. Until Reply is touched nothing takes the keyboard, so what the user is typing elsewhere can't land in the plugin's line. For **GoobBar's own plugins** (signed by its team) the touch that led to the `ask` counts, bound to one item: the `ask` names its own Reply button in `after` (an item id), the host remembers which item the last tap or press it passed to that plugin was on, and an `ask` within 1.5 s of a touch on **that** item goes straight to typing. A touch on any other item, a strip button, an `ask` without `after` or one that comes later waits for the host's Reply like any other. A third-party plugin's question always waits for the host's Reply.
2. **Typing happens on the bar.** The strip becomes "<plugin> · <prompt>" (the prompt at most 200 bytes), the line being typed with a caret (`placeholder`, at most 100 bytes, while it is empty; `text`, at most 1000, pre-filled), a send button and ✕. A long line scrolls so the caret stays in view; a selection is highlighted, an input method's unfinished text underlined, a pasted line break shown as ⏎. Nothing appears on screen: the keyboard is held by a window of the host's that shows nothing (one clear point without a shadow at the bottom middle of the screen, a non-activating panel that is made key, with GoobBar made the active app), holding an ordinary plain text view that the bar mirrors. So the input methods (their candidates open by that point, just above the Touch Bar), paste (⌘V, as plain text), ⌘A/⌘C/⌘X/⌘Z and the editing keys work as in any field; every other key equivalent (⌘Q, ⌘W, ⌘, and the like) is swallowed meanwhile, so none reaches GoobBar's menu. Spelling correction and text replacement are off. It is never a password-style field. The window counts as having the keyboard from the moment it becomes key; if it never does, it asks once more, and if it still can't get the keyboard within a second the question is cancelled with a toast ("Couldn't take the keyboard"). One that had the keyboard and lost it never takes it back.
3. Return or the send button sends `{"type": "answer", "text": "…"}` (at most 1000 bytes; no more than that can be typed). Escape, ✕, another window taking the keyboard (a click elsewhere, ⌘Tab), the screen locking, the display going to sleep, the bar being handed back (LyricsBar starting, the regular Touch Bar chosen), or `seconds` (10–300, default 120) passing answers `error` with code `cancelled` or `timeout`. Nothing typed is kept, and the app that was in front before is activated again, except when the user went to another app or window themselves: the one they chose keeps the keyboard.
4. **Limits:** one question at a time (another plugin's `ask` meanwhile gets `busy`); at most one `ask` per plugin every 10 s; after a question is turned down or times out, that plugin gets `busy` for 30 s. A **third-party** plugin's question that nobody touches goes after 20 s (`timeout`), whatever its `seconds`; once Reply is touched, the rest of its `seconds` (counted from the `ask`) is for typing. Each of its questions turned down (✕, Escape, going elsewhere) or timed out doubles its wait: 30 s, 1, 2, 4, 8, then at most 16 minutes; an answer, or 30 minutes without another, starts it afresh. So a plugin can't keep a question over the bar for long. Turning the `ask` grant off, or the plugin going away, takes its question away (`cancelled`), also while it is being typed. While the screen is locked the bar is down: a waiting question isn't shown until it is unlocked, and none goes to typing.

The keystrokes go to the host's text view, never to the plugin, which only gets the final text. The Swift SDK: `ask(prompt:placeholder:text:seconds:after:)` with a callback that gets the text or nil; it clamps `seconds` to 10–300 as the host does and waits that long and 5 s more, so a late answer is never dropped (a plugin speaking the protocol itself should wait as long).

## Describing what to show

### `render`

An event that replaces the region's whole content:

```json
{"type": "render", "items": [
  {"kind": "image", "id": "art", "imageId": "cover-1", "size": 26, "corner": 5, "gestures": ["tap", "hold"]},
  {"kind": "text", "id": "line", "width": "flex", "align": "center", "transition": "push",
   "runs": [{"text": "First "}, {"text": "line "}, {"text": "here"}], "gestures": ["tap", "drag"]},
  {"kind": "progress", "id": "pos", "style": "line",
   "clock": {"position": 83.2, "positionAt": 1764712345123, "rate": 1.0, "duration": 214.6}}
]}
```

Items are laid out left to right in the region, centred vertically. Every item has:

- `kind` and `id` (unique within the region; how touches and `update` name it);
- `width`: a number of points (0–1000), `"fit"` (the default: as wide as its content) or `"flex"` (shares what the fixed and fitting items leave);
- `gap` (points before it, 0–200, default 8), `hidden` (default false), `alpha` (0–1);
- `gestures`: which touch events the plugin wants for it (see "Touches").

A `render` with the same item ids as before is matched by id, so an unchanged item isn't redrawn and a changed text gets its transition.

### `update`

Changes some fields of items already there, without sending the rest: `{"type": "update", "items": [{"id": "play", "symbol": "pause.fill"}]}`. Unknown ids are ignored. The host merges the patch into the region's description and checks the result against the limits below, exactly as for a `render` (so an `update` that gives a group new `items` can't get past them).

### Item kinds

| Kind | Fields | Notes |
| --- | --- | --- |
| `text` | `text` or `runs`; `size` (11–18, default 15); `weight` (`regular`, `medium`, `semibold`, `bold`; default `semibold`); `align` (`left`, `center`); `transition` (`none`, `fade`, `push`, `slideLeft`, `slideRight`) | Truncated with … when too long. `runs` is a list of `{"text", "weight", "alpha", "t", "size"}`: pieces of one line with their own weight, opacity and size (9–18; a smaller run sits on the same baseline, e.g. the media plugin's "NEXT"). `swipe` (with `gestures: ["drag"]`): what a swipe shows beside the line, below. |
| `symbol` | `name` (SF Symbol), `size` (6–24, default 14), `color` (`#rrggbb`, default white) | The host bakes the colour in (the Touch Bar ignores tint colours). |
| `image` | `imageId` (from `putImage`), `size` (points, square, 8–30), `corner` (0–15) | |
| `button` | `symbol` or `title`; `subtitle` (a second, smaller line under the title); `size` of the symbol (6–24, default 15); `color` of the symbol (`#rrggbb`, default white, or the accent when `selected`); `enabled` (default true); `selected` (drawn in the theme's accent); `style` (deprecated: `pill` is drawn as `plain`) | A tap sends `press`. Width defaults to 44 (the touch target is the whole width). Drawn as the symbol or the text alone, in one colour, with nothing behind it; it dims while pressed (below, "Buttons"). |
| `strip` | `cells` (at most 200: `{"id", "title", "subtitle"}`, id 64 bytes, texts 100); `edit` (bool: cells can be moved, removed and cleared); `clearTitle` (default "Clear"); `revision` (a number: a new one redraws the cells even when they look the same) | A scrolling row of cells drawn and moved by the host, LyricsBar's Up Next strip: a swipe scrolls it with momentum (a fling), a tap sends `{"type": "strip", "item": "upnext", "action": "tap", "cell": "7", "index": 2}`. With `edit`: holding a cell 0.45 s lifts it; dragging moves it (the strip scrolls by itself near the edges) and letting go sends `action: "move"` with `index` and `to` (indexes among the cells); letting go on the bin that appears at the right end sends `action: "remove"`; pulling the strip right past its start shows a Clear pill whose tap sends `action: "clear"`. `action: "interact"` (at most twice a second) says the user is using it (to keep a view open). The host shows the result at once and keeps it until the plugin sends new cells; a plugin whose edit failed sends its cells again with a new `revision`. |
| `group` | `items`, `style` (deprecated: `pill` is drawn as `none`) | A row inside the row, with nothing drawn behind it. |
| `progress` | `style` (`line`: 2 pt along the region's bottom edge, outside the row, and for GoobBar's own plugins as wide as a `behind` surface, so it runs under the strip to the bar's edge; `bar`: a slider in the row), `value` (0–1) **or** `clock`; `color`; `seekable` (bar only) | With `seekable`, a drag sends `seek` events with `fraction`. A `line` fades out over 0.35 s when it becomes `hidden` and back in when shown (LyricsBar's line on pause). |
| `time` | `clock`, `show` (`elapsed`, `remaining`) | `1:23` / `-2:01`, monospaced digits. |
| `surface` | `pixelWidth` (1–2000), `pixelHeight` (1–120); `place` (`row`, the default, or `behind`) | The fast path, below. `behind` lays it under the whole region, outside the row, and lets touches through to the items above it (the visualiser behind the lyric); for GoobBar's own plugins it also reaches under the strip and the bar's margins (`behindWidth` in `size`). The picture is scaled to the item. |
| `spacer` | | Empty; usually `"width": "flex"`. |

**Buttons.** Every button on the bar, the host's and the plugins', is drawn the same way: its symbol or text alone in one colour, no plate, capsule or frosted background (the earlier `pill` style is gone, and a description that asks for it gets the plain look). A press dims it at once and it comes back over 0.22 s; `selected` draws it in the theme's accent; `enabled: false` draws it at 35 %. Touch targets keep their size (a symbol button is 44 pt wide, the strip's 52). The host's own ✕, Reply and send, the Up Next cells, Clear (red text) and the bin (a red symbol while a cell is over it) follow the same rule.

**Changes fade and glide.** An item a new description brings in fades in over 0.22 s (ease-out) and one it drops fades out (the controls opening over the line, as in LyricsBar); an item that stays but moves or changes width glides to its new place over the same time; a change of an item's `alpha` fades over 0.5 s (a cover dimming while paused). The region's first picture appears at once. With Reduce Motion nothing glides. A touch always goes where an item is going, never where it is drawn mid-way.

**A row that doesn't fit** is never squeezed: fixed and fitting items keep their width, `flex` items share what is left (down to nothing), and an item that doesn't fit whole, and every item after it, gets no width at all (it isn't shown and takes no touch). So a plugin whose region narrows (‹ opening) should leave out what matters least itself when its `size` says it is narrow; the media plugin drops the player's volume, then speed, then the times.

**Centred text** (`align: "center"`) is centred on the glass, as LyricsBar's lyric is, when it fits there without leaving its item; otherwise it moves just far enough to fit. While the strip beside the region is open it starts at its item's left edge instead (above, "The strip").

**Clocks.** `progress`, `time` and timed `text` runs take a `clock`, the same fields as the media source contract's `state`: `position` (s), `positionAt` (Unix ms), `rate`, `duration`, and optionally `offset` (s, added to the position: a plugin following the sound passes `-outputLatency × rate`). The host computes the current position as the contract says (`position + (now − positionAt)/1000 × rate`, clamped to `0…duration`) and moves these items itself, so a plugin sends nothing while a song plays. A `rate` of 0 stops them.

**Word lighting.** A `text` item with a `clock` and runs that carry `t` (s) lights each run from its `t` on: runs not yet reached are drawn at `dimAlpha` (default 0.4), the rest at full. The host checks 20 times a second and redraws only when a run changes. This is LyricsBar's word lighting, done in the host so that it needs no messages.

**The bar's background** (GoobBar's own plugins only). `{"type": "background", "id": 6, "imageId": "cover-1"}` offers one of the plugin's images as the bar's background, used when General → Background is **Album Art**: blurred and squashed into the bar's shape the way the wallpaper is, faded in over 0.6 s. `"imageId": null` takes the offer back (the wallpaper again), from the plugin that made it only (another gets `denied`); so does the plugin's disconnecting. A third-party plugin gets `denied`. The media plugin offers the cover while a song plays and while the cover stays bright after a pause.

**Images.** `{"type": "putImage", "id": 5, "imageId": "cover-1", "mime": "image/jpeg", "data": "<base64>"}` stores a PNG or JPEG of at most 512 KB and **at most 1024 × 1024 pixels** for this plugin; reply `ok` once it is decoded. The pixel size is read from the file's header (`CGImageSourceCopyPropertiesAtIndex`) before anything is decoded, since a small file can hold a huge image; a larger one gets `invalid` ("At most 1024 × 1024 pixels"). The image is decoded off the main thread (`CGImageSourceCreateThumbnailAtIndex`, at most 1024 px a side), at most 4 waiting per plugin (more get `busy`). The host keeps 16 MB of **decoded** images per plugin and drops the least recently used beyond that; an item naming an image the host doesn't have draws nothing, so a plugin re-sends one it hasn't used for a while (the media plugin counts only on its last three). An `imageId` is per plugin.

**Not checked:** `raw` touches are sent but untested; `visible` is sent on hand-back and while the display sleeps, but not when a region is hidden by layout (a hidden region gets `size` with `shown: false` instead).

### Settings a plugin declares

A plugin may declare its settings once it is welcomed; the host shows them on the plugin's page in the settings window (kept from its last run while it isn't running), stores the user's values in `config.json` (`pluginSettings`) and tells the plugin:

```json
{"type": "settings", "id": 4, "items": [
  {"key": "words", "title": "Light Up Each Word", "kind": "switch", "default": true, "section": "Lyrics"},
  {"key": "visualiser", "title": "Visualiser", "kind": "choice", "default": "behind", "section": "Bar",
   "options": [{"value": "off", "title": "Off"}, {"value": "behind", "title": "Behind the Line"}, {"value": "compact", "title": "Beside the Cover"}]}]}
```

Reply `ok`, then at once and after every change `{"type": "settings", "values": {"words": true, "visualiser": "behind"}}`. At most 32 items; keys and values 64 bytes, titles 100; a choice needs at least one option, and a default that isn't one of them becomes the first. A stored value that is no longer valid (the plugin changed its options) gives the default. The settings window gives each plugin with settings a pane of its own, named after the plugin: `section` starts a group; a switch is a switch, a choice of up to three short options is a segmented control, a longer one a pop-up menu.

### The suite theme

After `welcome` and whenever the shared theme changes, the host sends `{"type": "theme", "source": "wallpaper", "seed": "#4f5f3a", "accent": "#a5b78d", "derived": true}`. The host reads and watches GoobKit's theme file (`contracts/theme.md`; read only, GoobBar never writes it) and gives plugins one colour to use for accents on the dark bar: the dark scheme's accent text. `derived` says it came from the file's `derived` block (false: GoobBar's own accent, `#58a6ff`, or an external palette's own colour). Plugins don't read the file themselves. See the README ("Colours").

### Limits

The host checks every description where it is parsed (`Host/Limits.swift`), before anything else reads it, so nothing a plugin sends can crash the host, make it draw outside the plugin's region, or take it unbounded time.

| Limit | Value | Over it |
| --- | --- | --- |
| Numbers | Finite, each in its field's range (above; clock `position` and `duration` 0–10,000,000 s, `rate` −16–16, `offset` −60–60 s, `positionAt` not after now) | Out of range: clamped. Not finite (the JSON parser reads `-1e400` as −∞): the field is ignored. A clock without a usable `position` is no clock. |
| Items in a region | 64, **counted across all levels** (a group and everything in it) | Items after the 64th, in reading order, are left out. |
| Nesting | 3 levels: the region's row, a group in it, a group in that | A group on the third level is drawn empty. (Past about 512 levels of JSON the parser refuses the line, which closes the connection.) |
| Text | 300 UTF-8 bytes per item: `text`, or all of an item's `runs` together | Cut at a character boundary; control characters become spaces. |
| Runs | 200 in a region, all items together | Runs after the 200th are left out. |
| Strings | ids 64 bytes, symbol names 64, button titles 100, `imageId` 200 | Cut. |
| Fields | Only the fields in this document are kept | Others are dropped, so they cost nothing later. |
| `render` and `update` | Shown at most 30 times a second per plugin | Coalesced: the description is updated with each message, and what is shown follows at most every 1/30 s. |
| Messages | 240 a second sustained, 480 at once, 4 MiB a second | Dropped unread; disconnected after 2 s over (see "Transport"). |
| `topicRequest` waiting | 16 per plugin | `busy`. |
| `topicRequest` rate | 20 a second (40 at once), and 2 MiB of replies a second (4 MiB at once) per plugin, a reply counted by its image data (`getArtwork`) or as 512 bytes | `busy` ("Too many requests; try again shortly") until the budget refills. |
| Images | 512 KB and 1024 × 1024 pixels each, 16 MB decoded per plugin, 4 decodes waiting | `invalid` (too big), `busy` (too many waiting); least recently used dropped beyond 16 MB. |

Each region and each group clips what it holds to its own bounds, so even a description that passes these limits can't draw over another plugin.

Measured in the preview window with `Tools/Probe` beside the media plugin (main-thread latency is the time from `SIGHUP` until the host's main thread writes a stamp, `pkill` included; about 12 ms when idle):

| Hostile input | Before (reported by review) | Now |
| --- | --- | --- |
| A `time` clock at 1e300 | Host killed (SIGTRAP); reproduced | Drawn as `166666:40` (the 10,000,000 s cap); host fine |
| 64 groups × 64 items | Main thread frozen 16.6 s | 64 items drawn; latency 12–15 ms; host 0.7 % CPU |
| One 900 KB text | Accepted whole | Cut to 300 bytes; latency 12–17 ms |
| 20,000 timed runs on a moving clock | Host at 83 % CPU | 200 runs; host 6.6 % CPU while every run lit in turn (each 0.05 s apart, the worst case); latency 13–18 ms |
| Groups nested 200 deep | Not tried | 3 levels drawn; latency 15–16 ms |
| Flood of `update`s | ~39 % CPU, memory grew and stayed | Disconnected after 2 s; host memory 15–18 MB throughout |
| Giant symbol, negative gap and width | Drew over the media plugin (`docs/screenshots/before-overdraw.png`) | Stays in its 120 pt region (`after-overdraw.png`) |
| 40 PNGs of 20000 × 20000 pixels (48,685 bytes each), 4 a second, each shown | Host 4.2 GB after 7 s and 6.1 GB at the end, 75 % CPU, latency 652 ms | Each refused (`invalid`, "At most 1024 × 1024 pixels"); host 19–21 MB, 1–2 % CPU, latency 12–14 ms |
| `getArtwork` topic requests as fast as the probe could (2,038–2,111 in 15 s) | Host 61–87 % CPU, memory 92 → 180 MB and stayed; 382 replies | Host 0.7–4 % CPU, 20–21 MB; 83 replies (from the host's cache), the rest `busy`; test source idle |
| A group of width 0 holding items | Children at x = 17,592,186,044,416 (from `CGRect.null`), a layout warning | Children laid out at width 0 |

## Touches

Touch Bar touches carry only horizontal movement, so every touch event has x only, in points from the left edge of the item.

`gestures` on an item lists what the plugin wants:

| Gesture | Event | Host's rule |
| --- | --- | --- |
| `tap` | `{"type": "gesture", "item": "art", "kind": "tap"}` | Lifted within 0.5 s, moved < 10 pt |
| `hold` | `kind: "hold"` | Held 0.5 s without moving 10 pt. Fires while still down; no `tap` follows |
| `drag` | `kind: "dragBegan"`, then `"drag"` with `dx`, then `"dragEnded"` with `dx` (or `"dragCancelled"`) | Starts after 10 pt of movement. `drag` events at most 60 per second (moves in between aren't sent; `dragEnded` carries the final `dx`) |
| `raw` | `{"type": "touch", "item": "viz", "phase": "began" \| "moved" \| "ended" \| "cancelled", "x": 41.5, "at": 1764712345123}` | Everything, unprocessed, except `moved`: at most 60 a second |

Buttons send `{"type": "press", "item": "play"}` on a tap; a `seekable` progress bar sends `{"type": "seek", "item": "scrub", "fraction": 0.42, "phase": "moved" | "ended" | "cancelled"}`.

All plugins get the same thresholds, which are LyricsBar's. Touch feedback that has to follow the finger exactly (the lyric following a swipe) is drawn by the host: a text item with `gestures: ["drag"]` moves with the finger while dragging and glides back to its place when released; new text the plugin sends meanwhile arrives with its transition. It moves by its layer's transform with implicit actions off, never by its frame, because a frame change on every touch makes the Touch Bar measure the whole bar again (`docs/seam.md`).

**Swipe previews** (LyricsBar's swipe between songs). A text item may carry `swipe`: `{"current": runs, "next": runs, "previous": runs, "restart": bool}` (each a list of at most 8 runs with `text`, `weight`, `alpha`, `size`; text from the same budget as the item's). While the finger is down the line shows `current` (the song's title), fading out over 110 pt, and what letting go would land on follows the finger beside it: to the left `next` (or ⏭ when absent); to the right ↶ when `restart` is true, held in place from 80 pt for another 70 pt, then `previous` (or ⏮). Letting go more than 60 pt away slides the preview into the line's place; the host keeps it there until the plugin's text changes (at most 4 s) and shows the new text **without a transition** when it is the same as the landed text (a plugin sends the landed song's title as its title card: nothing moves). Text the plugin sends while the finger is down is shown once the swipe is over. The plugin still gets the plain `dragEnded` with `dx` and decides what it means; the thresholds above are what it should use: `|dx| > 60` lands, and to the right with `restart`, `dx ≤ 150` is ↶.

## The fast path

For a plugin that draws its own pictures at display rate (the visualiser).

1. The plugin puts a `surface` item in its region and asks for buffers: `{"type": "createSurface", "id": 9, "item": "viz", "pixelWidth": 400, "pixelHeight": 60, "buffers": 2}` (1–3 buffers, at most 4 surfaces a plugin, the `surface` grant).
2. The host creates one POSIX shared memory object (`shm_open`, through a small C shim; unlinked at once) of `buffers × pixelWidth × pixelHeight × 4` bytes and replies `{"type": "surface", "re": 9, "item": "viz", "stride": 1600, "buffers": 2, "pixelWidth": 400, "pixelHeight": 60, "format": "BGRA8-premultiplied"}` with its file descriptor attached to that same line (`SCM_RIGHTS`, on the line's first byte). The plugin `mmap`s it read-write. On macOS a shared memory object is sized once and can't be truncated or grown afterwards, so a plugin can't shrink it under the host's copy (an ordinary file could be truncated, and the host's copy would then die of SIGBUS); the host also checks the size with `fstat` before each copy and keeps its own mapping until it has finished.
3. To show a frame the plugin writes into a buffer it owns and sends `{"type": "frame", "item": "viz", "buffer": 0}`. The buffer then belongs to the host until the host sends `{"type": "released", "item": "viz", "buffer": 0}`. The host copies the frame **off its main thread** into one of two IOSurfaces of its own that it gives the layer in turn, then releases the buffer. A plugin that writes into a buffer it has handed over only tears its own picture; the host reads nothing outside the object.
4. **At most one frame per display frame:** one copy per surface is under way at a time, and the next starts no sooner than 1/60 s after the last. Frames handed over meanwhile are coalesced to the newest; an older one waiting is released unshown. A frame for a buffer or item that doesn't exist is ignored, and once the `surface` grant is turned off frames are ignored, existing surfaces are dropped (their pictures go) and `createSurface` is `denied`.

The memory is never read by the host while the plugin owns it, so a well-behaved plugin sees no tearing and needs no locking. The cost was measured with the media plugin's visualiser behind the line (988 × 60 pixels, 30 frames a second, preview window): first, with each frame made into a `CGImage`, Core Animation converted its colours on every commit and the host used 8.1 % CPU (the plugin 6.4 %, anti-aliased paths); giving the layer an IOSurface directly, drawing plain rectangles at 1 px a point across, and drawing only when levels arrive brought it to **host 4.1–4.4 %, plugin 2.5–2.7 %**.

**Why not an IOSurface shared with the plugin:** sharing one between processes needs a Mach port (or XPC), and a Unix socket can't carry one; it would also tie plugins to Apple's frameworks. Shared memory and a file descriptor work from any language. The host uses IOSurfaces only on its own side.

The host sends `{"type": "visible", "visible": false}` when its bar isn't on the glass (handed back to the regular Touch Bar, or the plugin hidden), so a drawing plugin can stop. It can't report the Touch Bar going dark after its idle timeout: no API was found that says so.

## Topics

Plugins don't talk to each other or to media sources directly. **The host carries named topics.** A topic is fed by publishers, and plugins subscribe to it.

```json
{"type": "subscribe", "id": 3, "topics": ["media"]}
```

Reply `ok` (or `denied` for a topic without its grant), then at once the current list of publishers and the last value of everything they have said, then each new message as it comes. As in the contract, a later `subscribe` replaces the set.

### The `media` topic

The publishers of `media` are **media sources**, exactly as GoobKit's contract defines them. **The host is the contract's consumer**, with the identifier `dev.goob.bar`: it finds sources in the runtime folder, runs the contract's trust checks, says hello, subscribes to `state`, `queue` and `lyrics` (as far as each source's capabilities go), reconnects with the contract's back-off, and shows only sources the user has switched on (a first-party source is on unless the user switched it off; only the user's choices are stored). In detail:

- **Finding sources:** a rescan of the folder every 2 s. A descriptor counts only when it is named `<key>.json` after its id's key (the first 12 hex digits of the SHA-256 of the id: `dev.goob.music` is `91e8eccd5bd6`), is at most 64 KiB, has `contract: goob.media-source`, a valid id (1 to 128 bytes of `A–Z a–z 0–9 . -`) that is known (equal to an identifier on the host's source list, or below one: `dev.goob.music.radio`), `socket` equal to `<key>.sock`, and `protocols` a non-empty list of positive whole numbers. Anything else is ignored. One that shares no protocol version with the host is listed in the menu but not connected, as "GoobBar needs updating to use `<name>`" when its highest version is above the host's, else "`<name>` needs updating". The host never deletes anything in the folder.
- **Connecting:** the hello is `{"type":"hello","id":1,"protocols":[1],"consumer":{"id":"dev.goob.bar","name":"GoobBar"}}`. When check 2 fails but the source's program file on disk is signed as one of the listed identifiers the way the host is (its team or its certificate), the menu says "`<name>` was updated while it was running; quit and reopen it" (the connection is still refused). A source that refuses `hello` with `protocol` is shown with its message and not tried again until its descriptor changes.
- **At `welcome`** (check 3): `welcome.protocol` must be one the host speaks, `welcome.source.id` must equal the descriptor's `id` (else "Calls itself `<x>`, not `<id>`"), and that id must be the identifier check 2 found or begin with it plus a dot (else "`<name>` doesn't match its signature"). Otherwise the connection is closed with that reason in the menu.
- **Waiting:** replies are awaited 6 s (11 s for `getArtwork`, 16 s for `playItems`); three timeouts in a row close the connection. A `ping` is sent only after 30 s without any message from the source, and a ping that times out closes the connection at once.
- **cleans what sources send** where it arrives (`SourceCleaner` in `Host/Limits.swift`): the contract's length caps (ids 128 bytes; `title`, `artist`, `album`, `albumArtist` and a lyric line's `text` 300; `credit` 100; a line's `words` cut to still add up to the cut line), at most 1000 lyric lines and 200 queue items, numbers that aren't finite taken out (they can't be passed on as JSON), and positions, durations, `rate`, `outputLatency` and `volume` clamped to sane ranges. `null` stays `null` where the contract gives it a meaning (`track.duration: null` for a live stream, `queue.current: null` when nothing in the queue plays). A lyric line's `words` are checked against the line's text **as sent**, before anything is cut: words that don't add up to it are dropped for that line (the contract's "ignore them"), so cutting both to 300 bytes can't make invalid words look valid. The contract says a receiver cuts over-long text; it isn't treated as an error. Tried with the test source's `--hostile` flag (a 30 KB title, a 3 KB lyric line, numbers at 1e300): the host and the media plugin carried on, and a subscribed plugin received a 300-byte title, a 300-byte line whose words still added up, and a 100-byte credit.
- **bounds what a source can cost it**, on each source connection's reading thread: `state`, `queue` and `lyrics` events are coalesced to the latest of each, so at most 10 `state`s and one `queue` and one `lyrics` a second reach the main thread, and only those are parsed in full and cleaned (a line of 64 KB or more of those kinds is kept as bytes, after a scan of its top level for `type` and `re`, until its turn comes; one replaced before then is never parsed). Other messages (replies) go to the main thread at most 64 at a time, after which the reading thread waits, which holds the source back. Past 400 messages or 8 MiB a second lines are dropped unread, and 10 s of that ends the connection (it reconnects with the usual back-off). Towards plugins, only the latest of each kind from each source waits to be written to a plugin (`sendLatest`), so a slow plugin gets the newest value and no backlog. Measured with `GoobTestSource --flood-lyrics` (`lyrics` of 1,039,961 bytes, 1000 lines with words): at 7 a second, before, the host ran at 74–130 % CPU and 74–147 MB and the media plugin at 84 % CPU growing 42 → 165 MB; now the host runs at 11–12 % CPU and 35–37 MB, the media plugin at 0.5 % CPU and a steady 7.7 MB, main-thread latency 13–14 ms throughout, and the media plugin kept drawing with no restart. At 40 a second (over the byte limit) the host's figures were the same, and the test source saw the host leave twice in 30 s (dropped for 10 s over the limit, then reconnected with the back-off).
- **asks for the state when it may be stale:** after the Mac wakes (`didWakeNotification`), after the system clock is changed (`NSSystemClockDidChange`), or when its own check every 2 s finds the wall clock and the monotonic clock more than 2 s apart (a jump, or a sleep the notification missed), it sends each source `getState` once and treats the reply like a `state` event. Tried through the `clockjump` debug hook (the test source logged the request); a real wake and a real clock change weren't tried.

It then passes the messages along inside an envelope:

```json
{"type": "publishers", "topic": "media", "publishers": [
  {"id": "dev.goob.music", "name": "GoobMusic", "kind": "library", "connected": true,
   "capabilities": ["play", "pause", "next", "previous", "seek", "queue", "lyrics", "artwork"]}]}

{"type": "topic", "topic": "media", "from": "dev.goob.music",
 "msg": {"type": "state", "playback": "playing", "track": {…}, "position": 83.2, "positionAt": 1764712345123, …}}
```

A plugin with `topic:media:command` sends a contract request to one source and gets the contract's reply back (numbers that aren't finite are taken out of the request first):

```json
{"type": "topicRequest", "id": 12, "topic": "media", "to": "dev.goob.music", "msg": {"type": "seek", "position": 30}}
{"type": "topicReply", "re": 12, "msg": {"type": "ok"}}
```

The host gives the request its own id towards the source and maps the reply back; it waits the consumer's times from the contract (6 s, 11 s for `getArtwork`, 16 s for `playItems`) and answers `busy` on its own if the source doesn't reply by then.

**What may be sent is an allowlist** (`PluginSession.mediaRequests` in `Host/Plugins.swift`); anything else gets `denied` ("… can't be sent to a source") and never reaches the source:

| Who | May send |
| --- | --- |
| Any plugin with "Control playback" (`topic:media:command`) | `play`, `pause`, `togglePlay`, `next`, `previous`, `seek`, `setShuffle`, `setRepeat`, `setVolume`, `setRate`, `setLiked`, `playQueueItem`, `moveQueueItem`, `removeQueueItem`, `clearQueue`, and the reads `getState`, `getQueue`, `getArtwork` |
| GoobBar's own plugins, besides | `show` (the media plugin's Library button) and `playItems` (hand-over) |
| Nobody | `hello`, `subscribe` and `ping` (the host's), `devices` (what the consumer offers is the host's to say), and any request the contract doesn't list or adds later until it is put on the list |

So a plugin from another developer can play, pause, seek, change the queue, like and set the volume (what "Control playback" says), but can't bring a source's window forward, replace what is playing with a list of its own, or speak for the host. When a source goes away the host sends `publishers` again without it (and nothing else: the contract's "show nothing, not an error").

So a media plugin is written against the contract's messages, and the host does the contract's connection work once. Which source the plugin shows, when several play, is the plugin's decision (the user's choice first, then the newest `lastActive` that is playing, as the contract suggests).

### `media.levels`

A plugin subscribed to `media.levels` (covered by the `topic:media` grant) receives sound levels from sources with the `levels` capability (the contract's "Sound levels"). They arrive on the `media` topic like the rest: `{"type": "topic", "topic": "media", "from": "dev.goob.testsource", "msg": {"type": "levels", "at": 1764712345123, "bands": [0.42, 0.8, …]}}`. `at` is when that sound reaches the output; it is heard `outputLatency` later, so a plugin shows it at `at + outputLatency × 1000`. The host subscribes a source to `levels` only while at least one plugin listens, sends each plugin only the latest (a newer one replaces one not yet sent: dropped, never queued; at most 30 a second), and never stores them. **Only GoobBar's own (first-party) plugins get levels**, as the contract says levels are shown, not passed on: a third-party plugin subscribing to `media.levels` gets `denied`. Sources are asked for levels only while such a plugin is subscribed and actually seen (on the bar, not hidden by layout or a takeover, the bar presented, the display awake, the screen unlocked). Bands: 8–64, each 0–1 (clamped); a message with fewer than 8 is not passed on. A source sends one all-zero message when playback stops, but that can be dropped too, so a plugin treats any `state` whose `playback` isn't `playing` (`buffering` included) as silence. The media plugin unsubscribes from levels while it isn't seen (`visible: false`, e.g. while the display sleeps). The test source offers levels; GoobMusic doesn't yet.

### Other topics

Names are short lowercase words (`media`, later perhaps `phone`). In protocol 1 topics are fed only by the host's own bridges (the media sources above); a plugin can't publish. A program that wants to feed the bar speaks the matching contract (a media source) or is a plugin itself.

## Closing

Either side may send `{"type": "bye"}` and close. The host removes a plugin's region when its connection closes (crash included) and lays out the rest again; a bundled or installed plugin is restarted as described above.

## A whole exchange

```
plugin → {"type":"hello","id":1,"protocols":[1],"plugin":{"id":"dev.goob.bar.media","name":"Now Playing","version":"1.0"}}
host   → {"type":"welcome","re":1,"protocol":1,"host":{"id":"dev.goob.bar","version":"0.1"},"bar":{"height":30,"scale":2},"grants":[…]}
plugin → {"type":"declare","id":2,"region":{"min":300,"ideal":1000,"max":1000,"priority":80}}
host   → {"type":"ok","re":2}
host   → {"type":"size","width":988,"height":30,"shown":true}
plugin → {"type":"subscribe","id":3,"topics":["media"]}
host   → {"type":"ok","re":3}
host   → {"type":"publishers","topic":"media","publishers":[{"id":"dev.goob.testsource",…}]}
host   → {"type":"topic","topic":"media","from":"dev.goob.testsource","msg":{"type":"state",…}}
host   → {"type":"topic","topic":"media","from":"dev.goob.testsource","msg":{"type":"lyrics",…}}
plugin → {"type":"putImage","id":4,"imageId":"al-1","mime":"image/png","data":"…"}
plugin → {"type":"render","items":[…]}
host   → {"type":"gesture","item":"line","kind":"dragEnded","dx":-140}
plugin → {"type":"topicRequest","id":5,"topic":"media","to":"dev.goob.testsource","msg":{"type":"next"}}
host   → {"type":"topicReply","re":5,"msg":{"type":"ok"}}
```
