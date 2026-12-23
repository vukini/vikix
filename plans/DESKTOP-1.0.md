# Vikix Desktop 1.0 — critical path

Status: **top development priority**, agreed 2026-10-21. Scope: **desktop, local AI agents, and personally owned devices**. **Vikix Cloud/product hosting is excluded.** This is a *readiness milestone*, not a claim that 1.0 has shipped or a request to change version numbers now.

## Product objective

Stop measuring progress by the number of features. Make Vikix (1) a desktop trustworthy for everyday work, (2) an AI development environment that can execute checked work with bounded supervision, and (3) a coherent experience across the X1 and ROG Z13 (Zog).

**Priority rule:** work required for a Desktop 1.0 acceptance gate takes precedence over new applications, runtimes, courses, experiments, publishing or music features. Critical security/regression fixes may interrupt any phase. Do not silently discard existing TODOs; move unrelated work to the optional backlog below. Do not deploy unverified main commits merely to make progress on the milestone.

## Review of 2026-12-16

Vid asked, before more work on 1.0, whether the plans still make sense now that Anthropic, OpenAI and xAI ship so much of the same, and whether the Office does. This section holds the evidence; the notes dated 2026-12-16 in `TODO.md` and the designs are its verdicts. They are notes: nothing was deleted, struck or renumbered, and a decision of Vid's recorded elsewhere stands until he changes it.

**The verdict: the Office is the gate the agents' work passes through, not the manager of the agents.** The vendors now ship the managing (sessions, lists, worktrees, messages, the phone), each for its own agents. What none of them ships is one set of rules, one record, one tester and one release for all of them, on Void. Finish that half; stop building the other.

**What the vendors have** (read in their own documentation that day, not tried on Void):

