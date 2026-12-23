"""What every command of vikix agents needs: the constants, the agents at work
found in their terminals (the desktop asked, /proc read), what holds one's
shell (a release's turn, the tests' slots), the office's journal and seats,
the desk records (lib/handoff.py), and the small helpers.

A part of bin/vikix-agents, which reads the parts into its one namespace in
their order (its header lists the commands): not a module to import.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from importlib.machinery import SourceFileLoader
import importlib.util

VIKIX_DIR = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
# Tests name a stand-in for vikix-eval (the live window manager), as vikix-mcp's do.
EVAL = os.environ.get("VIKIX_EVAL") or os.path.join(VIKIX_DIR, "bin", "vikix-eval")
# And another /proc: a test's desktop shouldn't list the real one's agents.
PROC = os.environ.get("VIKIX_PROC") or "/proc"
PROGRAMS = ("claude", "codex", "opencode", "gemini", "aider", "agy")
NAMES = {"agy": "antigravity"}     # a program whose name isn't its agent's
# A provider's program run as a server is no session: codex app-server (runit's
# daemon), claude mcp serve, opencode serve. Never listed as an agent.
SERVERS = {"codex": ("app-server", "exec-server", "mcp-server"), "claude": ("mcp",), "opencode": ("serve", "web", "acp")}
FIELDS = ("agent", "pid", "folder", "workspace", "window", "seconds", "state", "doing", "said", "title", "desk_title",
          "attention")   # what its terminal needs of you: asks, gup, close or "" (agents.lisp)
# What vikix agents handoff writes, given any of them (no "set" needed).
SETTINGS = ("--task", "--status", "--summary", "--next", "--estimate", "--from",
            "--acceptance", "--done", "--defect", "--defect-done", "--review", "--review-done", "--decided")
# Of those, the ones given several times (a line each), and the ones that take a number.
SETTINGS_MANY = ("--acceptance", "--defect", "--review", "--decided")
SETTINGS_NUMBER = ("--done", "--defect-done", "--review-done")


def die(message):
    print(f"vikix agents: {message}", file=sys.stderr)
    # From the menu there is no terminal to read this in: say it on the desktop.
    if not sys.stderr.isatty() and os.environ.get("DISPLAY") and shutil.which("notify-send"):
        subprocess.run(["notify-send", "-a", "Vikix", "vikix agents", message[:300]], check=False)
    sys.exit(1)


def desktop(strict=False):
    """The agents in the desktop's terminals, as StumpWM finds them
    (agents.lisp): a dict each."""
    def failed(message):
        if strict:
            raise RuntimeError(message)
        die(message)
    form = ("(if (fboundp 'vikix-agents-tsv) (progn (princ (vikix-agents-tsv)) (values)) "
            "(error \"this desktop is older than vikix agents: reload it (Super+m, Reload config)\"))")
    try:
        r = subprocess.run(([sys.executable, EVAL] if EVAL.endswith("/bin/vikix-eval") else [EVAL]) + [form],
                           capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        failed("StumpWM didn't answer (is the desktop running? vikix doctor)")
    out = r.stdout + r.stderr
    if "error: " in out:
        failed(out.split("error: ", 1)[1].splitlines()[0])
    if r.returncode != 0:
        failed("StumpWM didn't answer (is the desktop running? vikix doctor)")
    agents = []
    for line in r.stdout.splitlines():
        parts = line.split("\t")
        # A desktop from before the windows were named for their desks has two
        # fields fewer, one from before the colours one fewer.
        if line.startswith("=> ") or len(parts) not in (len(FIELDS) - 2, len(FIELDS) - 1, len(FIELDS)):
            continue
        a = dict(zip(FIELDS, parts + [""] * (len(FIELDS) - len(parts))))
        for k in ("pid", "seconds"):
            a[k] = int(a[k]) if a[k].isdigit() else 0
        agents.append(a)
    return agents


def cmdline(pid):
    try:
        with open(f"{PROC}/{pid}/cmdline", "rb") as f:
            return [w.decode("utf-8", "replace") for w in f.read().split(b"\0") if w]
    except OSError:
        return []


def agent_name(words):
    for word in words[:2]:
        name = os.path.basename(word).lstrip("-")
        if name in PROGRAMS:
            return NAMES.get(name, name)
    return None


def server_p(words):
    """True for a provider's program run as a server (SERVERS): its first
    word after the program that isn't a flag."""
    for i, word in enumerate(words[:2]):
        name = os.path.basename(word).lstrip("-")
        if name in PROGRAMS:
            sub = next((w for w in words[i + 1:] if not w.startswith("-")), "")
            return sub in SERVERS.get(name, ())
    return False


def whereabouts(pid, parent):
    """Where an agent without a window runs, in words: a text console, or
    whatever started it (an editor, tmux, a shell over ssh)."""
    by = (os.path.basename((cmdline(parent) or ["?"])[0]) or "?").lstrip("-")
    try:
        tty = os.readlink(f"{PROC}/{pid}/fd/0")
    except OSError:
        tty = ""
    if tty.startswith("/dev/tty") and tty[8:].isdigit():
        return f"on the text console {tty[5:]} (Ctrl+Alt+F{tty[8:]}), started by {by}"
    return f"started by {by}"


def elsewhere(known, strict=False):
    """Agents running with no terminal window of their own here (an
    editor's, one in tmux or over ssh): not children of one we know."""
    found = []
    try:
        uptime = float(open(f"{PROC}/uptime").read().split()[0])
    except OSError as e:
        if strict:
            raise RuntimeError("process discovery unavailable: " + str(e)) from e
        return found
    for entry in os.listdir(PROC):
        if not entry.isdigit() or int(entry) in known:
            continue
        pid = int(entry)
        try:
            if os.stat(f"{PROC}/{pid}").st_uid != os.getuid():
                continue
            words = cmdline(pid)
            name = agent_name(words)
            if not name:
                continue
            stat = open(f"{PROC}/{pid}/stat").read()
            rest = stat[stat.rindex(")") + 2:].split()
            parent = int(rest[1])
            # A daemon is not an agent (codex's app-server under runit was listed as
            # "codex running"): a server subcommand, or no controlling terminal (stat's
            # tty_nr) and no window here (those are KNOWN). A session in a terminal, in
            # tmux, over ssh or in an Emacs terminal has a tty; one on pipes alone hasn't.
            if server_p(words) or int(rest[4]) == 0:
                continue
            # One an agent started itself (a helper of the same name) is that agent's.
            if agent_name(cmdline(parent)) or parent in known:
                continue
            found.append({"agent": name, "pid": pid, "folder": os.readlink(f"{PROC}/{pid}/cwd"),
                          "workspace": "", "window": "", "seconds": max(0, round(uptime - int(rest[19]) / 100)),
                          "state": "running", "doing": "running", "said": "",
                          "title": "no window of its own: " + whereabouts(pid, parent), "desk_title": "",
                          "attention": ""})
        except (OSError, ValueError, IndexError):
            continue
    return found


