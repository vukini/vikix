#!/usr/bin/env bash
# tests/plan.sh — the plan runner (vikix agents plan) and the office's event
# log, without a screen: a made-up project whose tests/run.sh and
# .claude/release are stand-ins, a stand-in terminal and agent, agents faked
# in a made-up /proc, and the runner driven a round at a time (--once).
#
#   A plan file is read and checked (a mistake named with its task); a task
#   after one at another desk needs a desk of its own. The first round makes
#   the desks and starts a worker at each, up to at-once, each worker's task
#   its first prompt and the record's task (a queue lock held by another is
#   tried again next round, not a stopped desk). A hand-in (status review) has
#   its tests run, and once they pass and the worker is dismissed the next
#   task of the chain starts at the same desk with the handoff before it (a
#   worker seated there again by the user holds it under Needs you); a
#   failed round's next worker is told why in the inbox, and the third
#   failure stops the desk under Needs you (status waiting by vikix). The
#   chain's end releases the desk with the project's .claude/release, held
#   for the user's yes when the gate is me; a task after desks waits for
#   their release and starts at a fresh desk. Pause starts nothing; stop
#   ends the runner; run again carries on. Each record write that others
#   wait on is a line of the month's event log.

set -euo pipefail
# set -e ends the test without a word when a command outside a check fails;
# under load it has ended within nine seconds, twice, with nothing to go on
# (2026-10-22). So the line is named.
trap 'echo "FAIL: tests/plan.sh ended at line $LINENO (exit $?), outside a check"' ERR
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
unset XDG_STATE_HOME XDG_CONFIG_HOME
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export HOME="$t/home" VIKIX_RECORDS_DB="$t/records.db" VIKIX_PROC="$t/proc"
export TESTER_CALLS="$t/calls" TESTER_FAIL="$t/fail" RELEASE_FAIL="$t/release-fail"
# A made-up display, so a worker's terminal opens: the terminal, the eval and
# the agent are stand-ins, and notify-send is one too (never the real desktop's).
export DISPLAY=:7 VIKIX_TERMINAL="$t/bin/term" VIKIX_EVAL="$t/bin/eval" VIKIX_AGENT_CMD="$t/bin/agent"
export VIKIX_PLAN_GRACE=30 VIKIX_PLAN_POLL=4 VIKIX_PLAN_BUSY_WAIT=0.1
mkdir -p "$HOME/.config/vikix" "$t/src" "$t/proc" "$t/bin"
printf 'root=%s\n' "$t/src" > "$HOME/.config/vikix/projects"
echo "5000.00 1.00" > "$t/proc/uptime"
cat > "$t/bin/notify-send" <<'N'
#!/bin/sh
echo "$*" >> "${NOTIFIED:-/dev/null}"
N
cat > "$t/bin/term" <<'T'
#!/bin/sh
# A terminal: runs what follows -e, here, in the folder it was started in.
[ "$1" = "-e" ] && shift
exec "$@"
T
cat > "$t/bin/eval" <<'E'
#!/bin/sh
exit 0
E
cat > "$t/bin/agent" <<'A'
#!/bin/sh
# An agent: notes where it was started and its words (the task is the last).
printf '%s\t%s\n' "$PWD" "$*" >> "$AGENTS_LOG"
A
# Stand-ins for claude and codex: the plan's workers use them, and the
# scheduler starts none for a provider that isn't installed; the machine's own
# aren't there on GitHub's runner (2026-12-07: every run failed there). Never
# started: the stand-in agent above is.
for a in claude codex; do printf '#!/bin/sh\nexit 0\n' > "$t/bin/$a"; done
chmod +x "$t"/bin/*
export PATH="$t/bin:$PATH" NOTIFIED="$t/notified" AGENTS_LOG="$t/agents"
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }
not() { ! "$@"; }
agents() { python3 "$here/bin/vikix-agents" "$@" 2>&1 </dev/null || true; }
as() { local pid=$1; shift; VIKIX_AGENT_PID=$pid VIKIX_TESTER=0 python3 "$here/bin/vikix-agents" "$@" 2>&1 </dev/null || true; }
proc() {   # proc PID NAME FOLDER: an agent process in the made-up /proc
  mkdir -p "$t/proc/$1"
  printf '%s\0%s\0' "$2" "--some-flag" > "$t/proc/$1/cmdline"
  printf '%s (%s) S 1 %s 1 34816 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 100000 0 0\n' "$1" "$2" "$1" > "$t/proc/$1/stat"
  ln -sfn "$3" "$t/proc/$1/cwd"
}
gone() { rm -rf "$t/proc/$1"; }
round() { agents plan run "$plan" --once; }
wait_for() {   # wait_for WORDS COMMAND...: up to 15 s for the command's output to hold WORDS
  local _; for _ in $(seq 1 60); do grep -q "$1" <<<"$("${@:2}")" && return 0; sleep 0.25; done; return 1
}

# The project: a runner that records and fails when told, a release that merges
# the branch into main, removes the worktree and marks the record closed, as
# .claude/release does, and fails when told.
git -C "$t/src" init -q -b main book; cd "$t/src/book"; git config user.name T; git config user.email t@example.com
echo '# Log' > log.md; mkdir -p tests .claude
cat > tests/run.sh <<'R'
#!/bin/sh
{ printf '%s %s:' "$PWD" "$*"; ls *.md | tr '\n' ' '; echo; } >> "$TESTER_CALLS"
if [ -f "$TESTER_FAIL" ]; then echo "=== spell (1s)"; echo "FAIL: the spell check found 2 words"; echo "FAILED: spell"; exit 1; fi
echo "all passed: spell"
R
cat > .claude/release <<'R'
#!/bin/sh
# A stand-in for .claude/release TOPIC "line": the branch onto main, the worktree gone, the record closed.
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
echo "release $1: $2" >> "$RELEASES_LOG"
[ -f "$RELEASE_FAIL" ] && { echo "xx the tests failed"; exit 1; }
wt=$here-$1
git -C "$wt" rebase -q main
git -C "$here" merge -q --ff-only "$1"
python3 "$VIKIX_HANDOFF" closed "$(cd "$here" && cd "$(git rev-parse --git-common-dir)" && pwd)" "$wt" release || true
git -C "$here" worktree remove "$wt"
git -C "$here" branch -d "$1" >/dev/null
R
chmod +x tests/run.sh .claude/release; git add -A; git commit -q -m first
export RELEASES_LOG="$t/releases" VIKIX_HANDOFF="$here/lib/handoff.py"
cd "$here"
events() { cat "$HOME"/.local/state/vikix/office/events-*.jsonl 2>/dev/null || true; }

# --- The plan file, read and checked ---------------------------------------------------------
plan="$t/book.toml"
cat > "$plan" <<'P'
project = "book"
at-once = 2
gate = "me"

[[task]]
name = "intro"
desk = "part-one"
task = "Write the intro. Short and warm."

[[task]]
name = "middle"
desk = "part-one"
after = ["intro"]
task = "Write the middle, after the intro."
release = "Part one: the intro and the middle"

[[task]]
name = "index"
task = "Make the index."
no-tests = true

[[task]]
name = "cover"
after = ["middle", "index"]
task = "Design the cover."
agent = "codex"
push = true
P
out=$(agents plan status "$plan")
check "a plan file not run yet is read and shown: $(head -1 <<<"$out")" \
  grep -q '^Plan book (.*book.toml): book, 2 workers at once, your yes before a release; not run yet' <<<"$out"
check "its desks and tasks: $(tr '\n' '|' <<<"$out")" \
  bash -c 'grep -q "desk part-one: intro: ready to start" <<<"$1" && grep -q "desk index: index: ready to start" <<<"$1" && grep -q "desk cover: cover: after middle (part-one released), index (index released)" <<<"$1" && grep -q "^         middle               after intro" <<<"$1"' _ "$out"
printf 'project = "book"\n[[task]]\nname = "a"\ntask = "A"\n[[task]]\nname = "b"\ndesk = "a"\nafter = ["a"]\ntask = "B"\n[[task]]\nname = "c"\ndesk = "a"\nafter = ["b"]\ntask = "C"\n' > "$t/ok.toml"
check "a chain whose afters are at its own desk is fine" grep -q 'desk a: a: ready to start' <<<"$(agents plan status "$t/ok.toml")"
printf 'project = "book"\n[[task]]\nname = "a"\ntask = "A"\n[[task]]\nname = "b"\ntask = "B"\n[[task]]\nname = "c"\ndesk = "a"\nafter = ["b"]\ntask = "C"\n' > "$t/bad.toml"
out=$(agents plan status "$t/bad.toml")
check "a task after one at another desk needs a desk of its own: $out" \
  grep -q 'task 3 (c): after b, at another desk, so it needs a desk of its own, made from main once that desk is released; a has a already' <<<"$out"
printf 'project = "book"\n[[task]]\nname = "a"\ntask = "A"\nspeed = 3\n' > "$t/bad.toml"
check "an unknown key is refused with the task named" grep -q "task 1: 'speed'? a task has name, task, desk" <<<"$(agents plan status "$t/bad.toml")"
printf 'project = "book"\ngate = "boss"\n[[task]]\nname = "a"\ntask = "A"\n' > "$t/bad.toml"
check "the gate is me or none" grep -q 'gate is "me"' <<<"$(agents plan status "$t/bad.toml")"
printf 'project = "nowhere"\n[[task]]\nname = "a"\ntask = "A"\n' > "$t/bad.toml"
check "a project that isn't there is said" grep -q 'no project called nowhere' <<<"$(agents plan status "$t/bad.toml")"
printf 'project = "book"\n[[task]]\nname = "a"\n' > "$t/bad.toml"
check "a task needs its words" grep -q 'task 1 (a): task = "..." is the worker'"'"'s job' <<<"$(agents plan status "$t/bad.toml")"
check "no plan has run yet" grep -q 'no plan has run yet' <<<"$(agents plan status)"

# --- A busy queue: the round starts nothing, says so, and the desk isn't stopped --------------
# The queue's lock is held a moment by a launch, a release closing its desk
# or a snapshot (the music-sounds desk of 2026-10-17 was called stopped over
# one): the runner tries again within the round, then leaves it to the next.
mkdir -p "$HOME/.local/state/vikix/office"
flock "$HOME/.local/state/vikix/office/queue.lock" sleep 60 & lockpid=$!
sleep 0.3
out=$(round)
check "a busy queue is said, with the round count, the desks made first: $(tr '\n' '|' <<<"$out" | cut -c1-300)" \
  bash -c 'grep -q "\$ desk book part-one" <<<"$1" && grep -q "part-one: the queue is busy (round 1 of 5); intro is tried again next round" <<<"$1"' _ "$out"
check "no worker started" test ! -s "$t/agents"
check "the desk isn't stopped: $(agents plan status book | grep 'desk part-one')" bash -c '! grep -q "stopped" <<<"$1"' _ "$(agents plan status book)"
check "the note counts the busy round" python3 -c '
import glob, json, sys
n = json.load(open(glob.glob(sys.argv[1] + "/.local/state/vikix/office/plans/*.json")[0])); assert n["busy"] == {"part-one": 1, "index": 1}, n' "$HOME"
# flock's sleep holds the lock's fd too. Each kill may find its process gone
# already (flock ends as soon as its sleep is killed), and under set -e that
# ended the test outside a check, twice under a loaded run on 2026-10-22.
pkill -P "$lockpid" 2>/dev/null || true; kill "$lockpid" 2>/dev/null || true; wait "$lockpid" 2>/dev/null || true

# --- The first round: the desks made, a worker at each, up to at-once --------------------------
out=$(round)
check "the first round says what it did: $(tr '\n' '|' <<<"$out" | cut -c1-300)" \
  bash -c 'grep -q "runner started" <<<"$1" && grep -q "\$ worker .*/book-part-one Write the intro. Short and warm." <<<"$1" && grep -q "\$ worker .*/book-index Make the index. --no-tests" <<<"$1"' _ "$out"