- *Claude Code:* [five ways to run agents in parallel](https://code.claude.com/docs/en/agents) (subagents, agent view, teams, workflows, projects), in each of which "the workers are Claude sessions"; worktrees; messages between sessions; [Remote Control](https://code.claude.com/docs/en/remote-control), a local session continued from the phone, with its permission prompts and questions; `claude agents --json`, the [supported way](https://code.claude.com/docs/en/agent-view) for another program to read a session's state (`busy`, `waiting`, `idle`, and what it waits for). Its Bash sandbox, by its own page, ["isn't a security boundary"](https://code.claude.com/docs/en/sandboxing).
- *Codex:* `codex agents`, `codex queue`, [hooks](https://learn.chatgpt.com/docs/hooks), [worktrees](https://learn.chatgpt.com/docs/environments/git-worktrees), a [sandbox](https://learn.chatgpt.com/docs/sandboxing). [From the phone](https://learn.chatgpt.com/docs/remote-connections) the documented hosts are macOS and Windows; the CLI has an experimental `remote-control`, not looked into.
- *Grok Build* (a terminal agent, not the Grok Bot of `DESIGN-grok.md`): [worktrees](https://docs.grok.com/build/features/worktrees), [headless runs and ACP](https://docs.grok.com/build/cli/headless-scripting), [hooks](https://docs.grok.com/build/features/hooks), a [sandbox](https://docs.grok.com/build/features/sandbox).
- *The desktop apps:* neither [ChatGPT's for Linux](https://learn.chatgpt.com/docs/linux/linux-app) nor [Claude's](https://code.claude.com/docs/en/desktop) lists Void, and ChatGPT's has no computer use on Linux yet.

**What the Office's own log says** (2026-10 to 2026-12-16, the dev machine):

| Part | Recorded |
|---|---|
| Test runs at desks | 399, of which 145 failed (the machine's load among the causes) |
| Work sent back; released | 41; 37 |
| Tasks queued; a priority set; handed to another provider | 2; 1; 1 |
| The Office opened from the menu since 2026-10-18 (Emacs and the terminal aren't counted) | 5 |
| Keys of the desks' map (`Super+Alt+d`) never pressed since 2026-10-18 | 10 |

The checking is used; the managing hardly is.

**Plan by plan:**

| Plan | Verdict |
|---|---|
| *Trusted desktop* and *Install and hardware*; `DESIGN-ci.md`, `DESIGN-dependable.md`, `DESIGN-security.md` | Keep, first |
| TODO 115, the task board | Shrink: phase 6's recovery, and the history it has |
| TODO 119, orchestration | Shrink to two rules: a skipped or empty test is never a pass; an approval belongs to one exact commit |
| `DESIGN-accelerators.md` | Keep the release queue (2) and a small morning brief (3, TODO 100); drop what is left of 1, 4 and 7; 5, 6, 8 and 9 are the desktop's, after 1.0 |
| TODO 97, the office live | Keep the "needs you" count in the bar; drop a permission list for each agent |
| TODO 99, file locks | Drop |
| `DESIGN-distributed-office.md` | Park; drop the Manager and the departments; its autonomy policy stays Vid's |
| `DESIGN-phone.md` (TODO 13) | Remote Control for a week first; the bridge only for what that leaves |
| `DESIGN-openclaw.md`, Hermes | Drop |
| `DESIGN-grok.md` | Its "never a worker" is true of Grok Bot only; Grok Build could be one |
| `DESIGN-cloud.md` (TODO 117) | Stay parked |
| `DESIGN-remote.md`, TODO 16 to 18 | Keep R1 to R3; the extended display (R4) out of 1.0 |
| TODO 19 and 102 | One item: 102, with export as its form |
| TODO 21, mail, documents, investing | Look again before building: the vendors' connectors reach mail; Vid's rule of a local model for business mail decides |
| The rules, `why`, `what`, restore, the door | Keep, after 1.0: this is what no vendor makes |

**Next, in order:** *Checked Office* as the four items noted under it; Claude Code's state read from `claude agents --json` (TODO 97); the week with Remote Control; then *Trusted desktop*, where most of what is left wants the real machines.

**Not looked at:** the music, Cuis, site, docs, publishing and tutorial plans, which 1.0 puts off already.

## Critical path (ordered; each part has evidence)

Four parts, called by name: ***Trusted desktop*** (updates, rollback, tests, containment), ***Checked Office*** (the agents' work checked and released), ***Linked machines*** (the X1 and the Z13 as one), ***Install and hardware*** (clean installs, the real parts, thirty days of use). Until 2026-12-17 they were gates A, B, C and D, in that order; older commits and notes say it so.

### Trusted desktop — P0

Dependencies: none. This gate comes before increasing unattended agent autonomy.

- [ ] **Verified release channel:** a machine's updates track a known-good, CI-verified revision by default, not an unverified fast-moving main. The machine Vikix is developed on (the Z13, 2026-10-21) deliberately follows main: its safety is the rollback below and the verdict arriving afterwards (the bar says when CI failed on the commit it runs), not a wait. Run a local smoke check before declaring the update successful. See `plans/DESIGN-dependable.md` (1), `plans/DESIGN-ci.md`.
  *2026-10-21:* the `good` tag (CI job `good`) and the channel file (`~/.config/vikix/channel`, `good` by default) are in; left: the smoke check and the bar's CI verdict.
  *Evidence 2026-10-22:* both in. A core update ends with a check before it says it is up to date: the StumpWM image asked whether it starts, the links into the checkout, the doctor's findings counted (`vikix update check` by itself; an image that doesn't start ends the update in failure naming `vikix update --back`; `tests/update.sh` runs a stubbed core update both ways). On the main channel `vikix-updates` asks GitHub's API for the test workflow's verdict on the commit the machine runs, every ten minutes while it runs; the bar says `tests failed` and a notification says it once (`tests/updates.sh`). Seen for real: the verdict `ok` for 0.72.135's commit from the Z13. Not yet seen: a failed commit on a running machine. Still open in this gate: nothing of item 1.
- [ ] **Rollback exercised on hardware:** demonstrate `vikix update --back` / `vikix rollback` after a deliberately broken test update, restoring Vikix config/binary/package state. Test snapshot behavior on btrfs separately; do not assert it works until actually run. TODO 6.
  *Evidence 2026-10-21, Z13 (ext4):* first real `vikix update --back` on hardware. After `gup` took the machine from 0.72.130 (244c133) to 0.72.132, the StumpWM binary was moved away by hand; `vikix update --back` restored record `20261021-215442` in 5.5 s with no sudo (0 packages): `~/vikix` detached at 244c133, `VERSION` 0.72.130, 40-config re-run (snapshot e91fba3), the binary back with the record's sha256, `vikix doctor` all good; the running desktop was untouched. Found on the way: the status listing erred on a record without a `changes` file (fixed, 0.72.132); the doctor says nothing about a detached `~/vikix` or a kept record (TODO 6). Still to run: on the X1; a record with package changes (`keep packages`, `-f` reinstall); btrfs (no btrfs machine).
- [ ] **Reproducible toolchain and recovery:** pin StumpWM/SBCL/Quicklisp inputs and retain a known-working desktop executable; recovery path documented and tested. `DESIGN-dependable.md` (3).
  *Evidence 2026-10-21:* the Quicklisp release pinned (`QL_DIST`, 30-lisp; the build moves `~/quicklisp` to it), the build noted for the doctor, a rebuilt image checked before it replaces the old one, the old one kept as `stumpwm.prev` and started by the session when the new one dies at login (`DESIGN-dependable.md` 3; `tests/lisp-stage.sh`, `tests/session.sh`; a real build on the X1 answered the check). SBCL is not pinned: it is Void's package, and is recorded instead. Still to do: the fallback seen at a real login with a broken image; TODO 92's dumped core on the same path.
- [ ] **Release tests that fail safely:** fast pre-release gate, full soak/load tests, visible failure details, retries for identified flakes only, CI results captured by job; no missing runner, empty test selection or skipped required check counts as green. `DESIGN-ci.md`, TODO 119.
  *Evidence 2026-10-22:* retries for identified flakes only: a screen test (it sources `tests/lib/wm.sh` or starts an Xvfb) that fails runs once more with the machine to itself, counts as passed only then, and is noted in `~/.local/state/vikix/test-flakes.log` with its first FAIL lines; any other failure stands (`tests/run.sh`, `tests/queue.sh`). Visible failure details: the release keeps one log a run in `.git/vikix-release-tests/`, says the load and the other runs' tests as it begins, and names the flakes after a pass; CI runs every test step after a failed one and runs once per commit (no run for the tag). Left: the fast pre-release gate and the full set at night (`DESIGN-ci.md` 3, `DESIGN-dependable.md` 7), CI results captured by job, the strict gates of TODO 119.
  *Evidence 2026-10-22, later:* tests see none of the machine's keys or agent settings (the runner and `tests/ci.sh` drop them; lint holds them to it; `tests/queue.sh`), one shellcheck version for the laptop and CI said aloud with sbcl's and makeinfo's, and CI runs an `office` job of fifteen screenless tests the `good` tag waits for, with lint holding every workflow step to a test in `tests/` and in the runner's list (`DESIGN-ci.md` 2, 5, 6). The office job's first run on Ubuntu comes with the next push.
  *Evidence 2026-10-26:* the full set at night is in (`DESIGN-dependable.md` 7): `.claude/night-tests` waits for a free machine on mains power, runs `tests/run.sh --all` under a bound, and is green only on a clean exit with the runner's "all passed" line (a missing runner, a stopped run or a silent clean exit is not); the bar says `night tests failed` the morning after, the doctor says the last run, `tests/night.sh` drives it against a stand-in runner. The fast pre-release gate is met by measurement on the Z13: the release's gate ran 125 tests in 166 s (2026-10-21). Not yet seen: a real night on the Z13 (the rule is Vid's to add). Left: CI results captured by job, the strict gates of TODO 119.
  *Evidence 2026-12-17:* the strict gates: a run ends passed, failed, *not checked* (a test couldn't run, whole or in part) or *nothing to test*, and only the first is a pass, for the tester, the plan runner, the release, the night run and CI (`tests/queue.sh`, `release.sh`, `tester.sh`, `night.sh`). What it found the day it was made: CI's `swank` step had been green having run nothing, for want of Quicklisp (the step is gone); `door`'s screen part is skipped there too, now said on the run's page; and `tests/screens-mend.sh`, the stuck screen's test, was in no list, so nothing had run it since its release (it is in, and passes). On the Z13 `music`'s browser part had been skipped unseen, for want of `python3-websocket-client` (now in `packages/dev.list`; it passes with it). A run of `--changed HEAD~1` could stand in for a release's own; it can't now. Left: CI results captured by job; a worker can still write a passing check into its own record by hand. Not yet seen: CI's first run under it, which comes with the push.
- [ ] **Secrets and containment:** least-privilege keys per tool, scoped agent filesystem access (real enforcement, not hooks alone), permissions/approval boundaries; lock-screen security verified on actual hardware and after long idle. `DESIGN-security.md`, `DESIGN-dependable.md` (8–9), TODO 97/99. *From Omarchy 4.0 to 4.6, 2026-12-07 (`IDEAS.md`):* three candidates for this gate, none built: the password prompt naming the agent that asks and why; local models run with no network; a crash handed to the agent to diagnose.
  *Evidence 2026-12-16:* the filesystem half of the containment is in for Claude Code, opt-in: `vikix agent --confine`, or `confine=on` in `~/.config/vikix/office` (`lib/confine.py`, bubblewrap; `docs/agents.md`, "Held to its desk"). `tests/confine.sh` tries twenty-four things from inside the real sandbox that must fail (the project's own folder, another desk, the home, the repository's config and hooks, Claude Code's settings by writing and by replacing, keys, SSH, the browser, Swank's password, the runtime folder's sockets, another process's environment, new privileges) and ten that must work. On the Z13: this repository's handoff, house, lisp, door, registry and socket tests passed inside it, and a real Claude Code (2.1, Haiku) signed in, committed on its branch and could not write in the home. Left: a day's work by a confined worker, then Vid's word on `confine=on` as the default; the other agents (OpenCode, Gemini CLI, Antigravity, Aider); the tester's and the release's runs of a desk's code, which are outside it; least-privilege keys (`DESIGN-dependable.md` 8); the lock screen after a long idle on hardware.
- [ ] **Hardware health / repairs:** post-update diagnostics and safe `vikix doctor --fix` for deterministic faults; never overwrite user-owned settings. TODO 103.
  *Evidence 2026-10-22:* `vikix doctor --fix [--yes]` is in (0.72.138; `bin/vikix-doctor`, `tests/doctor.sh`): a plain run names under each fault with one safe answer what `--fix` would do and lists them at the end; `--fix` mends Vikix's links, a service not enabled, the modes of `~/.slime-secret` and the secrets folder, the manual and man pages from another Vikix, the plugins behind the pin, asking first, all through `run` (`DRY_RUN=1` prints); nothing of the user's beyond a mode. The doctor also says the rollback records kept and a checkout on no branch. The post-update diagnostics are the update's check (above). Left: hardware diagnostics (`DESIGN-dependable.md` 6: `vikix-hwreport` into `bin/`, suspend, lid, keys, sound, touchpad) and `--fix` seen on a real fault on the Z13.
  *Evidence 2026-12-11:* the hardware diagnostics are in: `vikix hardware` compares the parts the kernel has (sound, input, backlight, lid, battery, sleep, Wi-Fi, Bluetooth, camera, each device's driver) with what the user kept, a part gone, a lost driver or a failed suspend a fault; the doctor carries its line, so the update's check does; `vikix hardware try` walks brightness, sound, the microphone, the touchpad, the lid and suspend, each pass or fail kept with the day and the kernel (`tests/hardware.sh`, on a made-up machine; the read-only check run on the Z13, which it read whole). Not yet seen: the walk on real hardware (Vid's hands: the Z13, then the X1), a real part gone after a kernel, and `--fix` on a real fault.

**Pass evidence:** commit/tag and CI run; logged rollback rehearsal and recovery steps; security/containment tests; post-update doctor report; successful regular desktop use.

### Checked Office — P1

**Dependency:** *Trusted desktop*'s release gates and isolation/security foundations.

*2026-12-16 (the review above):* proposed as this gate's whole scope, four items; the boxes below stay as they were until Vid cuts them:
1. *Strict checks:* no runner, an empty selection, a skipped required test or a stale result is never a pass (TODO 119, phase 1's first milestone).
2. *An approval tied to a commit:* what was approved is one exact candidate; a rebase or a change asks again (119, phase 4's core). Unattended releases take the same road.
3. *A release queue that can't stall silently:* it says what it waits for and why, and a night's failure is there in the morning (`DESIGN-accelerators.md` 2, TODO 100).
4. *An interrupted worker recovered:* a crash, a reboot or a usage limit leaves a task that says so and can be taken up, never launched twice (TODO 115, phase 6).

Left out by it: agents proposing tasks, graph revisions and downstream invalidation, learning proposals. The dogfood item below stays as the proof of all four.

*Evidence 2026-12-17 (item 1, strict checks):* in, 0.72.168; the note is under *Trusted desktop*, "Release tests that fail safely".

*Evidence 2026-12-23 (item 2, an approval tied to a commit):* the user's acceptance of a review keeps the desk's commit (`accept`, `accepted_state` in `lib/tasks.py`), and files uncommitted are refused. A commit or an edit after it: the Office's item is the review again with no Release, the Office's Release refuses, the worker's *finished* goes back to *needs review*, and `.claude/release` refuses with nothing changed, whoever runs it. The release's own rebase onto a main that moved carries the acceptance (the same change, tested before it merges); a rebase at the desk does not. The plan's yes (`gate = "me"`) is to the desk's commit too: an early one says *changed since your yes* and asks again. `tests/tasks.sh` (`decisions.py`), `tests/release.sh`, `tests/plan.sh`. What it is not: a release of a desk nobody accepted still goes on the releaser's word (Vid's "release it" in a chat is not in any record), so an unattended release is not yet *required* to have an acceptance; and it is a record against a slip, not a lock: an unconfined agent can write the record. Whether a release without an acceptance should be refused is Vid's to decide. Not yet seen: a real desk accepted, changed and refused on the dev machine.

*Evidence 2026-12-23 (item 3, a release queue that can't stall silently):* every release's end is kept in the repository (`.git/vikix-release-ended`: released, refused, failed or stopped, the step, why, the tests' log), a release ended from outside or killed is said as *stopped*, and `.claude/release --queue` and the Office's Releases box list the last day's ends, so a night's refusal is there in the morning; one not released is a notification as it ends and stays under Needs attention for two days while its branch stands. A release that waits says for whom, and when no release holds the lock, which processes have it open (the stall of 2026-10-08); a release two hours at its tests, or a quarter of an hour at another step, is said as long and needs you. `tests/release.sh`, `tests/office-ui.py`, `tests/office-ui.el`. What it is not: the queue does not run itself (finished desks are still released on somebody's word; `DESIGN-accelerators.md` 2's other half), nothing ends a stalled release for you, and the morning brief (TODO 100) is not built: the morning's place is `--queue` and the Office. With the Office closed nothing notices a stall: the bar's "needs you" count (TODO 97) would. Not yet seen: a real release refused overnight on the dev machine and found the next day.

*Evidence 2026-12-23 (item 4, an interrupted worker recovered):* a running task whose worker went with no exit noted (a closed terminal, a kill, the machine restarted) is blocked on its worker at the Office's next look, saying which (`settle_lost` in `lib/tasks.py`), under Needs attention; the desk keeps its files and the record the conversation's id, and `vikix agents resume` takes it up as a launch with a number of its own. A start made twice within thirty seconds is refused, so a worker not yet seen is not doubled. A turn ended by a usage limit, a login run out or any API error is kept by Claude Code's watcher with the error's own words and said on the row and under Needs attention; nobody is woken for it. `tests/tasks.sh` (`decisions.py`), `tests/office-ui.py`, `tests/reconnect.sh`, `tests/handoff.sh`; the scheduler's crash cases were in `tests/scheduler.sh` already. What it is not: only Claude Code's transcript says how a turn ended, so a Codex worker at a usage limit sits at its prompt unsaid; the usage limit's shape is read as Claude Code marks API errors (`isApiErrorMessage`), and no real limit has been seen on this machine's transcripts; a worker is not woken when its limit resets; and the settling happens when something looks (the Office, `vikix agents tasks`), not by itself. Not yet seen: a real reboot with a worker running, and the task found blocked after it.

- [ ] Finish Office TODO 115 phases 5–6: proposals and provider handoffs, crash recovery, complete task history and comprehensive tests.
- [ ] Implement TODO 119's versioned task contracts and executable acceptance gates with immutable evidence; reject weak/skipped checks.
- [ ] Record durable attempts, dependency edges, bounded retries and invalidation of affected downstream work.
- [ ] Verify risk-based approval is tied to a specific candidate/operation. Unattended releases must use the same checked path as manual releases.
- [ ] Make release queue/self-recovery and Office attention/health visible; failures cannot stall overnight without surfacing a cause. `DESIGN-accelerators.md` (1–4), TODO 100, `DESIGN-ci.md`.
- [ ] Dogfood with real Claude + Codex desks: one failing task, a successful retry, interrupted worker recovery, cross-provider handoff and release with traceable evidence.

**Pass evidence:** repeatable end-to-end scenario from goal -> dependency plan -> implementation -> verified result -> permitted release; deterministic failure/recovery demo; one-screen audit of task/worker/test/release state.

### Linked machines — P1

**Dependency:** *Trusted desktop*'s secure access and recovery baseline. This is local/personal-device work, **not Vikix Cloud**.

- [ ] Implement `plans/DESIGN-remote.md` R0–R5 incrementally: secure SSH and encrypted private-network access; control X1's existing StumpWM session from Zog on LAN and from another network; lid-closed/headless behavior. Extended display is explicitly **experimental** and must not be represented as the same as desktop mirroring. *2026-12-16:* R1 to R3 are the gate's; R4, the extended display, proposed as outside 1.0.
- [ ] Add configuration portability: TODO 19 export/import and/or TODO 102 declarative `desktop.toml` + `vikix apply`, with dry-run, safe ownership semantics and secret exclusion. *2026-12-16:* one item, TODO 102, with 19's export as its form.
- [ ] Add opt-in file sync and phone integration where it meaningfully improves continuity (TODO 16–18); avoid inventing a custom sync protocol. *2026-12-16:* for the agents on the phone, try Claude Code's Remote Control before building anything (`DESIGN-phone.md`'s note).
- [ ] Validate reconnection after sleep, network changes and power loss; never expose public VNC or SSH by default.

**Pass evidence:** X1 controlled from Zog on same LAN and remote network, authenticated/authorized; configuration reproduced on a fresh machine; data sync conflict/recovery scenario documented.

### Install and hardware — P1

Can proceed alongside *Checked Office* and *Linked machines* after *Trusted desktop*'s baseline is in place.

- [ ] Clean-install and upgrade tests on both X1 and Zog via the documented path; publish and verify a versioned install image (TODO 20).
- [ ] Finish Z13 real-world checks: rotation, sound ceiling, Bluetooth, camera, SD, suspend/resume and power profile (TODO 59/63; USB4 passed 2026-10-25 with a Corsair EX400U SSD, once udev's Thunderbolt rule authorized it). Record explicit pass/fail instead of assuming support.
- [ ] Recovery rehearsal for user documents and machine configuration (TODO 80, backup/setup and restore interface).
- [ ] Test daily use for **30 consecutive days** with no critical unrecoverable failure; record updates, battery/suspend faults and regressions in a log, and restart the observation window after a critical failure.
- [ ] Bound runaway logs, journals and stores (TODO 96); monitor responsiveness and battery impacts against measured baselines.

**Pass evidence:** hardware compatibility matrix, reproducible install/restore logs, sustained-use log and closed release blockers.

## Desktop 1.0 release decision

Ship only when all four parts have their acceptance evidence. A skipped/untested item is **not** a pass. Document any limited hardware exception explicitly; security, rollback, isolation and core install correctness are non-waivable. “Ready for my daily use” is separate from “ready for public users”; distribution/public-support obligations are not part of this milestone.

## Later — do not block Desktop 1.0

- **Org-based notes and knowledge environment:** separate product/project roadmap; integrate with Vikix and Emacs/mobile when ready, but not a desktop release gate.
- New language runtimes, optional AI providers, Cuis, music creation, books/publishing, tutorial expansion, stylistic enhancements and other exploratory ideas.
- **Cloud hosting/commercial VPS offering:** remains in `plans/DESIGN-cloud.md` and its own TODO; **excluded** from this plan.
- The existing numbered items in `TODO.md` and full designs remain authoritative for implementation detail. This document overrides their *priority*, not their recorded history.

## Delivery practice

For each acceptance item: nominate an owner/desk, add an executable or reproducible check first, link test evidence and docs in the release, then mark checked. Update this plan as milestones ship; do not mark implemented items complete from design prose alone.
