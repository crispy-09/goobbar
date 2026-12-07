#!/bin/zsh
# Tools/check.sh [build-dir]: the security and robustness checks from the review, run live against a second,
# preview-only host with its own folder (GOOBBAR_HOME), so it can run beside the GoobBar on the Touch Bar.
# Needs a development build with the test tools (`GOOBBAR_TEST_TOOLS=1 ./build.sh build/dev`). Prints PASS/FAIL per check and exits non-zero on a failure.
# Sections 4b, 16 and 21 take the keyboard for a moment (eight times, once and once) (a reply typed on the bar), and 4b brings
# Finder forward twice (and the app that was in front back after): don't type meanwhile.
# Leaves nothing behind: the host, the test source and the probes are stopped and the folder removed.
set -u
cd "${0:A:h}/.."
B="${1:-build/dev}"
[[ -x "$B/GoobBar.app/Contents/MacOS/GoobBar" && -x "$B/GoobProbeFirstParty" && -x "$B/GoobTestSource" ]] || { echo "build $B first (GOOBBAR_TEST_TOOLS=1 ./build.sh $B)"; exit 2 }
H=$(mktemp -d /tmp/goobbar-check.XXXXXX)          # short: a socket path is at most 104 bytes
CFG="$H/theme"; mkdir -p "$CFG"
export GOOBBAR_HOME="$H" GOOBBAR_SOCKET="$H/plugins.sock"
FAILS=0
pass() { print "PASS $*" }
fail() { print "FAIL $*"; FAILS=$((FAILS + 1)) }
expect() { if eval "$1"; then pass "$2"; else fail "$2"; fi }

HP=""; TP=""
cleanup() {
  [[ -n "$HP" ]] && kill "$HP" 2>/dev/null
  [[ -n "$TP" ]] && kill "$TP" 2>/dev/null
  pkill -f "$B/GoobProbe" 2>/dev/null
  sleep 0.5; rm -rf "$H"
}
trap cleanup EXIT

hook() {
  rm -f "$H/debug.out"; print -r -- "$*" > "$H/debug.cmd"; kill -HUP "$HP"
  for i in {1..150}; do [[ -f "$H/debug.out" ]] && break; sleep 0.02; done; sleep 0.02
  cat "$H/debug.out" 2>/dev/null
}
fds() { lsof -p "$HP" 2>/dev/null | wc -l | tr -d ' ' }
alive() { kill -0 "$HP" 2>/dev/null }
# waits for a line in a probe's log
waitfor() { for i in {1..700}; do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1 }

print '{"version":1,"source":"custom","custom":"#336699"}' > "$CFG/theme.json"
"$B/GoobTestSource" --quiet > "$H/ts.log" 2>&1 & TP=$!
GOOBBAR_PREVIEW=1 GOOB_CONFIG_DIR="$CFG" "$B/GoobBar.app/Contents/MacOS/GoobBar" > "$H/host.log" 2>&1 & HP=$!
sleep 5
alive || { echo "the host didn't start"; cat "$H/host.log"; exit 2 }

print "== 0: default grants: takeover and ask for GoobLink's plugins only"
d=$(hook dump)
expect "print -r -- \"\$d\" | grep '^dev.goob.bar.media greeted' | grep -v takeover | grep -vq '\"ask\"'" "the media plugin has neither takeover nor ask"
expect "print -r -- \"\$d\" | grep -q '^defaults dev.goob.bar.visualizer=.*' && ! print -r -- \"\$d\" | grep '^defaults dev.goob.bar.visualizer=' | grep -qE 'takeover|\"ask\"'" "nor has the visualiser"
expect "print -r -- \"\$d\" | grep '^defaults dev.goob.link.bar=' | grep takeover | grep -q '\"ask\"'" "GoobLink's bar plugin has both"
# the first-party probe is signed as the visualiser: the user's switches give it the two for the checks below
for g in takeover ask; do hook grant dev.goob.bar.visualizer $g on > /dev/null; done

print "== 1, 10, 8: fast path"
"$B/GoobProbeFirstParty" abuse fastpath > "$H/fp.log" 2>&1 &
PP=$!
if waitfor "$H/fp.log" SURFACE_REVOKE_NOW; then
  d=$(hook dump | grep '^dev.goob.bar.visualizer')
  shown=$(print -r -- "$d" | sed -n 's/.*framesShown=\([0-9]*\).*/\1/p'); co=$(print -r -- "$d" | sed -n 's/.*coalesced=\([0-9]*\).*/\1/p')
  print "frames shown $shown, coalesced $co"
  expect "(( shown <= 300 && co > 0 ))" "a frame flood is shown at display rate at most (4 s: $shown shown) and the rest coalesced"
  hook grant dev.goob.bar.visualizer surface off > /dev/null
fi
wait $PP
grep -E "PASS|FAIL|ftruncate|frames sent" "$H/fp.log"
FAILS=$((FAILS + $(grep -c '^[0-9]* FAIL' "$H/fp.log")))
expect "alive" "the host survived the fast-path attacks"
sent=$(sed -n 's/.*FRAMES_SENT \([0-9]*\).*/\1/p' "$H/fp.log")
print "frames sent: $sent in 4 s (the host shows at most 60 a second, the rest coalesced)"
hook grant dev.goob.bar.visualizer surface on > /dev/null

print "== 2: descriptors"
before=$(fds)
"$B/GoobProbeFirstParty" abuse fdflood > "$H/fd.log" 2>&1
grep -E "PASS|FAIL|sent" "$H/fd.log"
sleep 1
after=$(fds)
print "host descriptors before $before, after $after (1,500 sent)"
expect "(( after - before < 10 ))" "the host closed the descriptors it was sent"
expect "alive" "the host survived the descriptor flood"