check "two worktrees, two workers started in them, the task each one's first prompt: $(cat "$t/agents")" \
  bash -c '[ -d "$1/src/book-part-one" ] && [ -d "$1/src/book-index" ] && grep -q "^$1/src/book-part-one	Write the intro. Short and warm." "$1/agents" && grep -q "^$1/src/book-index	Make the index." "$1/agents" && [ "$(grep -c "	" "$1/agents")" = 2 ]' _ "$t"
check "the cover's desk waits (its befores at other desks)" test ! -d "$t/src/book-cover"
check "the records have the tasks" bash -c 'grep -q "^Task (user, just now): Write the intro" <<<"$(python3 "$1" handoff part-one)" && grep -q "^Tests: not run by themselves" <<<"$(python3 "$1" handoff index)"' _ "$here/bin/vikix-agents"
check "the event log has the two workers: $(events | cut -c1-100)" \
  bash -c '[ "$(grep -c "\"kind\": \"worker\"" <<<"$(cat)")" = 2 ]' <<<"$(events)"
out=$(agents plan status book)
check "the status by the plan's name: $(tr '\n' '|' <<<"$out" | cut -c1-300)" \
  bash -c 'grep -q "^Plan book .*; its runner isn.t running" <<<"$1" && grep -q "desk part-one: intro: the worker starts" <<<"$1" && grep -q "desk index: index: the worker starts" <<<"$1"' _ "$out"
