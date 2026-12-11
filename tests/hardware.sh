#!/usr/bin/env bash
# tests/hardware.sh — vikix hardware, on a made-up /sys and /proc: the
# parts read; nothing kept is said and no fault; keep, then all there; a
# new kernel said; a touchpad gone, a device with no driver and a failed
# suspend each a fault with exit 1; a USB thing gone and a new device only
# said; a part that can't be read left out, never called gone; the
# doctor's one line each way; the walk with stand-ins for the sound
# programs (a brightness key pressed, a tone heard, a voice and a dead
# microphone, a lid closed and opened, a suspend refused) and what it
# keeps; tried, on another kernel; help, and vikix hardware handing over.
#
# Nothing of the machine's is read: VIKIX_SYS and VIKIX_PROC name the
# made-up trees, wpctl, pw-play and pw-record are stand-ins, no pointer is
# asked of X, and nothing is suspended.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME DISPLAY
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
pids=()
trap 'for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$t"' EXIT
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }
no() { ! "$@"; }

export HOME="$t/home" VIKIX_SYS="$t/sys" VIKIX_PROC="$t/proc" VIKIX_KERNEL=6.18.1_1
export VIKIX_HARDWARE_WAIT=2 VIKIX_HARDWARE_ANSWERS=1 VIKIX_HARDWARE_NO_POINTER=1
state="$HOME/.local/state/vikix/hardware"
s=$VIKIX_SYS p=$VIKIX_PROC
mkdir -p "$HOME" "$t/bin" "$s/class/backlight/panel0" "$s/class/power_supply/BAT0" "$s/class/power_supply/AC" \
         "$s/class/net/wlan0/wireless" "$s/class/net/lo" "$s/class/bluetooth/hci0" "$s/class/video4linux/video0" \
         "$s/power/suspend_stats" "$s/bus/pci/devices/0000:01:00.0" "$s/bus/pci/devices/0000:02:00.0" "$s/bus/pci/devices/0000:03:00.0" \
         "$s/drivers/iwlwifi" "$s/drivers/snd_hda_intel" "$p/asound" "$p/bus/input" "$p/acpi/button/lid/LID"
echo 255 > "$s/class/backlight/panel0/max_brightness"; echo 100 > "$s/class/backlight/panel0/brightness"
echo Battery > "$s/class/power_supply/BAT0/type"; echo Mains > "$s/class/power_supply/AC/type"
echo "Made-up camera" > "$s/class/video4linux/video0/name"
echo "[s2idle] deep" > "$s/power/mem_sleep"
echo 4 > "$s/power/suspend_stats/success"; echo 0 > "$s/power/suspend_stats/fail"
: > "$s/power/suspend_stats/last_failed_dev"; : > "$s/power/suspend_stats/last_failed_step"
pci() { echo "$2" > "$s/bus/pci/devices/$1/class"; echo 0x8086 > "$s/bus/pci/devices/$1/vendor"; echo "$3" > "$s/bus/pci/devices/$1/device"; }
pci 0000:01:00.0 0x028000 0x1111; ln -s "$s/drivers/iwlwifi" "$s/bus/pci/devices/0000:01:00.0/driver"
pci 0000:02:00.0 0x040300 0x2222; ln -s "$s/drivers/snd_hda_intel" "$s/bus/pci/devices/0000:02:00.0/driver"
pci 0000:03:00.0 0x060000 0x3333   # a bridge: no part of the report
printf ' 0 [Generic        ]: HDA-Intel - Made-up Audio\n                      Made-up Audio at 0xfe irq 1\n' > "$p/asound/cards"
echo "state:      open" > "$p/acpi/button/lid/LID/state"
inputs() {   # inputs NAME:BUS ... — the kernel's list of input devices
  local d; : > "$p/bus/input/devices"
  for d in "$@"; do printf 'I: Bus=%s Vendor=0001 Product=0001 Version=0001\nN: Name="%s"\nH: Handlers=event0\n\n' "${d##*:}" "${d%:*}" >> "$p/bus/input/devices"; done
}
inputs "Made-up keyboard:0011" "Made-up Touchpad:0018" "Lid Switch:0019" "Travel Mouse:0003" "Headset:0005"
# The sound server: a sink and a source by their descriptions, or no answer.
cat > "$t/bin/wpctl" <<W
#!/bin/sh
[ -e "$t/no-sound-server" ] && exit 1
case "\$2" in *SINK*) echo '  * node.description = "Made-up Speakers"' ;; *) echo '  * node.description = "Made-up Microphone"' ;; esac
W
chmod +x "$t/bin/wpctl"
export PATH="$t/bin:$PATH"
hw() { python3 "$here/bin/vikix-hardware" "$@" 2>&1; }
run() { out=$(hw "$@") && code=0 || code=$?; }