# --- What holds an agent: a release's turn, a test slot ------------------------------------
def read_notes(folder, lines, clear=True):
    """The notes in FOLDER, one a process (its pid the file's name, LINES
    lines in it): [(pid, lines)]. A note whose process is gone is nobody's
    and is cleared away; not a release's (CLEAR false), which the release
    script clears itself, saying the release that stopped
    (.git/vikix-release-ended)."""
    notes = []
    try:
        names = os.listdir(folder)
    except OSError:
        return notes
    for name in names:
        if not name.isdigit():
            continue
        path = os.path.join(folder, name)
        try:
            os.kill(int(name), 0)
        except ProcessLookupError:
            if clear:
                try:
                    os.unlink(path)
                except OSError:
                    pass
            continue
        except OSError:
            pass
        try:
            with open(path) as f:
                got = [f.readline().rstrip("\n") for _ in range(lines)]
        except OSError:
            continue
        notes.append((int(name), got))
    return notes


def test_notes():
    """tests/run.sh's notes: (pid, [state, test, since]) each, state
    waiting (for a slot), alone (for the machine to itself) or running."""
    folder = os.environ.get("VIKIX_TEST_SLOTS_DIR") or os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp",
                                                                      "vikix-test-slots")
    return read_notes(os.path.join(folder, "notes"), 3)


def tests_running_at(folder):
    """The pid of a tests/run.sh going in FOLDER (its note in the slots'
    runs/ names its log folder, whose run file names the folder), or 0."""
    slots = os.environ.get("VIKIX_TEST_SLOTS_DIR") or os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp",
                                                                     "vikix-test-slots")
    want = os.path.realpath(folder)
    try:
        names = os.listdir(os.path.join(slots, "runs"))
    except OSError:
        return 0
    for name in names:
        try:
            pid = int(name)
            with open(os.path.join(slots, "runs", name)) as f:
                logs = f.readline().strip()
            with open(os.path.join(logs, "run")) as f:
                where = f.readline().strip()
            os.kill(pid, 0)
        except (OSError, ValueError):
            continue
        if os.path.realpath(where) == want:
            return pid
    return 0


def release_notes():
    """.claude/release's notes, in each project repository: (pid, [topic,
    state, since, kind, summary, step_since, step, worktree]) each; the last
    three empty for a note of five lines (a release script from before)."""
    notes = []
    for common in known_repos():
        notes += read_notes(os.path.join(common, "vikix-release-queue"), 8, clear=False)
    return notes


def under(pid, agents):
    """The pid of the agent of AGENTS ({pid, folder} each) that PID runs
    under (PID itself when it is one), or 0. A process no agent is above
    (a shell Claude Code runs in the background is reparented to init) is
    the agent's whose folder it works in: the one with the deepest folder
    over its cwd, when that is one agent alone and not just home (an agent
    at home, no desk, is over everything)."""
    pids = {a["pid"] for a in agents}
    p = pid
    for _ in range(40):
        if p in pids:
            return p
        p = parent_of(p)
        if p <= 1:
            break
    try:
        cwd = os.readlink(f"{PROC}/{pid}/cwd")
    except OSError:
        return 0
    home = os.path.expanduser("~")
    over = [a for a in agents if a["folder"] and a["folder"].rstrip("/") != home and inside(cwd, a["folder"])]
    if not over:
        return 0
    deepest = max(len(a["folder"]) for a in over)
    over = [a for a in over if len(a["folder"]) == deepest]
    return over[0]["pid"] if len(over) == 1 else 0


def at(since):
    try:
        return time.strftime("%H:%M", time.localtime(int(since)))
    except (ValueError, OverflowError):
        return "?"


def waits(agents):
    """What holds each agent of AGENTS ({pid, folder} each), from the notes
    its processes left: {pid: (words, line)}. Tests of its waiting for a
    slot (and none running) are "waiting for a test slot"; its release
    waiting its turn is "waiting for a release"; a release under way or
    tests running, what step. The line under it says which, since when,
    and what it is behind."""
    held = {}
    tests = {}
    for pid, (state, name, since) in test_notes():
        a = under(pid, agents)
        if a:
            tests.setdefault(a, []).append((state, name, since))
    releases = {}
    all_releases = release_notes()
    for pid, (topic, state, since, kind, summary, _, step, _) in all_releases:
        a = under(pid, agents)
        if a:
            releases[a] = (pid, topic, state, since, kind, summary, step)
    for a in set(tests) | set(releases):
        words = line = None
        if a in releases:
            pid, topic, state, since, kind, summary, step = releases[a]
            # Its step of the seven (the script's note), when the note has one.
            if step.isdigit() and int(step) > 0:
                state = f"step {step} of 7: {state}"
            if state.startswith("waiting"):
                # Ahead of it: the one whose turn it is, then those that came before it.
                ahead = [t for p, (t, st, s, *_) in sorted(all_releases, key=lambda n: (n[1][1].startswith("waiting"), n[1][2]))
                         if p != pid and (not st.startswith("waiting") or s < since)]
                words = "waiting for a release"
                line = (f"its release {topic} waits for its turn since {at(since)}"
                        + (f", behind {', '.join(ahead)}" if ahead else "") + " (.claude/release --queue)")
            else:
                words = f"releasing: {state}"
                line = f"its release {topic}: {state} since {at(since)}; {summary}"
        if a in tests:
            waiting = [n for st, n, _ in tests[a] if st != "running"]
            running = [n for st, n, _ in tests[a] if st == "running"]
            first = min(s for _, _, s in tests[a])
            if waiting and not running:
                words = "waiting for a test slot"
                line = (f"its test{'s' if len(waiting) != 1 else ''} {', '.join(sorted(waiting)[:4])}"
                        f"{'...' if len(waiting) > 4 else ''} wait{'' if len(waiting) != 1 else 's'} for a slot since "
                        f"{at(first)}: other runs are testing on this machine"
                        + (f" (release {releases[a][1]})" if a in releases else ""))
            elif running and not words:
                words = "testing"
                line = (f"its tests: {len(running)} running" + (f", {len(waiting)} waiting for a slot" if waiting else "")
                        + f" since {at(first)}")
        if words:
            held[a] = (words, line)
    return held


