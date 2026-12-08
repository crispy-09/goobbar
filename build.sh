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
# Signing: GOOBBAR_SIGN_ID names a code-signing identity (SHA-1 or name). What it is decides the trust mode, printed
# in one line (docs/plugin-protocol.md, "Trust"):
#   team             the certificate carries an Apple developer Team ID (Apple Development, Developer ID): the
#                    programs get the App Group entitlement `<TeamID>.dev.goob` (the media sources' runtime folder);
#   own certificate  a certificate without a Team ID, such as one made in Keychain Access (README, "No Apple
#                    developer account?"): the programs trust what is signed with that same certificate, and get no
#                    entitlement (an App Group needs a Team ID);
#   ad hoc: nobody   no identity: everything is signed ad hoc, and ad hoc builds check nobody, so they connect to
#                    nothing (by design).
# The Team ID, or the certificate's SHA-1, is read from the identity at build time and never written into the
# repository. It is pinned into the plugin SDK (out-dir/GoobBarPin.swift, compiled with every SDK plugin): a plugin
# checks the host against it, whatever its own signature.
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

# the Team ID, or else the certificate, of the signing identity: sign a scratch copy of a tiny program once and
# read it back
TEAM=""; CERT=""
if [[ "$SIGN" != "-" ]]; then
  TMP=$(mktemp -d)
  echo 'print(0)' > "$TMP/p.swift"
  swiftc "$TMP/p.swift" -o "$TMP/probe" 2>/dev/null
  codesign --force -s "$SIGN" "$TMP/probe" 2>/dev/null || {
    rm -rf "$TMP"; echo "can't sign with GOOBBAR_SIGN_ID's identity: not found in your keychain, or not usable for code signing (security find-identity -p codesigning lists them; a certificate you made yourself shows there as not trusted, which is fine)" >&2; exit 1 }
  TEAM=$(codesign -dv "$TMP/probe" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  if [[ ! "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
    TEAM=""
    # no Team ID: the SHA-1 of the leaf certificate it was signed with (nothing: not a certificate identity)
    (cd "$TMP" && codesign -d --extract-certificates=cert "$TMP/probe" >/dev/null 2>&1) || true
    [[ -f "$TMP/cert0" ]] && CERT=$(shasum -a 1 "$TMP/cert0" | cut -c1-40)
    [[ "$CERT" =~ ^[0-9a-f]{40}$ ]] || CERT=""
  fi
  rm -rf "$TMP"
  [[ -n "$TEAM$CERT" ]] || { echo "GOOBBAR_SIGN_ID's identity signed without a certificate; use a certificate identity (README, \"No Apple developer account?\")" >&2; exit 1 }
fi
if [[ -n "$TEAM" ]]; then echo "trust mode: team (admits plugins and sources signed by the same team)"
elif [[ -n "$CERT" ]]; then echo "trust mode: own certificate (admits plugins and sources signed with this same certificate; no Apple team)"
else echo "trust mode: ad hoc: nobody (admits no plugin and no source, not even its own Now Playing)"; fi
PIN="$OUT/GoobBarPin.swift"
{
  echo "// Written by build.sh: how GoobBar is signed, pinned into the plugin SDK (a Team ID, or the SHA-1 of a"
  echo "// certificate without one; neither: an ad hoc build, so SDK plugins trust no host)."
  if [[ -n "$TEAM" ]]; then echo "let goobBarHostTeam: String? = \"$TEAM\""; else echo "let goobBarHostTeam: String? = nil"; fi
  if [[ -n "$CERT" ]]; then echo "let goobBarHostCertificate: String? = \"$CERT\""; else echo "let goobBarHostCertificate: String? = nil"; fi
} > "$PIN"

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