proc 1001 claude "$t/src/book-part-one"; proc 1002 claude "$t/src/book-index"
sleep 2.5
out=$(round)
check "a second round starts nothing more (at-once 2, both at work): $out" test "$(grep -c "	" "$t/agents")" = 2
check "the status shows them at work" grep -q 'desk part-one: intro: claude 1001 at work' <<<"$(agents plan status book)"

# --- A hand-in: the tests run, then the worker is dismissed and the next task starts -----------
echo "intro" > "$t/src/book-part-one/intro.md"; git -C "$t/src/book-part-one" add intro.md; git -C "$t/src/book-part-one" commit -q -m intro
as 1001 handoff set --status review --summary "The intro is written" >/dev/null
check "the hand-in is an event" grep -q '"kind": "handoff".*"status": "review"' <<<"$(events)"
out=$(round)
check "the round starts the tests of a hand-in: $out" grep -q 'part-one: intro handed in; its tests started' <<<"$out"
check "and the status says so" grep -q 'desk part-one: intro: handed in (review)' <<<"$(agents plan status book)"
wait_for 'tests passed' agents handoff part-one || echo "FAIL: the tests never came back: $(agents handoff part-one | tail -5)"
check "the check is an event" grep -q '"kind": "tests done".*"ok": true' <<<"$(events)"
# The worker, a real process standing in, is dismissed once its tests are in.
sleep 300 & spid=$!; gone 1001; proc "$spid" claude "$t/src/book-part-one"
out=$(round)
check "tests passed: the worker is dismissed: $out" grep -q "part-one: intro is in; its worker dismissed, the desk goes on" <<<"$out"
check "it was asked to exit (SIGTERM)" bash -c 'for i in $(seq 1 20); do kill -0 "$1" 2>/dev/null || exit 0; sleep 0.1; done; exit 1' _ "$spid"
gone "$spid"
# Someone seated again after the dismissal (resume, a terminal by hand) is
# the user's and stays; the desk waits under Needs you instead of going quiet.
proc 1008 claude "$t/src/book-part-one"
out=$(round)
check "a worker back at a finished desk is Needs you, not dismissed again: $(tr '\n' '|' <<<"$out" | cut -c1-300)" \
  grep -q "needs you: part-one: intro is in, but claude 1008 sits at the desk again: the next task waits until the desk is free (vikix agents dismiss $t/src/book-part-one)" <<<"$out"