print "== 3, 9: takeover and levels for a third-party plugin"
"$B/GoobProbe" abuse takeover > /dev/null 2>&1         # connects once to be listed as waiting
sleep 0.5
hook approve dev.goob.probe > /dev/null
for g in takeover ask topic:media; do hook grant dev.goob.probe $g on > /dev/null; done
"$B/GoobProbe" abuse takeover > "$H/to.log" 2>&1 &
PP=$!
sleep 3
d=$(hook dump)
expect "print -r -- \"\$d\" | grep -q 'takeover=dev.goob.probe .*guard=true guardLabel=Not signed by a developer · dev.goob.probe'" "the host draws ✕ and the plugin's signer and signed identifier during a third-party takeover, the signer first"
if waitfor "$H/to.log" HOLDING; then hook grant dev.goob.probe takeover off > /dev/null; fi
wait $PP
grep -E "PASS|FAIL|held" "$H/to.log"
FAILS=$((FAILS + $(grep -c '^[0-9]* FAIL' "$H/to.log")))
hook grant dev.goob.probe takeover on > /dev/null

print "== 4: ask"
"$B/GoobProbe" abuse ask > "$H/ask.log" 2>&1 &
PP=$!
if waitfor "$H/ask.log" ASKED; then
  d=$(hook dump)
  expect "print -r -- \"\$d\" | grep -q 'askOnBar=true typing=false key=false front=false askLabel=\"Not signed by a developer · dev.goob.probe: '" "the question waits on the bar, named from the signature, without taking the keyboard"
  sleep 1
  hook askdismiss > /dev/null
fi
wait $PP
grep -E "PASS|FAIL" "$H/ask.log"
FAILS=$((FAILS + $(grep -c '^[0-9]* FAIL' "$H/ask.log")))
# a question open when the grant is revoked goes
"$B/GoobProbe" abuse ask > /dev/null 2>&1 &   # (it asks; turned down below by the revoke; its own checks aren't counted)
PP=$!
sleep 12
hook grant dev.goob.probe ask off > /dev/null
sleep 0.5
expect "hook dump | grep -q 'asking=false askOnBar=false'" "revoking the ask grant takes the question away"
kill $PP 2>/dev/null
hook grant dev.goob.probe ask on > /dev/null

