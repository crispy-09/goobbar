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

## Still open in the revised contract

1. **What `revision` does in `playQueueItem`.** The table says `revision` is "the queue revision the consumer saw", but the only rule given is that the source replies `stale` when `index` no longer holds `itemId`. Taken literally, an older revision with the item still in place isn't stale, so `revision` has no effect. The test source follows the literal rule. The contract could either drop the field or say that a different revision is always `stale`.
2. **The restart message's `<Name>` on the source side.** Check 2 runs before `hello`, so a source refusing a consumer has only the signing identifier, not `consumer.name`. The test source reports "refused dev.goob.bar: it was updated while it was running; quit and reopen it". The consumer side uses the descriptor's `name`. The contract could say that a source names the consumer by its identifier.
3. **Names shown before any check.** "GoobBar needs updating to use <name>" and the restart message use the descriptor's `name`, which any program running as the user can write. It is plain text and capped at 100 bytes, so it can't do harm beyond a misleading label, but the contract could say to show the id as well, or to trust the name only after `welcome`.
4. **"What has been tried" is out of date.** It still lists as untried the hashed file names, `protocols` in the descriptor, check 3, the restart message, and `getQueue`, `playQueueItem` and `playItems` at a source. GoobBar has now run all of these on macOS 27.2.1 with development signing, as listed in GoobBar's README ("Trust and stability", "Queue and hand-over at the test source"). Still untried: a consumer using the queue or `playItems`, and check 3's "doesn't match its signature" path (every allowed program serves only its own id, so nothing reaches it).
