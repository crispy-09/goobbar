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

A bundled or installed plugin is a folder named `<name>.goobplugin` laid out like an app bundle: `Contents/Info.plist` with `CFBundleIdentifier` (the plugin id), `CFBundleName` and `CFBundleExecutable`, and the program in `Contents/MacOS/`. The host starts it with the environment variable `GOOBBAR_SOCKET` set to the socket path, and restarts it after it exits unexpectedly: after 1 s, 5 s, 30 s, then not again until the user switches it off and on. A plugin the user has switched off is not started. Attached plugins find the socket at the path below.

The host stops a plugin it started by closing the connection, then `SIGTERM` after 2 s, then `SIGKILL` after 2 more.

## Transport

- Socket: `~/Library/Application Support/GoobBar/plugins.sock`, a Unix stream socket, mode `0600`, in a folder of mode `0700`. (Not the media sources' App Group folder: a plugin from another developer can't hold the Goob team's App Group entitlement, and every plugin can reach Application Support.)
- Messages are UTF-8 JSON, one object per line, at most 1 MiB per line, exactly as in the media source contract: every message has a `type`; a **request** has an `id` and gets a **reply** with `re`; anything else is an **event**. Broken input is handled as there (a line over 1 MiB or that isn't a JSON object with `type` closes the connection; a bad field gets `invalid` if the message has an `id`).
- Errors use the contract's shape and codes: `{"type": "error", "re": 4, "code": "denied", "message": "…"}` with `unsupported`, `invalid`, `notFound`, `stale`, `denied`, `busy`, `protocol`, `internal`.
- The host answers every request within 5 s. It pings a plugin it hasn't heard from for 15 s, and drops one that doesn't answer within 5 s (a bundled or installed one is then stopped, with `SIGKILL` if `SIGTERM` doesn't do it, and started again), or that falls more than 256 messages behind on what the host sends it. A plugin therefore answers `ping` with `ok` (the Swift SDK does). Measured: a frozen plugin is replaced about 30 s after it froze.
- Files are passed with `SCM_RIGHTS` on the fast path only (below).

## Trust

Run on every connection by both sides, before a message is read.

1. **Same user.** `getpeereid` on the socket; anything else is closed.
2. **Signature.** As in GoobLink's private channel (`PrivateChannel.swift`) and the media source contract: each side reads its own Team ID from its own signature, gets the peer's audit token (`LOCAL_PEERTOKEN`), and checks the peer's running code against `anchor apple generic and identifier "<id>" and certificate leaf[subject.OU] = "<own Team ID>"` for each identifier on its allowlist. The host's allowlist holds the first-party plugins (`dev.goob.bar.media`, the visualiser, GoobLink's `dev.gooblink.mac`). A plugin checks that the host is `dev.goob.bar` of the same team. **A host without a Team ID of its own (an ad hoc build) admits no plugins at all.**
3. **The user's switch.** Every plugin has an on/off switch in GoobBar's settings. A plugin that is off isn't started, and an attached one that connects is closed after `welcome` is refused (`denied`).

### Third-party plugins

A plugin signed by another developer, or not signed by one, fails check 2. Instead of closing at once the host:

1. Reads what the signature says (identifier, developer name and Team ID from the certificate, or "not signed by a developer") and its designated requirement (`SecCodeCopyDesignatedRequirement`), answers `hello` with `{"type": "error", "code": "denied", "message": "Waiting for you to allow this plugin in GoobBar's settings"}`, and closes.
2. Lists it in settings under "Other plugins", with what the signature says, and a switch.
3. When the user turns the switch on, records the designated requirement (for a developer-signed plugin, "this identifier, this team", so updates keep working; for an ad hoc build, the code hash, so every rebuild needs approving again) and starts it (installed) or accepts it next time (attached). Turning the switch off removes the record and disconnects it.

**What an approved plugin may do** is a set of **grants**, each its own switch under the plugin in settings and listed in `welcome`:

| Grant | Allows | First-party | Third-party, when approved |
| --- | --- | --- | --- |
| `region` | Draw in its own region and get its touches | on | on (it is what approving means) |
| `toast` | Show a short message over the main region | on | off |
| `takeover` | Take the whole bar for a while (a picker, a list) | on | off |
| `topic:<name>` | Read a topic | on | off, per topic |
| `topic:<name>:command` | Send requests along a topic (pause, seek) | on | off, per topic |
| `surface` | The fast drawing path | on | on |

A request without its grant gets `denied`. Nothing a plugin sends is ever run or treated as markup: text is plain text, symbol names are looked up in SF Symbols, images are decoded as images.

## Opening

Plugin:

```json
{"type": "hello", "id": 1, "protocols": [1],
 "plugin": {"id": "dev.goob.bar.media", "name": "Now Playing", "version": "1.0"}}
```

`plugin.id` must equal the identifier the signature check matched (for a third-party plugin, its signature's identifier).

Host:

```json
{"type": "welcome", "re": 1, "protocol": 1,
 "host": {"id": "dev.goob.bar", "version": "0.1"},
 "bar": {"height": 30, "scale": 2},
 "grants": ["region", "toast", "takeover", "topic:media", "topic:media:command", "surface"]}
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
{"type": "size", "width": 988, "height": 30, "shown": true}
```

A hidden plugin keeps its connection and its topics, and may still send `toast`.

### Toasts and takeover

- `toast` (request, grant `toast`): `{"type": "toast", "id": 7, "text": "Copied to the phone", "symbol": "iphone", "seconds": 3}`. The host shows it over the **main region** (the widest shown one) for `seconds` (1–15, default 3). A newer toast replaces an older one. Reply `ok`.
- `takeover` (request, grant `takeover`): `{"type": "takeover", "id": 8, "seconds": 10}`. The plugin's region becomes the whole bar until it sends `release`, or `seconds` (at most 60) pass, or the user presses ✕, which the host draws at the left edge meanwhile. The others get `size` with `shown: false` and then their own size back. **Not implemented in the host yet.**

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
- `width`: a number of points, `"fit"` (the default: as wide as its content) or `"flex"` (shares what the fixed and fitting items leave);
- `gap` (points before it, default 8), `hidden` (default false), `alpha` (0–1);
- `gestures`: which touch events the plugin wants for it (see "Touches").

A `render` with the same item ids as before is matched by id, so an unchanged item isn't redrawn and a changed text gets its transition.

### `update`

Changes some fields of items already there, without sending the rest: `{"type": "update", "items": [{"id": "play", "symbol": "pause.fill"}]}`. Unknown ids are ignored.

### Item kinds

| Kind | Fields | Notes |
| --- | --- | --- |
| `text` | `text` or `runs`; `size` (11–18, default 15); `weight` (`regular`, `medium`, `semibold`, `bold`; default `semibold`); `align` (`left`, `center`); `transition` (`none`, `fade`, `push`) | Truncated with … when too long. `runs` is a list of `{"text", "weight", "alpha", "t"}`: pieces of one line with their own weight and opacity. |
| `symbol` | `name` (SF Symbol), `size` (default 14), `color` (`#rrggbb`, default white) | The host bakes the colour in (the Touch Bar ignores tint colours). |
| `image` | `imageId` (from `putImage`), `size` (points, square, at most 30), `corner` | |
| `button` | `symbol` or `title`; `enabled` (default true); `style` (`plain`, `pill`) | A tap sends `press`. Width defaults to 44. |
| `group` | `items`, `style` (`pill`: a rounded frosted capsule, or `none`) | A row inside the row. |
| `progress` | `style` (`line`: 2 pt along the region's bottom edge, outside the row; `bar`: a slider in the row), `value` (0–1) **or** `clock`; `color`; `seekable` (bar only) | With `seekable`, a drag sends `seek` events with `fraction`. |
| `time` | `clock`, `show` (`elapsed`, `remaining`) | `1:23` / `-2:01`, monospaced digits. |
| `surface` | `pixelWidth`, `pixelHeight` | The fast path, below. |
| `spacer` | | Empty; usually `"width": "flex"`. |

**Centred text** (`align: "center"`) is centred on the glass, as LyricsBar's lyric is, when it fits there without leaving its item; otherwise it moves just far enough to fit.

**Clocks.** `progress`, `time` and timed `text` runs take a `clock`, the same fields as the media source contract's `state`: `position` (s), `positionAt` (Unix ms), `rate`, `duration`, and optionally `offset` (s, added to the position: a plugin following the sound passes `-outputLatency × rate`). The host computes the current position as the contract says (`position + (now − positionAt)/1000 × rate`, clamped to `0…duration`) and moves these items itself, so a plugin sends nothing while a song plays. A `rate` of 0 stops them.

**Word lighting.** A `text` item with a `clock` and runs that carry `t` (s) lights each run from its `t` on: runs not yet reached are drawn at `dimAlpha` (default 0.4), the rest at full. The host checks 20 times a second and redraws only when a run changes. This is LyricsBar's word lighting, done in the host so that it needs no messages.

**Images.** `{"type": "putImage", "id": 5, "imageId": "cover-1", "mime": "image/jpeg", "data": "<base64>"}` stores a PNG or JPEG of at most 512 KB for this plugin; reply `ok`. The host keeps up to 16 MB per plugin and drops the least recently used beyond that; an item naming an image the host doesn't have draws nothing. An `imageId` is per plugin.

**Not implemented in the host yet:** `takeover`, the `surface` item and the fast path (`createSurface` gets `unsupported`), `raw` touches are sent but untested, and `visible` is sent on hand-back but not when a region is hidden by layout.

### Limits

- `render` and `update`: at most 30 per second per plugin; more are coalesced (the last one wins), not refused.
- At most 64 items in a region, groups included; text 300 UTF-8 bytes per item (cut, as in the contract).

## Touches

Touch Bar touches carry only horizontal movement, so every touch event has x only, in points from the left edge of the item.

`gestures` on an item lists what the plugin wants:

| Gesture | Event | Host's rule |
| --- | --- | --- |
| `tap` | `{"type": "gesture", "item": "art", "kind": "tap"}` | Lifted within 0.5 s, moved < 10 pt |
| `hold` | `kind: "hold"` | Held 0.5 s without moving 10 pt. Fires while still down; no `tap` follows |
| `drag` | `kind: "dragBegan"`, then `"drag"` with `dx`, then `"dragEnded"` with `dx` (or `"dragCancelled"`) | Starts after 10 pt of movement. `drag` events at most 60 per second |
| `raw` | `{"type": "touch", "item": "viz", "phase": "began" \| "moved" \| "ended" \| "cancelled", "x": 41.5, "at": 1764712345123}` | Everything, unprocessed |

Buttons send `{"type": "press", "item": "play"}` on a tap; a `seekable` progress bar sends `{"type": "seek", "item": "scrub", "fraction": 0.42, "phase": "moved" | "ended" | "cancelled"}`.

All plugins get the same thresholds, which are LyricsBar's. Touch feedback that has to follow the finger exactly (the lyric following a swipe) is drawn by the host: a text item with `gestures: ["drag"]` moves with the finger while dragging and glides back to its place when released; new text the plugin sends meanwhile arrives with its transition.

## The fast path

For a plugin that draws its own pictures at display rate (the visualiser).

1. The plugin puts a `surface` item in its region and asks for buffers: `{"type": "createSurface", "id": 9, "item": "viz", "pixelWidth": 400, "pixelHeight": 60, "buffers": 2}`.
2. The host creates one shared memory object (`shm_open`, then unlinked at once, so only the two processes hold it) of `buffers × pixelWidth × pixelHeight × 4` bytes, and replies `{"type": "surface", "re": 9, "stride": 1600, "buffers": 2, "format": "BGRA8-premultiplied"}` with its file descriptor attached to that same line (`SCM_RIGHTS`). The plugin `mmap`s it.
3. To show a frame the plugin writes into a buffer it owns and sends `{"type": "frame", "item": "viz", "buffer": 0}`. The buffer then belongs to the host until the host sends `{"type": "released", "item": "viz", "buffer": 0}`, after it has copied it to the screen (on its next display refresh). At the start the plugin owns every buffer.
4. The host draws at most one frame per display refresh; a newer frame for the same item releases the older one unseen.

The memory is never read by the host while the plugin owns it, so there is no tearing and no locking. Copying a 400 × 60 frame is 96 KB, nothing at 60 frames a second.

**Why not IOSurface**, as the README first said: sharing an IOSurface between processes needs a Mach port (or XPC), and a Unix socket can't carry one; it would also tie plugins to Apple's frameworks. Shared memory and a file descriptor work from any language. **The host side of the fast path isn't implemented yet**; it comes with the visualiser.

The host sends `{"type": "visible", "visible": false}` when its bar isn't on the glass (handed back to the regular Touch Bar, or the plugin hidden), so a drawing plugin can stop. It can't report the Touch Bar going dark after its idle timeout: no API was found that says so.

## Topics

Plugins don't talk to each other or to media sources directly. **The host carries named topics.** A topic is fed by publishers, and plugins subscribe to it.

```json
{"type": "subscribe", "id": 3, "topics": ["media"]}
```

Reply `ok` (or `denied` for a topic without its grant), then at once the current list of publishers and the last value of everything they have said, then each new message as it comes. As in the contract, a later `subscribe` replaces the set.

### The `media` topic

The publishers of `media` are **media sources**, exactly as GoobKit's contract defines them. **The host is the contract's consumer**, with the identifier `dev.goob.bar`: it finds sources in the runtime folder, runs the contract's trust checks, says hello, subscribes to `state`, `queue` and `lyrics` (as far as each source's capabilities go), reconnects with the contract's back-off, and shows only sources the user has switched on. It then passes everything along unchanged inside an envelope:

```json
{"type": "publishers", "topic": "media", "publishers": [
  {"id": "dev.goob.music", "name": "GoobMusic", "kind": "library", "connected": true,
   "capabilities": ["play", "pause", "next", "previous", "seek", "queue", "lyrics", "artwork"]}]}

{"type": "topic", "topic": "media", "from": "dev.goob.music",
 "msg": {"type": "state", "playback": "playing", "track": {…}, "position": 83.2, "positionAt": 1764712345123, …}}
```

A plugin with `topic:media:command` sends a contract request to one source and gets the contract's reply back:

```json
{"type": "topicRequest", "id": 12, "topic": "media", "to": "dev.goob.music", "msg": {"type": "seek", "position": 30}}
{"type": "topicReply", "re": 12, "msg": {"type": "ok"}}
```

The host gives the request its own id towards the source and maps the reply back; it applies the contract's timeouts (5 s, 10 s for `getArtwork`, 15 s for `playItems`) and answers `busy` on its own if the source doesn't. The plugin never sends `hello`, `subscribe` or `ping` along a topic: those are the host's. When a source goes away the host sends `publishers` again without it (and nothing else: the contract's "show nothing, not an error").

So a media plugin is written against the contract's messages, and the host does the contract's connection work once. Which source the plugin shows, when several play, is the plugin's decision (the user's choice first, then the newest `lastActive` that is playing, as the contract suggests).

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
