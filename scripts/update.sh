#!/bin/bash
# Updates GoobBar from this clone: pulls the newest commits (fast-forward only), then builds and installs them with
# the options of your last scripts/install.sh run (remembered in .install-options, git-ignored).
#
#   scripts/update.sh            pull, and reinstall if anything new arrived (or the last install didn't finish)
#   scripts/update.sh --rebuild  reinstall even when nothing new arrived
#   scripts/update.sh --help
#
# It never stops a running GoobBar: quit it first (its menu bar item → Quit GoobBar), then open it again afterwards.
set -eu

die() { printf 'update.sh: %s\n' "$*" >&2; exit 1; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }

REBUILD=0
for arg in "$@"; do
  case "$arg" in
    --rebuild) REBUILD=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $arg (see --help)" ;;
  esac
done

REPO=$(cd "$(dirname "$0")/.." && pwd)
SAVED="$REPO/.install-options"
cd "$REPO"

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$REPO isn't a git clone; update by cloning again"
[ -f "$SAVED" ] || die "GoobBar hasn't been installed from this clone yet: run scripts/install.sh first (its options are then remembered)"

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  git status --short --untracked-files=no >&2
  die "this clone has local changes (above). Commit or stash them (git stash), then run this again. Nothing was changed."
fi
branch=$(git symbolic-ref --quiet --short HEAD) || die "this clone isn't on a branch (detached HEAD); check out the main branch first"
git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1 ||
  die "the branch $branch has no upstream to pull from (git branch --set-upstream-to=origin/$branch)"

before=$(git rev-parse HEAD)
echo "Pulling $branch..."
if ! git pull --ff-only; then
  die "git couldn't fast-forward: your branch and the remote's have diverged (you have commits the remote doesn't). Nothing was installed. Look with 'git log --oneline --graph --all', then rebase or reset your branch yourself."
fi
after=$(git rev-parse HEAD)

installed=$(sed -n 's/^COMMIT=//p' "$SAVED" | head -1)
if [ "$after" = "$installed" ] && [ "$REBUILD" = 0 ]; then
  echo "Already up to date: the installed GoobBar is built from $(git log -1 --format='%h %s' "$after")."
  exit 0
fi
if [ "$before" != "$after" ]; then
  echo "New:"; git log --oneline "$before..$after"
fi
echo
"$REPO/scripts/install.sh" --saved
echo
echo "Updated. Open GoobBar again to use the new version (a copy that was running had to be quit first)."
