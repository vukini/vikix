#!/usr/bin/env bash
# tests/office.sh — the office (agents.lisp, bin/vikix-agents): the agents
# at work on the desktop, in a real StumpWM on a hidden screen.
#
#   A terminal with an agent in it is found, one with a shell's job isn't:
#   the agent the terminal started itself, one a script started, by its
#   name (Antigravity CLI's program agy shown as antigravity); its folder,
#   its workspace, how long it has run; what it is doing
#   from its window's title as Claude Code keeps it (at its prompt, working)
#   and from the agent-waiting plugin's note (waits for your yes, with what
#   it asked); its window carries its name; the menu goes to the one picked;
#   vikix agents prints them with each folder's branch and how many files
#   wait uncommitted there, an agent with no window of its own last, and
#   --json the same as data; none running is said. vikix agents desk gives
#   an agent a workspace to itself and a git worktree of its project on a
#   branch of the topic (used again when it is there; a collection's
#   project in the collection's worktree; no worktree for a folder that is
#   no repository, or without a topic; a folder in the way left alone),
#   --here in this terminal, and asks for the project, the topic and the
#   agent when they aren't given (--use and --local reach vikix agent).
#
# Needs Xvfb, xdotool, alacritty and Vikix's own StumpWM, as viri does;
# without them it says so and stops there. Its own screen, port and home.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
unset VIKIX_AGENT_SSH   # a desk started with --push sets it for its agent, whose tests would then see every desk push
here=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib/wm.sh
. "$here/tests/lib/wm.sh"
wm_setup office
wm_start

yes() { test "$(ask "(princ (if $1 1 0))")" = 1; }
agents() { ask '(progn (setf *print-pretty* nil) (format t "~{~a~^ | ~}" (mapcar (lambda (a) (format nil "~a ~a ~a ~(~a~)" (getf a :name) (file-namestring (string-right-trim "/" (getf a :folder))) (group-name (window-group (getf a :window))) (getf a :state))) (vikix-agents))))'; }
# To a workspace, asked of StumpWM itself: a key sent to a busy hidden screen is sometimes lost.
go() { ask "(run-commands \"gselect $1\")" >/dev/null; sleep 0.3; }
cli() {
  # Only fixture processes belong to this Office. The real machine's agents
  # otherwise appear as windowless agents and can add unrelated file clashes.
  python3 - "$t" <<'PY'
import os
from pathlib import Path
import sys
root = Path(sys.argv[1])
proc = root / 'proc'
proc.mkdir(exist_ok=True)
for link in proc.iterdir():
    link.unlink()
(proc / 'uptime').symlink_to('/proc/uptime')
for entry in Path('/proc').iterdir():
    if not entry.name.isdigit():
        continue
    try:
        cwd = os.readlink(entry / 'cwd')
        if cwd == str(root) or cwd.startswith(str(root) + '/'):
            (proc / entry.name).symlink_to(entry)
    except OSError:
        pass
PY
  HOME=$home VIKIX_PROC=${VIKIX_PROC:-$t/proc} VIKIX_SWANK_PORT=$port python3 "$here/bin/vikix-agents" "$@" 2>&1 || true
}

# Stand-in agents: programs called as the real ones are, that only stay.
mkdir -p "$t/bin" "$t/proj-a" "$t/proj-b" "$home/.local/state/vikix/agents"
for name in claude codex gemini agy; do
  printf '#!/bin/sh\nwhile :; do sleep 1; done\n' > "$t/bin/$name"; chmod +x "$t/bin/$name"
done
git -C "$t/proj-a" init -q -b topic; git -C "$t/proj-a" config user.name T; git -C "$t/proj-a" config user.email t@example.com
echo one > "$t/proj-a/one"; git -C "$t/proj-a" add one; git -C "$t/proj-a" commit -q -m first
echo changed >> "$t/proj-a/one"; echo new > "$t/proj-a/two"