echo "--- the parts read, nothing kept yet"
run
check "nothing kept is no fault: $code: $out" test "$code" = 0
check "and is said with what to do" grep -q 'Nothing kept to compare with yet: vikix hardware keep' <<<"$out"
check "the kernel" grep -qx 'kernel 6.18.1_1' <<<"$out"
check "the touchpad among the input devices, the Bluetooth headset not: $out" grep -q 'input device: Made-up keyboard, Made-up Touchpad, Lid Switch, Travel Mouse$' <<<"$out"
check "sound out by the server's word" grep -q 'sound out: Made-up Speakers' <<<"$out"
check "the Wi-Fi with its driver" grep -q 'network (Wi-Fi) 8086:1111 at 0000:01:00.0: iwlwifi' <<<"$out"
check "a bridge is no part" no grep -q '3333' <<<"$out"
check "the sleep states as the kernel has them" grep -qF 'sleep: [s2idle] deep' <<<"$out"
check "the suspends counted" grep -q '4 went well, 0 failed' <<<"$out"
run doctor
check "the doctor's line: nothing kept, exit 0: $code: $out" test "$code" = 0 -a "$out" = "hardware: nothing kept to compare with yet (vikix hardware keep, when all of it works)"

echo "--- keep, then all there; a new kernel is said"
run keep
check "keep says what it kept: $out" grep -q '^kept: [0-9]* parts on kernel 6.18.1_1$' <<<"$out"
check "in the state folder" test -s "$state/kept.json"
run
check "all there: $code: $out" test "$code" = 0
check "said with the day" grep -q "All that was kept is there (kept $(date +%F) on kernel 6.18.1_1)" <<<"$out"
out=$(VIKIX_KERNEL=6.19.0_1 hw) && code=0 || code=$?
check "a new kernel with all there is no fault: $code" test "$code" = 0
check "and is said: $out" grep -q 'on kernel 6.18.1_1, and the kernel is 6.19.0_1 now' <<<"$out"
out=$(VIKIX_KERNEL=6.19.0_1 hw doctor)
check "the doctor's line names both kernels: $out" grep -q "the hardware is all there, as kept $(date +%F) (kernel 6.18.1_1 then, 6.19.0_1 now)" <<<"$out"