print "== 4b: a reply typed on the bar (takes the keyboard for a moment, eight times)"
state() { hook dump | grep '^takeover=' }
replybanner() { hook takeoverforget > /dev/null; hook askforget > /dev/null; "$1" banner normal 20 hold > "$H/rp.log" 2>&1 & RP=$!; waitfor "$H/rp.log" "takeover normal: true"; sleep 0.3 }
# a third-party plugin's own Reply button: its question still waits for the host's Reply
replybanner "$B/GoobProbe"
hook tap dev.goob.probe reply > /dev/null; sleep 0.8
d=$(state)
expect "print -r -- \"\$d\" | grep -q 'askOnBar=true typing=false key=false'" "a touch on a third-party plugin's own button doesn't move the keyboard"
expect "[[ \"\$(hook type stolen)\" == 'not typing' ]]" "and nothing can be typed yet"
hook askopen > /dev/null; sleep 0.7
d=$(state)
expect "print -r -- \"\$d\" | grep -q 'typing=true key=true front=true askLabel=\"Not signed by a developer · dev.goob.probe · '" "Reply on the bar: the line is typed on the bar under the plugin's signed name, the host's hidden window has the keyboard"
hook key escape > /dev/null; sleep 0.4
expect "grep -q 'answer: none' '$H/rp.log' && state | grep -q 'asking=false askOnBar=false typing=false key=false'" "Escape cancels and lets go of the keyboard"
kill $RP 2>/dev/null
# a first-party plugin: only a touch on the item its ask names (after) counts as the user's touch
replybannerx() { hook takeoverforget > /dev/null; hook askforget > /dev/null; "$B/GoobProbeFirstParty" banner normal 20 hold "$@" > "$H/rp.log" 2>&1 & RP=$!; waitfor "$H/rp.log" "takeover normal: true"; sleep 0.3 }
replybannerx noafter
hook finger 900 > /dev/null; sleep 0.8
expect "grep -q 'reply pressed' '$H/rp.log' && state | grep -q 'askOnBar=true typing=false key=false'" "a first-party ask that names no item waits for the host's Reply"
hook askdismiss > /dev/null; kill $RP 2>/dev/null
replybannerx askontap
hook finger 300 > /dev/null; sleep 0.8
expect "grep -q 'tapped, asking' '$H/rp.log' && state | grep -q 'askOnBar=true typing=false key=false'" "a first-party ask after a touch on another item than the one it names waits for the host's Reply"
hook askdismiss > /dev/null; kill $RP 2>/dev/null
replybanner "$B/GoobProbeFirstParty"
hook finger 900 > /dev/null; sleep 0.8
expect "state | grep -q 'typing=true key=true front=true'" "a first-party plugin's Reply button (named in the ask's after) goes straight to typing"
hook type "Hello thare" > /dev/null; hook key left > /dev/null; hook key left > /dev/null; hook key delete > /dev/null; hook type e > /dev/null
d=$(state)
expect "print -r -- \"\$d\" | grep -q 'typed=\"Hello there\" sel=9+0'" "keys sent to the hidden window are mirrored on the bar (typing, arrows, delete)"
hook type " and then a line long enough to run past the end of the field on the bar, word after word after word after word, until the caret would be out of sight" > /dev/null
d=$(state)
cx=$(print -r -- "$d" | sed -n 's/.*caretX=\([0-9]*\).*/\1/p'); sc=$(print -r -- "$d" | sed -n 's/.*scroll=\([0-9]*\).*/\1/p'); fw=$(print -r -- "$d" | sed -n 's/.* width=\([0-9]*\).*/\1/p')
expect "(( sc > 0 && cx > 0 && cx <= fw ))" "a long line scrolls and the caret stays in view (caret at $cx of $fw, scrolled $sc)"
hook key return > /dev/null; sleep 0.4
expect "grep -q 'answer: 16[0-9] bytes' '$H/rp.log' && state | grep -q 'asking=false askOnBar=false typing=false key=false .* typed=\"\"'" "Return sends the text, lets go of the keyboard and keeps nothing"
kill $RP 2>/dev/null
replybanner "$B/GoobProbeFirstParty"
hook finger 900 > /dev/null; sleep 0.8; hook type "not sent" > /dev/null
hook screens lock > /dev/null; sleep 0.4
expect "grep -q 'answer: none' '$H/rp.log' && state | grep -q 'asking=false askOnBar=false typing=false key=false'" "locking the screen ends typing (cancelled)"
hook screens unlock > /dev/null; sleep 0.4
kill $RP 2>/dev/null
# the display going to sleep, or the bar handed back (LyricsBar starting, Regular Touch Bar), ends typing too
replybanner "$B/GoobProbeFirstParty"
hook finger 900 > /dev/null; sleep 0.8; hook type "not sent" > /dev/null
hook screens sleep > /dev/null; sleep 0.4
expect "grep -q 'answer: none' '$H/rp.log' && state | grep -q 'asking=false askOnBar=false typing=false key=false'" "the display going to sleep ends typing (cancelled)"
hook screens wake > /dev/null; sleep 0.4
kill $RP 2>/dev/null
replybanner "$B/GoobProbeFirstParty"
hook finger 900 > /dev/null; sleep 0.8; hook type "not sent" > /dev/null
hook bar hide > /dev/null; sleep 0.4
expect "grep -q 'answer: none' '$H/rp.log' && state | grep -q 'asking=false askOnBar=false typing=false key=false'" "the bar handed back ends typing (cancelled)"
hook bar show > /dev/null; sleep 0.4
kill $RP 2>/dev/null
# ⌘Q and the other menu keys don't reach GoobBar's menu while a reply is typed; only the editing ones work
replybanner "$B/GoobProbeFirstParty"
hook finger 900 > /dev/null; sleep 0.8; hook type "kept" > /dev/null
hook key cmdq > /dev/null; hook key cmdcomma > /dev/null; hook key cmdw > /dev/null; sleep 0.5
expect "alive && state | grep -q 'typing=true key=true .*typed=\"kept\"' && ! hook dump | grep -q 'settingsOpen=true'" "⌘Q, ⌘, and ⌘W while typing are swallowed: GoobBar keeps running and the line keeps the keyboard"
hook key escape > /dev/null; sleep 0.4
kill $RP 2>/dev/null
# leaving for another app: typing ends, the catcher doesn't take the keyboard back, and the app chosen stays in front
# (Finder, brought forward by the hook as a click on it would; whatever was in front is brought back afterwards)
prev=$(hook front); print "in front before: $prev"
leave() {
  replybanner "$B/GoobProbeFirstParty"
  hook finger 900 > /dev/null
  for i in {1..40}; do state | grep -q 'key=true' && break; sleep 0.02; done
  sleep $1; hook askleave > /dev/null; sleep 1.5
}
leave 0
expect "grep -q 'answer: none' '$H/rp.log' && state | grep -q 'typing=false key=false' && [[ \$(hook front) == com.apple.finder ]]" "leaving within the first moment cancels and nothing takes the keyboard back"
kill $RP 2>/dev/null
[[ -n "$prev" && "$prev" != none && "$prev" != com.apple.finder ]] && open -b "$prev"; sleep 0.5
leave 1
expect "grep -q 'answer: none' '$H/rp.log' && state | grep -q 'typing=false key=false' && [[ \$(hook front) == com.apple.finder ]]" "leaving later cancels, and the app the user went to stays in front (the one before isn't brought back)"
kill $RP 2>/dev/null
[[ -n "$prev" && "$prev" != none && "$prev" != com.apple.finder ]] && open -b "$prev"; sleep 0.5
# the SDK waits for an answer as long as the host holds the question: asked for 2 s, held for the least, 10 s
hook takeoverforget > /dev/null; hook askforget > /dev/null
"$B/GoobProbeFirstParty" banner normal 20 hold ask short > "$H/rp.log" 2>&1 & RP=$!
waitfor "$H/rp.log" "takeover normal: true"; sleep 8; hook answer "hi" > /dev/null; sleep 0.5
expect "grep -q 'answer: 2 bytes' '$H/rp.log'" "an answer 8 s into a question asked for 2 s (held for 10) reaches the plugin through the SDK"
kill $RP 2>/dev/null
hook grant dev.goob.probe ask off > /dev/null

print "== 5: settings window"
# the page is loaded once it has drawn its panes (a first start of the web view can take a few seconds)
settingsup() { hook settings > /dev/null; for i in {1..40}; do [[ "$(hook settingsjs "document.body.textContent.includes('Touch Bar') ? 'up' : 'no'")" == up ]] && return 0; sleep 0.5; done; return 1 }
expect "settingsup" "the settings page loads"
hook settingsjs "location.href='https://example.com/'" > /dev/null; sleep 1
hook settingsjs "var f=document.createElement('iframe'); f.src='https://example.com/frame'; document.body.appendChild(f); 1" > /dev/null; sleep 1
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'setting',id:'dev.goob.bar.media',key:'evil',value:'x'})" > /dev/null
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'setting',id:'dev.goob.bar.media',key:'visualiser',value:'nonsense'})" > /dev/null
sleep 0.5
d=$(hook dump)
print -r -- "$d" | grep -o 'refusedNavigations=[0-9]* refusedMessages=[0-9]* url=[^ ]*'
expect "print -r -- \"\$d\" | grep -q 'url=settings.html'" "the page stayed the bundled one"
expect "print -r -- \"\$d\" | grep -qE 'refusedNavigations=[2-9]'" "navigation away and a frame to another file were refused"
expect "print -r -- \"\$d\" | grep -qE 'refusedMessages=[2-9]'" "an undeclared key and an invalid choice were refused"
expect "! grep -q evil '$H/config.json' 2>/dev/null" "nothing undeclared was stored"
expect "[[ \$(hook set media visualiser nonsense) == refused && \$(hook set media visualiser compact) == ok ]]" "the hook path checks values too"
hook set media visualiser behind > /dev/null

