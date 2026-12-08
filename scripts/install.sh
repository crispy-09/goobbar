#!/bin/bash
# Builds GoobBar from this clone and installs it. macOS only.
#
#   scripts/install.sh [options]
#
#   --sign-id ID     the code-signing identity to sign with (name or SHA-1; see `security find-identity -p
#                    codesigning`). Instead of this option you can set GOOBBAR_SIGN_ID. Required unless --adhoc.
#                    No Apple developer account? Make your own certificate: README, "No Apple developer account?".
#   --adhoc          sign ad hoc (no identity). GoobBar then runs but shows no plugins: see below.
#   --system         install to /Applications/GoobBar.app instead of ~/Applications/GoobBar.app
#   --prefix DIR     install to DIR/GoobBar.app
#   --uninstall      remove the installed app (only the app; your settings and plugins stay, and their place is
#                    printed)
#   --saved          use the options of the last successful install from this clone (scripts/update.sh does)
#   -h, --help       this text
#
# Why a signing identity: GoobBar admits a plugin, and connects to a music player, only when the other program is
# signed the way GoobBar itself is (macOS code signatures, checked on every connection): by the same developer
# team, or, with a certificate that has no Team ID (one you made yourself in Keychain Access), with that same
# certificate. An ad hoc build has neither, so it trusts nobody: it runs, with at most the host's own buttons at
# the right end of the bar (brightness, volume, ...) and its settings window, but not even its built-in Now Playing
# plugin can connect, no music player can, and plugins can't be added. GoobBar has been run signed with an Apple
# Development certificate and with a self-signed one; a Developer ID one hasn't been tried. Music players (such as
# GoobMusic) and first-party plugins connect only when built and signed with the same team or the same certificate.
#
# Nothing is built over a running copy: the app is built in a temporary folder, and the install stops if the
# GoobBar at the destination is running (quit it from its menu bar item first). Nothing is ever stopped for you.
set -eu

die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }
note() { printf '%s\n' "$*"; }
warn() { printf '\nWARNING: %s\n\n' "$*" >&2; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }

REPO=$(cd "$(dirname "$0")/.." && pwd)
SAVED="$REPO/.install-options"
BUNDLE_ID=dev.goob.bar

DEST_DIR="$HOME/Applications"
ADHOC=0
UNINSTALL=0
USE_SAVED=0
SIGN_ID="${GOOBBAR_SIGN_ID:-}"
DEST_SET=""

while [ $# -gt 0 ]; do
  case "$1" in
    --sign-id) [ $# -ge 2 ] || die "--sign-id needs a value"; SIGN_ID=$2; shift ;;
    --sign-id=*) SIGN_ID=${1#--sign-id=} ;;
    --adhoc) ADHOC=1 ;;
    --system) DEST_DIR=/Applications; DEST_SET=system ;;
    --prefix) [ $# -ge 2 ] || die "--prefix needs a folder"; DEST_DIR=$2; DEST_SET=prefix; shift ;;
    --prefix=*) DEST_DIR=${1#--prefix=}; DEST_SET=prefix ;;
    --uninstall) UNINSTALL=1 ;;
    --saved) USE_SAVED=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done