# agent TITLE DIR COMMAND...: a terminal titled TITLE, in DIR, running COMMAND.
agent() {
  local title=$1 dir=$2; shift 2
  LIBGL_ALWAYS_SOFTWARE=1 alacritty --class officetest --title "$title" --working-directory "$dir" -e "$@" >/dev/null 2>&1 &
  pids+=($!)
  for _ in $(seq 1 40); do
    [ "$(ask "(princ (if (find \"$title\" (screen-windows (current-screen)) :key (function window-title) :test (function equal)) 1 0))")" = 1 ] && break
    sleep 0.25
  done
  sleep 0.5
}

# (Another /proc for this one: the machine's own agents, on the real desktop,
# have no window here and would be listed as such.)
check "none running is said: $(VIKIX_PROC=/nonexistent cli | head -1)" grep -q '^No agent is running here' <<<"$(VIKIX_PROC=/nonexistent cli)"
win Shell
agent "✳ Books" "$t/proj-a" "$t/bin/claude"
check "a terminal with an agent in it is found, by its name, folder and workspace; a shell's isn't: $(agents)" \
  test "$(agents)" = "claude proj-a 1 idle"
go 2
agent "◐ Tests running" "$t/proj-b" "$t/bin/claude"
agent "[ ! ] Action Required | Build the Office | proj-b" "$t/proj-b" sh -c "$t/bin/codex"
check "one working, and one a script started, each on its workspace; Codex's title says it waits for you: $(agents)" \
  test "$(agents)" = "claude proj-a 1 idle | claude proj-b 2 working | codex proj-b 2 asks"
check "how long each has run is known" yes '(every (lambda (a) (< 0 (getf a :seconds) 300)) (vikix-agents))'
check "its window carries its name (_VIKIX_AGENT)" \
  yes '(equal (sb-ext:octets-to-string (coerce (xlib:get-property (window-xwin (getf (first (vikix-agents)) :window)) :_VIKIX_AGENT) (quote (vector (unsigned-byte 8))))) "claude")'

# The agent-waiting plugin's note for a window: it waits for you.
id=$(ask '(princ (xlib:window-id (window-xwin (find "✳ Books" (screen-windows (current-screen)) :key (function window-title) :test (function equal)))))')
printf 'ask %s\n%s\nMay I run the tests?\n' "$(date +%s)" "$t/proj-a" > "$home/.local/state/vikix/agents/$id"
check "a note that it asks: it waits for your yes: $(agents)" grep -q '^claude proj-a 1 asks |' <<<"$(agents)"
line=$(ask '(princ (vikix-agent-line (first (vikix-agents))))')
check "its line says so, with what it asked: $line" grep -q 'waits for your yes .*May I run the tests?' <<<"$line"

# The menu: pick one, and you are at its window.
ask '(run-commands "vikix-agents-pick")' >/dev/null &
sleep 1.5; xdotool key Return; wait $! 2>/dev/null || true; sleep 0.5
check "the menu goes to the one picked: workspace $(ask '(princ (group-name (current-group)))'), $(ask '(princ (window-title (current-window)))')" \
  yes '(and (equal (group-name (current-group)) "1") (equal (window-title (current-window)) "✳ Books"))'
check "Super+m has it, under AI" yes '(find (quote vikix-agents-pick) *vikix-menu* :key (function second))'

# A window asked for again by its X id (the Office's Emacs frame, open
# already): gone to on its workspace, brought here from a hidden one.
go 2
check "vikix-show-window-id goes to the window's workspace: $(ask "(princ (vikix-show-window-id $id))") $(ask '(princ (group-name (current-group)))')" \
  yes "(and (vikix-show-window-id $id) (equal (group-name (current-group)) \"1\") (equal (window-title (current-window)) \"✳ Books\"))"
check "an id no window has is nil" yes '(null (vikix-show-window-id 1))'
# (add-group switches to the new group unless told not to.)
ask "(let ((w (find $id (screen-windows (current-screen)) :key (function window-id)))) (move-window-to-group w (add-group (current-screen) \".hid\" :background t)))" >/dev/null
go 2
check "from a hidden workspace it is brought here: $(ask '(princ (group-name (current-group)))')" \
  yes "(and (vikix-show-window-id $id) (equal (group-name (current-group)) \"2\") (equal (window-title (current-window)) \"✳ Books\"))"
ask "(move-window-to-group (find $id (screen-windows (current-screen)) :key (function window-id)) (find-group (current-screen) \"1\"))" >/dev/null
go 1

# vikix agents, in a terminal.
# One with no window of its own; in the test's folder, not this checkout's,
# where a run of the tests would make the listing call it "testing".
# On a terminal of its own (script gives it one): a provider's program with
# no controlling terminal and no window is a daemon, not an agent.
(cd "$t" && exec script -qfc "exec $t/bin/gemini" /dev/null) </dev/null >/dev/null 2>&1 & pids+=($!)
sleep 0.5
# (The stand-in itself, under script's pty: ended by its own number at the end.)
while read -r p; do pids+=("$p"); done < <(pgrep -f "$t/bin/gemini" || true)
out=$(cli)
# (The machine's own agents are counted too, and when two of them are on one
# file the line says so: that part is theirs, not this test's.)
check "vikix agents says how many, and how many wait: $(head -1 <<<"$out")" grep -qE '^[0-9]+ agents, 2 waiting for you(, [0-9]+ files? two are on)?:$' <<<"$(head -1 <<<"$out")"
check "each with its folder's branch and what waits uncommitted there: $(grep 'proj-a' <<<"$out" | head -1)" \
  grep -qE '^  claude +.*proj-a \(topic, 2 uncommitted, no desk\) +workspace 1 +[0-9]+ (s|min) +waits for your yes$' <<<"$out"
check "under it its window's name, for its folder, and what it asked" grep -qx '           proj-a · Claude: May I run the tests?' <<<"$out"
check "a folder that isn't a repository is only named, with no desk: $(grep 'codex' <<<"$out")" grep -qE '^  codex +.*proj-b \(no desk\) +workspace 2 +[0-9]+ (s|min) +waits for your yes$' <<<"$out"
check "one with no window of its own is listed too: $(grep -A1 gemini <<<"$out" | tr '\n' ' ')" \
  bash -c "grep -A1 '^  gemini ' <<<\"\$1\" | grep -q 'no window of its own: started by'" _ "$out"
# Antigravity CLI's program is agy: found by that name, shown as antigravity, in Lisp and in the terminal.
agent "agy" "$t/proj-b" "$t/bin/agy"
check "an agy in a terminal is the agent antigravity: $(agents)" grep -qE 'antigravity proj-b [0-9] running' <<<"$(agents)"
check "its window carries that name" \
  yes '(let ((a (find "antigravity" (vikix-agents) :key (lambda (a) (getf a :name)) :test (function equal)))) (and a (equal (sb-ext:octets-to-string (coerce (xlib:get-property (window-xwin (getf a :window)) :_VIKIX_AGENT) (quote (vector (unsigned-byte 8))))) "antigravity")))'
check "vikix agents lists it as antigravity: $(cli | grep antigravity)" grep -qE '^  antigravity +.*proj-b \(no desk\) +workspace [0-9] ' <<<"$(cli)"
kill "${pids[-1]}" 2>/dev/null || true; sleep 0.5
json=$(cli --json)
check "--json is the same as data" python3 -c '
import json, sys
agents = json.loads(sys.argv[1])
a = next(a for a in agents if a["folder"].endswith("proj-a"))
assert a["agent"] == "claude" and a["branch"] == "topic" and a["uncommitted"] == 2 and a["state"] == "asks", a
assert a["workspace"] == "1" and a["said"] == "May I run the tests?" and a["seconds"] > 0, a
' "$json"
# --- A desk: a workspace and a worktree for one agent ------------------------------------------
# Projects as vikix project finds them: a repository, one inside a
# collection's repository, and a folder that is no repository.
mkdir -p "$home/src/books" "$home/src/series/book-a" "$home/src/plain"
for d in books series series/book-a plain; do printf '# Log: %s\n' "$d" > "$home/src/$d/log.md"; done
for d in books series; do
  git -C "$home/src/$d" init -q -b main; git -C "$home/src/$d" config user.name T; git -C "$home/src/$d" config user.email t@example.com
  git -C "$home/src/$d" add -A; git -C "$home/src/$d" commit -q -m first
done
export LIBGL_ALWAYS_SOFTWARE=1     # the desk's terminal is alacritty, on this hidden screen
desk() { HOME=$home VIKIX_SWANK_PORT=$port VIKIX_AGENT_CMD="${AGENT_CMD:-$t/bin/claude}" python3 "$here/bin/vikix-agents" desk "$@" 2>&1 || true; }
# Until an agent works in a folder ending so (its terminal takes a moment).
at_desk() { for _ in $(seq 1 40); do grep -q " $1 " <<<" $(agents) " && return 0; sleep 0.25; done; return 0; }

worker() { HOME=$home VIKIX_SWANK_PORT=$port VIKIX_AGENT_CMD="${AGENT_CMD:-$t/bin/claude}" python3 "$here/bin/vikix-agents" worker "$@" 2>&1 || true; }
out=$(desk books "Fix typos")
check "a desk is a worktree beside the project, on a branch of the topic: $out" \
  test "$(git -C "$home/src/books-fix-typos" rev-parse --abbrev-ref HEAD 2>/dev/null)" = fix-typos
check "and it says so, with nobody at it: $out" \
  grep -q '^a desk: in ~/src/books-fix-typos, a new worktree on the branch fix-typos. Nobody sits at it: vikix agents worker fix-typos "the task" starts a worker there$' <<<"$out"
check "a desk alone starts no agent: $(agents)" not grep -q 'books-fix-typos' <<<"$(agents)"
out=$(worker fix-typos "Fix the typos")
check "a worker at the desk, on a workspace to itself: $out" grep -q '^a worker at ~/src/books-fix-typos, the task its first prompt, on workspace 3$' <<<"$out"
at_desk "claude books-fix-typos 3 running"
check "the agent works there, on a workspace to itself: $(agents)" grep -q 'claude books-fix-typos 3 running' <<<"$(agents)"
check "vikix agents shows its branch: $(cli | grep fix-typos)" grep -qE 'books-fix-typos \(fix-typos, nothing uncommitted\) +workspace 3 ' <<<"$(cli)"
out=$(desk books fix-typos)
check "a desk that is there is used again, not made twice, and says who is at it: $out" grep -qE 'the worktree that was there \(branch fix-typos\); claude [0-9]+ is at it$' <<<"$out"
out=$(worker fix-typos "A second task")
check "one worker at a time: $out" grep -q 'is at this desk already, and a desk takes its workers one at a time' <<<"$out"
check "one worktree for it still" test "$(git -C "$home/src/books" worktree list | grep -c fix-typos)" = 1
out=$(desk book-a notes --task "Notes for book A")
at_desk "claude book-a 4 running"
check "a project inside a collection: its own folder in the collection's worktree, and --task starts a worker there: $out" \
  bash -c "[ -f '$home/src/series-notes/book-a/log.md' ] && grep -q 'a desk, and a worker at it: in ~/src/series-notes/book-a, a new worktree on the branch notes, the task its first prompt, on workspace 4' <<<\"\$1\"" _ "$out"
out=$(desk plain anything)
check "a project that is no repository: a desk is its own folder, and it's said: $out" \
  grep -q "plain isn't a git repository, so it has no worktrees: a desk there is its own folder" <<<"$out"
out=$(desk books)
check "a repository named without a topic is refused, since its own folder is for merging only: $out" \
  grep -q "a repository's desk is a worktree of it, and books is one: give a topic (vikix agents desk books TOPIC)" <<<"$out"
out=$(desk plain)
check "a project that is no repository, without a topic: its own folder: $out" \
  grep -q "^a desk: in ~/src/plain, the project's own folder (no repository, so no worktree). Nobody sits at it" <<<"$out"
out=$(worker "$home/src/plain" "Sort the notes")
check "a worker there works in that folder: $out" grep -q '^a worker at ~/src/plain, the task its first prompt, on workspace 5$' <<<"$out"
mkdir "$home/src/books-taken"
out=$(desk books taken)
check "a folder in the way that is no worktree is left alone: $out" grep -q "is there already, and isn't a worktree" <<<"$out"
out=$(desk books '!!!')
check "a topic that gives no name is refused: $out" grep -q 'gives no name for a branch' <<<"$out"
printf '#!/bin/sh\npwd\n' > "$t/bin/where"; chmod +x "$t/bin/where"
out=$(AGENT_CMD="$t/bin/where" desk books in-place --here --task "In place")
check "--here starts the worker in this terminal, in the worktree: $(tail -1 <<<"$out")" test "$(tail -1 <<<"$out")" = "$home/src/books-in-place"
# Asked on the desktop: a stand-in rofi picks the project called books, types the topic
# $t/topic-typed holds, answers the task with what $t/task-typed holds (nothing: the desk
# alone), picks the agent $t/agent-pick names (the first row, yours, when the file is
# empty), and answers the last question, may it push as you, with the row $t/push-pick
# names (0: no). A topic a run, since a desk takes one worker at a time.
cat > "$t/bin/rofi" <<R
#!/bin/sh
case " \$* " in
  *" -p Agent -mesg "*) grep -n "^\$(cat "$t/agent-pick")" | head -1 | cut -d: -f1 | awk '{ print \$1 - 1 }' ;;
  *" -p Push -mesg "*) cat >/dev/null; cat "$t/push-pick" ;;
  *" -format i "*) grep -n '^books ' | head -1 | cut -d: -f1 | awk '{ print \$1 - 1 }' ;;
  *" -p Task -mesg "*) cat >/dev/null; cat "$t/task-typed" ;;
  *) cat >/dev/null; cat "$t/topic-typed" ;;