def git(folder, *args):
    try:
        r = subprocess.run(["git", "-C", folder, *args], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def with_git(agent):
    """The folder's branch and how many files wait uncommitted there."""
    folder = agent["folder"]
    agent["branch"], agent["uncommitted"] = None, None
    if folder and os.path.isdir(folder):
        branch = git(folder, "rev-parse", "--abbrev-ref", "HEAD")
        if branch is not None:
            agent["branch"] = branch.strip()
            status = git(folder, "status", "--porcelain")
            agent["uncommitted"] = len(status.splitlines()) if status is not None else None
    return agent


def how_long(seconds):
    if seconds < 60:
        return f"{seconds} s"
    if seconds < 3600:
        return f"{seconds // 60} min"
    if seconds < 86400:
        return f"{seconds // 3600} h {seconds % 3600 // 60} min"
    return f"{seconds // 86400} d"


def short(path):
    home = os.path.expanduser("~")
    return "~" + path[len(home):] if path == home or path.startswith(home + "/") else path


def where(agent):
    place = short(agent["folder"]) or "?"
    mark = "" if agent.get("desk") else "no desk"
    if agent["branch"] is None:
        return place + (f" ({mark})" if mark else "")
    n = agent["uncommitted"]
    left = "nothing uncommitted" if n == 0 else f"{n} uncommitted" if n is not None else "?"
    return f"{place} ({agent['branch']}, {left}{', ' + mark if mark else ''})"


def projects():
    """vikix-project as a module: its projects are the ones a desk is for."""
    sys.dont_write_bytecode = True     # no __pycache__ left in bin/
    loader = SourceFileLoader("vikix_project", os.path.join(VIKIX_DIR, "bin", "vikix-project"))
    spec = importlib.util.spec_from_loader("vikix_project", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


# vikix agents start sets it: every question rofi would ask is asked in the
# terminal the command was typed in, where its agent then starts.
ASK_IN_TERMINAL = False


def ask_terminal(prompt, message, lines=None):
    """rofi's question in the terminal, with rofi's answers: one of LINES
    (its number, as text), or with none a line of text; None when it was
    closed (Esc in fzf, Ctrl-D, Ctrl-C, or nothing typed at a list). A
    list is fzf's when this is a terminal and fzf is here; else numbered
    rows, answered by a number or by letters that only one row has (its
    first word, its start, or anywhere in it)."""
    import textwrap
    wide = max(40, min(shutil.get_terminal_size((80, 24)).columns, 100) - 2)
    said = textwrap.fill(message, wide)
    tty = sys.stdin.isatty() and sys.stderr.isatty()
    if lines is not None and tty and shutil.which("fzf"):
        r = subprocess.run(["fzf", "--prompt", prompt + "> ", "--header", said, "--height", "~60%", "--reverse",
                            "--delimiter", "\t", "--with-nth", "2.."],
                           input="\n".join(f"{i}\t{l}" for i, l in enumerate(lines)), stdout=subprocess.PIPE, text=True)
        return r.stdout.split("\t")[0].strip() if r.returncode == 0 and r.stdout.strip() else None

    def line(asked):
        try:
            if tty:
                try:
                    import readline  # noqa: F401  the arrow keys in what is typed
                except ImportError:
                    pass
                return input(asked).strip()
            sys.stderr.write(asked)
            sys.stderr.flush()
            got = sys.stdin.readline()
        except (EOFError, KeyboardInterrupt):
            got = ""
        sys.stderr.write("\n")     # what is piped in isn't echoed: the answer's line ends here
        sys.stderr.flush()
        return got.strip() if got else None

    sys.stderr.write("\n" + said + "\n")
    if lines is None:
        return line(prompt + ": ")
    shown = list(enumerate(lines))
    while True:
        for i, l in shown:
            sys.stderr.write(f"{i + 1:>3}  {l[:wide - 5]}\n")
        got = line(f"{prompt} (a number, or letters of one; nothing leaves): ")
        if not got:
            return None
        if got.isdigit():
            if 1 <= int(got) <= len(lines):
                return str(int(got) - 1)
            continue
        low = got.casefold()
        for fits in (lambda l: (l.split() or [""])[0].casefold() == low, lambda l: l.casefold().startswith(low),
                     lambda l: low in l.casefold()):
            found = [(i, l) for i, l in enumerate(lines) if fits(l)]
            if found:
                break
        if len(found) == 1:
            return str(found[0][0])
        if found:
            shown = found
        sys.stderr.write(f"{len(found) or 'no'} rows have \"{got}\"\n")


def rofi(prompt, message, lines=None, absent=None):
    """Ask on the desktop: one of LINES (its number), or with none, a line
    of text. None when the menu was closed. ABSENT is what to say when
    there is no desktop to ask on."""
    if ASK_IN_TERMINAL:
        return ask_terminal(prompt, message, lines)
    if not os.environ.get("DISPLAY") or not shutil.which("rofi"):
        die(absent or "say which project: vikix agents desk PROJECT [TOPIC] (vikix project list names them)")
    cmd = ["rofi", "-dmenu", "-i", "-p", prompt, "-mesg", message]
    cmd += ["-format", "i", "-no-custom"] if lines is not None else ["-l", "0"]
    r = subprocess.run(cmd, input="\n".join(lines or []), capture_output=True, text=True)
    if r.returncode != 0:
        return None
    return r.stdout.strip()


# The agents that can run on a model on this laptop (LOCAL_OK in bin/vikix-agent).
LOCAL = ("opencode", "codex", "aider")


def lisp_str(text):
    """TEXT as a Lisp string, for a form the desktop reads."""
    return '"' + str(text).replace("\\", "\\\\").replace('"', '\\"') + '"'


def desk_name(folder):
    """What a desk's workspace is called when it needs a name: the topic
    (the worktree's name after the repository's and a dash), else the
    folder's own name."""
    base = os.path.basename(folder.rstrip("/"))
    return base.split("-", 1)[1] if desk_of(folder) and "-" in base else base


def say(message):
    """Said in the terminal, and on the desktop when there is no terminal
    to read it in (the menu)."""
    print(message)
    if not sys.stdout.isatty() and os.environ.get("DISPLAY") and shutil.which("notify-send"):
        subprocess.run(["notify-send", "-a", "Vikix", "vikix agents", message[:300]], check=False)


# --- The desk records (lib/handoff.py): the handoff's helpers every part uses -------------------
_handoff = None


def handoff_module():
    """lib/handoff.py as a module: the desk records."""
    global _handoff
    if _handoff is None:
        sys.dont_write_bytecode = True
        loader = SourceFileLoader("vikix_handoff", os.path.join(VIKIX_DIR, "lib", "handoff.py"))
        spec = importlib.util.spec_from_loader("vikix_handoff", loader)
        _handoff = importlib.util.module_from_spec(spec)
        loader.exec_module(_handoff)
    return _handoff


_tasks = None


def tasks_module():
    """lib/tasks.py as a module: the task records, the sequence, the
    events (after lib/handoff.py, whose clean and event log it shares)."""
    global _tasks
    if _tasks is None:
        handoff_module()
        sys.dont_write_bytecode = True
        loader = SourceFileLoader("vikix_tasks", os.path.join(VIKIX_DIR, "lib", "tasks.py"))
        spec = importlib.util.spec_from_loader("vikix_tasks", loader)
        _tasks = importlib.util.module_from_spec(spec)
        loader.exec_module(_tasks)
        _tasks._H = handoff_module()     # one copy of lib/handoff.py, so a test's stand-ins reach both
    return _tasks


def task_id_at(folder):
    """The id of the desk FOLDER's task, from its record; '' for none."""
    H = handoff_module()
    rec = H.load(H.desk_id(common_of(folder), folder)) or {}
    return str((rec.get("task") or {}).get("id") or "")


def task_origin():
    """Whose a task made from this shell is: (kind, by, source). An
    automation names itself in VIKIX_TASK_ORIGIN (the plan runner: "plan
    NAME"); an agent above this process makes it the agent's (sit --task,
    a foreman); else it is the user's."""
    source = (os.environ.get("VIKIX_TASK_ORIGIN") or "").strip()
    by, me = by_me()
    if source:
        return "automation", by, source
    if me:
        return "agent", by, ""
    return "user", by, ""


def task_make(rec, folder, text, by, choices=None, topic=""):
    """A task record for TEXT at the desk whose record is REC (inside the
    record's write: the id is set in REC's task), with the worker's
    CHOICES. The task's id, or '' when it couldn't be made (said on
    stderr; the desk's record goes on without one)."""
    T = tasks_module()
    kind, _, source = task_origin()
    tid = (rec.get("task") or {}).get("id") or ""
    have = T.load(tid) if tid else None
    if have and (have.get("status") or {}).get("value") not in T.FINAL:
        # The same task, said again (handoff --task on a desk that has one):
        # its words change, its id, history and launches stay. A task that is
        # done (a desk made again on a released branch) is never reopened.
        try:
            T.update(tid, lambda t: (t.update(text=T.clean(text, "the task"), title=T.title_of(text)),
                                     T._log(t, by, "the words changed")))
        except T.TaskError as e:
            sys.stderr.write(f"the task {tid} kept its words: {e}\n")
        return tid
    try:
        task = T.new(text, project_of(folder, common_of(folder)), by, kind=kind, desk=T.desk_of_record(rec),
                     topic=topic, worker=choices, source=source)
    except T.TaskError as e:
        sys.stderr.write(f"the task's record wasn't made: {e}\n")
        return ""
    if isinstance(rec.get("task"), dict):
        rec["task"]["id"] = task["id"]
    return task["id"]


def task_launch(tid, provider, by, how, mode="", numbered=True):
    """Task TID launched (lib/tasks.py's launch), its event appended;
    nothing when the task isn't there or refuses (said on stderr)."""
    if not tid:
        return None
    T = tasks_module()
    try:
        return T.launch(tid, provider, by, how, mode=mode, numbered=numbered)
    except T.TaskError as e:
        sys.stderr.write(f"the task {tid} wasn't launched in its record: {e}\n")
        return None


def task_folded(entry, by):
    """The task of a folded worker ENTRY (fold_worker's) kept open at the
    desk's back: blocked on worker, since another task starts there."""
    tid = (entry or {}).get("task_id")
    if not tid:
        return
    T = tasks_module()
    task = T.load(tid)
    if task and T.can_move(task, "blocked")[0]:
        try:
            T.move(tid, "blocked", by, "another task started at its desk", blocked_on="worker")
        except T.TaskError:
            pass


def common_of(folder):
    """The repository's common git dir for FOLDER, '' for no repository."""
    common = (git(folder, "rev-parse", "--path-format=absolute", "--git-common-dir") or "").strip()
    return os.path.realpath(common) if common else ""


def project_of(folder, common):
    if common:
        name = known_repos().get(common)
        if name:
            return name
        return os.path.basename(os.path.dirname(common))
    return os.path.basename(folder.rstrip("/"))


def by_me():
    """Who writes: the agent this runs under, else the user."""
    me = my_agent()
    return (who(me), me) if me else ("user", None)


def desk_record(folder, task="", by="user", change=None):
    """The record of the desk FOLDER, made when there is none, with TASK
    set when given and CHANGE applied. The record."""
    H = handoff_module()
    common = common_of(folder)
    branch = (git(folder, "rev-parse", "--abbrev-ref", "HEAD") or "").strip() if common else ""

    def apply(rec):
        if task:
            H.set_task(rec, task, by)
        if change:
            change(rec)
    try:
        return H.update(common, folder, apply, branch=branch, project=project_of(folder, common))
    except H.HandoffError as e:
        die(str(e))


def tests_set(rec, on):
    """The desk's tester switch in its record: `tests` "off" under `desk`
    when a hand-in should run nothing by itself; absent when it should.
    Keyed under desk, not handoff, since it is the user's setting for the
    place, which a new worker's cleared handoff must not take away."""
    if on:
        rec["desk"].pop("tests", None)
    else:
        rec["desk"]["tests"] = "off"


def tests_off(folder):
    """Whether the desk's tests are not to run by themselves at a hand-in."""
    H = handoff_module()
    rec = H.load(H.desk_id(common_of(folder), folder)) or {}
    return (rec.get("desk") or {}).get("tests") == "off"


def agents_at(folder):
    """The agents whose seat or folder is FOLDER, from /proc alone."""
    return [a for a in live_agents() if a["folder"] and os.path.realpath(a["folder"]) == os.path.realpath(folder)]


# A worker just started at a desk is not seen for its first seconds (the
# terminal opens, the agent's program starts): a second start in that time
# (Resume pressed twice) would put two workers in one worktree. So a start
# leaves a mark, which a second start within STARTING_FOR seconds is refused
# by; the launcher's exit line clears it (a worker that ended at once can be
# started again at once), and past that time the agents seen decide.
STARTING_FOR = int(os.environ.get("VIKIX_STARTING_FOR") or 30)


def starting_path(folder):
    import hashlib
    return os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state"),
                        "vikix", "office", "starting", hashlib.sha1(os.path.realpath(folder).encode()).hexdigest()[:20])


def starting_age(folder):
    """How many seconds ago a worker was started at FOLDER, when that is
    under STARTING_FOR; None otherwise."""
    try:
        age = int(time.time() - os.path.getmtime(starting_path(folder)))
    except OSError:
        return None
    return age if 0 <= age < STARTING_FOR else None


def starting_mark(folder):
    try:
        os.makedirs(os.path.dirname(starting_path(folder)), exist_ok=True)
        with open(starting_path(folder), "w") as f:
            f.write(os.path.realpath(folder) + "\n")
    except OSError:
        pass


def starting_clear(folder):
    try:
        os.unlink(starting_path(folder))
    except OSError:
        pass


def starting_refusal(folder):
    """The words that refuse a second start at FOLDER, '' when none is under way."""
    age = starting_age(folder)
    if age is None:
        return ""
    return (f"a worker was started at this desk {age} s ago and isn't seen yet: a desk takes its workers one at a time "
            "(vikix agents shows it once it is up; --another, on resume, starts a second on purpose)")


def process_gone(pid):
    """Whether the process PID has ended, asked of the kernel (never of
    the /proc the tests make up, which outlives their stand-ins)."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError:
        return False
    return False


def left(argv):
    """Claude Code's and Codex's SessionEnd hook: how the agent left its
    desk, noted. Codex's reason is always "other" (its documentation,
    0.160), so for it the record says left, without a cause."""
    hook_for(argv)
    got, _ = hook_input()
    reason = str(got.get("reason") or "exit")[:40]
    if HOOK == "codex" and reason == "other":
        reason = "left"
    me = my_agent()
    if not me or not me["folder"]:
        return 0
    H = handoff_module()
    common = common_of(me["folder"])
    if not H.load(H.desk_id(common, me["folder"])):
        return 0
    dirty = (H.observe(me["folder"]) if os.path.isdir(me["folder"]) else {}).get("dirty")

    def change(rec):
        before = rec.get("left") or {}
        # A dismissal noted a moment ago is the reason; the hook's "other" would hide it.
        if not (before.get("reason") == "dismissed" and time.time() - before.get("at", 0) < 120):
            rec["left"] = {"at": int(time.time()), "by": who(me), "reason": reason, "dirty": dirty}
        H._log(rec, who(me), f"left: {reason}")
    try:
        rec = H.update(common, me["folder"], change)
    except (H.HandoffError, OSError):
        return 0
    # The desk's task: its last launch ended, and from running it is blocked
    # on its worker (lib/tasks.py), never completed by an exit.
    tid = (rec.get("task") or {}).get("id")
    if tid:
        T = tasks_module()
        try:
            T.exited(tid, reason=reason, by=who(me), dirty=dirty)
        except (T.TaskError, OSError):
            pass
    return 0


def tester_paths(folder):
    """(the log of the desk's last run, the note of a run under way)."""
    H = handoff_module()
    d = os.path.join(STATE, "vikix", "office", "tests")
    did = H.desk_id(common_of(folder), folder)
    return os.path.join(d, did + ".log"), os.path.join(d, did + ".running")


def tester_running(folder):
    """The pid of a tester at work on the desk, or 0; a note whose process is gone is nobody's."""
    try:
        with open(tester_paths(folder)[1]) as f:
            pid = int(f.read().split()[0])
        os.kill(pid, 0)
        return pid
    except (OSError, ValueError, IndexError):
        return 0


def runner_of(folder):
    """The project's test runner for the desk FOLDER: tests/run.sh in the
    folder, else at its worktree's top. (where, runner, takes --changed),
    Nones without one."""
    top = (git(folder, "rev-parse", "--show-toplevel") or "").strip()
    for where in dict.fromkeys([folder, top]):
        runner = os.path.join(where, "tests", "run.sh") if where else ""
        if runner and os.access(runner, os.X_OK):
            try:
                with open(runner, errors="replace") as f:
                    changed = "--changed" in f.read()
            except OSError:
                changed = False
            return where, runner, changed
    return None, None, False


def tester_start(folder):
    """The desk's tests started by themselves, apart from this process
    (a hand-in): their words to the log's side file."""
    log, _ = tester_paths(folder)
    os.makedirs(os.path.dirname(log), exist_ok=True)
    with open(log + ".tester", "w") as out:
        subprocess.Popen([sys.executable, os.path.realpath(__file__), "test", folder], cwd=folder,
                         stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)


def project_folder_p(folder):
    """A project of vikix project's that is no repository: a desk of its own."""
    try:
        return any(os.path.realpath(str(p.path)) == os.path.realpath(folder) for p in projects().discover())
    except (OSError, SystemExit):
        return False


def default_agent():
    try:
        r = subprocess.run([os.path.join(VIKIX_DIR, "bin", "vikix-agent"), "--which"], capture_output=True, text=True, timeout=10)
        return r.stdout.strip() or "claude"
    except (OSError, subprocess.TimeoutExpired):
        return "claude"


# --- Modes: how free a worker is (Codex's, for now: bin/vikix-agent's MODES is the same list) ---
MODES = ("supervised", "autonomous", "unrestricted")
OFFICE_CONF = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config"),
                           "vikix", "office")


