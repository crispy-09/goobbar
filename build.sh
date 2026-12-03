#!/bin/zsh
# Builds GoobBar.app (the host, with the media plugin inside it) and GoobTestSource (a development tool).
#   ./build.sh [out-dir]          → out-dir (default build/)/GoobBar.app and GoobTestSource
# Signing: GOOBBAR_SIGN_ID names a code-signing identity (SHA-1 or name). Without one everything is signed ad hoc,
# and ad hoc builds check nobody, so they connect to nothing (by design: see docs/plugin-protocol.md, "Trust").
# All three programs get the App Group entitlement `<TeamID>.dev.goob` (the media sources' runtime folder); the
# Team ID is read from the identity's certificate at build time and never written into the repository.
# RELEASE=1 leaves the test source out of the host's list of known sources.
set -euo pipefail
cd "${0:A:h}"
OUT="${1:-build}"
SIGN="${GOOBBAR_SIGN_ID:--}"
mkdir -p "$OUT"
FLAGS=(-O -swift-version 5)
HOSTFLAGS=()
[[ "${RELEASE:-0}" == 1 ]] || HOSTFLAGS=(-D GOOB_TEST_SOURCE)
SHARED=(Shared/*.swift)

APP="$OUT/GoobBar.app"
NEW="$OUT/GoobBar.building.app"
rm -rf "$NEW"
PLUG="$NEW/Contents/PlugIns/Media.goobplugin"
mkdir -p "$NEW/Contents/MacOS" "$PLUG/Contents/MacOS"
cp Resources/Host-Info.plist "$NEW/Contents/Info.plist"
cp Resources/Media-Info.plist "$PLUG/Contents/Info.plist"

fail() { rm -rf "$NEW"; echo "build failed; $APP was left unchanged" >&2; exit 1 }
swiftc $FLAGS $HOSTFLAGS $SHARED Host/*.swift -o "$NEW/Contents/MacOS/GoobBar" || fail
swiftc $FLAGS $SHARED SDK/Swift/GoobBarPlugin.swift Plugins/Media/*.swift -o "$PLUG/Contents/MacOS/GoobBarMedia" || fail
swiftc $FLAGS $SHARED Tools/TestSource/*.swift -o "$OUT/GoobTestSource.new" || fail

ENT=()
if [[ "$SIGN" != "-" ]]; then
  # the Team ID: sign a scratch copy once and read it back
  TMP=$(mktemp -d)
  cp "$OUT/GoobTestSource.new" "$TMP/probe"
  codesign --force -s "$SIGN" "$TMP/probe" 2>/dev/null
  TEAM=$(codesign -dv "$TMP/probe" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  rm -rf "$TMP"
  if [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
    cat > "$OUT/goob.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.application-groups</key><array><string>$TEAM.dev.goob</string></array>
</dict></plist>
PLIST
    ENT=(--entitlements "$OUT/goob.entitlements")
  else
    echo "warning: no Team ID in that identity's certificate; nothing will connect" >&2
  fi
fi

codesign --force --options runtime --identifier dev.goob.bar.media -s "$SIGN" $ENT "$PLUG" >/dev/null
codesign --force --options runtime --identifier dev.goob.bar -s "$SIGN" $ENT "$NEW" >/dev/null
codesign --force --options runtime --identifier dev.goob.testsource -s "$SIGN" $ENT "$OUT/GoobTestSource.new" >/dev/null
rm -rf "$APP"; mv "$NEW" "$APP"
mv -f "$OUT/GoobTestSource.new" "$OUT/GoobTestSource"
echo "built: $APP and $OUT/GoobTestSource"
