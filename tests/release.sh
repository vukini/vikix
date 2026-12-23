#!/usr/bin/env bash
# tests/release.sh — .claude/release: a branch onto main, the version, the tag.
#
#   A topic is merged, VERSION goes up by one (--middle: the middle number,
#   the last from 0), the release commit has the
#   summary (and a co-author when given), it is tagged, and the worktree
#   and the branch are gone. When main has moved on, the topic is put on
#   top of it first. Two topics that changed the same line: the second is
#   refused and nothing changes (no version, no tag, its worktree as it
#   was). Tests that fail, changes not committed, a main folder with
#   changes of its own, a topic with nothing new: each refused, nothing
#   changed. Two releases at once both land, one after the other, with
#   numbers of their own. --plain merges without a version; --keep leaves
#   the worktree; --tests none runs none. The desk's record (the office's)
#   is marked closed by the release, and none is made for a desk without
#   one. --queue: nothing when nothing
#   is releasing; with one testing and one waiting, the one whose turn it
#   is first, each with what it is doing and its summary; a note left by a
#   release that died is cleared and said as a release that stopped; none
#   left when they have landed. No release ends unsaid: each end is kept
#   (released, refused with why and the tests' log, stopped when ended from
#   outside) and --queue lists the last day's; one refused is a notification
#   (a stand-in's); one waiting says for whom, and when the lock is held by
#   no release at all, by which process. With an
#   origin, a main behind it (a release made elsewhere) is refused with
#   nothing changed, and goes once pulled; an origin that can't be reached
#   is said, and the release goes on. What the user accepted in the Office
#   is one commit: a commit after it is refused with nothing changed until
#   accepted again, the release's own rebase carries the acceptance, a
#   rebase at the desk doesn't, and a desk nobody accepted goes as before.
#
# In a made-up repository: git only, no network (the origin is a folder).

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
unset XDG_STATE_HOME   # the desks' records go under this test's home
here=$(cd "$(dirname "$0")/.." && pwd)
command -v flock >/dev/null || { echo "SKIP: release: needs flock"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export HOME="$t/home" GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME"; printf '[init]\n\tdefaultBranch = main\n' > "$t/gitconfig"
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }
not() { ! "$@"; }

# A repository shaped like Vikix: VERSION, .claude/release, and tests that
# pass unless the folder they run in has a file called fail.
r="$t/vikix"
mkdir -p "$r/.claude" "$r/tests"
cp "$here/.claude/release" "$r/.claude/"
printf '0.1.5\n' > "$r/VERSION"
printf 'one\ntwo\nthree\n' > "$r/words"
cat > "$r/tests/run.sh" <<'END'
#!/bin/sh
echo "run.sh $*" >> "$(dirname "$0")/../.git-test-calls" 2>/dev/null || true
while [ -e "$(dirname "$0")/../../hold" ]; do sleep 0.2; done   # held up while the test says so
if [ -e "$(dirname "$0")/../says" ]; then cat "$(dirname "$0")/../says"; exit "$(cat "$(dirname "$0")/../exits")"; fi
[ -e "$(dirname "$0")/../fail" ] && { echo "FAIL: made to"; echo "FAILED: made"; exit 1; }
echo "all passed: made-up"
END
chmod +x "$r/tests/run.sh"
printf '.git-test-calls\nsays\nexits\n' > "$r/.gitignore"
# A project of vikix project's (a log, under a root): where vikix agents looks for release notes.
printf '# Log: Vikix\n' > "$r/log.md"
# The desks' records: the release marks a desk's closed through lib/handoff.py.
mkdir -p "$r/lib"; cp "$here/lib/handoff.py" "$here/lib/tasks.py" "$r/lib/"
mkdir -p "$HOME/.config/vikix"; printf 'root=%s\n' "$t" > "$HOME/.config/vikix/projects"
git -C "$r" init -q
git -C "$r" add -A && git -C "$r" commit -q -m "Vikix 0.1.5: the start"
git -C "$r" tag v0.1.5

topic() {   # topic NAME FILE TEXT: a worktree with one commit that writes TEXT to FILE
  git -C "$r" worktree add -q "$t/vikix-$1" -b "$1" 2>/dev/null
  printf '%s\n' "$3" > "$t/vikix-$1/$2"
  git -C "$t/vikix-$1" add "$2" && git -C "$t/vikix-$1" commit -q -m "$1: $2"
}
release() { "$r/.claude/release" "$@" 2>&1; }
records="$HOME/.local/state/vikix/office/desks"
record() {   # record TOPIC TASK: a desk record for the worktree of TOPIC, as vikix agents desk --task makes one, its task record too
  python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import handoff as H; import tasks as T
def change(r):
    H.set_task(r, sys.argv[4], "user")
    r["task"]["id"] = T.new(sys.argv[4], "vikix", "user", desk=T.desk_of_record(r))["id"]
H.update(sys.argv[2], sys.argv[3], change, branch=sys.argv[5])' \
    "$r/lib" "$r/.git" "$t/vikix-$1" "$2" "$1" >/dev/null
}
record_of() {   # record_of TOPIC: the record whose worktree is TOPIC's, as JSON
  python3 -c 'import json, sys, glob
for f in glob.glob(sys.argv[1] + "/*.json"):
    r = json.load(open(f))
    if r["desk"]["worktree"].endswith("/vikix-" + sys.argv[2]): print(json.dumps(r))' "$records" "$1"
}
version() { cat "$r/VERSION"; }
head_of() { git -C "$r" log -1 --format=%s; }
state() { echo "$(version) $(git -C "$r" rev-parse --short HEAD) $(git -C "$r" tag | wc -l)"; }