check "nothing started meanwhile" test "$(grep -c "	" "$t/agents")" = 2
check "the status says so: $(agents plan status book | grep -A1 'part-one' | head -2 | tr '\n' '|')" grep -q 'desk part-one: intro is in; waits for claude 1008 to leave the desk' <<<"$(agents plan status book)"
gone 1008
out=$(round)
check "the next task of the chain starts at the same desk: $out" grep -q '\$ worker .*/book-part-one Write the middle, after the intro.' <<<"$out"
check "the record's history has the intro, and the task is the middle" \
  bash -c 'grep -q "^Task (user, just now): Write the middle" <<<"$1" && grep -q "review  Write the intro" <<<"$1"' _ "$(agents handoff part-one)"
check "the middle's worker started in the same worktree" grep -q "^$t/src/book-part-one	Write the middle, after the intro.$" "$t/agents"

# --- A failed round: the next worker told why; the third failure stops the desk ---------------
proc 1003 claude "$t/src/book-part-one"
echo "middle" > "$t/src/book-part-one/middle.md"; git -C "$t/src/book-part-one" add middle.md; git -C "$t/src/book-part-one" commit -q -m middle
touch "$TESTER_FAIL"
as 1003 handoff set --status review >/dev/null
round >/dev/null
wait_for 'FAILED  tests/run.sh' agents handoff part-one || echo "FAIL: the failing tests never came back"
gone 1003
out=$(round)
check "a failed round starts the next, the failure in the inbox: $out" grep -q 'worker .*/book-part-one Write the middle, after the intro.' <<<"$out"
check "the inbox says which round and what failed: $(agents handoff part-one | grep 'round 2')" \
  grep -q 'vikix (just now): plan book, round 2 of 3 for this task: round 1 handed in (review); tests failed: failed: spell' <<<"$(agents handoff part-one)"