def office_setting(key):
    """KEY's value in ~/.config/vikix/office (key=value lines, # comments), '' when unset."""
    try:
        with open(OFFICE_CONF) as f:
            found = [m.group(1).strip() for m in (re.match(rf"\s*{re.escape(key)}\s*=\s*([^#]*)", line)
                                                  for line in f) if m]
    except OSError:
        return ""
    return found[-1] if found else ""


def default_mode():
    """The house default for a worker's mode: mode= in the office file,
    autonomous when unset or misspelt (vikix agent writes the file with its
    meaning the first time Codex starts)."""
    m = office_setting("mode")
    return m if m in MODES else "autonomous"


def mode_check(provider, mode):
    """MODE for PROVIDER, or die: a mode is one of MODES, and Codex's for
    now (the other providers' mappings come as each is tried)."""
    if mode is None:
        return None
    if mode not in MODES:
        die(f"--mode which? {', '.join(MODES)} (vikix agent -h says what each is)")
    if provider != "codex":
        die(f"--mode is Codex's for now ({', '.join(MODES)}); {provider} runs as its own settings say "
            f"(--use codex --mode {mode})")
    return mode


def place_of(argv):
    """vikix agents place [FOLDER]: two words for the launcher, whether the
    folder's repository is one of your projects (known, unknown, none) and
    what the folder is in it (desk, own: the project's own folder, none)."""
    folder = os.path.realpath(argv[0] if argv else os.getcwd())
    top, common, _ = repo_of(folder)
    if not top:
        print("none none")
        return 0
    known = "known" if common in known_repos() else "unknown"
    print(f"{known} {'own' if os.path.realpath(top) == own_folder(top) else 'desk'}")
    return 0


