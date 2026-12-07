#!/bin/sh
# One command that builds GoobBar from source and installs it. Run it again later and it updates: it fetches what
# is new, and rebuilds and reinstalls only if something changed.
#
#   curl -fsSL https://raw.githubusercontent.com/crispy-09/goobbar/master/scripts/get.sh | sh
#
# or, from a checkout:  scripts/get.sh
#
# GoobBar needs a code-signing identity (GOOBBAR_SIGN_ID in the environment, or --sign-id), or --adhoc for a build
# that shows no plugins: `scripts/install.sh --help` says why. macOS with a Touch Bar only.
#
# Piped like the first line, it keeps the source in ~/.local/share/goob/src (set GOOB_SRC to choose another
# folder). Run from a checkout, it uses that checkout. Anything after the command is passed to scripts/install.sh
# (--sign-id, --adhoc, --system, --prefix), is remembered for later runs, and makes it install again even when
# nothing is new:
#
#   curl -fsSL .../scripts/get.sh | sh -s -- --sign-id "Apple Development: you (TEAMID)"
#
# It never deletes settings or data, and it won't replace the app while it is running: quit it first.
set -eu

APP="GoobBar"
REPO="goobbar"
BASE="${GOOB_REPO_BASE:-https://github.com/crispy-09}"

say() { printf '%s\n' "$*"; }
die() { printf 'get.sh: %s\n' "$*" >&2; exit 1; }
command -v git >/dev/null 2>&1 || die "git is needed (macOS: xcode-select --install; Linux: your package manager)."

# Where the source lives: this checkout when run from one, else the shared source folder.
here=""
case "$0" in
  */get.sh) d=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd) || d=""
            if [ -n "$d" ] && [ -d "$d/.git" ] && [ -f "$d/scripts/install.sh" ]; then here="$d"; fi ;;
esac
if [ -n "$here" ]; then
  app_dir="$here"
else
  src="${GOOB_SRC:-$HOME/.local/share/goob/src}"
  mkdir -p "$src"
  app_dir="$src/$APP"
fi
stamp="$(dirname "$app_dir")/.$REPO.installed"

# Clone what is missing, fast-forward what is there. Local changes or a diverged branch stop here, untouched.
sync() {
  dir="$1"; repo="$2"
  if [ -d "$dir/.git" ]; then
    if [ -n "$(git -C "$dir" status --porcelain)" ]; then die "$dir has local changes; commit or stash them, then run this again."; fi
    say "Fetching $repo..."
    git -C "$dir" pull --ff-only --quiet || die "$dir can't be fast-forwarded (its branch has diverged); sort that out by hand."
  elif [ -e "$dir" ]; then
    die "$dir exists but is not a git checkout."
  else
    say "Getting $repo..."
    git clone --quiet "$BASE/$repo.git" "$dir"
  fi
}
sync "$app_dir" "$REPO"

now="$(git -C "$app_dir" rev-parse HEAD)"
if [ "$#" -eq 0 ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$now" ]; then
  say "$APP is already up to date."
  exit 0
fi

# Install options are remembered, so an update installs to the same place as before.
if [ "$#" -gt 0 ]; then
  : > "$stamp.options"
  for o in "$@"; do printf '%s\n' "$o" >> "$stamp.options"; done
elif [ -f "$stamp.options" ]; then
  while IFS= read -r o; do set -- "$@" "$o"; done < "$stamp.options"
fi

if [ -f "$stamp" ]; then say "Updating $APP..."; else say "Building and installing $APP (the first build takes a few minutes)..."; fi
( cd "$app_dir" && ./scripts/install.sh "$@" )
printf '%s\n' "$now" > "$stamp"
say "Done. Run this again any time to update."