echo "--- a touchpad gone, a driver lost, a suspend failed: each a fault"
inputs "Made-up keyboard:0011" "Lid Switch:0019" "Travel Mouse:0003"
run
check "a part gone exits 1: $code" test "$code" = 1
check "named: $out" grep -q '^!! input device Made-up Touchpad is gone$' <<<"$out"
run doctor
check "the doctor's line says it and exits 1: $code: $out" test "$code" = 1 -a "$out" = "hardware: input device Made-up Touchpad is gone (vikix hardware)"
inputs "Made-up keyboard:0011" "Made-up Touchpad:0018" "Lid Switch:0019" "Travel Mouse:0003"
rm "$s/bus/pci/devices/0000:01:00.0/driver"
run
check "a device with no driver: $code: $out" grep -q '^!! driver network (Wi-Fi) 8086:1111 at 0000:01:00.0 has no driver now (it had iwlwifi)$' <<<"$out"
check "exits 1" test "$code" = 1
ln -s "$s/drivers/iwlwifi" "$s/bus/pci/devices/0000:01:00.0/driver"
echo 1 > "$s/power/suspend_stats/fail"; echo suspend_noirq > "$s/power/suspend_stats/last_failed_step"; echo 0000:01:00.0 > "$s/power/suspend_stats/last_failed_dev"
run
check "a failed suspend, with where: $code: $out" grep -q '^!! 1 suspend(s) failed since the machine started, the last at suspend_noirq 0000:01:00.0$' <<<"$out"
check "exits 1" test "$code" = 1
echo 0 > "$s/power/suspend_stats/fail"

echo "--- only said: a USB thing unplugged, a new device, another default output"
inputs "Made-up keyboard:0011" "Made-up Touchpad:0018" "Lid Switch:0019" "Pen:0018"
run
check "no fault: $code: $out" test "$code" = 0
check "the mouse may be unplugged" grep -q "input device Travel Mouse isn't there (USB: unplugged?)" <<<"$out"
check "the pen is new" grep -q 'input device Pen is new' <<<"$out"
run doctor
check "the doctor counts what changed: $out" grep -q '; 2 thing(s) changed (vikix hardware)$' <<<"$out"
inputs "Made-up keyboard:0011" "Made-up Touchpad:0018" "Lid Switch:0019" "Travel Mouse:0003"

echo "--- a part that can't be read is left out, never called gone"
: > "$t/no-sound-server"
run
check "no sound server: no fault: $code: $out" test "$code" = 0
check "said as not readable" grep -q 'sound out: not readable here' <<<"$out"
check "and not as gone" no grep -q 'Made-up Speakers' <<<"$out"
rm "$t/no-sound-server"
run --json
check "--json is data with the parts and what was kept: $code" python3 -c 'import json, sys; d = json.load(sys.stdin); assert d["kept"]["kernel"] == "6.18.1_1" and "Made-up Touchpad" in d["parts"]["input"] and d["faults"] == [], d' <<<"$out"

