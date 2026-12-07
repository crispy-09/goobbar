#!/bin/zsh
# Builds GoobBar.app (the host, with the media plugin inside it) and the development tools (Tools/).
#   ./build.sh [out-dir]          → out-dir (default build/)/GoobBar.app (development build, with the debug hooks),
#                                   GoobProbe and Probe.goobplugin (both ad hoc: a plugin from another developer)
#   GOOBBAR_TEST_TOOLS=1 ./build.sh [out-dir]
#                                 → also GoobTestSource, GoobProbeFirstParty and GoobProbeConsumer, which are signed
#                                   with GOOBBAR_SIGN_ID's identity (as dev.goob.testsource, as GoobBar's own plugin
#                                   dev.goob.bar.visualizer, and as the host dev.goob.bar with the App Group): only
#                                   when asked for, and best built into a scratch out-dir and deleted after testing
#   RELEASE=1 ./build.sh          → GoobBar.app only (never any tool; with GOOBBAR_TEST_TOOLS=1 it refuses)
#   GOOBBAR_SETTINGS_PAGE=committed  → use the committed Settings/settings.html instead of rebuilding it
# The output goes only to out-dir (default build/): build another copy elsewhere rather than over a running one.
# Signing: GOOBBAR_SIGN_ID names a code-signing identity (SHA-1 or name). Without one everything is signed ad hoc,
# and ad hoc builds check nobody, so they connect to nothing (by design: see docs/plugin-protocol.md, "Trust").
# All three programs get the App Group entitlement `<TeamID>.dev.goob` (the media sources' runtime folder); the
# Team ID is read from the identity's certificate at build time and never written into the repository.
# The same Team ID is pinned into the plugin SDK (out-dir/GoobBarPin.swift, compiled with every SDK plugin): a
# plugin checks the host against it, whatever its own signature.
# RELEASE=1 leaves the test source out of the host's list of known sources and the debug hooks out of the host,
# and builds no tools (no test source, no probes).
set -euo pipefail
cd "${0:A:h}"
if [[ "${RELEASE:-0}" == 1 && "${GOOBBAR_TEST_TOOLS:-0}" == 1 ]]; then
  echo "RELEASE=1 never builds the test tools; leave out GOOBBAR_TEST_TOOLS=1" >&2; exit 1