# The options of the last install, as KEY=value lines (read, never sourced).
if [ "$USE_SAVED" = 1 ]; then
  [ -f "$SAVED" ] || die "no saved options in $SAVED: run scripts/install.sh with your options once first"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      DEST_DIR=*) DEST_DIR=${line#DEST_DIR=} ;;
      ADHOC=*) ADHOC=${line#ADHOC=} ;;
      SIGN_ID=*) [ -n "$SIGN_ID" ] || SIGN_ID=${line#SIGN_ID=} ;;
    esac
  done < "$SAVED"
fi

[ "$(uname -s)" = Darwin ] || die "GoobBar runs only on macOS (on a Mac with a Touch Bar)"
case "$DEST_DIR" in /*) ;; *) DEST_DIR="$(pwd)/$DEST_DIR" ;; esac
DEST="${DEST_DIR%/}/GoobBar.app"

# Whether a GoobBar (or its bundled plugin) runs from the given app bundle; prints the pids.
running_from() {
  local app=$1 pid path
  for pid in $(pgrep -x GoobBar 2>/dev/null; pgrep -x GoobBarMedia 2>/dev/null); do
    path=$(ps -o comm= -p "$pid" 2>/dev/null || true)
    case "$path" in "$app"/*) printf '%s ' "$pid" ;; esac
  done
}

refuse_if_running() {
  local pids
  pids=$(running_from "$1")
  if [ -n "$pids" ]; then
    die "GoobBar is running from $1 (process ${pids% }). Quit it first (its menu bar item → Quit GoobBar), then run this again. This script never stops it for you."
  fi
}

is_goobbar() {
  [ -f "$1/Contents/Info.plist" ] &&
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null)" = "$BUNDLE_ID" ]
}

where_data_lives() {
  note "Left in place (delete them yourself if you want them gone):"
  note "  ~/Library/Application Support/GoobBar/         settings (config.json) and Plugins/ (plugins you added)"
  note "  defaults domain dev.goob.bar.media             the Now Playing plugin's remembered source"
  note "                                                 (defaults delete dev.goob.bar.media)"
  note "  ~/Library/Group Containers/<TeamID>.dev.goob/   the suite theme and media sources' folder, shared with"
  note "  or ~/Library/Application Support/Goob/          the other Goob apps (the second for builds without a Team ID)"
  note "If Open at Login was on, check System Settings → General → Login Items."
}

# ---- uninstall ------------------------------------------------------------------------------------------------
if [ "$UNINSTALL" = 1 ]; then
  if [ -d "$DEST_DIR" ]; then DEST_DIR=$(cd "$DEST_DIR" && pwd -P); DEST="$DEST_DIR/GoobBar.app"; fi
  if [ ! -e "$DEST" ]; then
    note "Nothing to remove: there is no $DEST."
    note "(Installed elsewhere? Pass the same --system or --prefix as when installing.)"
    exit 0
  fi
  is_goobbar "$DEST" || die "$DEST isn't GoobBar (its bundle id isn't $BUNDLE_ID); not removing it"
  refuse_if_running "$DEST"
  rm -rf "$DEST"
  note "Removed $DEST."
  # forget the remembered options only when they are for this copy
  if [ -f "$SAVED" ] && grep -qxF "DEST_DIR=$DEST_DIR" "$SAVED"; then rm -f "$SAVED"; fi
  where_data_lives
  exit 0
fi

# ---- prerequisites --------------------------------------------------------------------------------------------
note "Checking what the build needs..."
os=$(sw_vers -productVersion)
[ "${os%%.*}" -ge 14 ] || die "macOS $os found; GoobBar needs macOS 14 or newer"
note "  macOS $os"

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  die "the Swift compiler wasn't found. Install the Xcode command line tools (xcode-select --install) or Xcode, then run this again."
fi
swift_version=$(xcrun swiftc --version 2>&1 | sed -n 's/.*Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)
note "  Swift ${swift_version:-(version not recognised)}"
case "$swift_version" in
  [6-9].*|[1-9][0-9].*) ;;
  *) warn "GoobBar has only been built with Swift 6.4 (it compiles in Swift 5 language mode). Swift ${swift_version:-of an unknown version} wasn't tried; if the build fails, update the command line tools." ;;
esac
xcrun --find clang >/dev/null 2>&1 || die "clang wasn't found (it comes with the Xcode command line tools)"
command -v codesign >/dev/null 2>&1 || die "codesign wasn't found"
command -v zsh >/dev/null 2>&1 || die "zsh wasn't found (build.sh is a zsh script)"
note "  Settings page: the copy committed in the repository is used (Node is only needed to rebuild it while developing)"

# A Touch Bar: TouchBarServer runs on Macs that have one; Apple Silicon models also show `dfr` nodes in the I/O
# registry. Neither found: GoobBar would have nowhere to show anything.
model=$(sysctl -n hw.model 2>/dev/null || echo unknown)
if pgrep -x TouchBarServer >/dev/null 2>&1 || ioreg -l -w0 2>/dev/null | grep -q -E '\+-o (dfr-drv|dispdfr)'; then
  note "  Touch Bar: found ($model)"
else
  warn "This Mac ($model) doesn't seem to have a Touch Bar. GoobBar shows everything on the Touch Bar and has no on-screen version, so it is of no use here. Installing anyway."
fi

# Signing
if [ "$ADHOC" = 1 ]; then
  SIGN_ID=""
  warn "Building ad hoc (--adhoc). This copy runs, with at most its own buttons at the right end of the bar and its settings window, but admits NO plugins, not even its built-in Now Playing plugin, connects to no music player, and can't add plugins. Its theme is read from the unsigned apps' folder. Build with a signing identity for a useful GoobBar."
elif [ -z "$SIGN_ID" ]; then
  cat >&2 <<'EOF'
install.sh: no signing identity.

GoobBar checks the code signature of everything that connects to it: its own Now Playing plugin, every other
plugin, and music players. They are admitted only when signed by the same developer team as GoobBar. An ad hoc
build has no team, so it admits nothing: no Now Playing, no lyrics, no plugins; at most the bar's own
brightness and volume buttons.

Pass your identity with --sign-id "<name or SHA-1>" (or set GOOBBAR_SIGN_ID). To list yours:
    security find-identity -p codesigning
(A certificate you made yourself shows there as "not trusted"; that is fine for signing.)
GoobBar has been run signed with an Apple Development certificate (Xcode → Settings → Accounts makes one)
and with a self-signed certificate; a Developer ID certificate hasn't been tried.
No Apple developer account? Make your own code-signing certificate in Keychain Access and sign every Goob
app with that same one: README.md, "No Apple developer account? Make your own signing certificate".
To build without one anyway, knowing it will show no plugins: --adhoc
EOF
  exit 1
fi

# The destination (its real path, so a running copy is recognised whatever links lead to it)
[ -d "$DEST_DIR" ] || mkdir -p "$DEST_DIR" 2>/dev/null || die "can't create $DEST_DIR"
DEST_DIR=$(cd "$DEST_DIR" && pwd -P); DEST="$DEST_DIR/GoobBar.app"
[ -w "$DEST_DIR" ] || die "$DEST_DIR isn't writable by you. Choose another place (--prefix), or make it writable; don't run this script with sudo (your signing identity is in your own keychain)."
if [ -e "$DEST" ]; then
  is_goobbar "$DEST" || die "$DEST exists and isn't GoobBar; move it away first"
  refuse_if_running "$DEST"
fi

# ---- build in a temporary folder ------------------------------------------------------------------------------
TMP=$(mktemp -d "${TMPDIR:-/tmp}/goobbar-install.XXXXXX")
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

note ""
note "Building a release copy in a temporary folder (this takes a minute)..."
if ! (cd "$REPO" && GOOBBAR_SIGN_ID="$SIGN_ID" RELEASE=1 GOOBBAR_TEST_TOOLS=0 GOOBBAR_SETTINGS_PAGE=committed \
      zsh ./build.sh "$TMP/out" >"$TMP/build.log" 2>&1); then
  cat "$TMP/build.log" >&2
  die "the build failed (output above). Nothing was installed."
fi
BUILT="$TMP/out/GoobBar.app"
[ -d "$BUILT" ] || { cat "$TMP/build.log" >&2; die "the build made no GoobBar.app"; }

# Which trust mode the build has: team (a Team ID in its certificate), own certificate (a certificate without
# one: it admits what is signed with the same certificate), or ad hoc (nobody).
team=$(codesign -dv "$BUILT" 2>&1 | sed -n 's/^TeamIdentifier=//p')
MODE=adhoc
case "$team" in
  [A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]) MODE=team ;;
  *) if [ -n "$(codesign -dvv "$BUILT" 2>&1 | sed -n 's/^Authority=//p')" ]; then MODE=cert; fi ;;
esac
if [ "$ADHOC" != 1 ] && [ "$MODE" = adhoc ]; then
  die "the identity you gave signed without a certificate, so GoobBar would admit no plugins. Use a certificate identity (README.md, \"No Apple developer account?\"), or --adhoc. Nothing was installed."
fi
case "$MODE" in
  team) note "Trust mode: team (admits plugins and music players signed by the same team)" ;;
  cert) note "Trust mode: own certificate (admits plugins and music players signed with this same certificate; sign every Goob app with it)" ;;
  *) note "Trust mode: ad hoc: nobody (admits no plugins and no music players)" ;;
esac
codesign --verify --deep --strict "$BUILT" || die "the built app's signature doesn't verify. Nothing was installed."

# ---- install --------------------------------------------------------------------------------------------------
# Checked again just before replacing: the app may have been opened during the build.
if [ -e "$DEST" ]; then refuse_if_running "$DEST"; fi
STAGE="$DEST_DIR/.GoobBar.installing.app"
rm -rf "$STAGE"
ditto "$BUILT" "$STAGE"
rm -rf "$DEST"
mv "$STAGE" "$DEST"
codesign --verify --deep --strict "$DEST" || die "the installed copy's signature doesn't verify"

# Remember the options for scripts/update.sh (a git-ignored file in this clone, readable only by you).
umask 077
{
  printf 'DEST_DIR=%s\n' "$DEST_DIR"
  printf 'ADHOC=%s\n' "$ADHOC"
  [ "$ADHOC" = 1 ] || printf 'SIGN_ID=%s\n' "$SIGN_ID"
  printf 'COMMIT=%s\n' "$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unknown)"
} > "$SAVED"

note ""
note "Installed $DEST"
case "$MODE" in
  team) note "  signed by team $team" ;;
  cert) note "  signed with your own certificate: plugins and music players signed with the same certificate connect" ;;
  *) note "  signed ad hoc: no plugins, no music players (see above)" ;;
esac
other=""
for pid in $(pgrep -x GoobBar 2>/dev/null); do other="$other $(ps -o comm= -p "$pid" 2>/dev/null)"; done
if [ -n "$other" ]; then
  note ""
  note "Another GoobBar is running:$other"
  note "Only one copy runs at a time (a second one quits at once), so quit that one before opening this one."
fi
note ""
note "Open it from Finder or with: open \"$DEST\""
note "Its settings: the \"g\" in the menu bar → Settings… (turn on Open at Login there to start it with your Mac)."
case "$DEST_SET" in
  system) again=" --system" ;;
  prefix) again=" --prefix \"$DEST_DIR\"" ;;
  *) if [ "$DEST_DIR" = "$HOME/Applications" ]; then again=""; else again=" --saved"; fi ;;
esac
note "To update later: scripts/update.sh. To remove: scripts/install.sh --uninstall$again"