# --- The journal of edits, the agents' processes, and what a desk is (the house rules read them) ---
STATE = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")
JOURNAL = os.path.join(STATE, "vikix", "office", "journal.jsonl")
RECORDS = os.path.join(VIKIX_DIR, "bin", "vikix-records")


IDLE_SHELL_AFTER = int(os.environ.get("VIKIX_IDLE_SHELL_AFTER") or 600)   # seconds a shell may sleep in a loop before it is said
SHELLS = ("bash", "sh", "dash", "zsh")


def process_table():
    """Every process: {pid: (ppid, name, age in seconds)}, from /proc's stat
    files (the age from the start time and the uptime)."""
    try:
        ticks = os.sysconf("SC_CLK_TCK")
    except (ValueError, OSError):
        ticks = 100
    uptime = 0.0
    for path in (f"{PROC}/uptime", "/proc/uptime"):
        try:
            with open(path) as f:
                uptime = float(f.read().split()[0])
            break
        except (OSError, ValueError, IndexError):
            continue
    table = {}
    try:
        names = os.listdir(PROC)
    except OSError:
        return table
    for entry in names:
        if not entry.isdigit():
            continue
        try:
            with open(f"{PROC}/{entry}/stat") as f:
                stat = f.read()
            end = stat.rindex(")")
            fields = stat[end + 2:].split()
            table[int(entry)] = (int(fields[1]), stat[stat.index("(") + 1:end], max(0.0, uptime - int(fields[19]) / ticks))
        except (OSError, ValueError, IndexError):
            continue
    return table