esac
R
chmod +x "$t/bin/rofi"
: > "$t/task-typed"; echo "From the menu" > "$t/topic-typed"
printf '#!/bin/sh\necho "$*" > "%s"\necho "${VIKIX_AGENT_SSH-unset}" > "%s"\necho ready > "%s"\nexec "%s"\n' "$t/desk.args" "$t/desk.ssh" "$t/desk.ready" "$t/bin/claude" > "$t/bin/argsaver"; chmod +x "$t/bin/argsaver"
# Each terminal starts asynchronously. A completion marker written after both
# files prevents the next assertion from reading the previous launch's data.
wait_args() {
  for ((i=0; i<100; i++)); do
    [ ! -e "$t/desk.ready" ] || return 0
    sleep 0.1
  done
  echo "FAIL: the stand-in agent did not report its arguments"; exit 1
}
: > "$t/agent-pick"; echo 0 > "$t/push-pick"
rm -f "$t/desk.args"
rm -f "$t/desk.ready"
out=$(PATH="$t/bin:$PATH" AGENT_CMD="$t/bin/argsaver" desk)
check "without a project it asks which, then for a topic, then for the task; nothing typed is the desk alone: $out" \
  grep -q '^a desk: in ~/src/books-from-the-menu, a new worktree on the branch from-the-menu. Nobody sits at it' <<<"$out"
