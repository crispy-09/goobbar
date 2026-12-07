# Contributing

GoobBar is one person's hobby project, shared in case it is useful. Issues and pull requests are welcome, but there is **no promise of review time**, and changes that reopen settled design decisions (see `AGENTS.md`) are unlikely to be taken.

## Build and test

macOS with a Touch Bar, the Xcode command line tools, and a code-signing identity (an Apple Development certificate is what GoobBar has been run with). For the settings page, [GoobKit](https://github.com/crispy-09/goobkit) next to this clone with `npm install` run in it.

```sh
GOOBBAR_SIGN_ID="<identity>" GOOBBAR_TEST_TOOLS=1 ./build.sh build/dev   # a development copy, with the test tools
build/dev/GoobTestSource &                                               # a music source with made-up songs
GOOBBAR_HOME=/tmp/goobbar-dev GOOBBAR_PREVIEW=1 build/dev/GoobBar.app/Contents/MacOS/GoobBar
                                                                          # the bar in a window, your Touch Bar untouched
Tools/check.sh build/dev                                                  # the security checks: must be all PASS
```

Stop what you started by its process id, not by name: `pkill -x GoobBar` would also quit the GoobBar on your Touch Bar. Delete `build/dev` when you are done; its test tools are signed with your identity.

## What matters

- **Plugins stay separate programs**, and every connection stays checked. Don't loosen a signature check, a grant or a limit to make something work.
- **Every feature gets its own switch**, in the settings pane it belongs to.
- **The settings page uses GoobKit's tokens and components only**; one look, icons in one colour.
- **Protocol changes** update `docs/plugin-protocol.md` and the Swift SDK in the same pull request.
- **Documents are edited in place**: the README says how things are now; add new quirks to "Quirks and limits".
- **Say how you tested**: preview window or the real Touch Bar, hooks or a finger, which macOS. "It builds" is not "it works".
- **No personal data** in code, tests, screenshots or commit messages; use the test source's songs and the black background for screenshots.
- New third-party code needs a licence that allows redistribution and an entry in `THIRD_PARTY.md`.

By contributing you agree that your contribution is licensed under the MIT licence in `LICENSE`.