check "the status counts the round" grep -q 'middle .*(round 2)' <<<"$(agents plan status book)"
# The second round: the worker leaves without handing in.
proc 1004 claude "$t/src/book-part-one"; sleep 0.5; gone 1004; sleep 1.5
out=$(VIKIX_PLAN_GRACE=1 round)
check "a worker that left without handing in is a failed round too: $out" grep -q 'worker .*/book-part-one Write the middle' <<<"$out"
check "told so" grep -q 'round 3 of 3 for this task: round 2 the worker left without handing in' <<<"$(agents handoff part-one)"
# The third: tests fail again, and the desk stops under Needs you.
proc 1005 claude "$t/src/book-part-one"
echo "middle 3" > "$t/src/book-part-one/middle.md"; git -C "$t/src/book-part-one" commit -q -am middle3
as 1005 handoff set --status review >/dev/null
round >/dev/null
wait_for 'FAILED  tests/run.sh' agents handoff part-one || echo "FAIL: the third round's tests never came back"
gone 1005
out=$(round)
check "the third failure stops the desk: $out" grep -q 'needs you: part-one: middle failed 3 rounds' <<<"$out"
check "the desk is set waiting by vikix (under Needs you), with why: $(agents handoff part-one | grep -i 'status')" \
  grep -q 'Status: waiting (vikix, just now)' <<<"$(agents handoff part-one)"
check "the user is told once (the worker back at the desk, above, was the other)" bash -c '[ "$(grep -c "needs you" "$1")" = 2 ]' _ "$NOTIFIED"
check "the status says Needs you: $(agents plan status book | grep -A1 'Needs you')" grep -q '^Needs you:' <<<"$(agents plan status book)"
check "no fourth worker" test "$(grep -c "^$t/src/book-part-one	Write the middle" "$t/agents")" = 3
round >/dev/null
check "and says it once" bash -c '[ "$(grep -c "needs you" "$1")" = 2 ]' _ "$NOTIFIED"
# The user hands the task in; the tests pass; the chain goes on to its release, held for the yes.
rm -f "$TESTER_FAIL"
# A yes is to the desk as it stands: one given now, before the fix is committed, is for
# this commit, and asks again once the desk has another. A desk not made yet, or one with
# files uncommitted, has nothing to say yes to.
early=$(git -C "$t/src/book-part-one" rev-parse --short=7 HEAD)
out=$(agents plan release part-one)
check "a yes names the commit it is for: $out" grep -q "yes to the release of part-one (plan book) as it stands, at $early: .*a commit after this asks again" <<<"$out"
out=$(agents plan release cover 2>&1) || true
check "a desk not made yet has nothing to say yes to: $out" grep -q 'cover has no desk yet: there is nothing to say yes to' <<<"$out"
echo "middle, fixed" > "$t/src/book-part-one/middle.md"
out=$(agents plan release part-one 2>&1) || true
check "nor has one with files uncommitted: $out" grep -q 'part-one has 1 file not committed: a yes is to a commit' <<<"$out"
git -C "$t/src/book-part-one" commit -q -am fixed
late=$(git -C "$t/src/book-part-one" rev-parse --short=7 HEAD)
agents handoff set --desk part-one --status finished >/dev/null
round >/dev/null
# The handoff retains earlier passing checks. Wait for this round's release
# gate itself, rather than matching an older "tests passed" inbox entry.
for _ in $(seq 1 60); do
  out=$(round)
  grep -q 'needs you: part-one: ready to release' <<<"$out" && break
  sleep 0.25
done
check "the chain's end is held for the yes (gate me), the early one being for another commit: $out" \
  grep -q "needs you: part-one: ready to release, changed since your yes ($early then, $late now): vikix agents plan release part-one is your yes" <<<"$out"
check "the status says so" grep -q 'ready to release: your yes again, it changed' <<<"$(agents plan status book)"
check "nothing released yet" test ! -f "$RELEASES_LOG"
out=$(agents plan release part-one)
check "the yes: $out" grep -q 'yes to the release of part-one (plan book)' <<<"$out"
out=$(round)
check "the release starts: $out" grep -q 'part-one: release started (Part one: the intro and the middle)' <<<"$out"
wait_for 'release part-one' cat "$RELEASES_LOG" || echo "FAIL: the release never ran"
for _ in $(seq 1 40); do [ -d "$t/src/book-part-one" ] || break; sleep 0.25; done
check "the release stand-in merged and removed the desk" bash -c '[ ! -d "$1/src/book-part-one" ] && git -C "$1/src/book" log --oneline | grep -q middle' _ "$t"
check "the desk's closing is an event" grep -q '"kind": "closed".*"by": "release"' <<<"$(events)"
out=$(round)
check "the desk is released: $out" grep -q 'part-one: released' <<<"$out"
check "the cover still waits for the index" grep -q 'desk cover: cover: after index (index released)' <<<"$(agents plan status book)"