def idle_shells(pid, table=None, after=IDLE_SHELL_AFTER):
    """The shells under the agent PID that only sleep in a loop: a shell
    given its command on the line (bash -c, as an agent's tool runs one)
    whose children are all sleep, for AFTER seconds or more. [{pid,
    seconds, command}], the oldest first. What a command of the agent's
    leaves when its loop waits for a line that never comes (five of them,
    for hours, 2026-10-10): the agent sits at its prompt, nothing waits on
    them, and the Office sees only the agent. A script (bash tests/run.sh,
    a release) that sleeps between its steps is not one: it is doing
    something."""
    table = process_table() if table is None else table
    children = {}
    for p, (ppid, _, _) in table.items():
        children.setdefault(ppid, []).append(p)
    found, todo, seen = [], list(children.get(pid, [])), set()
    while todo:
        p = todo.pop()
        if p in seen:
            continue
        seen.add(p)
        _, name, age = table[p]
        kids = children.get(p, [])
        words = cmdline(p)
        if (name in SHELLS and len(words) > 1 and words[1] == "-c" and kids
                and all(table[k][1] == "sleep" for k in kids) and age >= after):
            found.append({"pid": p, "seconds": int(age), "command": " ".join(words[2:])[:120]})
        else:
            todo.extend(kids)
    return sorted(found, key=lambda s: -s["seconds"])


def end_shell(pid, table):
    """End the idle shell PID and its sleep, pinned by process descriptors and
    checked against TABLE (a fresh one) to be that shell still: True when
    ended. Never a bare kill of a number that may be another program's by now."""
    if not hasattr(os, "pidfd_open") or not hasattr(signal, "pidfd_send_signal"):
        return False
    row = table.get(pid)
    if not row or row[1] not in SHELLS:
        return False
    kids = [k for k, (ppid, name, _) in table.items() if ppid == pid and name == "sleep"]
    done = False
    for target in [pid] + kids:
        try:
            fd = os.pidfd_open(target)
        except OSError:
            continue
        try:
            signal.pidfd_send_signal(fd, signal.SIGTERM)
            done = done or target == pid
        except OSError:
            pass
        finally:
            os.close(fd)
    return done