print "== 6, 9: lock screen; levels only while seen"
sleep 1
expect "hook dump | grep -q 'subscribed=.*levels'" "levels are asked for while the media plugin is shown"
hook screens lock > /dev/null; sleep 0.5
d=$(hook dump)
expect "print -r -- \"\$d\" | grep -q 'presented=false lockedAway=true'" "locking takes the bar down"
expect "! print -r -- \"\$d\" | grep -q 'subscribed=.*levels'" "and the sources stop computing levels"
hook screens wake > /dev/null; sleep 0.3
expect "hook dump | grep -q 'presented=false'" "the display waking behind the lock screen doesn't bring it back"
hook screens unlock > /dev/null; sleep 0.5
expect "hook dump | grep -q 'presented=true lockedAway=false'" "unlocking brings it back"

print "== 7: theme files"
expect "hook theme | grep -q '#336699'" "a normal theme file is read"
rm "$CFG/theme.json"; mkfifo "$CFG/theme.json"
t0=$(date +%s)
hook theme > /dev/null
expect "alive && (( \$(date +%s) - t0 < 3 ))" "a FIFO named theme.json doesn't hang the host"
rm "$CFG/theme.json"
head -c 5000000 /dev/zero | tr '\0' ' ' > "$H/big.json"; ln -s "$H/big.json" "$CFG/theme.json"
expect "hook theme | grep -q 'seed.: <null>\\|\"seed\": <null>\\|seed\": null\\|seed.: null'" "a symbolic link to 5 MB is not followed"
rm "$CFG/theme.json"
print '{"version":1,"source":"external"}' > "$CFG/theme.json"
print '{"version":1,"seed":"#123456","dark":{"accent-text":"#aabbcc","evil":"<script>","x":{"deep":1}},"light":{"accent":"#112233"},"extra":"payload"}' > "$CFG/external.json"
sleep 2.5
p=$(hook pagetheme)
print -r -- "$p" | grep -o '"external":{[^}]*}[^}]*}[^}]*}'
expect "print -r -- \"\$p\" | grep -q aabbcc && ! print -r -- \"\$p\" | grep -qE 'script|payload|deep'" "only checked colours reach the settings page"

print "== 11: adding and removing plugins (Add Plugin…, a drop, Remove)"
X="$H/x"; mkdir -p "$X/Empty.goobplugin"
ln -s /etc "$X/Link.goobplugin"
cp -R "$B/Probe.goobplugin" "$X/Tampered.goobplugin"; print x >> "$X/Tampered.goobplugin/Contents/MacOS/GoobProbe"
cp -R "$B/Probe.goobplugin" "$X/Out.goobplugin"; ln -s /etc/hosts "$X/Out.goobplugin/Contents/hosts"
expect "hook addplugin $B/GoobProbe | grep -q refused" "a program that isn't a .goobplugin is refused"
expect "hook addplugin $X/Empty.goobplugin | grep -q refused" "an empty bundle is refused"
expect "hook addplugin $X/Link.goobplugin | grep -q refused" "a bundle that is a symbolic link is refused"
expect "hook addplugin $X/Tampered.goobplugin | grep -q refused" "a bundle changed after signing is refused"
expect "hook addplugin $X/Out.goobplugin | grep -q refused" "a bundle with a link out of itself is refused"
expect "hook addplugin $B/GoobBar.app/Contents/PlugIns/Media.goobplugin | grep -q refused" "a copy of a built-in plugin is refused"
expect "[[ \$(ls -A $H/Plugins 2>/dev/null | wc -l) -eq 0 ]]" "nothing refused was left in Plugins/"
# the probe bundle under an id nothing above has approved
cp -R "$B/Probe.goobplugin" "$X/Weather.goobplugin"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.example.weather" "$X/Weather.goobplugin/Contents/Info.plist"
codesign --force --identifier dev.example.weather -s - "$X/Weather.goobplugin" 2>/dev/null
expect "hook addplugin $X/Weather.goobplugin | grep -q 'added dev.example.weather'" "a signed bundle is added as Plugins/<id>.goobplugin"
d=$(hook dump)
expect "print -r -- \"\$d\" | grep -q 'launcher dev.example.weather: Waiting' && ! grep -q 'dev.example.weather' $H/config.json" "an added third-party plugin waits to be allowed (nothing approved)"
hook approve dev.example.weather > /dev/null; sleep 1.5
expect "hook dump | grep -q 'launcher dev.example.weather: Running'" "allowed, it runs"
expect "[[ \$(stat -f %Lp $H/Plugins) == 700 ]] && [[ -z \$(find $H/Plugins/dev.example.weather.goobplugin -perm -g+w -o -perm -o+w) ]]" "Plugins/ is 0700 and nothing in an added bundle is writable by group or others"
# a program that others could change isn't started: made group-writable, then ended (the launcher would restart it)
chmod g+w $H/Plugins/dev.example.weather.goobplugin/Contents/MacOS/GoobProbe
WP=$(pgrep -f "$H/Plugins/dev.example.weather.goobplugin/Contents/MacOS/GoobProbe"); [[ -n "$WP" ]] && kill $WP; sleep 2.5
expect "hook dump | grep -q 'launcher dev.example.weather: Its program can be changed by others'" "an installed plugin whose program is group-writable isn't started again"
chmod g-w $H/Plugins/dev.example.weather.goobplugin/Contents/MacOS/GoobProbe
expect "[[ \$(hook removeplugin dev.goob.bar.media) == refused ]]" "a built-in plugin can't be removed"
expect "[[ \$(hook removeplugin dev.example.weather) == removed && ! -e $H/Plugins/dev.example.weather.goobplugin ]] && ! grep -q 'dev.example.weather' $H/config.json" "Remove deletes the copy, its approval and its settings"
sleep 3
expect "! pgrep -f '$H/Plugins/' > /dev/null" "and the removed plugin isn't running"