# --- A release ---------------------------------------------------------------------
topic a file-a "from a"
record a "A thing to do"
out=$(release a "A thing" --co-author "Claude <c@example.com>") && code=0 || code=$?
check "a release should succeed: $code $out" test "$code" = 0
check "VERSION goes up by one: $(version)" test "$(version)" = 0.1.6
check "the release commit carries the summary: $(head_of)" test "$(head_of)" = "Vikix 0.1.6: A thing"
check "and the co-author" grep -q '^Co-Authored-By: Claude <c@example.com>$' <<<"$(git -C "$r" log -1 --format=%B)"
check "it is tagged" bash -c "git -C '$r' rev-parse -q --verify refs/tags/v0.1.6 >/dev/null"
check "the tag is on the release commit" test "$(git -C "$r" rev-parse v0.1.6)" = "$(git -C "$r" rev-parse HEAD)"
check "the topic's work is on main" test "$(cat "$r/file-a")" = "from a"
check "its worktree and branch are gone" bash -c "[ ! -e '$t/vikix-a' ] && ! git -C '$r' rev-parse -q --verify refs/heads/a >/dev/null"
check "the tests its changes reach were run, against main: $(cat "$t/vikix-a/.git-test-calls" 2>/dev/null || echo gone-with-the-worktree)" grep -q 'tests (changed)' <<<"$out"
check "it says it isn't pushed" grep -q 'not pushed' <<<"$out"
rec=$(record_of a)
check "the desk's record is marked closed by the release, and kept: $rec" python3 -c 'import json, sys
r = json.loads(sys.argv[1]); assert r["desk"]["closed"] > 0 and r["task"]["text"] == "A thing to do", r
assert r["log"][-1]["what"] == "desk closed" and r["log"][-1]["by"] == "release", r["log"]' "$rec"
check "the desk's task record is released and completed, with the version, in its events: $(cat "$HOME"/.local/state/vikix/office/events-*.jsonl | grep -c released)" python3 -B -c '
import json, sys, glob
sys.path.insert(0, sys.argv[1]); import tasks as T
t = [t for t in T.all_tasks() if t["text"] == "A thing to do"][0]
assert t["status"]["value"] == "completed" and t["status"]["by"] == "release" and t["done"], t["status"]
kinds = [e["kind"] for e in T.events_read(task=t["id"])]
assert kinds[:2] == ["completed", "released"], kinds
assert [e for e in T.events_read(task=t["id"]) if e["kind"] == "released"][0]["data"]["version"] == "0.1.6", kinds' "$r/lib"
check "a handoff with no status gets finished and the release's line, by release: $rec" python3 -c 'import json, sys
h = json.loads(sys.argv[1])["handoff"]
assert h["status"]["value"] == "finished" and h["status"]["by"] == "release", h
assert h["summary"]["text"] == "A thing" and h["summary"]["by"] == "release", h' "$rec"

# --- main has moved on ----------------------------------------------------------------
topic b file-b "from b"; topic c file-c "from c"
release b "B" >/dev/null
out=$(release c "C") && code=0 || code=$?
check "a topic behind main is put on top of it and released: $code $out" bash -c "[ $code = 0 ] && grep -q 'main has moved on' <<<\"\$1\"" _ "$out"
check "both are there, with numbers of their own: $(version)" bash -c "[ '$(version)' = 0.1.8 ] && [ -e '$r/file-b' ] && [ -e '$r/file-c' ]"
check "a desk without a record gets none from its release: $(ls "$records")" test "$(ls "$records"/*.json | wc -l)" = 1
check "main was never rewritten: every release is behind the newest" bash -c "git -C '$r' merge-base --is-ancestor v0.1.6 HEAD && git -C '$r' merge-base --is-ancestor v0.1.7 HEAD"

# --- The same line, twice -------------------------------------------------------------
topic d words "d's words"; topic e words "e's words"
record d "D's thing"
python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import handoff as H
H.update(sys.argv[2], sys.argv[3], lambda r: H.set_handoff(r, "claude 1", status="review", summary="d is done"))' \
  "$r/lib" "$r/.git" "$t/vikix-d" >/dev/null
release d "D" >/dev/null
rec=$(record_of d)
check "a status the agent wrote stays through the release: $rec" python3 -c 'import json, sys
h = json.loads(sys.argv[1])["handoff"]; assert h["status"]["value"] == "review" and h["summary"]["text"] == "d is done", h' "$rec"
before=$(state)
out=$(release e "E") && code=0 || code=$?
check "a topic that changed the same line is refused: $code $out" bash -c "[ $code != 0 ] && grep -q 'changed the same lines (words' <<<\"\$1\"" _ "$out"
check "and nothing changed: no version, no tag, no merge: $(state)" test "$(state)" = "$before"
check "its worktree is as it was, not in the middle of a rebase" bash -c "[ \"\$(cat '$t/vikix-e/words')\" = \"e's words\" ] && [ -z \"\$(git -C '$t/vikix-e' status --porcelain)\" ]"
git -C "$r" worktree remove --force "$t/vikix-e"; git -C "$r" branch -q -D e