echo "--- the walk"
# pw-play notes it was asked; pw-record writes a second of a voice, or of nothing.
cat > "$t/bin/pw-play" <<W
#!/bin/sh
echo "played \$1" >> "$t/played"
W
cat > "$t/bin/pw-record" <<W
#!/usr/bin/env python3
import os, struct, sys, time, wave
loud = 0 if os.path.exists("$t/mic-dead") else 12000
with wave.open(sys.argv[-1], "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
    w.writeframes(struct.pack("<h", loud) * 8000)
time.sleep(30)
W
chmod +x "$t/bin/pw-play" "$t/bin/pw-record"
( sleep 0.8; echo 140 > "$s/class/backlight/panel0/brightness" ) & pids+=($!)
out=$(printf 'y\n' | hw try brightness sound mic) && code=0 || code=$?
check "brightness, a tone heard, a voice: all pass: $code: $out" test "$code" = 0
check "the key was seen" grep -q 'pass: panel0 went to 140' <<<"$out"
check "the tone was played" grep -q 'played .*tone.wav' "$t/played"
check "and heard, by ear" grep -q 'pass: by ear' <<<"$out"
check "the voice measured" grep -q 'pass: loudest 3[0-9]% of full' <<<"$out"
check "the count" grep -q '^3 passed, 0 failed, 0 skipped$' <<<"$out"
check "each answer kept with the kernel: $(cat "$state/tried.log")" test "$(grep -c $'\tpass\t.*\t6.18.1_1\t' "$state/tried.log")" = 3
check "no recording left behind" test -z "$(find "$t" /tmp -maxdepth 2 -name mic.wav -newer "$t/played" 2>/dev/null)"
: > "$t/mic-dead"
out=$(hw try mic brightness </dev/null) && code=0 || code=$?
check "a dead microphone and a key never pressed fail: $code: $out" test "$code" = 1
check "the microphone by its level" grep -q 'fail: loudest 0% of full' <<<"$out"
check "the brightness by where it stayed" grep -q 'fail: panel0 stayed at 140 for 2 s' <<<"$out"
check "the count names them" grep -q '^0 passed, 2 failed, 0 skipped: mic, brightness failed$' <<<"$out"
rm "$t/mic-dead"
( sleep 0.6; echo "state:      closed" > "$p/acpi/button/lid/LID/state"; sleep 0.8; echo "state:      open" > "$p/acpi/button/lid/LID/state" ) & pids+=($!)
out=$(hw try lid </dev/null) && code=0 || code=$?
check "the lid closed, then open: $code: $out" grep -q 'pass: closed, then open' <<<"$out"
: > "$t/suspended"
out=$(printf 'n\n' | VIKIX_SUSPEND="sh -c 'echo yes >> $t/suspended'" hw try suspend) && code=0 || code=$?
check "a suspend not wanted is skipped: $code: $out" grep -q 'skipped: not wanted' <<<"$out"
check "and nothing was asked to suspend" test ! -s "$t/suspended"
check "a skipped part is not kept as an answer" no grep -q '^suspend' "$state/tried.log"
out=$(printf 'y\n' | hw try touchpad) && code=0 || code=$?
check "the touchpad by eye, without a screen: $out" grep -q 'pass: by eye' <<<"$out"
out=$(hw try keyboard </dev/null) && code=0 || code=$?
check "a part it doesn't know is refused with the parts: $code: $out" grep -q 'no part keyboard (the parts: brightness, sound, mic, touchpad, lid, suspend)' <<<"$out"
out=$(VIKIX_HARDWARE_ANSWERS='' hw try sound </dev/null) && code=0 || code=$?
check "without a terminal the walk says so and plays nothing: $code: $out" grep -q 'run it in a terminal' <<<"$out"

echo "--- tried"
run tried
check "the last answer a part; a fail makes it exit 1: $code: $out" test "$code" = 1
check "the microphone's last answer is the dead one" grep -q '^mic        fail  .*loudest 0% of full$' <<<"$out"
check "the lid passed" grep -q '^lid        pass  .*closed, then open$' <<<"$out"
check "the suspend was never tried" grep -q '^suspend    not tried$' <<<"$out"
out=$(VIKIX_KERNEL=6.19.0_1 hw tried) || true
check "on another kernel it says which it was tried on: $out" grep -q '(on kernel 6.18.1_1; it is 6.19.0_1 now)' <<<"$out"
out=$(VIKIX_KERNEL=6.19.0_1 hw) || true
check "and the check says a walk is worth it again: $out" grep -q 'Tried on another kernel, worth a walk again: .*lid.*(vikix hardware try)' <<<"$out"

echo "--- help, a bad word, and vikix hardware"
run help
check "help prints the header: $out" grep -q '^vikix-hardware — is this machine' <<<"$out"
run mend
check "a bad word dies with the usage: $code: $out" test "$code" = 1
grep -q 'vikix hardware \[keep|try \[PART ...\]|tried|report|--json\]' <<<"$out" || { echo "FAIL: the usage: $out"; fail=1; }
out=$(bash "$here/bin/vikix" hardware help) && code=0 || code=$?
check "vikix hardware hands over to the script: $code: $out" grep -q '^vikix-hardware — ' <<<"$out"

[ "$fail" = 0 ] && echo "hardware: the parts read from a made-up machine, kept and compared (gone, no driver, a failed suspend; unplugged and new only said; unreadable left out), the doctor's line, the walk with stand-ins, tried"
exit "$fail"