# --- A task with no-tests: the hand-in alone; a release that fails needs you -------------------
echo "index" > "$t/src/book-index/index.md"; git -C "$t/src/book-index" add index.md; git -C "$t/src/book-index" commit -q -m index
as 1002 handoff set --status finished >/dev/null
gone 1002
agents plan release index >/dev/null
touch "$RELEASE_FAIL"
out=$(round)
check "no tests wanted: the hand-in alone, and the release starts: $out" grep -q 'index: release started (Make the index)' <<<"$out"
wait_for 'release index' cat "$RELEASES_LOG" || echo "FAIL: the index release never ran"
sleep 1
out=$(round)
check "a release that failed needs you: $out" grep -q 'needs you: index: its release failed; .*index.release.log says why, vikix agents plan release index tries again' <<<"$out"
rm -f "$RELEASE_FAIL"
agents plan release index >/dev/null
round >/dev/null
wait_for 'release index' bash -c 'grep -c "release index" "$RELEASES_LOG"' 2>/dev/null || true
for _ in $(seq 1 40); do [ -d "$t/src/book-index" ] || break; sleep 0.25; done
check "release again: the desk released" test ! -d "$t/src/book-index"
out=$(round)
check "both befores released: the cover starts at a fresh desk, with its worker's choices: $out" \
  grep -q '\$ worker .*/book-cover Design the cover. --use codex --push' <<<"$out"
check "its worktree is made from main after the releases" bash -c '[ -f "$1/src/book-cover/intro.md" ] && [ -f "$1/src/book-cover/index.md" ]' _ "$t"
proc 1006 codex "$t/src/book-cover"

# --- Pause, stop, run again; the runner as a process; the Office's view -------------------------
out=$(agents plan pause book)
check "pause: $out" grep -q 'plan book paused: the workers at work carry on, nothing new starts' <<<"$out"
check "the status says paused" grep -q '; paused: nothing new starts' <<<"$(agents plan status book)"
out=$(agents plan run "$plan")
check "run again starts the runner as a process and carries on: $out" grep -q 'plan book runs (pid [0-9]*): 4 tasks at 3 desks of book' <<<"$out"
pid=$(sed -n 's/.*pid \([0-9]*\)).*/\1/p' <<<"$out" | head -1)
check "the status says running" grep -q "; running (pid $pid)" <<<"$(agents plan status book)"
out=$(agents plan run "$plan")
check "run while running says so: $out" grep -q 'plan book is running already' <<<"$out"
out=$(agents plan stop book)
check "stop: $out" grep -q 'plan book stopped: its runner ends, the workers at work carry on' <<<"$out"
check "the runner's process ended" bash -c 'for i in $(seq 1 40); do kill -0 "$1" 2>/dev/null || exit 0; sleep 0.25; done; exit 1' _ "$pid"
check "the log has what it did" grep -q 'runner started' <<<"$(agents plan log book)"
out=$(agents office --json)
check "the Office's snapshot has the plan, its desks and what needs you: $(python3 -c 'import json,sys; p=json.load(sys.stdin)["plans"][0]; print(p["name"], p["state"], [d["topic"] for d in p["desks"]])' <<<"$out")" \
  python3 -c 'import json,sys; p=json.load(sys.stdin)["plans"][0]; assert p["name"]=="book" and p["state"]=="stopped" and [d["topic"] for d in p["desks"]]==["part-one","index","cover"] and p["desks"][0]["released"] and p["desks"][2]["tasks"][0]["state"]=="running"' <<<"$out"

# --- Templates, a plan written from one, drafts; the Office's New plan ---------------------------
out=$(agents plan templates)
for tp in one-task build-chain two-desks; do
  check "templates lists $tp with its line: $out" grep -q "^$tp  *[a-z].*" <<<"$out"
  check "$tp reads as a plan" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import plan; plan.read_plan(sys.argv[2])' "$here/lib" "$here/config/plans/$tp.toml"
  check "$tp's first line says what it is for" grep -q "^# $tp — ." "$here/config/plans/$tp.toml"
  check "$tp's project is the placeholder" grep -q '^project = "PROJECT"' "$here/config/plans/$tp.toml"
  check "$tp's tasks are EDIT: lines" grep -q '^task = "EDIT: ' "$here/config/plans/$tp.toml"