# --- Only a run that says it passed is a pass -----------------------------------------
topic s1 file-s "from s1"
says() { printf '%s\n' "$2" > "$t/vikix-s1/says"; echo "$1" > "$t/vikix-s1/exits"; }
before=$(state)
says 3 "not checked here:
  tray: needs Xvfb
NOT CHECKED: tray"
out=$(release s1 "S") && code=0 || code=$?
check "a test that couldn't run stops the release, saying which and why: $code $out" \
  bash -c "[ $code != 0 ] && grep -q 'tray: needs Xvfb' <<<\"\$1\" && grep -q 'a test skipped is no pass' <<<\"\$1\"" _ "$out"
says 0 ""
out=$(release s1 "S") && code=0 || code=$?
check "so does a run that ends well saying nothing: $code $out" bash -c "[ $code != 0 ] && grep -q 'without saying all passed' <<<\"\$1\"" _ "$out"
says 4 "some other runner's exit 4"
out=$(release s1 "S") && code=0 || code=$?
check "an exit 4 that doesn't say why is a failure: $code $out" bash -c "[ $code != 0 ] && grep -q 'the tests failed' <<<\"\$1\"" _ "$out"
check "nothing merged any of these times: $(state)" test "$(state)" = "$before"
# The desk's record: a run from a later commit than main saw a part of the change.
sha=$(git -C "$t/vikix-s1" rev-parse HEAD)
vouch() { python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import handoff as H
H.update(sys.argv[2], sys.argv[3], lambda r: H.add_check(r, sys.argv[4], True, "t", sys.argv[3], outcome=sys.argv[5]))' "$r/lib" "$r/.git" "$t/vikix-s1" "$1" "${2:-}" >/dev/null
  python3 -B "$r/lib/handoff.py" fresh-check "$r/.git" "$t/vikix-s1" "$sha" changed main; }
check "a run of --changed HEAD doesn't stand in for the release's" not vouch "tests/run.sh --changed HEAD"
check "nor one no test covered" not vouch "tests/run.sh --changed main" uncovered
check "nor one where a test was let skip" not vouch "tests/run.sh --changed main (may skip: tray)"
check "one from main does" vouch "tests/run.sh --changed main" >/dev/null
check "until a later one couldn't check it all" not vouch "tests/run.sh --changed main" unchecked
says 4 "NOTHING TO TEST: nothing changed that a test covers"
out=$(release s1 "S" --plain) && code=0 || code=$?
check "a change no test covers goes on, said as that and not as passed: $code $out" \
  bash -c "[ $code = 0 ] && grep -q 'no test covers what s1 changed: nothing was checked' <<<\"\$1\" && ! grep -q 'all passed' <<<\"\$1\"" _ "$out"

# --- Refused, nothing changed ---------------------------------------------------------
topic f file-f "from f"; touch "$t/vikix-f/fail"; printf 'fail\n' >> "$t/vikix-f/.gitignore"; git -C "$t/vikix-f" add .gitignore; git -C "$t/vikix-f" commit -q -m "f: ignore"
before=$(state)
out=$(release f "F") && code=0 || code=$?
check "tests that fail stop it: $code $out" bash -c "[ $code != 0 ] && grep -q 'the tests failed' <<<\"\$1\" && grep -q 'Nothing merged' <<<\"\$1\"" _ "$out"
check "with nothing merged: $(state)" test "$(state)" = "$before"
check "the failures are shown" grep -q 'FAIL: made to' <<<"$out"
check "the run's log is kept, one a release, named for the topic: $(ls "$r/.git/vikix-release-tests/" 2>/dev/null | tr '\n' ' ')" \
  bash -c "ls '$r/.git/vikix-release-tests/'f-*.log >/dev/null 2>&1 && grep -q 'all they said: $r/.git/vikix-release-tests/f-' <<<\"\$1\"" _ "$out"
check "and the machine's state is said as the tests begin" grep -qE 'tests \(changed\), in .* \(load .* on [0-9?]+ cores; [0-9]+ test\(s\) of other runs on the machine\)' <<<"$out"
out=$(release f "F" --tests none) && code=0 || code=$?
check "--tests none runs none (you ran them): $code" bash -c "[ $code = 0 ] && grep -q 'tests: not run' <<<\"\$1\"" _ "$out"

# --- The record's own check vouches for the commit -------------------------------------
# One commit was tested four times in a day (the worker's run, the tester at the hand-in,
# the release twice; 2026-10-11): a passing run of the runner on the very commit, as wide
# as the release's, with a clean tree, is enough; a run of named tests, a check on an older
# commit, or a failed run after the passing one is not.
checked() {   # checked TOPIC NAME OK [NOTE]: a check in TOPIC's record, on its worktree's commit now
  python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import handoff as H
H.update(sys.argv[2], sys.argv[3], lambda r: H.add_check(r, sys.argv[4], sys.argv[5] == "ok", "vikix", sys.argv[3], sys.argv[6]), branch=sys.argv[7])' \
    "$r/lib" "$r/.git" "$t/vikix-$1" "$2" "$3" "${4:-}" "$1" >/dev/null
}
was=$(git -C "$r" rev-parse --short=7 main)   # what the tester names: where the branch left main
topic tg file-tg "from g"; record tg "G, tested already"; checked tg "tests/run.sh --changed $was" ok "passed in 9 s"
out=$(release tg "G" --keep) && code=0 || code=$?
check "a passing check on the very commit: the tests are skipped, and said: $code $out" \
  bash -c "[ $code = 0 ] && grep -q 'tests: not run: the desk.s record has tests/run.sh --changed $was passed on [0-9a-f]* with a clean tree (vikix, just now: passed in 9 s)' <<<\"\$1\" && ! grep -q 'tests (changed)' <<<\"\$1\" && [ ! -e '$t/vikix-tg/.git-test-calls' ]" _ "$out"
