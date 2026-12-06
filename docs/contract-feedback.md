# Feedback on GoobKit's media source contract

Found while building GoobBar's host (a consumer) and its test source against [`media-source.md`](../../GoobKit/contracts/media-source.md), protocol 1. GoobKit hasn't been changed from here; these are for whoever next works on the contract. The first list was answered by the contract's revision (GoobKit commits 9f46ed0 and ac819eb); each item says where. The second list is what is still open in the revised text.

## Tried and working (now in the contract)

- **The App Group folder without a provisioning profile**, with Apple Development signing, command-line tools included. Now stated in "The runtime folder", macOS, "Signing and entitlement".
- **Development signing satisfies check 2.** Now stated in check 2 ("A development build signed with an Apple Development certificate of the team does have the Team ID and passes this check").

## Resolved by the revision

1. **The folder can't be created with mkdir.** Resolved: "The runtime folder", macOS, "The container is created by the system, not by `mkdir`" (with the Swift call and a cgo version for Go). GoobBar already did this.
2. **Socket path length on macOS.** Resolved: "File names and the path limit". Files are named by a 12-digit key of the id, so the limit depends only on the home folder (at most 36 bytes on macOS). GoobBar's host and test source now use the key names.
3. **An updated app fails check 2 until it restarts.** Resolved: check 2, "After an update, restart". A refused peer whose file on disk is signed with a listed identifier by the same team is reported as "<Name> was updated while it was running; quit and reopen it". Implemented on both sides in GoobBar (`Trust.updatedWhileRunning`).
4. **Which consumer identifier.** Resolved: "Opening" (the `hello` example now says `dev.goob.bar`) and check 2's table (consumers `dev.goob.bar`, `dev.gooblink.mac`, with a note that the host, not the plugin, holds the connection).
5. **A descriptor's `id` and the signature aren't tied together.** Resolved: check 3, "The source id fits the program". `welcome.source.id` must equal the descriptor's id and be the signing identifier or below it. Implemented in the host at `welcome`.
6. **Development-only sources.** Resolved: "Development builds: the test source" reserves `dev.goob.testsource`, added by a build flag in development builds only.
7. **`protocol` in the descriptor is one number.** Resolved: "Descriptor" and "Versions". The descriptor now carries `protocols`, a list; the source picks the highest shared version; with no overlap the consumer says which side needs updating. The host now reads only `protocols`.
8. **The user's first switch.** Resolved: check 4, "First run, and sources added later". First-party sources start on, and only the user's choices are stored. GoobBar's config now stores `sourceChoices` and converts the old `sourcesOn` list.

## Raised against the revision, settled by GoobKit c3c7807

1. **What `revision` does in `playQueueItem`.** Settled: "Requests from the consumer" now gives `playQueueItem` only `index` and `itemId`, and says the id is the whole test. The test source no longer asks for `revision` (a request without it used to get `invalid`).
2. **The restart message's name on the source side.** Settled: check 2, "After an update, restart". A source uses the name it keeps beside each identifier on its allowlist. The test source keeps "GoobBar" and "GoobLink" there and logs "refused GoobBar: it was updated while it was running; quit and reopen it".
3. **Names shown before any check.** Settled: "Descriptor", `name`. Until a connection has passed the checks, the name is only a label that a file in the folder claims, shown as plain text. GoobBar shows it that way.
4. **"What has been tried" was out of date.** Settled: the section now lists what GoobBar ran. It names the second half of check 3, a key collision and a symbolic link in place of the folder as untried. GoobBar has since refused a symbolic link (the Music Sources menu says "The Goob runtime folder isn't usable …"), but hasn't tried the other two.

## When macOS refuses a program changed on disk (a note for the contract)

The contract says a program "whose file is replaced while it runs" is refused. Tried on macOS 27.2.1 with the test source, restarting the host each time so that it checked a fresh connection:

