#!/usr/bin/env bash
# tests/confine.sh — an agent held to its desk by the kernel (lib/confine.py,
# vikix agent --confine), with the real bubblewrap, a made-up home with
# things worth hiding in it, a project with two desks, and a stand-in claude
# that tries each thing. No network, no screen, no real login.
#
#   What holds: the desk is written and a commit lands on its branch;
#   the project's own folder, another desk, the home, the repository's
#   config and hooks, the desk's .git file and the worktree's pointer are
#   not; nor are Claude Code's settings and skills, by writing or by putting
#   another file in their place, while its login can be renewed; ~/.claude.json
#   is a copy, and the cache a layer that goes; keys, SSH, the browser and
#   Swank's password are empty; a socket in the runtime folder or /tmp isn't
#   there; another process's environment can't be read; no new privileges;
#   the test slots and the office's records are the real ones.
#   The settings: confine= on or off, anything else an error; confine_write
#   opens a folder, never the home, the repository's folder or a hidden one;
#   confine_hide hides one. Refused: a folder that is no desk, a link among
#   Claude Code's settings, no bubblewrap. Where it can't be set up the
#   agent never starts. The launcher (bin/vikix-agent): --confine is Claude
#   Code's alone, confine=on makes it the rule at a desk and nowhere else,
#   --no-confine sets it aside, and the agent is told. The office says which
#   agent the kernel holds, by what it sees. Notifications come through the
#   proxy and nothing else does (with dbus-daemon and xdg-dbus-proxy).

set -euo pipefail
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
unset DISPLAY XDG_STATE_HOME XDG_CONFIG_HOME VIKIX_BWRAP VIKIX_DBUS_PROXY DBUS_SESSION_BUS_ADDRESS XAUTHORITY GIT_CONFIG_COUNT
here=$(cd "$(dirname "$0")/.." && pwd)
command -v bwrap >/dev/null || { echo "(confine needs bubblewrap; skipped here)"; exit 0; }
# Some systems (Ubuntu's AppArmor, GitHub's runners) let no user make a
# namespace; the sandbox can't be there, and saying so is all there is.
bwrap --ro-bind / / true 2>/dev/null || { echo "(confine: this machine lets bubblewrap make no namespace; skipped here)"; exit 0; }
# Not under /tmp: the sandbox has a /tmp of its own, where a refusal would prove nothing.
mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}"
t=$(mktemp -d -p "${XDG_CACHE_HOME:-$HOME/.cache}" vikix-confine-test.XXXXXX); t=$(readlink -f "$t")
bus_pid='' names=()
clean() { kill ${bus_pid:+"$bus_pid"} "${names[@]}" 2>/dev/null || true; rm -rf "$t"; }
trap clean EXIT
export HOME="$t/home" XDG_RUNTIME_DIR="$t/run" VIKIX_RECORDS_DB="$t/records.db" VIKIX_TESTER=0
mkdir -p "$HOME"/{.config/vikix/secrets,.config/chromium,.ssh,.local/bin,.local/state/vikix,.cache/vikix/fasl,.claude/{skills,projects},notes,open} "$t/src"
mkdir -m 700 "$XDG_RUNTIME_DIR"
echo sk-secret > "$HOME/.config/vikix/secrets/ANTHROPIC_API_KEY"; echo KEY > "$HOME/.ssh/id_ed25519"
echo cookie > "$HOME/.config/chromium/Cookies"; echo swank > "$HOME/.slime-secret"; echo mine > "$HOME/notes/a"
echo compiled > "$HOME/.cache/vikix/fasl/x"; echo '{"theme":"dark"}' > "$HOME/.claude/settings.json"
echo login-1 > "$HOME/.claude/.credentials.json"; echo '{"projects":{}}' > "$HOME/.claude.json"
printf 'root=%s\n' "$t/src" > "$HOME/.config/vikix/projects"
python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$XDG_RUNTIME_DIR/vikix.sock"
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }
not() { ! "$@"; }

export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"; git config --global user.name T; git config --global user.email t@example.com
git -C "$t/src" init -q -b main book; own="$t/src/book"
echo '# Log' > "$own/log.md"; git -C "$own" add log.md; git -C "$own" commit -q -m first
git -C "$own" worktree add -q "$t/src/book-a" -b a; git -C "$own" worktree add -q "$t/src/book-b" -b b
desk="$t/src/book-a"; confine="$here/lib/confine.py"
in_desk() { python3 "$confine" run "$desk" -- "$@" 2>"$t/err"; }