sleep 0.5
check "and no agent, no question after" test ! -e "$t/desk.args"
# A task typed: the questions a worker needs, which agent and may it push, then a worker at the
# desk, the task its first prompt (trimmed) and the record's.
echo "  Fix the index from the menu  " > "$t/task-typed"; echo "menu-two" > "$t/topic-typed"
rm -f "$t/desk.ready"
out=$(PATH="$t/bin:$PATH" AGENT_CMD="$t/bin/argsaver" desk)
check "a task typed starts a worker at the new desk: $out" grep -q 'a desk, and a worker at it: in ~/src/books-menu-two, a new worktree on the branch menu-two, the task its first prompt, on workspace' <<<"$out"
wait_args
check "yours, the first row, adds nothing but the task, trimmed: '$(head -1 "$t/desk.args" 2>/dev/null)'" test "$(head -1 "$t/desk.args" 2>/dev/null)" = "Fix the index from the menu"
check "no to the last question, may it push as you, keeps your SSH agent from it: '$(cat "$t/desk.ssh" 2>/dev/null)'" test "$(cat "$t/desk.ssh" 2>/dev/null)" = unset
check "and in the record" grep -q 'books-menu-two  no status, just now: Fix the index from the menu' <<<"$(cli handoff list)"
echo 1 > "$t/push-pick"; echo "menu-three" > "$t/topic-typed"
rm -f "$t/desk.ready"
out=$(PATH="$t/bin:$PATH" AGENT_CMD="$t/bin/argsaver" desk)
wait_args
check "yes hands it over, and it's said: '$(cat "$t/desk.ssh" 2>/dev/null)' $out" \
  bash -c '[ "$(cat "$2")" = 1 ] && grep -q "menu-three, and it may push as you, the task its first prompt, on workspace" <<<"$1"' _ "$out" "$t/desk.ssh"
