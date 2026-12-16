#!/usr/bin/env python3
"""confine.py — an agent's session held to its desk by the kernel.

    confine.py run DESK -- COMMAND [ARGS]   COMMAND in the sandbox, in DESK's
                                            worktree; never outside it: what
                                            can't be set up is an error
    confine.py show DESK                    what the sandbox opens, keeps,
                                            throws away and hides, one a line
    confine.py setting                      confine= in ~/.config/vikix/office:
                                            on or off (off when it isn't said)

For `vikix agent --confine` (Claude Code at a desk). The house rules' hook
judges the edits and commands it recognises; this holds whatever the agent
starts, through bubblewrap (a mount namespace of the session's own):

  - the whole disk is read-only, but for the desk, what git needs to commit
    on its branch, Claude Code's own session files, the office's records and
    the test slots;
  - your keys, logins and browsers' folders aren't there (HIDDEN);
  - what would run a program outside for it isn't there either: /run and
    the runtime folder (the desktop's socket, Alacritty's, Emacs's,
    libvirt's), /tmp (X's socket, the session's D-Bus), X's cookie and
    Swank's password. Of D-Bus only notifications come through
    (xdg-dbus-proxy);
  - caches (THROWAWAY) can be written, in a layer that goes with the session;
  - sudo doesn't work (no new privileges), and another program's /proc
    (its environment, its folder) can't be read.

Not held: the network; reading the rest of your files; a signal to another
program of yours; the repository's other branches (git keeps them in one
folder); and what is run from the desk outside the sandbox afterwards (a
release runs the desk's tests). docs/agents.md, "Held to its desk".

A folder's binding holds whatever happens outside. A single file's is lost
when a program outside replaces that file (a rename over it), so what must
hold is held by its folder where it can be.
"""

import os
import subprocess
import sys

HOME = os.path.realpath(os.path.expanduser("~"))
CONFIG = os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config")
STATE = os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local/state")
OFFICE_CONF = os.path.join(CONFIG, "vikix", "office")
RUNTIME = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
BWRAP = os.environ.get("VIKIX_BWRAP") or "bwrap"
PROXY = os.environ.get("VIKIX_DBUS_PROXY") or "xdg-dbus-proxy"

# Not there for the agent: keys, logins, browsers (their cookies are
# logins), and the passwords of the doors into the desktop.
HIDDEN = """
~/.config/vikix/secrets ~/.slime-secret ~/.Xauthority ~/.ssh ~/.gnupg ~/.password-store
~/.netrc ~/.git-credentials ~/.config/git/credentials ~/.config/gh ~/.config/hub ~/.npmrc ~/.pypirc
~/.cargo/credentials ~/.cargo/credentials.toml ~/.aws ~/.azure ~/.kube ~/.docker ~/.config/gcloud
~/.config/rclone ~/.config/rbw ~/.config/io.datasette.llm ~/.config/freerdp ~/.local/share/keyrings
~/.codex/auth.json ~/.gemini ~/.local/share/opencode ~/.dropbox
~/.mozilla ~/.config/mozilla ~/.config/chromium ~/.config/google-chrome ~/.config/nyxt ~/.local/share/nyxt
~/.cache/mozilla ~/.cache/chromium ~/.cache/rbw ~/.thunderbird
""".split()

# Written to by builds and tools, kept by nobody: a layer over what is there.
# ~/.cache must never be the real one: StumpWM loads compiled code from it.
THROWAWAY = "~/.cache ~/.npm ~/.cargo ~/.gradle ~/.m2 ~/go ~/.julia ~/.ipython".split()

# ~/.claude is writable (Claude Code renews its login there, and a login
# renewed but not saved signs every session out), and these are the
# sessions' own. Anything else in it is settings or code that later sessions
# run outside the sandbox: read-only.
CLAUDE_STATE = """
.credentials.json .last-cleanup .last-update-result.json backups cache debug downloads file-history
history.jsonl ide jobs mcp-needs-auth-cache.json paste-cache plans projects session-env sessions
shell-snapshots state stats-cache.json statsig tasks teams telemetry todos usage-data
""".split()
CLAUDE_CODE_DIRS = "skills commands agents plugins hooks rules output-styles".split()


class Refused(Exception):
    """Why nothing was started."""


def real(path):
    return os.path.realpath(os.path.expanduser(path))


def inside(path, folder):
    return path == folder or path.startswith(folder.rstrip("/") + "/")