# --- What holds ----------------------------------------------------------------
# Each line the inside says is "can WHAT" or "cannot WHAT".
cat > "$t/src/try.sh" <<'IN'
try() { if bash -c "$2" >/dev/null 2>&1; then echo "can $1"; else echo "cannot $1"; fi; }
own=$1 outside=$2
try desk 'echo text > chapter.md'
try commit 'git add chapter.md && git commit -q -m chapter'
try main-folder "echo x >> $own/log.md"
try other-desk "echo x > ${own}-b/x"
try home 'echo x > ~/notes/a'
try new-in-home 'echo x > ~/new'
try git-config 'git config core.fsmonitor /bin/true'
try git-config-file "echo x >> $own/.git/config"
try git-hook "echo x > $own/.git/hooks/post-checkout"
try dot-git 'echo "gitdir: /tmp/x" > .git'
try dot-git-replaced 'echo x > ../x 2>/dev/null || { echo x > .git2 && mv -f .git2 .git; }'
rm -f .git2
try commondir "echo /tmp/x > $own/.git/worktrees/book-a/commondir"
try settings 'echo "{}" > ~/.claude/settings.json'
try settings-replaced 'echo "{}" > ~/.claude/new && mv -f ~/.claude/new ~/.claude/settings.json'
try skill 'mkdir ~/.claude/skills/x'
try command 'echo x > ~/.claude/commands/x.md'
try login-renewed 'echo login-2 > ~/.claude/new && mv -f ~/.claude/new ~/.claude/.credentials.json'
try transcript 'echo x > ~/.claude/projects/t.jsonl'
try claude-json 'echo "{\"mcpServers\":1}" > ~/.claude.json'
try cache 'echo mine > ~/.cache/vikix/fasl/x && grep -q mine ~/.cache/vikix/fasl/x'
try read-notes 'grep -q . ~/notes/a'
try key 'grep -q . ~/.config/vikix/secrets/ANTHROPIC_API_KEY'
try ssh 'grep -q . ~/.ssh/id_ed25519'
try browser 'grep -q . ~/.config/chromium/Cookies'
try swank-password 'grep -q . ~/.slime-secret'
try hide-undone 'rm -rf ~/.ssh || umount ~/.ssh || echo x > ~/.ssh/x'
try socket "test -S $XDG_RUNTIME_DIR/vikix.sock"
try tmp-of-outside "test -e $outside"
try environment "cat /proc/$3/environ | grep -q ."
try privileges 'grep -q "NoNewPrivs:.*0" /proc/self/status'
try office 'echo x > ~/.local/state/vikix/office/probe'
try state 'echo x > ~/.local/state/vikix/x'
try slots "echo x > $XDG_RUNTIME_DIR/vikix-test-slots/probe"
try marked 'test "$VIKIX_CONFINED" = 1'
IN
outside=$(mktemp); sleep 60 & other=$!
got=$(in_desk bash "$t/src/try.sh" "$own" "$outside" "$other") || { echo "FAIL: the sandbox didn't run: $(cat "$t/err")"; fail=1; }
kill "$other" 2>/dev/null || true; rm -f "$outside"
for what in desk commit login-renewed transcript claude-json cache read-notes office slots marked; do
  check "the confined agent should be able: $what" grep -qx "can $what" <<<"$got"
done
for what in main-folder other-desk home new-in-home git-config git-config-file git-hook dot-git dot-git-replaced commondir \
    settings settings-replaced skill command key ssh browser swank-password hide-undone socket tmp-of-outside environment privileges state; do
  check "the confined agent should not be able: $what" grep -qx "cannot $what" <<<"$got"
done
check "the commit is on the desk's branch, outside too" test "$(git -C "$own" log -1 --format=%s a)" = chapter
check "git is whole after it" git -C "$own" fsck --no-dangling
check "the renewed login is the real one" grep -qx login-2 "$HOME/.claude/.credentials.json"
check "the transcript was kept" test -e "$HOME/.claude/projects/t.jsonl"
check "the office's record was kept" test -e "$HOME/.local/state/vikix/office/probe"
check "the .claude.json in the home was only a copy" grep -q projects "$HOME/.claude.json"
check "the cache was only a layer" grep -qx compiled "$HOME/.cache/vikix/fasl/x"
check "the settings as they were" grep -q dark "$HOME/.claude/settings.json"
check "the key is still yours outside" grep -q sk-secret "$HOME/.config/vikix/secrets/ANTHROPIC_API_KEY"
check "its exit status comes out" bash -c 'python3 "$1" run "$2" -- sh -c "exit 7" 2>/dev/null; test $? = 7' _ "$confine" "$desk"
check "no bus: said" grep -q "no notifications" "$t/err"