echo 0 > "$t/push-pick"
echo "codex " > "$t/agent-pick"; echo "menu-four" > "$t/topic-typed"
rm -f "$t/desk.ready"
out=$(PATH="$t/bin:$PATH" AGENT_CMD="$t/bin/argsaver" desk)
# Codex gets the house mode too (autonomous unless ~/.config/vikix/office says; tests/codex.sh has the modes).
check "another agent picked reaches vikix agent as --use, and is said: $out" grep -q 'menu-four, codex, autonomous, the task its first prompt, on workspace' <<<"$out"
wait_args
check "... as --use codex: '$(head -1 "$t/desk.args" 2>/dev/null)'" test "$(head -1 "$t/desk.args" 2>/dev/null)" = "--use codex --mode autonomous Fix the index from the menu"
mkdir -p "$home/.local/bin"; cp "$t/bin/codex" "$home/.local/bin/codex"     # installed: its local row is offered
echo "codex        on a model" > "$t/agent-pick"; echo "menu-five" > "$t/topic-typed"
rm -f "$t/desk.ready"
out=$(PATH="$t/bin:$PATH" AGENT_CMD="$t/bin/argsaver" desk)
wait_args
check "the local row adds --local: '$(head -1 "$t/desk.args" 2>/dev/null)'" test "$(head -1 "$t/desk.args" 2>/dev/null)" = "--use codex --local --mode autonomous Fix the index from the menu"
: > "$t/task-typed"
here() { HOME=$home VIKIX_SWANK_PORT=$port VIKIX_AGENT_CMD="${AGENT_CMD:-$t/bin/claude}" python3 "$here/bin/vikix-agents" here "$@" 2>&1 || true; }
: > "$t/desk.args"
rm -f "$t/desk.ready"
out=$(AGENT_CMD="$t/bin/argsaver" here --use codex --local)
wait_args
check "vikix agents here starts the agent named in a terminal in the home folder, no desk: '$(cat "$t/desk.args")' $out" \
  test "$(cat "$t/desk.args")" = "--use codex --local"