print "== 12: music without words shows a note (the media plugin with line-synced lyrics)"
# an intro before the first line, an empty line and a line that is only ♪ (GoobTestSource --breaks)
kill "$TP" 2>/dev/null; sleep 0.5
"$B/GoobTestSource" --quiet --breaks > "$H/ts.log" 2>&1 & TP=$!
# only the line's own lyrics count: a title card, or another source that is playing on this Mac taking the line for
# a moment (the media plugin follows the newest active one), is left out of the sequence
seen=""; last=""
for i in {1..90}; do
  t=$(hook dump | grep -m1 '^  text line' | sed -E 's/.*text="([^"]*)".*/\1/')
  case "$t" in ♪|"the first words after an intro"|"a second line"|"back after an empty line"|"back after a note line"|"") [[ "$t" != "$last" ]] && seen+="[$t]"; last="$t";; esac
  sleep 0.5
  [[ "$seen" == *"[back after a note line]"* ]] && break
done
expect "[[ '$seen' == *'[♪][the first words after an intro]'* ]]" "before the first line: ♪"
expect "[[ '$seen' == *'[a second line][♪][back after an empty line]'* ]]" "an empty line: ♪"
expect "[[ '$seen' == *'[back after an empty line][♪][back after a note line]'* ]]" "a line that is only ♪: ♪"
expect "[[ '$seen' != *'[]'* ]]" "the line is never blank while lyrics play"

print "== 13: the media region still takes touches after every way a takeover ends, and after a toast"
# `finger` finds its target the way a real touch does (the bar's hit test); `look` only says what it found
media() { [[ "$(hook finger 500 look)" == "dev.goob.bar.media "* && "$(hook finger 20 look)" == "dev.goob.bar.media "* ]] }
banner() { hook takeoverforget > /dev/null; "$B/GoobProbe" banner normal "$1" hold > "$H/bn.log" 2>&1 & BP=$!; waitfor "$H/bn.log" "takeover normal: true"; sleep 0.3 }
ended() { waitfor "$H/bn.log" "takeover ended: $1" || [[ -z "$1" ]]; sleep 0.4; kill $BP 2>/dev/null; wait $BP 2>/dev/null; sleep 0.3 }
hook grant dev.goob.probe toast on > /dev/null
expect "media" "before any takeover a touch reaches the media plugin"
hook toast "a toast" > /dev/null; sleep 0.4
expect "media" "during a toast"
sleep 3.5
expect "media" "after a toast"
banner 20
expect "[[ \"\$(hook finger 500 look)\" == 'dev.goob.probe t' ]]" "during a takeover a touch reaches the banner"
hook finger 500 > /dev/null; ended released; sleep 0.5        # the banner tapped: it gives the bar back and toasts
expect "media" "after a banner was tapped (released, then its toast)"
sleep 3
expect "media" "and after that toast is over"
banner 20; hook finger 960 > /dev/null; ended released
expect "media" "after the banner's Clear"
banner 20; hook takeoverclose > /dev/null; ended user
expect "media" "after ✕ (closed by the user)"
banner 2; ended timeout
expect "media" "after the time ran out"
banner 20
"$B/GoobProbeFirstParty" banner high 4 hold > "$H/bh.log" 2>&1 & FP=$!
waitfor "$H/bh.log" "takeover high: true"; waitfor "$H/bn.log" "takeover ended: preempted"; sleep 0.3
d=$(hook dump)
expect "print -r -- \"\$d\" | grep -q '^dev.goob.probe .*hidden=true' && print -r -- \"\$d\" | grep -q 'takeover=dev.goob.bar.visualizer'" "a banner that lost the bar to a higher priority is hidden"
waitfor "$H/bh.log" "takeover ended: timeout"; sleep 0.4
expect "media" "after a preempted banner and the one that took its place"
kill $FP 2>/dev/null; ended ""
banner 20; hook grant dev.goob.probe takeover off > /dev/null; ended revoked
hook grant dev.goob.probe takeover on > /dev/null
expect "media" "after the takeover grant was revoked"
banner 20; kill $BP; sleep 0.8
expect "media" "after the plugin holding the bar went away"
expect "hook dump | grep -q 'takeover=none .*guard=false'" "and nothing of a takeover is left on the bar"

print "== 14: the strip of buttons at the right end (brightness, volume, the media plugin's Library)"
strip() { hook dump | grep '^strip=' }
expect "strip | grep -q '^strip=brightness,volume,library expanded=false panel=none'" "brightness, volume and the media plugin's Library button are on the bar"
expect "[[ \"\$(hook finger 985 look)\" == 'strip library' && \"\$(hook finger 840 look)\" == 'strip brightness' && \"\$(hook finger 500 look)\" == 'dev.goob.bar.media '* ]]" "touches reach the strip's buttons, and the media plugin beside them"
hook finger 985 > /dev/null
expect "waitfor '$H/ts.log' 'asked for the window (show toggle): shown'" "Library asks the source for its window (show, toggle)"
hook finger 985 > /dev/null
expect "waitfor '$H/ts.log' 'asked for the window (show toggle): hidden'" "pressed again while the window is in front, it goes away"
hook set media library false > /dev/null; sleep 0.5
expect "strip | grep -q '^strip=brightness,volume expanded'" "the media plugin's Library Button switch takes it away"
hook set media library true > /dev/null; sleep 0.5
settingsup
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'stripButton',id:'siri',value:'more'})" > /dev/null
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'stripButton',id:'evil',value:'bar'})" > /dev/null
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'stripButton',id:'volume',value:'everywhere'})" > /dev/null
sleep 0.5
expect "strip | grep -q '^strip=more,brightness,volume,library expanded=false' && ! grep -q 'evil\|everywhere' '$H/config.json'" "the settings put a button behind ‹; an unknown button or place is refused"
expect "[[ \$(hook settingsjs \"document.body.textContent.includes('Regular Touch Bar') && document.body.textContent.includes('Behind') ? 'yes' : 'no'\") == yes ]]" "the settings page lists the strip's buttons"
hook strip tap more > /dev/null; sleep 0.2
expect "strip | grep -q '^strip=more,siri,brightness,volume,library expanded=true'" "‹ shows what is behind it"
hook strip tap brightness > /dev/null; sleep 0.2
expect "strip | grep -q '^strip=close,icon,slider expanded=false panel=brightness'" "a touch on Brightness opens its slider in the strip's place"
hook strip tap close > /dev/null; sleep 0.2
expect "strip | grep -q '^strip=more,brightness,volume,library expanded=false panel=none'" "✕ closes it"
hook takeoverforget > /dev/null
"$B/GoobProbe" banner normal 3 hold strip > "$H/sb.log" 2>&1 & SP=$!
waitfor "$H/sb.log" "takeover normal: true"; sleep 0.3
d=$(strip)
expect "grep -q 'stripButtons: error denied' '$H/sb.log' && ! print -r -- \"\$d\" | grep -q probe" "a third-party plugin gets no button in the strip"
expect "print -r -- \"\$d\" | grep -q 'hidden=true' && [[ \"\$(hook finger 985 look)\" != strip* ]]" "a takeover has the whole bar: the strip is hidden and takes no touches"
waitfor "$H/sb.log" "takeover ended: timeout"; sleep 0.4; kill $SP 2>/dev/null
hook takeoverforget > /dev/null
"$B/GoobProbeFirstParty" banner normal 2 hold strip > "$H/sb.log" 2>&1 & SP=$!
waitfor "$H/sb.log" "takeover ended: timeout"; sleep 0.4
expect "strip | grep -q '^strip=more,brightness,volume,library,probe expanded=false panel=none .*hidden=false'" "one of GoobBar's own plugins adds a button, after the system's"
kill $SP 2>/dev/null; sleep 0.8
expect "strip | grep -q '^strip=more,brightness,volume,library expanded'" "and it goes with the plugin"