| What happened to the running program's file | Code directory hash (CDHash) | Check 2 |
| --- | --- | --- |
| `codesign -f` with the same identity, identifier, options and entitlements (a new file, new inode) | unchanged | **passes** |
| The same as above, with `--timestamp` added | unchanged | **passes** |
| The identical build copied over it | unchanged | **passes** |
| `codesign -f` with other options (`--options runtime,library`) | changed | refused: "Test source was updated while it was running; quit and reopen it" |
| The same for the host, seen by the test source | changed | refused: "refused GoobBar: it was updated while it was running; quit and reopen it" |
| A rebuild with changed code (first pass) | changed | refused |

So what matters isn't the file being replaced but the **code directory** changing. `SecCodeCheckValidity` on a running process compares the hash the process was started with against the file on disk. A file that is re-signed the same way, or rebuilt to identical bytes, still matches, because the signature's CMS blob (certificate, timestamp) isn't part of the code directory. Anything that changes the code, the signing options, the identifier or the entitlements gives a new hash, and the process is refused until it restarts. That is why the second review couldn't reproduce the refusal with a plain `codesign -f`.

**A reliable test** changes the code directory on purpose: re-sign the running program with an extra option (`--options runtime,library`), or rebuild it after a code change, then make the other side open a new connection. The contract could say "whose code changed on disk" instead of "whose file was replaced". Not tried: modifying the file in place (same inode) while it runs, which macOS may answer by killing the process when it next pages in code.

## Proposed: sound levels for visualisers (`levels`)

GoobBar's visualiser should only move with the real sound. The plugin (or the host) can't measure it honestly by itself: a Core Audio process tap needs the "Screen & System Audio Recording" permission, which would make the Touch Bar app ask to record everything the Mac plays, and it would still not know which player the levels belong to. The player already has the samples, so the smallest addition is for the source to send them.

- **Capability** `levels`: the source can send sound levels.
- **Subscribe** with `"topics": [..., "levels"]`; a source sends them **only while a consumer is subscribed to `levels` and the source is playing**, and stops (one last all-zero message, or simply nothing) when paused.
- **Event** `{"type": "levels", "at": 1764712345123, "bands": [0.0–1.0, …]}`: `at` is the Unix ms the levels belong to at the speaker (so a consumer can line them up with `outputLatency` the way it lines up lyrics), `bands` at most 64 numbers from low to high frequency, each 0–1 on a scale the source chooses to look right (e.g. dB from −60 to 0 mapped to 0–1). About 30 a second; a consumer must cope with fewer.
- **Never stored or forwarded** by consumers beyond showing them; not part of `getState`.
- Cost: 30 short lines a second only while someone is watching. GoobBar subscribes a source to `levels` only while one of its plugins subscribes to `media.levels`, and passes on only the latest to each plugin.

Built against GoobBar's test source (`levels` with 16 made-up bands at 30 a second) and the media plugin's visualiser. GoobMusic doesn't offer it yet (its player is mpv; mpv's `lavfi` `astats`/`showfreqs` filters or a tap on its PCM output are the likely ways), so the visualiser stays hidden with GoobMusic, as it should.

## The theme contract from Swift (for `theme.md`)

GoobBar reads `theme.json` as `contracts/theme.md` says, but **there is no Swift `paletteFromSeed`**, so a native app can't derive the same `accent-text` as the web apps. GoobBar approximates the dark `accent-text` in CIE LCh (seed's hue, chroma at most 62, lightness 72–85); it is close to HCT tone 80 but not the same colour. Either of these would make native apps exact: the writer of `theme.json` also writes the derived accents (`"derived": {"dark": {"accent-text": "#…"}, "light": {…}}`), or GoobKit ships a small Swift port of `paletteFromSeed`. The first is smaller and also serves matugen-style writers.

Also: when `source` is `wallpaper` and no app has written a `seed`, each app has to work out the wallpaper colour itself, and two apps will round differently. GoobBar uses its own approximation in that case and never writes the file.