echo "codex " > "$t/agent-pick"; : > "$t/desk.args"
rm -f "$t/desk.ready"
out=$(PATH="$t/bin:$PATH" AGENT_CMD="$t/bin/argsaver" here)
wait_args
check "without --use it asks which agent, as a desk does: '$(cat "$t/desk.args")' $out" test "$(cat "$t/desk.args")" = "--use codex"
out=$(DISPLAY='' here)
check "with no desktop to ask on it says how to name one: $out" grep -q 'say which agent: vikix agents here --use NAME' <<<"$out"
# From a shell's prompt (vikix agents start, the alias aa): Super+a's question and every one
# after it asked in the terminal itself (here from stdin: numbered rows, a number or letters of
# one), never in rofi, which would fail the run; then the agent in this terminal: here in the
# folder it was typed in, or at the new desk, a task typed or not.
printf '#!/bin/sh\necho rofi was asked >&2; exit 1\n' > "$t/bin/norofi"; chmod +x "$t/bin/norofi"
mkdir -p "$t/typed-in" "$t/norofi"; ln -sf "$t/bin/norofi" "$t/norofi/rofi"
start() { HOME=$home VIKIX_SWANK_PORT=$port VIKIX_AGENT_CMD="${AGENT_CMD:-$t/bin/claude}" PATH="$t/norofi:$PATH" python3 "$here/bin/vikix-agents" start 2>&1 || true; }
out=$(cd "$t/typed-in" && printf '1\n1\n' | AGENT_CMD="$t/bin/where" start)
check "vikix agents start, here: asked in the terminal, the agent in it, in the folder it was typed in: $(tail -1 <<<"$out")" \
  bash -c 'grep -q "^  1  Agent here: pick which" <<<"$1" && grep -q "^AI agent (a number, or letters of one" <<<"$1" && [ "$(tail -1 <<<"$1")" = "$2" ]' _ "$out" "$t/typed-in"
out=$(cd "$t/typed-in" && printf 'desk\nbooks\nfrom-prompt\n\n1\n' | AGENT_CMD="$t/bin/where" start)
check "at a new desk, by letters; no task typed: a session there all the same, in this terminal: $(tail -2 <<<"$out")" \
  bash -c 'grep -q "a desk, and an agent at it: in ~/src/books-from-prompt, a new worktree on the branch from-prompt, no task" <<<"$1" && [ "$(tail -1 <<<"$1")" = "$2" ]' _ "$out" "$home/src/books-from-prompt"
# In this terminal the stand-in must end by itself: argsaver goes on as an agent that stays.
printf '#!/bin/sh\necho "$*" > "%s"\n' "$t/desk.args" > "$t/bin/argsonce"; chmod +x "$t/bin/argsonce"
out=$(cd "$t/typed-in" && printf '2\nbooks\nfrom-prompt-two\nFix it from the prompt\n1\n1\n' | AGENT_CMD="$t/bin/argsonce" start)
check "a task typed: which agent and may it push asked too, a worker at the desk, the task its first prompt: $(tail -1 <<<"$out")" \
  bash -c 'grep -q "a desk, and a worker at it: in ~/src/books-from-prompt-two, .*the task its first prompt$" <<<"$1" && grep -q "^Push (a number" <<<"$1" && [ "$(head -1 "$2")" = "Fix it from the prompt" ]' _ "$out" "$t/desk.args"