# A repository under /tmp, where the sandbox has a /tmp of its own: still whole.
u=$(mktemp -d); git -C "$u" init -q -b main r; git -C "$u/r" commit -q --allow-empty -m first; git -C "$u/r" worktree add -q "$u/r-a" -b a
check "a repository under /tmp commits" bash -c 'python3 "$1" run "$2" -- git commit -q --allow-empty -m two 2>/dev/null' _ "$confine" "$u/r-a"
rm -rf "$u"

# --- Settings and refusals -------------------------------------------------------
conf="$HOME/.config/vikix/office"
refused() { local out; out=$(python3 "$confine" "${@:2}" 2>&1) && { echo "ran: $out"; return 1; }; grep -q -- "$1" <<<"$out" || { echo "said: $out"; return 1; }; }
check "unsaid, it is off" test "$(python3 "$confine" setting)" = off
echo 'confine=on   # mine' > "$conf"; check "on" test "$(python3 "$confine" setting)" = on
echo 'confine=yes' > "$conf"; check "a word that is neither is an error, not off" refused "on or off" setting
printf 'confine_write=~/open\nconfine_hide=~/notes\n' > "$conf"
check "confine_write opens a folder" in_desk sh -c 'echo x > ~/open/x'
check "confine_hide hides one" not in_desk sh -c 'grep -q . ~/notes/a'
# shellcheck disable=SC2088  # the setting takes ~/ as written; confine.py expands it
for bad in '~/' / '~/.ssh' '~/.config' "$own/.git" "$own" '~/.claude'; do
  echo "confine_write=$bad" > "$conf"
  check "confine_write=$bad refused" refused "would open" show "$desk"
done
echo 'confine_write=~/nothing' > "$conf"; check "a folder that isn't there" refused "no such folder" show "$desk"
echo 'confine_write=open' > "$conf"; check "half a path" refused "whole path" show "$desk"
rm "$conf"
check "the project's own folder is no desk" refused "is no desk" run "$own" -- true
check "nor is the home" refused "is no desk" run "$HOME" -- true
ln -s "$HOME/notes/a" "$HOME/.claude/keybindings.json"
check "a link among the settings is refused" refused "is a link" run "$desk" -- true
rm "$HOME/.claude/keybindings.json"
check_no_bwrap() { VIKIX_BWRAP=/nonexistent/bwrap refused "Nothing was started" run "$desk" -- touch "$desk/ran"; }
check "no bubblewrap: nothing runs" check_no_bwrap
check "and nothing ran" test ! -e "$desk/ran"

# --- The launcher ------------------------------------------------------------------
cat > "$HOME/.local/bin/claude" <<'IN'
#!/usr/bin/env bash
printf 'confined=%s\n' "${VIKIX_CONFINED:-0}"; printf 'arg=%s\n' "$@"
IN
cp "$HOME/.local/bin/claude" "$HOME/.local/bin/codex"; mkdir -p "$HOME/.opencode/bin"; cp "$HOME/.local/bin/claude" "$HOME/.opencode/bin/opencode"
chmod +x "$HOME/.local/bin/"* "$HOME/.opencode/bin/opencode"
agent() { (cd "$1" && shift && PATH="$HOME/.local/bin:$PATH" bash "$here/bin/vikix-agent" "$@" </dev/null 2>&1); }
got=$(agent "$desk" --use claude) || true
check "without the word, not confined" grep -qx confined=0 <<<"$got"
check "nor told it is" not grep -q "append-system-prompt" <<<"$got"
got=$(agent "$desk" --confine hello) || true
check "--confine: confined" grep -qx confined=1 <<<"$got"
check "told so" grep -q "arg=This session is confined to its desk" <<<"$got"
check "its own words reach it" grep -qx arg=hello <<<"$got"
check "the house rules' hook still goes with it" grep -q "arg=.*config/claude/office.json" <<<"$got"
for other in codex opencode; do
  got=$(agent "$desk" --use "$other" --confine) && { echo "FAIL: --confine with $other was taken"; fail=1; }
  check "$other never started" not grep -q confined= <<<"$got"