def parent_of(pid):
    try:
        stat = open(f"{PROC}/{pid}/stat").read()
        return int(stat[stat.rindex(")") + 2:].split()[1])
    except (OSError, ValueError, IndexError):
        return 0


def started_at(pid):
    """When the process PID started, as a Unix time: the boot's time (now
    less the uptime) plus its start in clock ticks (stat's 22nd field); 0
    when it can't be read. What says whether a note is from before an
    agent's time at the desk."""
    try:
        uptime = float(open(f"{PROC}/uptime").read().split()[0])
        stat = open(f"{PROC}/{pid}/stat").read()
        ticks = int(stat[stat.rindex(")") + 2:].split()[19])
        return int(time.time() - uptime + ticks / os.sysconf("SC_CLK_TCK"))
    except (OSError, ValueError, IndexError):
        return 0


def my_agent():
    """The agent this process runs under (a hook is the agent's child, a
    few shells down), as {agent, pid, folder}; None when there is none.
    VIKIX_AGENT_PID names it outright (the MCP server, the tests)."""
    pid = int(os.environ.get("VIKIX_AGENT_PID") or 0) or os.getppid()
    for _ in range(8):
        if pid <= 1:
            return None
        name = agent_name(cmdline(pid))
        if name:
            # A helper the agent started under its own name (Claude Code's daemon runs
            # the shell commands) is that agent's: the topmost of the same name.
            for _ in range(8):
                up = parent_of(pid)
                if up <= 1 or agent_name(cmdline(up)) != name:
                    break
                pid = up
            try:
                folder = os.readlink(f"{PROC}/{pid}/cwd")
            except OSError:
                folder = ""
            # The folder is the desk it sat down at, when it did; cwd stays the process's own.
            return seated([{"agent": name, "pid": pid, "folder": folder, "cwd": folder}])[0]
        pid = parent_of(pid)
    return None


def live_agents():
    """Every agent running on the machine, from /proc alone (a terminal's
    or not): {agent, pid, folder} each. Nothing is asked of the desktop, so
    a hook never waits on it."""
    return seated([{k: a[k] for k in ("agent", "pid", "folder")} for a in elsewhere(set())])


def alive(pid):
    return agent_name(cmdline(pid)) is not None


def journal_read():
    entries = []
    try:
        with open(JOURNAL) as f:
            for line in f:
                try:
                    entries.append(json.loads(line))
                except ValueError:
                    continue
    except OSError:
        pass
    return entries


def journal_add(entry):
    """ENTRY to the journal, which keeps only the agents still running:
    the pid of one that is gone may be another program's tomorrow."""
    journal_write([e for e in journal_read() if alive(e.get("pid", 0))] + [entry])


HOOK = "claude"
SAID = False
NOTES = None
# The hooks (house.py reads and answers them; these are shared with the
# listing and the Stop and SessionEnd hooks). Whose hook carries words to the agent beside an allowed call (additionalContext).
NOTE_HOOKS = ("claude", "codex")
# Whose hook takes deny and allow only, never ask (OpenCode's plugin can only
# throw; Codex fails a hook that says ask and runs the tool): a clash is
# refused once with the reason, and the same edit within ten minutes passes,
# the agent having told the user.
NO_ASK = ("opencode", "codex")


def hook_for(argv):
    """--for PROVIDER taken out of ARGV: whose hook runs this command
    (codex, opencode, gemini; Claude Code's without). The provider in HOOK."""
    global HOOK
    if "--for" in argv:
        i = argv.index("--for")
        HOOK = argv[i + 1] if len(argv) > i + 1 else "claude"
        argv = argv[:i] + argv[i + 2:]
    return argv


def hook_input():
    """The hook's JSON on stdin: (the dict, the raw text); ({}, "") at a terminal or for no JSON."""
    if sys.stdin.isatty():
        return {}, ""
    try:
        raw = sys.stdin.read() or ""
        got = json.loads(raw or "{}")
    except (OSError, ValueError):
        return {}, ""
    return (got if isinstance(got, dict) else {}), raw