topic tk file-tk "from k"; record tk "K"; checked tk "tests/run.sh vk house" ok "passed in 3 s"
out=$(release tk "K" --keep) && code=0 || code=$?
check "a run of named tests vouches for nothing: the tests run: $code" bash -c "[ $code = 0 ] && grep -q 'tests (changed)' <<<\"\$1\"" _ "$out"
topic tl file-tl "from l"; record tl "L"; checked tl "tests/run.sh --changed" ok "passed in 4 s"
printf 'more\n' >> "$t/vikix-tl/file-tl"; git -C "$t/vikix-tl" commit -q -am "l: more"
out=$(release tl "L" --keep) && code=0 || code=$?
check "a check on an older commit: the tests run: $code" bash -c "[ $code = 0 ] && grep -q 'tests (changed)' <<<\"\$1\"" _ "$out"
topic tm file-tm "from m"; record tm "M"; checked tm "tests/run.sh --changed" ok "passed"; checked tm "tests/run.sh --changed" failed "failed: x"
out=$(release tm "M" --keep) && code=0 || code=$?
check "a failed run after the passing one: the tests run: $code" bash -c "[ $code = 0 ] && grep -q 'tests (changed)' <<<\"\$1\"" _ "$out"
topic tn file-tn "from n"; record tn "N"; checked tn "tests/run.sh --quick" ok "passed in 90 s"
out=$(release tn "N" --keep --tests full) && code=0 || code=$?
check "a check narrower than the run asked for: the tests run: $code" bash -c "[ $code = 0 ] && grep -q 'tests (full)' <<<\"\$1\"" _ "$out"
out=$(release tn "N again" --tests none) && code=0 || code=$?
check "--tests none as typed: $code" bash -c "[ $code != 0 ] && grep -q \"nothing main hasn't\" <<<\"\$1\"" _ "$out"
for x in tg tk tl tm tn; do git -C "$r" worktree remove --force "$t/vikix-$x" 2>/dev/null; git -C "$r" branch -q -D "$x" 2>/dev/null; done

# --- What was accepted is one commit ------------------------------------------------------
# The user's acceptance in the Office keeps the commit it was for: a release of
# that commit says so; a commit after it is refused with nothing changed, until
# it is accepted again; the release's own rebase onto a main that moved carries
# the acceptance along, and nobody else's does.
accept() {   # accept TOPIC: the user's acceptance of TOPIC's task, at its worktree's commit now
  python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import handoff as H; import tasks as T
tid = H.load(H.desk_id(sys.argv[2], sys.argv[3]))["task"]["id"]
if T.load(tid)["status"]["value"] == "ready": T.move(tid, "running", "user"); T.move(tid, "needs review", "claude 7")
T.accept(tid, "user", H.observe(sys.argv[3]), "Review accepted by the user")' "$r/lib" "$r/.git" "$t/vikix-$1" >/dev/null
}
accepted_of() {   # accepted_of TASK-TEXT: the task's status as JSON
  python3 -B -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import tasks as T
print(json.dumps([t for t in T.all_tasks() if t["text"] == sys.argv[2]][0]["status"]))' "$r/lib" "$1"
}
topic ua file-ua "from ua"; record ua "UA, accepted"; accept ua
at=$(git -C "$t/vikix-ua" rev-parse --short=7 HEAD)
printf 'more\n' >> "$t/vikix-ua/file-ua"; git -C "$t/vikix-ua" commit -q -am "ua: more, after the acceptance"
now=$(git -C "$t/vikix-ua" rev-parse --short=7 HEAD)
before=$(state)
out=$(release ua "UA") && code=0 || code=$?
check "a commit after the acceptance is refused, naming both commits: $code $out" \
  bash -c "[ $code != 0 ] && grep -q 'accepted at $at, the desk is at $now now: your acceptance in the Office was for that commit. Nothing done' <<<\"\$1\"" _ "$out"
check "with nothing changed, and no test run: $(state)" bash -c "[ '$(state)' = '$before' ] && [ ! -e '$t/vikix-ua/.git-test-calls' ] && [ -d '$t/vikix-ua' ]"
accept ua
out=$(release ua "UA") && code=0 || code=$?
check "accepted again at the commit there now, it is released, saying whose word it has: $code $out" \
  bash -c "[ $code = 0 ] && grep -q ':: the Office has it accepted at $now by user' <<<\"\$1\"" _ "$out"