print "== 15: the strip over the media plugin: the visualiser under it, ‹ narrowing the region without squeezing anything"
dmp() { hook dump }
expect "dmp | grep -q '^  surface viz frame=(-6.0, 0.0, 1000.0, 30.0)'" "the visualiser behind the line spans the whole bar, under the strip"
expect "[[ \"\$(hook finger 985 look)\" == 'strip library' && \"\$(hook finger 933 look)\" != dev.goob.bar.media* ]]" "the strip's buttons and the gaps between them take the touches there, not the picture beneath"
hook tap media art > /dev/null; sleep 0.4
d=$(dmp)
expect "! print -r -- \"\$d\" | grep -qE '^  group vol|^    button speed'" "the player's volume and speed are off in the controls by default"
hook set media controlsVolume true > /dev/null; hook set media controlsSpeed true > /dev/null; hook tap media art > /dev/null; hook tap media art > /dev/null; sleep 0.4
d=$(dmp)
expect "print -r -- \"\$d\" | grep -q '^  group vol' && print -r -- \"\$d\" | grep -q '^    button speed'" "switched on, they are there"
hook strip tap more > /dev/null
expect "[[ \"\$(hook finger 778 look)\" == 'strip siri' ]]" "a touch right after ‹ opened, mid-animation, lands on the button that is coming"
sleep 0.5
d=$(dmp)
expect "! print -r -- \"\$d\" | grep -q '^  group vol' && print -r -- \"\$d\" | grep -q '^    button upnext frame=([0-9.]*, 0.0, 44.0, 30.0)'" "with ‹ open the controls leave out the player's volume rather than squeeze the buttons"
expect "! print -r -- \"\$d\" | grep -E '^ +button ' | grep -vqE 'frame=\([0-9.]+, 0.0, (44|52)\.0, 30\.0\)'" "every button keeps its width"
hook strip tap more > /dev/null; hook tap media art > /dev/null; sleep 0.5
hook strip tap more > /dev/null; sleep 0.5
expect "dmp | grep -qE '^  text line .* label=\(0\.0, '" "with ‹ open the centred line starts at its item's left edge"
hook strip tap more > /dev/null; sleep 0.3
hook set media controlsVolume false > /dev/null; hook set media controlsSpeed false > /dev/null

print "== 16: a notification has the whole bar: banner, question, the toast after a reply, and the bar as it was afterwards"
before=$(hook dump | grep -E '^dev.goob.bar.media ' | sed -n 's/.* frame=\(([^)]*)\).*/\1/p'); sbefore=$(strip | sed -n 's/.* frame=\(([^)]*)\).*/\1/p')
hook takeoverforget > /dev/null; hook askforget > /dev/null
"$B/GoobProbeFirstParty" banner normal 20 hold > "$H/wb.log" 2>&1 & WP=$!
waitfor "$H/wb.log" "takeover normal: true"; sleep 0.4
expect "hook dump | grep -q '^dev.goob.bar.visualizer .*frame=(46.0, 0.0, 948.0, 30.0) hidden=false' && strip | grep -q 'hidden=true covered=true'" "a banner spans the bar from beside ✕ to the right edge, the strip hidden"
expect "[[ \"\$(hook finger 990 look)\" == 'dev.goob.bar.visualizer clear' ]]" "a touch where the strip was reaches the banner's button there"
hook finger 900 > /dev/null; sleep 0.8                 # Reply: the bar given back, the question typed on the bar
expect "hook dump | grep -q 'typing=true .* width=6[0-9][0-9]' && [[ \"\$(hook finger 990 look)\" != strip* ]]" "the reply line has the whole bar and the strip takes no touch under it"
hook answer "hello" > /dev/null; sleep 0.5          # answered: the probe confirms it with a toast, as GoobLink does
expect "strip | grep -q 'covered=true' && [[ \"\$(hook finger 990 look)\" != strip* ]]" "the toast after the answer has the whole bar too, the strip hidden"
sleep 2.4
after=$(hook dump | grep -E '^dev.goob.bar.media ' | sed -n 's/.* frame=\(([^)]*)\).*/\1/p'); safter=$(strip | sed -n 's/.* frame=\(([^)]*)\).*/\1/p')
expect "[[ '$before' == '$after' && '$sbefore' == '$safter' ]] && strip | grep -q 'hidden=false covered=false' && [[ \"\$(hook finger 985 look)\" == 'strip library' ]]" "afterwards the media region and the strip are as before ($after, strip $safter)"
kill $WP 2>/dev/null