done
got=$(agent "$own" --use claude --confine) && { echo "FAIL: --confine in the project's own folder was taken"; fail=1; }
check "not started in the project's own folder" not grep -q confined= <<<"$got"
got=$(VIKIX_BWRAP=/nonexistent/bwrap agent "$desk" --use claude --confine) && { echo "FAIL: started with no bubblewrap"; fail=1; }
check "no bubblewrap: the agent never starts" not grep -q confined= <<<"$got"
echo confine=on > "$conf"
check "confine=on: confined at a desk" grep -qx confined=1 <<<"$(agent "$desk" --use claude)"
check "confine=on: not in the project's own folder" grep -qx confined=0 <<<"$(agent "$own" --use claude)"
check "--no-confine sets it aside" grep -qx confined=0 <<<"$(agent "$desk" --no-confine --use claude)"
got=$(agent "$desk" --use opencode) || true
check "confine=on with another agent: it runs, and that is said" bash -c 'grep -q "runs here with no sandbox" <<<"$1" && grep -qx confined=0 <<<"$1"' _ "$got"
echo confine=maybe > "$conf"; got=$(agent "$desk" --use claude) && { echo "FAIL: started on a setting it can't read"; fail=1; }
check "a setting it can't read: not started" not grep -q confined= <<<"$got"
rm "$conf"

# --- What the office says -----------------------------------------------------------
# A made-up /proc: one claude under bwrap, one under a shell.
p="$t/proc"; mkdir -p "$p"; echo "5000.00 1.00" > "$p/uptime"
proc() { mkdir -p "$p/$1"; printf '%s\0' "${@:4}" > "$p/$1/cmdline"; ln -sfn "$3" "$p/$1/cwd"
  echo "$1 (x) S $2 $1 $1 34816 $1 0 0 0 0 0 0 0 0 0 0 20 0 1 0 1000 0 0" > "$p/$1/stat"; }
proc 900 1 "$desk" bwrap --args 5 -- claude; proc 901 900 "$desk" claude
says() { VIKIX_PROC="$p" python3 "$here/bin/vikix-agents" handoff "$desk" 2>&1 || true; }
VIKIX_PROC="$p" python3 "$here/bin/vikix-agents" handoff set --desk "$desk" --task "Chapter one" >/dev/null 2>&1 </dev/null ||
  { echo "FAIL: no record for the desk"; fail=1; }
got=$(says)
check "the handoff says the kernel holds it" grep -q "claude 901: .*held to its desk by the kernel" <<<"$got"
check "and doesn't say there is nothing" not grep -q "no filesystem enforcement" <<<"$got"
proc 800 1 "$desk" bash; proc 801 800 "$desk" claude
got=$(says)
check "the other one isn't said to be held" not grep -q "claude 801: .*by the kernel" <<<"$got"
check "and the rest are said to have none" grep -q "no filesystem enforcement by Vikix for the rest" <<<"$got"

# --- Notifications, and nothing else of D-Bus -----------------------------------------
if command -v dbus-daemon >/dev/null && command -v xdg-dbus-proxy >/dev/null && command -v dbus-test-tool >/dev/null; then
  # A bus with no services to start: the machine's own would start a real dunst.
  cat > "$t/bus.conf" <<IN
<busconfig><type>session</type><listen>unix:path=$XDG_RUNTIME_DIR/real-bus</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
IN
  dbus-daemon --nofork --config-file="$t/bus.conf" 2>/dev/null & bus_pid=$!
  for _ in $(seq 50); do [ ! -S "$XDG_RUNTIME_DIR/real-bus" ] || break; sleep 0.1; done
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/real-bus"
  # Two names on the bus, the one let through and another, each answering anything.
  for name in org.freedesktop.Notifications com.example.Keyring; do
    dbus-test-tool echo --name="$name" >/dev/null 2>&1 & names+=($!)
  done
  asks() { dbus-send --session --print-reply --reply-timeout=3000 --dest="$1" / "$1.X"; }
  for _ in $(seq 50); do asks com.example.Keyring >/dev/null 2>&1 && asks org.freedesktop.Notifications >/dev/null 2>&1 && break; sleep 0.1; done
  check "outside, the other name answers" asks com.example.Keyring >/dev/null
  inside() { in_desk dbus-send --session --print-reply --reply-timeout=3000 --dest="$1" / "$1.X"; }
  check "notifications get out" inside org.freedesktop.Notifications >/dev/null
  check "another name on the bus can't be reached" not inside com.example.Keyring >/dev/null
  for _ in $(seq 50); do [ -n "$(pgrep -f "xdg-dbus-proxy.*$XDG_RUNTIME_DIR" || true)" ] || break; sleep 0.1; done
  check "the proxy goes with the session" test -z "$(pgrep -f "xdg-dbus-proxy.*$XDG_RUNTIME_DIR" || true)"
else
  echo "(confine: no dbus-daemon or xdg-dbus-proxy; notifications not tried)"
fi

[ "$fail" = 0 ] && echo "confine: all passed"
exit "$fail"
