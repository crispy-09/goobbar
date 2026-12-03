# Feedback on GoobKit's media source contract

Found while building GoobBar's host (a consumer) and its test source against [`media-source.md`](../../GoobKit/contracts/media-source.md), protocol 1. GoobKit hasn't been changed; these are for whoever next works on the contract. Each says what happened and what the contract could say.

## Things that were tried and work (the contract says "not tried yet")

- **The App Group folder without a provisioning profile.** Programs signed with an *Apple Development* certificate (not Developer ID), not sandboxed, with `com.apple.security.application-groups = [<TeamID>.dev.goob]` and no profile, run normally on macOS 27.2.1 and can use the folder. Command-line tools work too (the test source is one).
- **Development signing satisfies check 2.** An Apple Development certificate's leaf has the team in `subject.OU`, and `anchor apple generic` accepts it, so the contract's requirement works for local development builds. The open point "Signing: … needs the apps signed with a Developer ID" can say that a development certificate of the same team is enough on the developer's own Mac.

## Wrong or missing

1. **The folder can't be created with mkdir.** Creating `~/Library/Group Containers/<TeamID>.dev.goob/run` directly fails with EPERM, even with the entitlement. `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` creates the container, after which `run/` can be made normally. The contract's "A process that creates the folder sets its mode" should say to get the container through that call first. (Swift: as above; Go: there is no equivalent outside Foundation, so a Go program on macOS needs a small cgo call or a helper.)

2. **Socket path length on macOS, concretely.** The path is `/Users/<user>/Library/Group Containers/<TeamID>.dev.goob/run/<id>.sock`, 62 bytes plus the user name plus the source id. With the 104-byte limit (103 plus the terminating zero), **user name + source id must stay within 41 bytes**. `dev.goob.testsource` (19) leaves 22 for the user name; a source id like `dev.goob.music.spotify-connect` leaves 11. The contract could fix a short socket name instead of `<id>.sock` (for example the first 12 hex digits of a hash of the id, with the full id in the descriptor), so the limit only depends on the user name.

3. **An updated app fails check 2 until it restarts.** `SecCodeCheckValidity` on a running process reads the program's file on disk. When the file is replaced while the program runs (a rebuild, an update installed in place), the running process no longer matches its file and every peer refuses it, with no error beyond "not one of the Goob apps". Seen with the test source after a rebuild. The contract should say: after updating itself a source or consumer must restart, and a refused connection whose peer is on the allowlist by name should be reported as "restart <app>" rather than as an impostor. (The same is true of GoobLink's private channel today.)

4. **Which consumer identifier.** The `hello` example uses `"consumer": {"id": "dev.goob.bar.media"}`. In GoobBar the **host** is the consumer (`dev.goob.bar`): it connects to sources once and carries their messages to the media plugin (see [plugin-protocol.md](plugin-protocol.md), "The media topic"), so the identifier a source must have on its consumer allowlist is `dev.goob.bar`, the host's signing identifier. The example and the allowlist in "What each party must do" could name `dev.goob.bar` and `dev.gooblink.mac`.

5. **A descriptor's `id` and the signature aren't tied together.** Check 2 proves the peer is one of the allowed *apps*; nothing says which *source ids* that app may serve. Any trusted Goob app could write a descriptor named `dev.goob.music`, and the user's per-source switch (keyed by id) would apply to it. Low risk while every source is first-party, but worth closing before third-party sources: the allowlist could map each identifier to the source ids it may serve, and the consumer could check `welcome.source.id` against the descriptor's `id` and that map.

6. **Development-only sources.** A test source needs to be on consumers' allowlists in development builds and off them in releases. GoobBar does this with a compile flag (`GOOB_TEST_SOURCE`, see `build.sh`). The contract could reserve an identifier for it (`dev.goob.testsource`) so every consumer treats it the same way.

7. **`protocol` in the descriptor is one number.** A source that speaks protocols 1 and 2 can only list one. GoobBar accepts a number or a list; the contract could make it `protocols: [1]`, matching `hello`.

8. **The user's first switch.** The contract says a consumer shows a source only once the user has switched it on. GoobBar has no settings window yet, so its first-party sources (`dev.goob.music`, and the test source in development builds) start switched on, and the menu bar menu can switch them off. Whether first-party sources may start on is worth stating in the contract, since every consumer will face the same first-run question.
