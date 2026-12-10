#!/usr/bin/env bash
# tests/screens.sh — vikix-screens, against made-up xrandr and autorandr
# (no screen is plugged in a test): a new screen is laid out right of the
# laptop's at the largest size it shows at 50 Hz or more (a 4K screen on
# HDMI 1.4: 2560x1440 at 60, not 4K at 30), saved for next time, and said
# in a notification; screens with a saved layout are autorandr's, left
# alone; an unplug leaves the laptop's alone, without a notification;
# mirror takes the largest size every screen has; external and laptop
# turn the other off; called inside autorandr (its own hook), it does
# nothing; autorandr's hook and Super+Ctrl+p are in place.
set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export HOME="$t/home" XDG_CONFIG_HOME="$t/home/.config"
mkdir -p "$HOME/.local/state/vikix" "$t/bin"
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }

# The laptop's screen, and a Samsung M80C on HDMI 1.4 (4K only at 30 Hz).
cat > "$t/plugged" <<'X'
Screen 0: minimum 8 x 8, current 1920 x 1080, maximum 32767 x 32767
eDP1 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 310mm x 170mm
   1920x1080     60.05*+  59.93    48.03
   1680x1050     59.88
HDMI1 connected (normal left inverted right x axis y axis)
   3840x2160     30.00 +  25.00    24.00
   2560x1440     59.95
   1920x1080     60.00    50.00    59.94
   1280x720      60.00
DP1 disconnected (normal left inverted right x axis y axis)
X
# Unplugged: HDMI1 still on, its screen gone.
cat > "$t/unplugged" <<'X'
Screen 0: minimum 8 x 8, current 4480 x 1440, maximum 32767 x 32767
eDP1 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 310mm x 170mm
   1920x1080     60.05*+
HDMI1 disconnected 2560x1440+1920+0 (normal left inverted right x axis y axis) 0mm x 0mm
DP1 disconnected (normal left inverted right x axis y axis)
X
cp "$t/plugged" "$t/now"
cat > "$t/bin/xrandr" <<SH
#!/bin/sh
if [ "\$1" = --query ]; then cat "$t/now"; else echo "\$*" >> "$t/xrandr-calls"; fi
SH
cat > "$t/bin/autorandr" <<SH
#!/bin/sh
case "\$1" in
  --fingerprint) awk '/ connected/ {print \$1, "edid-" \$1}' "$t/now" ;;
  --save) mkdir -p "$XDG_CONFIG_HOME/autorandr/\$2"; awk '/ connected/ {print \$1, "edid-" \$1}' "$t/now" > "$XDG_CONFIG_HOME/autorandr/\$2/setup" ;;
esac
SH
printf '#!/bin/sh\necho "$*" >> %s/notes\n' "$t" > "$t/bin/notify-send"
chmod +x "$t/bin/"*
export PATH="$t/bin:$PATH"
sc() { python3 "$here/bin/vikix-screens" "$@"; }

# A new screen: extended right, at its best fast mode, saved, said.
sc auto
call=$(tail -1 "$t/xrandr-calls")
check "the laptop's screen at 0,0, primary: $call" grep -q -- '--output eDP1 --mode 1920x1080 --rate 60.05 --pos 0x0 --rotate normal --primary' <<<"$call"
check "the new one right of it, 2560x1440 at 60, not 4K at 30: $call" grep -q -- '--output HDMI1 --mode 2560x1440 --rate 59.95 --pos 1920x0' <<<"$call"
check "a screen not plugged in is off: $call" grep -q -- '--output DP1 --off' <<<"$call"
saved=$(ls "$XDG_CONFIG_HOME/autorandr")
check "the layout should be saved for these screens: $saved" grep -q '^auto-' <<<"$saved"
check "and said: $(cat "$t/notes" 2>/dev/null)" grep -q 'A screen: lit up' "$t/notes"

# The same screens again: a saved layout, autorandr's to put back.
: > "$t/xrandr-calls"
sc auto
check "with a saved layout, it should leave them to autorandr" test ! -s "$t/xrandr-calls"

# Inside autorandr (its own hook, called again by autorandr): nothing.
rm -rf "$XDG_CONFIG_HOME/autorandr"/auto-*
VIKIX_SCREENS_INSIDE=1 sc predetect
check "inside autorandr it should do nothing" test ! -s "$t/xrandr-calls"

# Unplugged: the laptop's alone, HDMI1 off, no notification.
cp "$t/unplugged" "$t/now"; : > "$t/notes"
sc auto
call=$(tail -1 "$t/xrandr-calls")
check "unplugged, the gone screen should be off: $call" grep -q -- '--output HDMI1 --off' <<<"$call"
check "and the laptop's on" grep -q -- '--output eDP1 --mode 1920x1080' <<<"$call"
check "no notification for the laptop alone" test ! -s "$t/notes"

# Three screens on, the laptop's logically far left: moving and ordering
# change only where each is, and the order is saved.
cat > "$t/three" <<'X'
Screen 0: minimum 8 x 8, current 6400 x 1600, maximum 32767 x 32767
eDP1 connected primary 2560x1600+0+0 (normal left inverted right x axis y axis) 288mm x 180mm
   2560x1600    180.00*+  60.00
HDMI1 connected 1920x1080+2560+0 (normal left inverted right x axis y axis) 309mm x 174mm
   1920x1080     60.00*+