def plugin_note(what, raw):
    """The agent-waiting plugin's note for the agent's window (ask, done,
    clear), when the plugin is there: Claude Code's own hooks run it, Codex
    had only its notify setting's minute. Quiet, bounded, never fatal."""
    prog = shutil.which("agent-waiting")
    if not prog:
        return
    try:
        subprocess.run([prog, what], input=raw, capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        pass


# An edit, a command or a turn begun this long ago is "working".
WORKING_WINDOW = 60
JOURNAL_DOING = {"turn": "a turn begun", "shell": "a command", "edit": "an edit", "crossing": "an edit"}


def journal_states(agents):
    """What the journal says of an agent whose title says nothing
    (Codex writes no mark, so it was "running" all day): its last entry a
    turn begun, an edit or a command within WORKING_WINDOW is working,
    said with what and how long ago; a stop let through (stopping), with
    nothing after it, is at its prompt. Only a "running" agent is told by
    it: the title's mark and the plugin's note (the desktop) come first.
    AGENTS changed in place and returned."""
    last = {}
    for e in journal_read():
        if e.get("kind") in ("turn", "edit", "crossing", "shell", "stop") and isinstance(e.get("pid"), int):
            if e["pid"] not in last or e.get("at", 0) >= last[e["pid"]].get("at", 0):
                last[e["pid"]] = e
    now = int(time.time())
    for a in agents:
        e = last.get(a.get("pid"))
        if not e or a.get("state") != "running":
            continue
        ago = max(0, now - e.get("at", 0))
        if e["kind"] == "stop":
            a["state"], a["doing"] = "idle", ("stopped by the network: taken up again when it is back"
                                              if e.get("why") == "network"
                                              else f"stopped by an API error ({e['why']}): {e.get('words') or 'see its terminal'}"
                                              if e.get("why") else "at its prompt")
        elif ago <= WORKING_WINDOW:
            a["state"], a["doing"] = "working", f"working ({JOURNAL_DOING[e['kind']]} {how_long(ago)} ago)"
    return agents


# How much of a prompt the journal keeps (turn_began), and the listing shows.
PROMPT_MAX = 600


def journal_prompts(agents):
    """What each of AGENTS was asked, from the journal's turn entries with a
    text (the UserPromptSubmit hooks, Claude Code's and Codex's): "prompt",
    the last one, "prompt_at" when, and "first_prompt", the first this
    session of the journal has (what the agent was started for, when no
    task record says); "" and 0 without. AGENTS changed in place and
    returned."""
    first, last = {}, {}
    for e in journal_read():
        if e.get("kind") == "turn" and e.get("text") and isinstance(e.get("pid"), int):
            if e["pid"] not in first or e.get("at", 0) < first[e["pid"]].get("at", 0):
                first[e["pid"]] = e
            if e["pid"] not in last or e.get("at", 0) >= last[e["pid"]].get("at", 0):
                last[e["pid"]] = e
    for a in agents:
        e = last.get(a.get("pid"))
        a["prompt"] = e["text"] if e else ""
        a["prompt_at"] = e.get("at", 0) if e else 0
        a["first_prompt"] = first[a["pid"]]["text"] if a.get("pid") in first else ""
    return agents


def journal_write(entries):
    os.makedirs(os.path.dirname(JOURNAL), exist_ok=True)
    tmp = JOURNAL + ".tmp"
    with open(tmp, "w") as f:
        for e in entries:
            f.write(json.dumps(e, ensure_ascii=False) + "\n")
    os.replace(tmp, JOURNAL)


def record(kind, title, data, key):
    """Into the record store (plugin office), where vikix day and the
    agents' records_search find it; the same key again updates."""
    body = json.dumps({"plugin": "office", "kind": kind, "key": key, "title": title[:500], "data": data})
    try:
        subprocess.run([sys.executable, RECORDS, "add"], input=body, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        pass


def who(a):
    return f"{a['agent']} {a['pid']}"


def repo_of(path):
    """(top, common git dir, path inside the top) for a file, or Nones: a
    file that isn't there yet (Write) is asked about through its folder."""
    folder = path if os.path.isdir(path) else os.path.dirname(path)
    while folder and not os.path.isdir(folder):
        folder = os.path.dirname(folder)
    top = (git(folder, "rev-parse", "--show-toplevel") or "").strip()
    if not top:
        return None, None, None
    common = (git(folder, "rev-parse", "--path-format=absolute", "--git-common-dir") or "").strip()
    return top, os.path.realpath(common), os.path.relpath(path, top)


def changed_in(top, rel):
    """What the worktree TOP has done to REL, uncommitted: '' for nothing."""
    out = git(top, "status", "--porcelain", "--untracked-files=all", "--", rel) or ""
    return out.strip()


def codex_hook_ours():
    """Whether ~/.codex/hooks.json is Vikix's: the link vikix agents hooks
    codex --install makes, or a copy of the file (the installed checkout's),
    as the launcher judges it for the hook's trust."""
    target = os.path.join(os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex"), "hooks.json")
    ours = os.path.join(VIKIX_DIR, "config", "codex", "hooks.json")
    try:
        if os.path.realpath(target) == os.path.realpath(ours):
            return True
        with open(target) as a, open(ours) as b:
            return a.read() == b.read()
    except OSError:
        return False


def inside(path, folder):
    return bool(folder) and (path == folder or path.startswith(folder.rstrip("/") + "/"))


SEATS = os.path.join(STATE, "vikix", "office", "seats.jsonl")


def seats_read():
    """The seats taken (vikix agents sit), by pid: only the agents still
    running, since a pid that is gone may be another program's tomorrow."""
    seats = {}
    try:
        with open(SEATS) as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                if alive(e.get("pid", 0)):
                    seats[e["pid"]] = e
    except OSError:
        pass
    return seats


def desktop_nudge():
    """The desktop names the agent's window for its desk now (agents.lisp's
    pass), not at its next look. Nothing without a desktop, and never an
    error: the seat is taken either way."""
    form = "(progn (when (fboundp 'vikix-agent-titles-refresh) (vikix-agent-titles-refresh)) (values))"
    try:
        subprocess.run(([sys.executable, EVAL] if EVAL.endswith("/bin/vikix-eval") else [EVAL]) + [form],
                       capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        pass


def seats_write(seats):
    os.makedirs(os.path.dirname(SEATS), exist_ok=True)
    tmp = SEATS + ".tmp"
    with open(tmp, "w") as f:
        for e in seats.values():
            f.write(json.dumps(e, ensure_ascii=False) + "\n")
    os.replace(tmp, SEATS)


def seated(agents):
    """AGENTS, each one's folder replaced by the desk it sat down at."""
    seats = seats_read()
    for a in agents:
        s = seats.get(a["pid"])
        if s:
            a["folder"], a["seat"] = s["folder"], True
    return agents


_own = {}


def own_folder(top):
    """The project's own folder for the repository TOP is in: the first
    worktree listed, where main is merged. Never a desk."""
    if top not in _own:
        listed = git(top, "worktree", "list", "--porcelain") or ""
        first = next((line[9:] for line in listed.splitlines() if line.startswith("worktree ")), top)
        _own[top] = os.path.realpath(first)
    return _own[top]


def desk_of(folder):
    """The desk FOLDER is in: a worktree of a repository other than the
    project's own folder. None off one (home, a project's own folder, a
    folder that is no repository)."""
    if not folder or not os.path.isdir(folder):
        return None
    top, _, _ = repo_of(folder)
    if not top or os.path.realpath(top) == own_folder(top):
        return None
    return top


_known = None


def known_repos():
    """The repositories the rule holds for: the projects' (vikix project
    list), by their common git dir, each with the name of its own folder."""
    global _known
    if _known is None:
        _known = {}
        try:
            for p in projects().discover():
                common = (git(str(p.path), "rev-parse", "--path-format=absolute", "--git-common-dir") or "").strip()
                if common:
                    common = os.path.realpath(common)
                    _known.setdefault(common, os.path.basename(os.path.dirname(common)))
        except (OSError, SystemExit):
            pass
    return _known