def settings():
    """(confine, the paths of confine_write=, those of confine_hide=)."""
    on, write, hide = "off", [], []
    try:
        with open(OFFICE_CONF) as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        lines = []
    except OSError as e:
        raise Refused(f"{OFFICE_CONF} can't be read: {e}") from e
    for line in lines:
        key, sep, value = line.partition("=")
        key, value = key.strip(), value.partition(" #")[0].strip()
        if not sep or key.startswith("#"):
            continue
        if key == "confine":
            if value not in ("on", "off"):
                raise Refused(f"confine={value} in {OFFICE_CONF}: on or off")
            on = value
        elif key in ("confine_write", "confine_hide"):
            if not value.startswith(("/", "~/")):
                raise Refused(f"{key}={value} in {OFFICE_CONF}: a whole path, from / or ~/")
            (write if key == "confine_write" else hide).append(value)
    return on, write, hide


def desk_of(folder):
    """(worktree, the repository's common folder, the worktree's own folder in it)."""
    got = subprocess.run(["git", "-C", folder, "rev-parse", "--path-format=absolute", "--show-toplevel",
                          "--git-common-dir", "--git-dir"], capture_output=True, text=True, check=False)
    paths = [os.path.realpath(p) for p in got.stdout.splitlines()]
    if got.returncode != 0 or len(paths) != 3 or paths[1] == paths[2]:
        raise Refused(f"{folder} is no desk: an agent is confined to a worktree of its own "
                      "(vikix agents desk PROJECT TOPIC, or vikix agents sit)")
    return paths


def plan(folder):
    """What the sandbox is, as data: lists of real paths that exist."""
    top, common, own = desk_of(folder)
    _, more_write, more_hide = settings()
    hide = [real(p) for p in HIDDEN + more_hide]
    write = [top]
    # The repository's folder stays read-only, so neither its config nor its
    # hooks (which your own git runs) can be changed, and nothing new put in.
    write += [p for p in (os.path.join(common, n) for n in ("objects", "refs", "logs", "reftable")) if os.path.isdir(p)]
    write.append(own)
    keep = [os.path.join(top, ".git")] + [os.path.join(own, n) for n in ("commondir", "gitdir", "config.worktree")]
    write += [p for p in (os.path.join(STATE, "vikix", n) for n in ("office", "agents")) if os.path.isdir(p)]
    claude = os.path.join(HOME, ".claude")
    if os.path.isdir(claude):
        write.append(claude)
        for n in sorted(os.listdir(claude)):
            if n in CLAUDE_STATE:
                continue
            p = os.path.join(claude, n)
            if os.path.islink(p):      # a link can't be bound over: the agent could put a file in its place
                raise Refused(f"{p} is a link, which can't be held read-only: make it the file or folder itself")
            keep.append(p)
    for p in more_write:
        r = real(p)
        if not os.path.isdir(r):
            raise Refused(f"confine_write={p} in {OFFICE_CONF}: no such folder")
        over = next((h for h in [HOME, common, claude, *hide] if inside(h, r) or (h in hide and inside(r, h))), "")
        if over:
            raise Refused(f"confine_write={p} in {OFFICE_CONF} would open {over}: name a folder of its own")
        write.append(r)
    return {"repository": common, "write": write, "keep": [real(p) for p in keep if os.path.lexists(p)],
            "throwaway": [real(p) for p in THROWAWAY if os.path.isdir(real(p))],
            "hide": sorted({p for p in hide if os.path.exists(p)})}


def prepare():
    """What must be there to be bound: the office's folders, and an empty
    place for settings and code in ~/.claude, so that the agent can't be
    the one to make it."""
    claude = os.path.join(HOME, ".claude")
    folders = [os.path.join(claude, n) for n in CLAUDE_CODE_DIRS]
    folders += [os.path.join(STATE, "vikix", n) for n in ("office", "agents")]
    if os.path.isdir(RUNTIME):
        folders.append(os.path.join(RUNTIME, "vikix-test-slots"))
    for p in folders:
        os.makedirs(p, exist_ok=True)
    for name, text in (("settings.json", "{}\n"), ("CLAUDE.md", "")):
        p = os.path.join(claude, name)
        if not os.path.lexists(p):
            with open(p, "w") as f:
                f.write(text)