fi
OUT="${1:-build}"
SIGN="${GOOBBAR_SIGN_ID:--}"
mkdir -p "$OUT"
FLAGS=(-O -swift-version 5)
HOSTFLAGS=()
[[ "${RELEASE:-0}" == 1 ]] || HOSTFLAGS=(-D GOOB_TEST_SOURCE -D GOOB_DEBUG_HOOKS)
SHARED=(Shared/*.swift)

# the Team ID of the signing identity: sign a scratch copy of a tiny program once and read it back
TEAM=""
if [[ "$SIGN" != "-" ]]; then
  TMP=$(mktemp -d)
  echo 'print(0)' > "$TMP/p.swift"
  swiftc "$TMP/p.swift" -o "$TMP/probe" 2>/dev/null
  codesign --force -s "$SIGN" "$TMP/probe" 2>/dev/null || {
    rm -rf "$TMP"; echo "can't sign with GOOBBAR_SIGN_ID's identity: not found in your keychain, or not usable for code signing (security find-identity -v -p codesigning)" >&2; exit 1 }
  TEAM=$(codesign -dv "$TMP/probe" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  rm -rf "$TMP"
  [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || { echo "warning: no Team ID in that identity's certificate; nothing will connect" >&2; TEAM="" }
fi
PIN="$OUT/GoobBarPin.swift"
if [[ -n "$TEAM" ]]; then
  echo "// Written by build.sh: the Team ID GoobBar is signed with, pinned into the plugin SDK.
let goobBarHostTeam: String? = \"$TEAM\"" > "$PIN"
else
  echo "// Written by build.sh: no Team ID (ad hoc build), so SDK plugins trust no host.
let goobBarHostTeam: String? = nil" > "$PIN"
fi

APP="$OUT/GoobBar.app"
NEW="$OUT/GoobBar.building.app"
rm -rf "$NEW"
PLUG="$NEW/Contents/PlugIns/Media.goobplugin"
mkdir -p "$NEW/Contents/MacOS" "$PLUG/Contents/MacOS"
cp Resources/Host-Info.plist "$NEW/Contents/Info.plist"
cp Resources/Media-Info.plist "$PLUG/Contents/Info.plist"
# the settings window's page (the shared web UI, Settings/): rebuilt when node and GoobKit's packages are here,
# else the copy in the repository is used; GOOBBAR_SETTINGS_PAGE=committed always uses the committed copy and
# leaves the working tree untouched (scripts/install.sh does this)
mkdir -p "$NEW/Contents/Resources"
if [[ "${GOOBBAR_SETTINGS_PAGE:-}" != committed ]] && command -v node >/dev/null && [[ -d ../GoobKit/node_modules/vite ]]; then node Settings/build.mjs >/dev/null || { rm -rf "$NEW"; echo "settings page build failed" >&2; exit 1 }; fi
cp Settings/settings.html "$NEW/Contents/Resources/settings.html"
cp Resources/MenuBarIcon.png "$NEW/Contents/Resources/MenuBarIcon.png"
cp Resources/AppIcon.icns "$NEW/Contents/Resources/AppIcon.icns"   # drawn by GoobKit's tools/icons/make.py
cp -R licenses "$NEW/Contents/Resources/licenses"   # the licences of the third-party code in settings.html

fail() { rm -rf "$NEW"; echo "build failed; $APP was left unchanged" >&2; exit 1 }
clang -O2 -c Host/CShim/goobshm.c -o "$OUT/goobshm.o" || fail
swiftc $FLAGS $HOSTFLAGS $SHARED Host/*.swift -import-objc-header Host/CShim/goobshm.h "$OUT/goobshm.o" -o "$NEW/Contents/MacOS/GoobBar" || fail
swiftc $FLAGS $SHARED SDK/Swift/GoobBarPlugin.swift "$PIN" Plugins/Media/*.swift -o "$PLUG/Contents/MacOS/GoobBarMedia" || fail
TOOLS=0; SIGNED_TOOLS=0
if [[ "${RELEASE:-0}" != 1 ]]; then
  swiftc $FLAGS $SHARED SDK/Swift/GoobBarPlugin.swift "$PIN" Tools/Probe/*.swift -o "$OUT/GoobProbe.new" || fail
  TOOLS=1
  if [[ "${GOOBBAR_TEST_TOOLS:-0}" == 1 ]]; then
    swiftc $FLAGS $SHARED Tools/TestSource/*.swift -o "$OUT/GoobTestSource.new" || fail
    SIGNED_TOOLS=1
  fi
fi

ENT=()
if [[ -n "$TEAM" ]]; then
    cat > "$OUT/goob.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.application-groups</key><array><string>$TEAM.dev.goob</string></array>
</dict></plist>
PLIST
    ENT=(--entitlements "$OUT/goob.entitlements")
fi

codesign --force --options runtime --identifier dev.goob.bar.media -s "$SIGN" $ENT "$PLUG" >/dev/null
codesign --force --options runtime --identifier dev.goob.bar -s "$SIGN" $ENT "$NEW" >/dev/null
if [[ $SIGNED_TOOLS == 1 ]]; then
  # signed with the identity, only when asked for (GOOBBAR_TEST_TOOLS=1): the test source, and the probe with the
  # team's identity under a first-party id nothing else uses yet (so the host admits it with every grant, for the
  # hostile tests) and as a media source consumer (the host's identifier, with the App Group, for the test source's
  # checks)
  codesign --force --options runtime --identifier dev.goob.testsource -s "$SIGN" $ENT "$OUT/GoobTestSource.new" >/dev/null
  cp "$OUT/GoobProbe.new" "$OUT/GoobProbeFirstParty"
  cp "$OUT/GoobProbe.new" "$OUT/GoobProbeConsumer"
  codesign --force --options runtime --identifier dev.goob.bar.visualizer -s "$SIGN" "$OUT/GoobProbeFirstParty" >/dev/null
  codesign --force --options runtime --identifier dev.goob.bar -s "$SIGN" $ENT "$OUT/GoobProbeConsumer" >/dev/null
  mv -f "$OUT/GoobTestSource.new" "$OUT/GoobTestSource"
fi
if [[ $TOOLS == 1 ]]; then
  # the probe ad hoc, as a third-party plugin
  codesign --force --identifier dev.goob.probe -s - "$OUT/GoobProbe.new" >/dev/null
  # and as a plugin bundle from another developer (ad hoc), for "Add Plugin…" and Remove
  PB="$OUT/Probe.goobplugin"; rm -rf "$PB"; mkdir -p "$PB/Contents/MacOS"
  cp "$OUT/GoobProbe.new" "$PB/Contents/MacOS/GoobProbe"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string dev.goob.probe" -c "Add :CFBundleName string Probe" \
    -c "Add :CFBundleExecutable string GoobProbe" -c "Add :CFBundlePackageType string BNDL" "$PB/Contents/Info.plist" >/dev/null
  codesign --force --identifier dev.goob.probe -s - "$PB" >/dev/null
  mv -f "$OUT/GoobProbe.new" "$OUT/GoobProbe"
fi
rm -rf "$APP"; mv "$NEW" "$APP"
echo "built: $APP$([[ $TOOLS == 1 ]] && echo ", $OUT/GoobProbe, $OUT/Probe.goobplugin")$([[ $SIGNED_TOOLS == 1 ]] && echo ", $OUT/GoobTestSource, $OUT/GoobProbeFirstParty, $OUT/GoobProbeConsumer")"
if [[ $SIGNED_TOOLS == 0 ]]; then
  # tools signed with the identity by an earlier build are left alone, but named, so they can be deleted
  OLD=()
  for f in GoobTestSource GoobProbeFirstParty GoobProbeConsumer; do [[ -e "$OUT/$f" ]] && OLD+=("$OUT/$f"); done
  if (( ${#OLD} )); then echo "note: test tools signed with your identity by an earlier build are still here (delete them when done): ${OLD[*]}" >&2; fi
fi