out=$(cd "$t/typed-in" && printf '\n' | AGENT_CMD="$t/bin/where" start)
check "nothing typed at the first question starts nothing: '$(tail -1 <<<"$out")'" bash -c '! grep -q "typed-in$" <<<"$1"' _ "$out"
out=$(cd "$t/typed-in" && printf 'zz\n9\n' | AGENT_CMD="$t/bin/where" start)
check "letters no row has, a number past the rows, the end of what is typed: asked again, then nothing started" \
  bash -c 'grep -q "no rows have \"zz\"" <<<"$1" && ! grep -q "typed-in$" <<<"$1"' _ "$out"
out=$(cd "$t/typed-in" && printf '1\n1\n' | DISPLAY='' AGENT_CMD="$t/bin/where" start)
check "it needs no desktop: $(tail -1 <<<"$out")" test "$(tail -1 <<<"$out")" = "$t/typed-in"
check "the shell's aa is it" grep -qx "alias aa='vikix agents start'" "$here/config/bash/vikix.bash"
check "Super+a offers it first" yes '(equal (second (first *vikix-agent-choice-menu*)) (quote (run-shell-command "vikix-agents here")))'
check "Super+m has it, under AI" yes '(find (quote (run-shell-command "vikix-agents desk")) *vikix-menu* :key (function second) :test (function equal))'
# --task: the task is the agent's first prompt, in the shape its provider takes; aider gets none.
: > "$t/desk.args"
rm -f "$t/desk.ready"
out=$(AGENT_CMD="$t/bin/argsaver" desk books with-task --use codex --task "Fix the index")
wait_args
check "--task is the agent's first prompt, after its own words, and said: $out" \
  bash -c 'grep -q "with-task, codex, autonomous, the task its first prompt, on workspace" <<<"$1" && [ "$(head -1 "$2")" = "--use codex --mode autonomous Fix the index" ] && grep -q "read the handoff before you start" "$2"' _ "$out" "$t/desk.args"
check "and the task is in the record too" grep -q 'books-with-task  no status, just now: Fix the index' <<<"$(cli handoff list)"
: > "$t/desk.args"
rm -f "$t/desk.ready"
out=$(AGENT_CMD="$t/bin/argsaver" desk books with-task-oc --use opencode --task "Fix the index")
wait_args
check "opencode takes it as --prompt: '$(head -1 "$t/desk.args")'" test "$(head -1 "$t/desk.args")" = "--use opencode --prompt Fix the index"
: > "$t/desk.args"
rm -f "$t/desk.ready"
out=$(AGENT_CMD="$t/bin/argsaver" desk books with-task-aider --use aider --task "Fix the index")
wait_args
check "aider takes no first prompt: nothing added, and said: $out '$(cat "$t/desk.args")'" \
  bash -c 'grep -q "aider, the task in its handoff (aider takes no first prompt)" <<<"$1" && [ "$(cat "$2")" = "--use aider" ]' _ "$out" "$t/desk.args"
# A note for a worker at work on the desktop (vikix agents tell): its state, from the desktop, says when it lands.
desk books tell-demo --task "The index" >/dev/null
at_desk "claude books-tell-demo"
out=$(HOME=$home VIKIX_SWANK_PORT=$port python3 "$here/bin/vikix-agents" tell tell-demo "the index of names only" 2>&1)
check "a note for a worker at work is delivered at its next command: $out" \
  grep -q 'books-tell-demo: noted for its agent, delivered at its next tool call' <<<"$out"

check "vikix agents with a word it doesn't know points at help" grep -q 'no command called nonsense: vikix agents help lists them' <<<"$(cli nonsense)"
check "the desktop met no error" test -z "$(ls "$home/.local/state/vikix/errors" 2>/dev/null)"

wm_report office "agents found in their terminals by name, folder and workspace, what each is doing from its title and its note, its window marked, the menu to one, vikix agents with branches and uncommitted files, one without a window, --json; a desk: a workspace and a worktree for one agent, the task its first prompt"
exit "$fail"