def notifications():
    """A D-Bus with notifications on it and nothing else: (socket, the fd
    whose closing ends the proxy), or None when there is no bus or proxy."""
    bus = os.environ.get("DBUS_SESSION_BUS_ADDRESS")
    if not bus or not os.path.isdir(RUNTIME):
        return None
    folder = os.path.join(RUNTIME, "vikix-confine")
    os.makedirs(folder, mode=0o700, exist_ok=True)
    for name in os.listdir(folder):      # sockets of sessions that ended
        try:
            os.kill(int(name), 0)
        except ProcessLookupError:
            os.unlink(os.path.join(folder, name))
        except (OSError, ValueError):
            pass
    sock = os.path.join(folder, str(os.getpid()))   # bwrap keeps this number (exec)
    ours, theirs = os.pipe()
    try:
        subprocess.Popen([PROXY, f"--fd={theirs}", bus, sock, "--filter", "--talk=org.freedesktop.Notifications"],
                         pass_fds=[theirs], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        os.close(ours)
        os.close(theirs)
        return None
    os.close(theirs)
    if os.read(ours, 1) != b"x":       # it says x once it listens; nothing when it died
        os.close(ours)
        return None
    os.set_inheritable(ours, True)
    return sock, ours


def data_fd(content):
    fd = os.memfd_create("vikix-confine", 0)     # 0: kept over the exec
    with os.fdopen(os.dup(fd), "wb") as f:
        f.write(content)
    os.lseek(fd, 0, os.SEEK_SET)
    return fd


def mounts(p, bus):
    """bwrap's words for the plan P. A later one lies over an earlier one,
    so what is hidden comes last and wins."""
    a = ["--ro-bind", "/", "/", "--dev", "/dev", "--bind", "/proc", "/proc",
         "--tmpfs", "/tmp", "--tmpfs", "/var/tmp", "--tmpfs", "/run", "--perms", "0700", "--tmpfs", RUNTIME]
    resolv = os.path.realpath("/etc/resolv.conf")
    if inside(resolv, "/run") and os.path.exists(resolv):
        a += ["--ro-bind", resolv, resolv]
    for d in p["throwaway"]:
        a += ["--overlay-src", d, "--tmp-overlay", d]
    a += ["--ro-bind", p["repository"], p["repository"]]     # one under /tmp would be gone with it
    for d in p["write"]:
        a += ["--bind", d, d]
    for d in p["keep"]:
        a += ["--ro-bind", d, d]
    slots = os.path.join(RUNTIME, "vikix-test-slots")
    if os.path.isdir(slots):
        a += ["--bind", slots, slots]
    if bus:
        inner = os.path.join(RUNTIME, "bus")
        a += ["--bind", bus[0], inner, "--setenv", "DBUS_SESSION_BUS_ADDRESS", "unix:path=" + inner]
    else:
        a += ["--unsetenv", "DBUS_SESSION_BUS_ADDRESS"]
    # Claude Code's one file outside ~/.claude names the MCP servers later
    # sessions start: the agent has a copy, gone with the session.
    conf = real("~/.claude.json")
    if os.path.exists(conf):
        with open(conf, "rb") as f:
            a += ["--perms", "0600", "--bind-data", str(data_fd(f.read())), conf]
    for h in p["hide"]:
        if os.path.isdir(h):
            a += ["--perms", "0500", "--tmpfs", h, "--remount-ro", h]
        else:
            a += ["--perms", "0000", "--ro-bind-data", str(data_fd(b"")), h]
    return a


def environment():
    """No git housekeeping (it writes beside the refs, where nothing can be
    written), no self-update, and no watcher that would end the agent to
    start it again from in here, where no terminal can be opened."""
    a, n = [], int(os.environ.get("GIT_CONFIG_COUNT") or 0)
    for key, value in (("gc.auto", "0"), ("maintenance.auto", "false")):
        a += ["--setenv", f"GIT_CONFIG_KEY_{n}", key, "--setenv", f"GIT_CONFIG_VALUE_{n}", value]
        n += 1
    return a + ["--setenv", "GIT_CONFIG_COUNT", str(n), "--setenv", "VIKIX_CONFINED", "1",
                "--setenv", "DISABLE_AUTOUPDATER", "1", "--setenv", "VIKIX_RECONNECT", "0",
                "--unsetenv", "XAUTHORITY", "--unsetenv", "SSH_AUTH_SOCK"]


def run(folder, command):
    plan(folder)                         # a refusal comes before anything is made
    prepare()
    p = plan(folder)                     # again, with what prepare made
    bus = notifications()
    if not bus:
        print("confine: no notifications from inside this session (xdg-dbus-proxy or the session's D-Bus is missing); "
              "the Office still shows its hand-in", file=sys.stderr)
    words = mounts(p, bus) + environment() + ["--chdir", os.path.realpath(folder)]
    args = data_fd(b"".join(os.fsencode(w) + b"\0" for w in words))
    try:
        os.execvp(BWRAP, [BWRAP, "--args", str(args), "--", *command])
    except OSError as e:
        raise Refused(f"bubblewrap ({BWRAP}) didn't start: {e.strerror}. Nothing was started; "
                      "sudo xbps-install -S bubblewrap brings it") from e


def main(argv):
    try:
        if argv == ["setting"]:
            print(settings()[0])
        elif argv[:1] == ["show"] and len(argv) == 2:
            p = plan(argv[1])
            for word, key in (("writes", "write"), ("keeps read-only", "keep"),
                              ("throws away", "throwaway"), ("hides", "hide")):
                for path in p[key]:
                    print(f"{word}\t{path}")
        elif argv[:1] == ["run"] and len(argv) > 3 and argv[2] == "--":
            run(argv[1], argv[3:])
        else:
            print((__doc__ or "").split("\n\n")[1], file=sys.stderr)
            return 2
    except Refused as e:
        print(f"confine: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
