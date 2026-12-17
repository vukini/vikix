#!/usr/bin/env bash
# tests/bar.sh — what the bar shows and draws with: vikix-net labels the
# link (and hides a strong signal), vikix-bt shows Bluetooth only when it's
# on, vikix-dropbox counts what Dropbox has left to sync, and vikix-font
# gives StumpWM one font file, Iosevka when it can be had, a stand-in until
# then.
#
# nmcli, bluetoothctl, dropbox and the fonts are stand-ins in a made-up folder;
# nothing real is asked or written.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }

# --- vikix-net ------------------------------------------------------------------
mkdir -p "$t/bin"
# net SIGNAL [TYPE:STATE] — what vikix-net prints with this Wi-Fi signal
# (none: no Wi-Fi) and this wired state.
net() {
  cat > "$t/bin/nmcli" <<EOF
#!/bin/sh
case "\$*" in
  *"device wifi"*) echo "no:90:Neighbour"; [ "$1" = none ] || echo 'yes:$1:Cafe\\:Two' ;;
  *) echo "${2:-wifi:connected}" ;;
esac
EOF
  chmod +x "$t/bin/nmcli"
  PATH="$t/bin:$PATH" sh "$here/bin/vikix-net"
}
check "a strong signal should show only the name" test "$(net 80)" = "wifi Cafe:Two"
check "60% counts as strong" test "$(net 60)" = "wifi Cafe:Two"
check "a weak signal should show its strength" test "$(net 42)" = "wifi Cafe:Two 42%"
check "a cable should say wired" test "$(net none ethernet:connected)" = wired
check "nothing should say offline" test "$(net none ethernet:unavailable)" = offline
[ "$fail" = 0 ] && echo "bar: vikix-net labels Wi-Fi, and shows the signal only when it is weak"

# --- the Wi-Fi field's bars ---------------------------------------------------
# vikix-net-bars (modeline.lisp) draws "wifi VID" as three bars and the name,
# the bars the signal doesn't reach in the subtle colour: run in sbcl with the
# colour stood in. tests/tray.sh sees the field drawn in a real StumpWM.
if command -v sbcl >/dev/null; then
  lisp="$here/config/stumpwm/vikix/modeline.lisp"
  fns=$(awk '/^\(defparameter \*vikix-net-bars\*/,/^$/; /^\(defun vikix-net-bars/,/^$/' "$lisp")
  [ -n "$fns" ] || { echo "FAIL: vikix-net-bars isn't in modeline.lisp"; fail=1; }
  {
    echo '(defun vikix-colour (key) (declare (ignore key)) "#777777")'
    echo "$fns"
    echo '(dolist (net (list "wifi VID" "wifi My Net 42%" "wifi VID 12%" "wifi 100%" "wired" "offline" "wifi"))'
    echo '  (format t "~a => ~a~%" net (vikix-net-bars net)))'
  } > "$t/bars.lisp"
  bars=$(sbcl --script "$t/bars.lisp" 2>&1) || { echo "FAIL: vikix-net-bars failed to run: $bars"; fail=1; }
  dim='^(:push)^(:fg "#777777")'
  check "a strong signal should be three bars and the name: $bars" grep -qxF 'wifi VID => ▂▄▆ VID' <<< "$bars"
  check "a weak signal should dim the top bar and keep its figure" grep -qxF "wifi My Net 42% => ▂▄$dim▆^(:pop) My Net 42%" <<< "$bars"
  check "under 30% should light one bar" grep -qxF "wifi VID 12% => ▂$dim▄▆^(:pop) VID 12%" <<< "$bars"
  check "a name ending in % with no figure before it is a name" grep -qxF 'wifi 100% => ▂▄▆ 100%' <<< "$bars"
  check "a cable should stay a word" grep -qxF 'wired => wired' <<< "$bars"
  check "offline should stay a word" grep -qxF 'offline => offline' <<< "$bars"
  check "the bare word should be left as it is" grep -qxF 'wifi => wifi' <<< "$bars"
  [ "$fail" = 0 ] && echo "bar: the Wi-Fi field is three bars by the signal, and the name"
else
  echo "SKIP: no sbcl here: the Wi-Fi field's bars are skipped"
fi

# --- vikix-bt ---------------------------------------------------------------------
# bt POWERED DEVICES... — what vikix-bt prints when Bluetooth is on (yes) or
# off (no), with these devices connected, each "MAC NAME" or "MAC NAME BATTERY".
# POWERED "hang" is a bluetoothd that never answers.
bt() {
  local powered=$1; shift
  {
    echo '#!/bin/sh'
    [ "$powered" = hang ] && echo 'exec sleep 30'
    echo 'case "$1" in'
    echo "  show) echo 'Controller 00:11:22:33:44:55 (public)'; echo '	Powered: $powered' ;;"
    printf '  devices) '
    for d in "$@"; do printf "echo 'Device %s'; " "$(echo "$d" | cut -d'|' -f1)"; done
    echo ':;;'
    echo '  info) case "$2" in'
    for d in "$@"; do
      mac=$(echo "$d" | cut -d' ' -f1); pct=$(echo "$d" | cut -s -d'|' -f2)
      [ -n "$pct" ] && echo "    $mac) printf '\tBattery Percentage: 0x%x (%s)\n' $pct $pct ;;"
    done
    echo '  esac ;;'
    echo 'esac'
  } > "$t/bin/bluetoothctl"
  chmod +x "$t/bin/bluetoothctl"
  PATH="$t/bin:$PATH" sh "$here/bin/vikix-bt"
}
check "Bluetooth off should show nothing" test -z "$(bt no)"
check "on with nothing connected should say bt" test "$(bt yes)" = bt
check "a device with a battery should show its name and battery" \
  test "$(bt yes 'AA:BB:CC:DD:EE:01 WH-1000XM4|80')" = "bt WH-1000XM4 80%"