done
check "the templates say where a copy goes" grep -q 'writes one to ~/.config/vikix/plans/NAME.toml' <<<"$out"
out=$(agents plan new build-chain chapters book --gate none)
check "plan new writes the copy and names the EDIT: lines: $out" grep -q 'plan chapters written to ~/.config/vikix/plans/chapters.toml from build-chain: write its EDIT: lines (build, tests, guide), then' <<<"$out"
draft="$HOME/.config/vikix/plans/chapters.toml"
check "the project is filled in" grep -q '^project = "book"' "$draft"
check "the gate asked for, its comment kept" grep -q '^gate = "none" .*#' "$draft"
check "the desks are named for the plan" bash -c '[ "$(grep -c "^desk = \"chapters\"" "$1")" = 3 ]' _ "$draft"
check "the template's comments explain the file" grep -q '^# build-chain — ' "$draft"
out=$(agents plan new build-chain chapters book)
check "a plan that is there is refused: $out" grep -q 'is there already: another name, or edit that one' <<<"$out"
out=$(agents plan new nope x book)
check "no such template: $out" grep -q 'no template called nope' <<<"$out"
out=$(agents plan new one-task 'Bad Name' book)
check "a name that is no word: $out" grep -q "a plan's name is a word" <<<"$out"
check "nothing written for the refusals" bash -c '[ "$(ls "$1"/.config/vikix/plans/*.toml | wc -l)" = 1 ]' _ "$HOME"
out=$(agents plan new two-desks cover book --at-once 3)
check "at-once asked for" grep -q '^at-once = 3' "$HOME/.config/vikix/plans/cover.toml"
check "several desks named for the plan" grep -q '^desk = "cover-together"' "$HOME/.config/vikix/plans/cover.toml"
out=$(agents plan status)
check "status lists the drafts not run yet: $out" grep -q 'Not run yet (~/.config/vikix/plans): \(chapters, cover\|cover, chapters\)' <<<"$out"
out=$(agents plan status chapters)
check "a draft's status by its name, with what it needs: $out" grep -q "still the template's words (EDIT: lines) at build, tests, guide: write them first" <<<"$out"
out=$(agents plan run "$draft")
check "run refuses the EDIT: lines: $out" grep -q 'build, tests, guide still hold the template.s words (EDIT: lines): write them first' <<<"$out"
check "no note was made for it" bash -c '! ls "$1"/.local/state/vikix/office/plans/*.json 2>/dev/null | xargs grep -l chapters.toml' _ "$HOME" 2>/dev/null
# Your own template stands in for Vikix's of the same name, and brings its own words.
mkdir -p "$HOME/.config/vikix/plans/templates"
printf '# one-task — mine: one task, my way\nproject = "PROJECT"\n[[task]]\nname = "it"\ndesk = "topic"\ntask = "EDIT: mine"\n' > "$HOME/.config/vikix/plans/templates/one-task.toml"
printf '# bad — not a plan\nproject = 1\n' > "$HOME/.config/vikix/plans/templates/bad.toml"
out=$(agents plan templates)
check "your template stands in for Vikix's, marked yours: $out" grep -q '^one-task  *mine: one task, my way  (yours)' <<<"$out"
check "Vikix's of that name is gone from the list" bash -c '[ "$(grep -c "^one-task " <<<"$1")" = 1 ]' _ "$out"
check "a template that doesn't read as a plan is listed with why: $out" grep -q "^bad .*(yours)  (can't be read: .*project = \"NAME\"" <<<"$out"
out=$(agents plan new one-task mine book)
check "the copy is yours: $out" grep -q '^task = "EDIT: mine"' "$HOME/.config/vikix/plans/mine.toml"
out=$(agents plan new bad worse book)
check "a template that doesn't read as a plan is refused and the copy removed: $out" grep -q "the copy doesn't read as a plan, so it was removed again" <<<"$out"
check "nothing left of it" test ! -e "$HOME/.config/vikix/plans/worse.toml"
# The Office: the drafts in the snapshot with their state, and its New plan.
out=$(agents office --json)
check "the Office's snapshot has the drafts, each a draft with its EDIT: lines and what it needs: $(python3 -c 'import json,sys; print([(p["name"], p["state"], p["draft"], p["edit"]) for p in json.load(sys.stdin)["plans"]])' <<<"$out")" \
  python3 -c '