print "== 17: the visualiser's sensitivity, and the media plugin while paused (title and artist by default)"
line() { hook dump | grep '^  text line' | sed 's/.*text="\([^"]*\)".*/\1/' }
for i in {1..60}; do [[ -n "$(line)" ]] && break; sleep 0.25; done          # the controls folded back to the line
expect "hook dump | grep '^settings' | head -1 | grep -q '\"vizSensitivity\": \"medium\"'" "Visualiser Sensitivity is Medium by default"
f1=$(hook dump | grep '^dev.goob.bar.media ' | sed -n 's/.*framesShown=\([0-9]*\).*/\1/p'); sleep 1
f2=$(hook dump | grep '^dev.goob.bar.media ' | sed -n 's/.*framesShown=\([0-9]*\).*/\1/p')
expect "(( f2 - f1 > 10 ))" "the visualiser still moves at Medium ($((f2 - f1)) frames in 1 s)"
expect "hook dump | grep '^settings' | head -1 | grep -q '\"paused\": \"title\"'" "While Paused is Title and Artist by default"
playing=$(line); hook tap media line > /dev/null; sleep 2.7; paused=$(line)
hook tap media line > /dev/null; sleep 0.6; resumed=$(line)
# (the title and artist are one line with three spaces between them; a lyric line has none)
expect "[[ \$paused == *'   '* && -n \$resumed && \$resumed != *'   '* || \$playing == *'   '* ]]" "paused, the line becomes the title and artist (\"$paused\"); played again, the lyric line comes back (\"$resumed\")"
hook set media paused lyrics > /dev/null; sleep 0.3
hook tap media line > /dev/null; sleep 2.7; kept=$(line); hook tap media line > /dev/null
expect "[[ \$kept != *'   '* || \$playing == *'   '* ]]" "a stored choice of The Line is kept (\"$kept\")"
hook set media paused title > /dev/null

print "== 18: the strip's brightness: the built-in display, never to black"
hook brightdry on > /dev/null
hook strip tap brightness > /dev/null; sleep 0.2; hook strip set 0 > /dev/null
expect "hook dump | grep -q ' brightness=0.05 '" "the slider at its left end sets 5 %, not 0"
hook strip tap close > /dev/null; sleep 0.2
hook strip slide brightness -1 > /dev/null
expect "hook dump | grep -q ' brightness=0.05 '" "a finger slid all the way down stops at 5 % too"
hook brightdry off > /dev/null
expect "hook dump | grep -q 'brightnessDisplay=builtin'" "brightness is the built-in display's (whichever display is the main one)"

print "== 19: the volume is kept off the main thread and follows changes made elsewhere"
# nudges the system volume by 2 % (as the keyboard's keys would) and puts it back
v0=$(osascript -e 'output volume of (get volume settings)' 2>/dev/null)
if [[ "$v0" == <-> ]]; then
  v1=$(( v0 >= 50 ? v0 - 2 : v0 + 2 ))
  osascript -e "set volume output volume $v1"; sleep 0.6
  got=$(hook dump | sed -n 's/.* volume=\([0-9.]*\) .*/\1/p')
  osascript -e "set volume output volume $v0"; sleep 0.6
  back=$(hook dump | sed -n 's/.* volume=\([0-9.]*\) .*/\1/p')
  expect "(( got * 100 > v1 - 1.5 && got * 100 < v1 + 1.5 && back * 100 > v0 - 1.5 && back * 100 < v0 + 1.5 ))" "a change of the system volume reaches the kept value at once (set $v1 %: $got; back to $v0 %: $back)"
else
  print "(no output volume to nudge: skipped)"
fi
expect "hook dump | grep -q 'audioOnMain=0'" "no Core Audio call was made on the main thread"

print "== 20: toasts: a third-party plugin's are named as its own, few, and never across the whole bar; none covers a takeover's guard"
hook grant dev.goob.probe toast on > /dev/null; hook takeoverforget > /dev/null
"$B/GoobProbe" abuse toast > "$H/ta.log" 2>&1; sleep 0.2
d=$(hook dump)
expect "grep -q 'TOASTS ok=2 busy=4' '$H/ta.log'" "six toasts at once from a third-party plugin: two shown, the rest turned down (busy)"
expect "print -r -- \"\$d\" | grep -q 'toast=\"Not signed by a developer · dev.goob.probe: toast 2\" toastShown=true wide=false'" "its toast is named from its signature (the signer first) and isn't across the whole bar, though it has no region of its own"
sleep 4.5
"$B/GoobProbe" banner normal 20 hold > "$H/tb.log" 2>&1 & TB=$!
waitfor "$H/tb.log" "takeover normal: true"; sleep 0.4
"$B/GoobProbeFirstParty" abuse toast > "$H/tf.log" 2>&1; sleep 0.2
d=$(hook dump | grep '^toast=')
tx=$(print -r -- "$d" | sed -n 's/.*toastFrame=(\([0-9.]*\),.*/\1/p'); gx=$(print -r -- "$d" | sed -n 's/.*guardFrame=(\([0-9.]*\), [0-9.]*, \([0-9.]*\),.*/\1 + \2/p')
expect "grep -q 'TOASTS ok=6 busy=0' '$H/tf.log'" "GoobBar's own plugins may show a few more"
expect "print -r -- \"\$d\" | grep -q 'toast=\"toast 6\" toastShown=true wide=false .*guardAbove=true' && (( tx >= $gx ))" "during a takeover even a first-party toast without a region stays beside the host's ✕ and signed name, drawn under them (toast at $tx, guard ends at $gx)"
kill $TB 2>/dev/null; sleep 4