DP2 connected 1080x1920+4480+0 left (normal left inverted right x axis y axis) 309mm x 174mm
   1920x1080     60.00*+
DP1 disconnected (normal left inverted right x axis y axis)
X
cp "$t/three" "$t/now"; : > "$t/xrandr-calls"; : > "$t/notes"
sc move left DP2 >/dev/null
check "move left: DP2 changes places with HDMI1, nothing else said: $(tail -1 "$t/xrandr-calls")" test "$(tail -1 "$t/xrandr-calls")" = "--output eDP1 --pos 0x0 --output DP2 --pos 2560x0 --output HDMI1 --pos 3640x0"
check "the order is said" grep -q "Left to right: the laptop's, DP2, HDMI1" "$t/notes"
sc move right --at 100,100 >/dev/null
check "move right, by a point on the screen: the laptop's past HDMI1, a turned screen by its width as it stands: $(tail -1 "$t/xrandr-calls")" test "$(tail -1 "$t/xrandr-calls")" = "--output HDMI1 --pos 0x0 --output eDP1 --pos 1920x0 --output DP2 --pos 4480x0"
: > "$t/xrandr-calls"
sc move left eDP1 >/dev/null
check "the one furthest left stays, and it is said" bash -c 'test ! -s "$1/xrandr-calls" && grep -q "already the one furthest left" "$1/notes"' _ "$t"
sc order DP2 eDP1 >/dev/null
check "order: the named ones first, the rest after: $(tail -1 "$t/xrandr-calls")" test "$(tail -1 "$t/xrandr-calls")" = "--output DP2 --pos 0x0 --output eDP1 --pos 1080x0 --output HDMI1 --pos 3640x0"
check "a screen that isn't on is refused" bash -c '! python3 "$1/bin/vikix-screens" order DP1 2>/dev/null' _ "$here"
check "and a move without a way" bash -c '! python3 "$1/bin/vikix-screens" move up 2>/dev/null' _ "$here"
check "the menu has both moves, for the screen in front" grep -q 'vikix-screens move left --at' "$here/config/stumpwm/vikix/commands.lisp"

# The menu's choices, plugged in.
cp "$t/plugged" "$t/now"
sc mirror >/dev/null
call=$(tail -1 "$t/xrandr-calls")
check "mirror: the largest size both have, both at 0,0: $call" bash -c 'grep -q -- "--output eDP1 --mode 1920x1080 --rate 60.05 --pos 0x0" <<<"$1" && grep -q -- "--output HDMI1 --mode 1920x1080 --rate 60.00 --pos 0x0" <<<"$1"' _ "$call"
sc external >/dev/null
call=$(tail -1 "$t/xrandr-calls")
check "external: the laptop's off, the other at 0,0, primary: $call" bash -c 'grep -q -- "--output eDP1 --off" <<<"$1" && grep -q -- "--output HDMI1 --mode 2560x1440 --rate 59.95 --pos 0x0 --rotate normal --primary" <<<"$1"' _ "$call"
sc laptop >/dev/null
call=$(tail -1 "$t/xrandr-calls")
check "laptop: the other off: $call" grep -q -- '--output HDMI1 --off' <<<"$call"

# In place: autorandr's hook, Super+Ctrl+p and the display key.
check "the hook should run vikix-screens predetect" grep -q 'vikix-screens" predetect' "$here/config/autorandr/predetect.d/vikix"
check "the hook should be executable" test -x "$here/config/autorandr/predetect.d/vikix"
check "40-config should link the hook" grep -q 'autorandr/predetect.d/vikix' "$here/install/40-config.sh"
check "Super+Ctrl+p should be the screens menu" grep -q ':run "vikix-screens-pick" :key "s-C-p"' "$here/config/stumpwm/vikix/registry.lisp"
check "and the laptop's display key" grep -q ':run "vikix-screens-pick" :key "XF86Display"' "$here/config/stumpwm/vikix/registry.lisp"
# The wallpaper is painted at the root window's size, so a screen that joins
# would stay black: the head refresh paints it again.
check "a change of screens should paint the wallpaper again" grep -A24 '^(defun vikix-screens-refresh' "$here/config/stumpwm/vikix/commands.lisp" | grep -q '(run-shell-command "vikix-wallpaper")'
# StumpWM writes the new heads before it gives each workspace a frame for
# them, so one that fails halfway leaves the rest short, and every change
# after fails there (2026-11-04): the workspaces are mended before a change,
# and a change that failed is tried once more, mended again, and written down.
check "the workspaces should be mended before a change" grep -A24 '^(defun vikix-screens-refresh' "$here/config/stumpwm/vikix/commands.lisp" | grep -q '(mended (vikix-screens-mend screen))'
check "a change that failed should be tried once more" test "$(grep -A24 '^(defun vikix-screens-refresh' "$here/config/stumpwm/vikix/commands.lisp" | grep -c '(head-force-refresh screen new)')" = 2
check "and written down" grep -A24 '^(defun vikix-screens-refresh' "$here/config/stumpwm/vikix/commands.lisp" | grep -q 'vikix-screens-report'
check "the mend itself is tried in a real StumpWM (tests/screens-mend.sh)" test -x "$here/tests/screens-mend.sh"

[ "$fail" = 0 ] && echo "screens: a new screen extended at its best fast mode and saved, a saved one left to autorandr, unplugged back to the laptop, mirror, one only, the hook, the keys, the wallpaper painted again and the workspaces mended"
exit "$fail"