check "the released event keeps the commit that was accepted" python3 -B -c '
import sys; sys.path.insert(0, sys.argv[1]); import tasks as T
t = [t for t in T.all_tasks() if t["text"] == "UA, accepted"][0]
e = [e for e in T.events_read(task=t["id"]) if e["kind"] == "released"][0]
assert e["data"]["accepted"].startswith(sys.argv[2]), e' "$r/lib" "$now"
# main moves on under an accepted desk: the release rebases it, and the acceptance goes with it.
topic ub file-ub "from ub"; record ub "UB, accepted"; accept ub
topic uc file-uc "from uc"; release uc "UC" >/dev/null
at=$(git -C "$t/vikix-ub" rev-parse HEAD)
# The tests are made to fail by what they say (says and exits are ignored files: one called fail would be uncommitted work).
printf 'FAIL: made to\nFAILED: made\n' > "$t/vikix-ub/says"; echo 1 > "$t/vikix-ub/exits"
out=$(release ub "UB") && code=0 || code=$?
moved=$(git -C "$t/vikix-ub" rev-parse HEAD)
check "its tests fail after the release's rebase: nothing merged, the branch on the new main: $code" \
  bash -c "[ $code != 0 ] && grep -q 'main has moved on' <<<\"\$1\" && grep -q 'the tests failed' <<<\"\$1\" && [ '$at' != '$moved' ]" _ "$out"
st=$(accepted_of "UB, accepted")
check "the acceptance was carried to the rebased commit, by the release, and says from where: $st" python3 -c 'import json, sys
a = json.loads(sys.argv[1])["accepted"]
assert a["commit"] == sys.argv[2] and a["carried"]["from"] == sys.argv[3] and a["carried"]["by"] == "release" and a["by"] == "user", a' "$st" "$moved" "$at"
rm -f "$t/vikix-ub/says" "$t/vikix-ub/exits"
out=$(release ub "UB") && code=0 || code=$?
check "so the release goes when its tests pass, with no second acceptance: $code $out" \
  bash -c "[ $code = 0 ] && grep -q 'the Office has it accepted at ${moved:0:7} by user' <<<\"\$1\"" _ "$out"
# A rebase by anyone else is a change like any other.
topic ud file-ud "from ud"; record ud "UD, accepted"; accept ud
topic ue file-ue "from ue"; release ue "UE" >/dev/null
git -C "$t/vikix-ud" rebase -q main
before=$(state)
out=$(release ud "UD") && code=0 || code=$?
check "a rebase at the desk, not the release's own, asks again: $code $out" \
  bash -c "[ $code != 0 ] && grep -q 'your acceptance in the Office was for that commit' <<<\"\$1\" && [ '$(state)' = '$before' ]" _ "$out"
# A desk nobody accepted is released on the releaser's word, as before, and says nothing of the Office.
topic uf file-uf "from uf"; record uf "UF, never accepted"
out=$(release uf "UF") && code=0 || code=$?
check "no acceptance on record: released as before: $code" bash -c "[ $code = 0 ] && ! grep -q 'the Office has it' <<<\"\$1\"" _ "$out"
# The check itself breaking is said, and is no refusal: only its own word that the desk changed is.
topic ug file-ug "from ug"; record ug "UG"
printf 'raise SystemExit(1)\n' > "$t/vikix-ug/lib/tasks.py"; git -C "$t/vikix-ug" commit -q -am "ug: a tasks.py that breaks"
out=$(release ug "UG" --plain --keep) && code=0 || code=$?
check "a check that broke is said and doesn't pass for a changed desk: $code $out" \
  bash -c "[ $code = 0 ] && grep -q \"acceptance for ug couldn't be read (lib/tasks.py ended 1): releasing without it\" <<<\"\$1\"" _ "$out"
git -C "$r" revert --no-edit HEAD >/dev/null 2>&1   # main's lib/tasks.py back, for the releases after this
git -C "$r" worktree remove --force "$t/vikix-ug" 2>/dev/null; git -C "$r" branch -q -D ug 2>/dev/null
git -C "$r" worktree remove --force "$t/vikix-ud" 2>/dev/null; git -C "$r" branch -q -D ud 2>/dev/null

topic g file-g "from g"; echo more >> "$t/vikix-g/file-g"
before=$(state)
out=$(release g "G") && code=0 || code=$?
check "changes not committed in the topic stop it: $code $out" bash -c "[ $code != 0 ] && grep -q 'not committed' <<<\"\$1\"" _ "$out"
git -C "$t/vikix-g" checkout -q -- file-g
echo stray > "$r/stray"
out=$(release g "G") && code=0 || code=$?
check "a main folder with changes of its own stops it: $code $out" bash -c "[ $code != 0 ] && grep -q 'for merging only' <<<\"\$1\"" _ "$out"
rm "$r/stray"
check "and nothing changed either time: $(state)" test "$(state)" = "$before"
out=$(release g) && code=0 || code=$?
check "no summary, no release: $code" test "$code" != 0
out=$(release nosuch "X") && code=0 || code=$?
check "a topic that isn't there: $out" grep -q 'no branch nosuch' <<<"$out"
release g "G" >/dev/null
git -C "$r" worktree add -q "$t/vikix-h" -b h
out=$(release h "H") && code=0 || code=$?
check "a topic with nothing new is refused: $out" bash -c "[ $code != 0 ] && grep -q \"nothing main hasn't\" <<<\"\$1\"" _ "$out"
git -C "$r" worktree remove "$t/vikix-h"; git -C "$r" branch -q -D h