print "== 21: a third-party plugin's question: gone sooner untouched, and a longer wait each time one is turned down (takes the keyboard once)"
qstate() { hook dump | grep '^takeover=' }
qleft() { qstate | sed -n 's/.*askLeft=\([0-9-]*\).*/\1/p' }
qbanner() { hook takeoverforget > /dev/null; "$B/GoobProbe" banner normal 30 hold ask > "$H/q.log" 2>&1 & QP=$!; waitfor "$H/q.log" "takeover normal: true"; sleep 0.5 }
hook grant dev.goob.probe ask on > /dev/null; hook askforget > /dev/null
qbanner
l=$(qleft)
expect "qstate | grep -q 'askOnBar=true' && (( l > 0 && l <= 20 ))" "asked for 120 s, a third-party question waits untouched on the bar for 20 s at most (${l} s left)"
hook askopen > /dev/null; sleep 0.7; l=$(qleft)
expect "qstate | grep -q 'typing=true' && (( l > 100 && l <= 120 ))" "once Reply is touched, the rest of its 120 s is for typing (${l} s left)"
hook key escape > /dev/null; sleep 0.4
q=$(hook askquiet dev.goob.probe clear)
expect "[[ \$q == 'strikes=1 quiet='(29|30) ]]" "turned down once: it waits 30 s ($q)"
kill $QP 2>/dev/null; sleep 0.3
qbanner; hook askdismiss > /dev/null; sleep 0.3
q=$(hook askquiet dev.goob.probe clear)
expect "[[ \$q == 'strikes=2 quiet='(59|60) ]]" "twice: 60 s ($q)"
kill $QP 2>/dev/null; sleep 0.3
qbanner
waitfor "$H/q.log" "answer: none"
q=$(hook askquiet dev.goob.probe)
expect "[[ \$q == 'strikes=3 quiet='(11[0-9]|120) ]]" "left untouched, it went after 20 s, and that counts too: 120 s ($q)"
kill $QP 2>/dev/null
hook askforget > /dev/null; hook grant dev.goob.probe ask off > /dev/null

print "== 22: the bar's background is taken back only by the plugin that offered it"
settingsup
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'background',value:'artwork'})" > /dev/null
for i in {1..40}; do hook dump | grep -q 'background=art|dev.goob.bar.media' && break; sleep 0.25; done
if hook dump | grep -q 'background=art|dev.goob.bar.media'; then
  "$B/GoobProbeFirstParty" abuse bgclear > "$H/bg.log" 2>&1; sleep 0.5
  expect "grep -q 'BGCLEAR error denied' '$H/bg.log' && hook dump | grep -q 'background=art|dev.goob.bar.media'" "another first-party plugin's background: null is refused and the cover stays"
else
  fail "the media plugin's cover didn't become the background (Album Art)"
fi
hook settingsjs "window.webkit.messageHandlers.goobbar.postMessage({type:'background',value:'wallpaper'})" > /dev/null

print "== 23: an item dropped from a region takes no touches while it fades out"
"$B/GoobProbe" leave > "$H/lv.log" 2>&1 & LP=$!
if waitfor "$H/lv.log" READY; then
  sleep 0.6
  rx=$(hook dump | grep '^dev.goob.probe greeted' | sed -n 's/.* frame=(\([0-9.]*\),.*/\1/p'); rx=${rx%.*}
  hook tap dev.goob.probe y > /dev/null             # the probe drops x at once; it fades for 0.22 s over y
  for i in {1..10}; do r=$(hook finger $((rx + 60)) look); [[ "$r" != 'dev.goob.probe x' ]] && break; done
  expect "[[ '$r' == 'dev.goob.probe y' ]]" "a touch where the dropped item is fading out reaches the item gliding in beneath ($r)"
else
  fail "the leave probe didn't start"
fi
kill $LP 2>/dev/null

print "== 24: requests to sources: only the contract's playback requests, show and playItems only from GoobBar's own plugins"
hook grant dev.goob.probe topic:media:command on > /dev/null
"$B/GoobProbe" abuse commands > "$H/cm.log" 2>&1
grep -E "PASS|FAIL" "$H/cm.log"; FAILS=$((FAILS + $(grep -c '^[0-9]* FAIL' "$H/cm.log")))
expect "grep -q 'ALL PASS' '$H/cm.log'" "a third-party plugin's show, playItems, devices and made-up requests are refused, getState passes"
"$B/GoobProbeFirstParty" abuse commands > "$H/cf.log" 2>&1
grep -E "PASS|FAIL" "$H/cf.log"; FAILS=$((FAILS + $(grep -c '^[0-9]* FAIL' "$H/cf.log")))
expect "grep -q 'ALL PASS' '$H/cf.log'" "GoobBar's own plugin still sends show (the Library button); devices is refused for it too"

print "== 25: a long identifier made to look like a GoobBar banner doesn't hide who signed it"
LI="$H/GoobLink.incoming-call.from-contact"; cp "$B/GoobProbe" "$LI"
codesign --force --identifier GoobLink.incoming-call.from-contact -s - "$LI" 2>/dev/null
"$LI" abuse toast > /dev/null 2>&1; sleep 0.3          # listed as waiting
hook approve GoobLink.incoming-call.from-contact > /dev/null
for g in toast takeover; do hook grant GoobLink.incoming-call.from-contact $g on > /dev/null; done
hook takeoverforget > /dev/null; sleep 4
"$LI" abuse toast > /dev/null 2>&1; sleep 0.2
d=$(hook dump | grep '^toast=')
expect "print -r -- \"\$d\" | grep -q 'toast=\"Not signed by a developer · GoobLink.incoming-call.from-contact: toast'" "its toast starts with the signer's mark, then the whole identifier where there is room"
sleep 4
"$LI" banner normal 10 hold > "$H/li.log" 2>&1 & LB=$!
if waitfor "$H/li.log" "takeover normal: true"; then
  sleep 0.4; d=$(hook dump)
  g=$(print -r -- "$d" | sed -n 's/.*guardLabel=\(.*\) asking=.*/\1/p')
  expect "[[ '$g' == 'Not signed by a developer · Goob'*'…'*'contact' ]]" "beside ✕ the mark is whole and the long identifier is shortened in the middle ($g)"
else
  fail "the long-id probe didn't take the bar"
fi
kill $LB 2>/dev/null; sleep 0.5

alive || fail "the host is still running at the end"
print
(( FAILS == 0 )) && print "ALL CHECKS PASSED" || print "$FAILS CHECK(S) FAILED"
exit $(( FAILS > 0 ))