check "a second device should show as +1" \
  test "$(bt yes 'AA:BB:CC:DD:EE:01 Buds' 'AA:BB:CC:DD:EE:02 Mouse|40')" = "bt Buds +1"
check "a long name should be cut to 16 characters" \
  test "$(bt yes 'AA:BB:CC:DD:EE:01 A Very Long Headphone Name')" = "bt A Very Long Head"
start=$(date +%s)
check "a hung bluetoothd should show nothing" test -z "$(bt hang)"
check "a hung bluetoothd should not hold the bar up" test $(($(date +%s) - start)) -lt 6
[ "$fail" = 0 ] && echo "bar: vikix-bt shows Bluetooth when it's on, the device and its battery; nothing when off"

# --- vikix-dropbox ----------------------------------------------------------------
# dbx STATUS — what vikix-dropbox prints when `dropbox status` says STATUS
# (a literal \n between lines), with ~/.dropbox there. STATUS "hang" is a
# daemon that never answers.
mkdir -p "$t/home/.dropbox"
dbx() {
  if [ "$1" = hang ]; then
    printf '#!/bin/sh\nexec sleep 30\n' > "$t/bin/dropbox"
  else
    printf '#!/bin/sh\nprintf "%s\\n"\n' "$1" > "$t/bin/dropbox"
  fi
  chmod +x "$t/bin/dropbox"
  HOME="$t/home" PATH="$t/bin:$PATH" sh "$here/bin/vikix-dropbox"
}
check "up to date should show nothing" test -z "$(dbx 'Up to date')"
check "not running should say off" test "$(dbx "Dropbox isn't running!")" = "dbx off"
check "downloads should show what's left" \
  test "$(dbx 'Syncing 104,865 files • 2+ days\nDownloading 104,865 files (2,426 KB/sec, 2+ days)')" = "dbx ↓104,865"
check "both ways should show both" \
  test "$(dbx 'Syncing 5 files\nDownloading 2 files (1 KB/sec)\nUploading 1 file (3 KB/sec)')" = "dbx ↓2 ↑1"
check "syncing without a count should say sync" test "$(dbx 'Syncing "notes.txt"')" = "dbx sync"
check "paused should say so" test "$(dbx 'Syncing paused')" = "dbx paused"
check "a problem should show !" test "$(dbx "Can't sync \"x\" (access denied)")" = "dbx !"
check "starting should show dots" test "$(dbx 'Starting...')" = "dbx …"
start=$(date +%s)
check "a hung daemon should not say off" test "$(dbx hang)" = "dbx …"
check "a hung daemon should not hold the bar up" test $(($(date +%s) - start)) -lt 6
rm -r "$t/home/.dropbox"
check "never set up should show nothing" test -z "$(dbx "Dropbox isn't running!")"
rm "$t/bin/dropbox"
mkdir -p "$t/home/.dropbox"
check "no Dropbox should show nothing" test -z "$(HOME="$t/home" PATH="$t/bin" /bin/sh "$here/bin/vikix-dropbox")"
[ "$fail" = 0 ] && echo "bar: vikix-dropbox shows what's left to sync, off, paused or a problem; nothing when up to date"

# --- vikix-font -----------------------------------------------------------------
font() {
  VIKIX_FONT_DIR="$t/fonts" VIKIX_FONT_TTC="$t/Iosevka.ttc" \
    VIKIX_FONT_STANDIN="$t/Standin.ttf" sh "$here/bin/vikix-font" "$@"
}
echo standin > "$t/Standin.ttf"
out=$(font)
check "without Iosevka it should print wm.ttf" test "$out" = "$t/fonts/wm.ttf"
check "without Iosevka wm.ttf should link to the stand-in" test "$(readlink "$t/fonts/wm.ttf")" = "$t/Standin.ttf"
rm "$t/Standin.ttf"
if font >/dev/null 2>&1; then echo "FAIL: with no font at all vikix-font should fail"; fail=1; fi

# The real extraction, when this machine has Iosevka and fontTools.
if [ -r /usr/share/fonts/TTF/Iosevka.ttc ] && python3 -c 'import fontTools' 2>/dev/null; then
  ln -sfn /usr/share/fonts/TTF/Iosevka.ttc "$t/Iosevka.ttc"
  font >/dev/null
  check "wm.ttf should be a file of its own, not a link" test -f "$t/fonts/wm.ttf" -a ! -L "$t/fonts/wm.ttf"
  check "wm.ttf should be Iosevka Regular" python3 -c '
import sys; from fontTools.ttLib import TTFont
n = TTFont(sys.argv[1])["name"]
sys.exit(not (n.getDebugName(1) == "Iosevka" and n.getDebugName(2) == "Regular"))' "$t/fonts/wm.ttf"
  touch -d '2000-01-01 00:00 UTC' "$t/fonts/wm.ttf"
  font >/dev/null
  check "an existing wm.ttf should be kept, not made again" test "$(stat -c %Y "$t/fonts/wm.ttf")" = 946684800
  font --force >/dev/null
  check "--force should make wm.ttf again" test "$(stat -c %Y "$t/fonts/wm.ttf")" != 946684800
else
  echo "SKIP: no Iosevka or fontTools here: the extraction itself is skipped"
fi
[ "$fail" = 0 ] && echo "bar: vikix-font gives StumpWM Iosevka, or a stand-in until it is installed"
exit "$fail"
