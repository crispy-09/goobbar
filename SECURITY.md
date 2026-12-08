# Security

## Reporting a problem

Please report security problems **privately**, through GitHub's private vulnerability reporting: on this repository's **Security** tab, choose **Report a vulnerability**. Don't open a public issue for them.

GoobBar is one person's hobby project. Reports are read, but there is no promised response time and no bounty.

## The trust model, in short

GoobBar runs plugins and talks to music players as separate programs over local Unix sockets. On every connection, before a message is read, both sides check that the other is the same macOS user and check the other's **running code signature** (by audit token): the host admits its own plugins and media sources only when they are signed by the same developer team as the host (or, for a build signed with a certificate that has no Team ID, such as one the user made in Keychain Access, with exactly the same certificate), and plugins check the host against a Team ID or certificate pinned in the SDK. A plugin from anyone else is admitted only after the user allows it in the settings window, which records its designated requirement (for an ad hoc plugin, its exact code), and it can then do only what its **grants** allow, each a switch the user controls; a third-party plugin starts with almost none. Everything a plugin or source sends is treated as data and cut to fixed limits. An ad hoc build of GoobBar trusts nobody. The full model, the grants and the limits are in [`docs/plugin-protocol.md`](docs/plugin-protocol.md) ("Trust", "Limits").

## Scope

In scope:

- A program that gets admitted as a plugin or media source it isn't, or gets more than its grants allow (a third-party plugin taking the whole bar, asking for typed input, reading what is playing, sending commands to a player without the grant).
- A plugin bundle that gets run, or added, without passing the checks described in `docs/plugin-protocol.md` (signature, layout, links, size), or a third-party plugin shown under a name that isn't its signer and identifier.
- Crashing, hanging or exhausting the host through the protocol, the fast drawing path (shared memory, descriptors), images, or the theme files.
- The settings window's page being made to load or run anything other than its own page, or its message bridge accepting what it shouldn't.
- Development-only features (debug hooks, `GOOBBAR_HOME`, `GOOB_CONFIG_DIR`, the test source) reachable in a `RELEASE=1` build.
- `scripts/install.sh` or `scripts/update.sh` doing something other than what they say (for example, writing outside the install destination and the clone).

Out of scope: attacks that need code already running as the same user and signed by the same team as GoobBar (or with the same certificate, for a build signed with the user's own certificate: anything that can use that key in the user's keychain can sign itself in; README, "No Apple developer account?") (the model draws its line there; see the known residual limit about starting a plugin by path in `docs/plugin-protocol.md`), problems in macOS's private Touch Bar calls themselves, and problems in Svelte, Lucide or GoobKit (report those to their projects; GoobKit's own policy is in its repository).