# --- Two at once -----------------------------------------------------------------------
topic i file-i "from i"; topic j file-j "from j"
was=$(version)
release i "I" > "$t/i.out" & release j "J" > "$t/j.out" &
wait
n=${was##*.}
check "two releases at once both land: $(version); $(tail -1 "$t/i.out"); $(tail -1 "$t/j.out")" test "$(version)" = "0.1.$((n + 2))"
check "each with its own number and tag" bash -c "git -C '$r' rev-parse -q --verify refs/tags/v0.1.$((n + 1)) >/dev/null && git -C '$r' rev-parse -q --verify refs/tags/v0.1.$((n + 2)) >/dev/null"
check "and both topics' work" bash -c "[ -e '$r/file-i' ] && [ -e '$r/file-j' ]"
check "neither release is empty" bash -c "[ -n \"\$(git -C '$r' diff --name-only v0.1.$n v0.1.$((n + 1)) | grep -v VERSION)\" ] && [ -n \"\$(git -C '$r' diff --name-only v0.1.$((n + 1)) v0.1.$((n + 2)) | grep -v VERSION)\" ]"

# --- --middle: the middle number up, the last from 0 ---------------------------------------
topic m file-m "from m"
out=$(release m "M" --middle) && code=0 || code=$?
check "--middle bumps the middle number and starts the last again: $code $(version)" bash -c "[ $code = 0 ] && [ '$(version)' = 0.2.0 ]"
check "and tags it so" bash -c "git -C '$r' rev-parse -q --verify refs/tags/v0.2.0 >/dev/null"
topic n file-n "from n"
out=$(release n "N") && code=0 || code=$?
check "the next release goes on from there: $(version)" test "$(version)" = 0.2.1

# --- --plain, --keep ---------------------------------------------------------------------
topic k file-k "from k"
before=$(version); tags=$(git -C "$r" tag | wc -l)
out=$(release k --plain --keep) && code=0 || code=$?
check "--plain merges with no version and no tag: $code $(version)" bash -c "[ $code = 0 ] && [ '$(version)' = '$before' ] && [ \"\$(git -C '$r' tag | wc -l)\" = $tags ] && [ -e '$r/file-k' ]"
check "--keep leaves the worktree and the branch" bash -c "[ -d '$t/vikix-k' ] && git -C '$r' rev-parse -q --verify refs/heads/k >/dev/null"
check "the main folder is clean after it all" test -z "$(git -C "$r" status --porcelain)"

# --- The queue -----------------------------------------------------------------------
check "--queue with nothing releasing says so: $(release --queue | head -1)" test "$(release --queue | head -1)" = "No release is under way."
# Every end so far was kept: the first release of all, and the one its tests refused.
ended="$r/.git/vikix-release-ended"
check "each end is kept, a line an end, seven fields: $(head -1 "$ended" 2>/dev/null)" \
  bash -c "! grep -qvP '^[0-9]{10}\t[^\t]+\t(released|refused|failed|stopped)\t[0-9]\t[^\t]+\t[^\t]+\t[0-9]{10}\$' '$ended'"
check "a release that landed is kept as released, with its line: $(grep -P '^[0-9]+\ta\t' "$ended")" \
  grep -qP '^[0-9]+\ta\treleased\t7\tVikix 0\.1\.6: ' "$ended"
check "one its tests refused is kept as refused at step 4, with why and the log: $(grep -P '^[0-9]+\tf\t' "$ended" | head -1)" \
  grep -qP "^[0-9]+\tf\trefused\t4\tthe tests failed .*Nothing merged\t$r/.git/vikix-release-tests/f-[0-9-]+\.log\t" "$ended"
out=$(release --queue)
check "--queue lists the last day's ends, the latest first, after the ones under way: $(sed -n 2,3p <<<"$out")" \
  bash -c "[ \"\$(sed -n 2p <<<\"\$1\")\" = 'Ended in the last day, the latest first:' ] && sed -n 3p <<<\"\$1\" | grep -qE '^  k +released [0-9]{2}:[0-9]{2}: on main, with no new version' && grep -qE '^  f +refused [0-9]{2}:[0-9]{2} at step 4 of 7: the tests failed .*vikix-release-tests/f-' <<<\"\$1\"" _ "$out"
printf '1000000000\told\trefused\t4\tlong ago\t-\t1000000000\n%s\n' "$(cat "$ended")" > "$ended"
check "an end older than a day isn't listed" not grep -q 'long ago' <<<"$(release --queue)"
topic q1 file-q1 "q1"; topic q2 file-q2 "q2"
touch "$t/hold"
release q1 "the first of two" > "$t/q1.out" 2>&1 &
p1=$!
for _ in $(seq 1 50); do grep -q testing <<<"$(release --queue)" && break; sleep 0.2; done
release q2 --plain > "$t/q2.out" 2>&1 &
p2=$!
for _ in $(seq 1 50); do grep -q waiting <<<"$(release --queue)" && break; sleep 0.2; done
mkdir -p "$r/.git/vikix-release-queue"; printf 'ghost\ntesting (quick)\n1\n\na release that died\n' > "$r/.git/vikix-release-queue/999999"
out=$(release --queue)
check "--queue: the one whose turn it is first, at its step, testing, with its summary: $(sed -n 2p <<<"$out")" \
  grep -qE '^  q1 +step 4 of 7: testing \(changed\), [0-9]+ s +since [0-9]{2}:[0-9]{2}   the first of two$' <<<"$(sed -n 2p <<<"$out")"
# The note itself, as the Office reads it (release_queue in lib/office.py): eight
# lines, the step's number and its start among them, and the worktree the tests run in.
note=$(grep -l '^q1$' "$r"/.git/vikix-release-queue/* 2>/dev/null | head -1)
check "the release's note has eight lines: the step since when, its number of 7, the worktree: $(tr '\n' '|' < "${note:-/dev/null}")" \
  bash -c '[ "$(wc -l < "$1")" = 8 ] && [ "$(sed -n 2p "$1")" = "testing (changed)" ] && [ "$(sed -n 7p "$1")" = 4 ] && [ "$(sed -n 8p "$1")" = "$2" ] && sed -n 6p "$1" | grep -qE "^[0-9]{10}$"' _ "${note:-/dev/null}" "$t/vikix-q1"
check "then the one waiting (step 0: no step said), and that it brings no version: $(sed -n 3p <<<"$out")" \
  grep -qE '^  q2 +waiting for its turn, [0-9]+ s +since [0-9]{2}:[0-9]{2}    ?\(no version\)$' <<<"$(sed -n 3p <<<"$out")"
check "a note left by a release that died isn't listed among those under way, and is cleared away: $(sed '/^Ended/,$d' <<<"$out" | wc -l) lines" \
  bash -c "[ \"\$(sed '/^Ended/,\$d' <<<\"\$1\" | wc -l)\" = 3 ] && [ ! -e '$r/.git/vikix-release-queue/999999' ]" _ "$out"
check "it is said instead, once, as a release that stopped with no word: $(grep -c ghost "$ended") $(grep ghost <<<"$out")" \
  bash -c "[ \"\$(grep -c ghost '$ended')\" = 1 ] && grep -qE '^  ghost +stopped [0-9]{2}:[0-9]{2} before its turn: its process ended with no word .* while: testing \(quick\)' <<<\"\$1\" && [ \"\$(grep -c ghost <<<\"\$2\")\" = 1 ]" _ "$out" "$(release --queue)"
check "the one waiting says for whom, at its step: $(head -1 "$t/q2.out")" \
  grep -qF 'waiting for q1 (step 4 of 7: testing (changed))' "$t/q2.out"
# A long time at one step is said (the note's sixth line is when the step began).
cp "$note" "$t/note.kept"; sed -i "6s/.*/$(( $(date +%s) - 8000 ))/" "$note"
check "two hours of tests is long for the step, and said: $(release --queue | sed -n 2p)" \
  grep -qE '^  q1 +step 4 of 7: testing \(changed\), 2 h 13 min: long for this step' <<<"$(release --queue)"
cp "$t/note.kept" "$note"
check "--queue changes nothing: both still under way" bash -c "kill -0 $p1 && kill -0 $p2"
check "the one waiting is told how to see the queue" grep -q 'release --queue shows the queue' "$t/q2.out"
# What vikix agents says of an agent above each (here, the shell each release runs in).
held=$(python3 "$here/bin/vikix-agents" --waits "$p1" "$p2" 2>&1)
check "vikix agents: the one waiting is waiting for a release, behind the first: $(grep "^$p2" <<<"$held")" \
  grep -qE "^$p2	waiting for a release	its release q2 waits for its turn since [0-9]{2}:[0-9]{2}, behind q1 \(.claude/release --queue\)\$" <<<"$held"
check "and the first is releasing, at its step of the seven: $(grep "^$p1" <<<"$held")" \
  grep -qE "^$p1	releasing: step 4 of 7: testing \(changed\)	its release q1: step 4 of 7: testing \(changed\) since [0-9]{2}:[0-9]{2}; the first of two\$" <<<"$held"
rm -f "$t/hold"
wait "$p1" || true; wait "$p2" || true
check "both land once the first is done: $(tail -1 "$t/q1.out"); $(tail -2 "$t/q2.out" | head -1)" bash -c "[ -e '$r/file-q1' ] && [ -e '$r/file-q2' ]"
check "and the queue is empty again, no note left: $(release --queue | head -1)" \
  bash -c "[ \"\$1\" = 'No release is under way.' ] && [ -z \"\$(ls -A '$r/.git/vikix-release-queue' 2>/dev/null)\" ]" _ "$(release --queue | head -1)"
check "the main folder is clean after the queue's releases" test -z "$(git -C "$r" status --porcelain)"

# --- No release ends, or waits, unsaid ---------------------------------------------------
# Ended from outside while it tests (a closed terminal, a timeout): kept as stopped, at its step.
topic n1 file-n1 "n1"
touch "$t/hold"
release n1 "stopped from outside" > "$t/n1.out" 2>&1 &
p1=$!
for _ in $(seq 1 50); do grep -q 'testing' <<<"$(release --queue | sed -n 2p)" && break; sleep 0.2; done
before=$(state)
# The script's own process is the note's name (p1 is the shell above it).
script=$(grep -l '^n1$' "$r"/.git/vikix-release-queue/* 2>/dev/null | head -1); script=${script##*/}
kill -TERM "${script:-0}" 2>/dev/null || true; wait "$p1" 2>/dev/null || true
rm -f "$t/hold"; sleep 0.5   # its tests, left without it, end now
check "a release ended from outside is kept as stopped at its step, its note gone: $(grep -P '\tn1\t' "$ended")" \
  bash -c "grep -qP '^[0-9]+\tn1\tstopped\t4\tended with no word of its own' '$ended' && [ -z \"\$(ls -A '$r/.git/vikix-release-queue')\" ]"
check "nothing changed by it: $(state)" test "$(state)" = "$before"
# One refused is a notification too (here a stand-in's: a test's release tells nobody otherwise).
mkdir -p "$t/bin"; printf '#!/bin/sh\nprintf "%%s|" "$@" >> "%s"; echo >> "%s"\n' "$t/told" "$t/told" > "$t/bin/tell"; chmod +x "$t/bin/tell"
topic n2 file-n2 "n2"
printf 'FAIL: made to\nFAILED: made\n' > "$t/vikix-n2/says"; echo 1 > "$t/vikix-n2/exits"
out=$(PATH="$t/bin:$PATH" DISPLAY=:7 VIKIX_RELEASE_NOTIFY=tell release n2 "refused, and told") && code=0 || code=$?
check "a release refused is a notification, with why: $code $(cat "$t/told" 2>/dev/null)" \
  bash -c "[ $code != 0 ] && grep -q '^-a|Vikix|Release of n2 refused|the tests failed ' '$t/told'"
rm -f "$t/vikix-n2/says" "$t/vikix-n2/exits" "$t/told"
# The lock held by no release at all (a program a test left behind kept its
# descriptor, 2026-10-08): the one waiting says so and by whom, and goes on once it is gone.
flock "$r/.git/vikix-release.lock" sleep 60 &
holder=$!
for _ in $(seq 1 50); do sleeper=$(pgrep -P "$holder" 2>/dev/null) && break; sleep 0.1; done
PATH="$t/bin:$PATH" DISPLAY=:7 VIKIX_RELEASE_NOTIFY=tell release n2 "after a lock nobody held" > "$t/n2.out" 2>&1 &
p1=$!
for _ in $(seq 1 50); do grep -q 'waiting' "$t/n2.out" && break; sleep 0.2; done
check "a lock no release holds is said, with the processes that have it: $(head -1 "$t/n2.out")" \
  grep -qE "waiting for a lock no release holds: left open by.* $holder \(flock\)" "$t/n2.out"
check "and --queue says the same of the one waiting: $(release --queue | sed -n 2p)" \
  grep -qE "^  n2 +waiting for a lock no release holds: left open by.* ${sleeper:-none} \(sleep\)" <<<"$(release --queue)"
kill "${sleeper:-0}" 2>/dev/null || true; wait "$holder" 2>/dev/null || true
wait "$p1" && code=0 || code=$?
check "once it is gone the release lands, and tells nobody: $code $(tail -2 "$t/n2.out" | head -1)" bash -c "[ $code = 0 ] && [ -e '$r/file-n2' ] && [ ! -e '$t/told' ]"
check "the main folder is clean after them" test -z "$(git -C "$r" status --porcelain)"

# --- A release made elsewhere: origin's main ahead of this one --------------------------
git init -q --bare "$t/origin.git"
git -C "$r" remote add origin "$t/origin.git"; git -C "$r" push -q origin main
git clone -q "$t/origin.git" "$t/elsewhere"; echo cloud > "$t/elsewhere/file-cloud"
git -C "$t/elsewhere" add file-cloud; git -C "$t/elsewhere" commit -q -m "Vikix 0.9.9: from the cloud"; git -C "$t/elsewhere" push -q origin main
topic z file-z "from z"
before=$(state)
out=$(release z "Z") && code=0 || code=$?
check "a main behind origin's is refused, nothing changed: $code $out" \
  bash -c "[ $code != 0 ] && grep -q \"origin's main has 1 commit(s) this main hasn't\" <<<\"\$1\" && grep -q 'Vid: gpl' <<<\"\$1\"" _ "$out"
check "nothing changed: $(state)" test "$(state)" = "$before"
git -C "$r" pull -q --ff-only origin main
out=$(release z "Z") && code=0 || code=$?
check "once pulled, it goes: $code $out" bash -c "[ $code = 0 ] && [ -e '$r/file-z' ] && [ -e '$r/file-cloud' ]"
git -C "$r" remote set-url origin "$t/nowhere.git"
topic y file-y "from y"
out=$(release y "Y") && code=0 || code=$?
check "an origin that can't be reached is said, and the release goes on: $code $out" \
  bash -c "[ $code = 0 ] && grep -q \"origin couldn't be reached\" <<<\"\$1\"" _ "$out"

[ "$fail" = 0 ] && echo "release: merged, numbered and tagged; rebased when main moved; refused, with nothing changed, on a clash, failing tests or uncommitted work; two at once land in turn; --queue shows who is testing, at which of the seven steps, and who waits, for whom; every end kept, a refusal told, a stopped one said; an acceptance is for one commit: a later one refused, the release's own rebase carried"
exit "$fail"