import json, sys
plans = {p["name"]: p for p in json.load(sys.stdin)["plans"]}
assert plans["book"]["draft"] is False and plans["book"]["edit"] == []
c = plans["chapters"]
assert c["draft"] and c["state"] == "draft" and c["project"] == "book" and c["edit"] == ["build", "tests", "guide"]
assert [d["topic"] for d in c["desks"]] == ["chapters"] and c["needs"] == ["still the template'"'"'s words (EDIT: lines) at build, tests, guide: write them first"]
assert plans["cover"]["edit"] == ["first", "second", "together"] and [d["topic"] for d in plans["cover"]["desks"]] == ["cover-one", "cover-two", "cover-together"]
' <<<"$out"
out=$(agents office --plan build-chain office-made book --at-once 2 --gate me)
check "office --plan answers with the file alone: $out" test "$out" = "$HOME/.config/vikix/plans/office-made.toml"
check "with its settings" bash -c 'grep -q "^at-once = 2" "$1" && grep -q "^gate = \"me\"" "$1"' _ "$out"
out=$(agents office --plan build-chain office-made book)
check "office --plan refuses what plan new refuses: $out" grep -q 'is there already' <<<"$out"
# The form's tasks (--tasks, JSON on stdin): the plan composed from them, the template's head
# comment kept, each desk named for the plan; a task's words left to the template still need you.
out=$(python3 "$here/bin/vikix-agents" office --plan build-chain composed book --tasks 2>&1 <<<'[{"name":"build","desk":"topic","task":"Build the index.\nTwo lines.","release":"The index","acceptance":["a line"],"agent":"codex","local":true},{"name":"tests","desk":"topic","after":["build"],"task":"EDIT: the tests"}]' || true)
check "office --plan --tasks composes the plan from the form's tasks: $out" test "$out" = "$HOME/.config/vikix/plans/composed.toml"
check "with the words in, the desks named for the plan, the template's head kept: $(cat "$out" 2>/dev/null)" bash -c '
  grep -q "^# build-chain — " "$1" && grep -q "^project = \"book\"" "$1" && grep -q "^gate = \"me\"" "$1" && grep -q "^desk = \"composed\"" "$1" &&
  grep -q "^task = \"\"\"" "$1" && grep -q "^Two lines.\"\"\"" "$1" && grep -q "^release = \"The index\"" "$1" && grep -q "^acceptance = \[\"a line\"\]" "$1" &&
  grep -q "^agent = \"codex\"" "$1" && grep -q "^local = true" "$1" && grep -q "^after = \[\"build\"\]" "$1" && ! grep -q "^push" "$1"' _ "$out"
out=$(agents plan status composed)
check "the task left to the template still needs you, the other not: $out" grep -q "(EDIT: lines) at tests: write them first" <<<"$out"
out=$(python3 "$here/bin/vikix-agents" office --plan build-chain composed-bad book --tasks 2>&1 <<<'[{"name":"x","task":""}]' || true)
check "a task without words is refused, in read_plan's words: $out" grep -q "is the worker's job" <<<"$out"
out=$(python3 "$here/bin/vikix-agents" office --plan build-chain composed-bad book --tasks 2>&1 <<<'[{"name":"x","task":"ok","when":"now"}]' || true)
check "a key no task has is refused: $out" grep -q "'when'? a task has" <<<"$out"
out=$(python3 "$here/bin/vikix-agents" office --plan build-chain composed-bad book --tasks 2>&1 <<<'{"name":"x"}' || true)
check "the tasks are a JSON list: $out" grep -q 'are a JSON list' <<<"$out"
check "nothing written for a refusal" test ! -e "$HOME/.config/vikix/plans/composed-bad.toml"
out=$(agents office --form)
check "the form's offer has the templates, each with its tasks, and where a plan goes: $(python3 -c 'import json,sys; d=json.load(sys.stdin); print([t["name"] for t in d["templates"]], d["plans_folder"])' <<<"$out")" \
  python3 -c '
import json, sys, os
d = json.load(sys.stdin)
assert [t["name"] for t in d["templates"]] == ["one-task", "build-chain", "two-desks"] and d["templates"][0]["yours"] and not d["templates"][1]["yours"]
assert d["plans_folder"] == os.path.expanduser("~/.config/vikix/plans")
assert [t["name"] for t in d["templates"][1]["tasks"]] == ["build", "tests", "guide"] and d["templates"][1]["gate"] == "me" and d["templates"][1]["at_once"] == 1
assert d["templates"][1]["tasks"][1]["after"] == ["build"] and d["templates"][1]["tasks"][0]["text"].startswith("EDIT: ")
' <<<"$out"

[ "$fail" = 0 ] && echo "plan: ok (a plan read and checked; desks made and workers started up to at-once, a busy queue tried again next round; a hand-in tested, the worker dismissed, a worker back at the desk Needs you, the chain's next task; failed rounds told, the third stops the desk under Needs you; the release at the chain's end, held for the yes, tried again after a failure; a task after other desks at a fresh one; pause, stop, run again; the event log; templates, a plan written from one, drafts, the Office's New plan and a plan composed from its form's tasks)"
exit $fail
