#!/usr/bin/env bash
# tests/battery.sh — critical sleep through the real watcher, with fake
# battery readings, notifications, sleep and loginctl. No live power actions.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
here=$(cd "$(dirname "$0")/.." && pwd)
# Drive the public watcher with stand-in commands; never contact elogind.
python3 - "$here" <<'PYTEST'
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

watcher = str(Path(sys.argv[1]) / "bin/vikix-battery")
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    bindir = root / "bin"
    bindir.mkdir()
    stub = r"""#!/usr/bin/env python3
import json, os, signal
from pathlib import Path
r = Path(os.environ['BAT_TEST'])
name = Path(__file__).name
states = json.loads((r / 'states').read_text())
i = int((r / 'step').read_text())
s = states[i]
def clock(add=0):
    p = r / 'clock'
    t = int(p.read_text()) + add if p.exists() else 1800000000 + add
    p.write_text(str(t))
    return t
if name == 'date':
    # The watcher's clock is the test's; any other date is the real one.
    if os.sys.argv[1:] == ['+%s']:
        print(clock())
    else:
        os.execv(os.environ['REAL_DATE'], ['date'] + os.sys.argv[1:])
elif name == 'sleep':
    with (r / 'sleeps').open('a') as f: f.write(os.sys.argv[1] + '\n')
    clock(int(os.sys.argv[1]) + s.get('asleep', 0))   # asleep: the laptop slept through this wait
    i += 1
    if i == len(states):
        os.kill(os.getppid(), signal.SIGTERM)
    else:
        (r / 'step').write_text(str(i))
        s = states[i]
        for field in ('capacity', 'status', 'energy_now'):
            (r / 'power/BAT0' / field).write_text(str(s.get(field, '')))
        (r / 'power/usb-c/online').write_text(str(s.get('online', 0)))
elif name == 'notify-send':
    with (r / 'warnings').open('a') as f: f.write(os.sys.argv[-2] + '\n')
    if s.get('plug_on_notify'):
        (r / 'power/usb-c/online').write_text('1')
    raise SystemExit(s.get('notify_fail', 0))
elif name == 'loginctl':
    assert os.sys.argv[1:] == ['suspend']
    with (r / 'requests').open('a') as f: f.write('suspend\n')
    raise SystemExit(s.get('fail', 0))
"""
    for name in ('sleep', 'notify-send', 'loginctl', 'date'):
        p = bindir / name
        p.write_text(stub)
        p.chmod(0o755)

    def state(level, status='Discharging', **kw):
        return dict(capacity=level, status=status, **kw)

    def run(label, states, requests, sleeps, warnings=None, once=False, **settings):
        import json
        r = root / label
        (r / 'power/BAT0').mkdir(parents=True)
        (r / 'power/usb-c').mkdir()
        (r / 'states').write_text(json.dumps(states))
        (r / 'step').write_text('0')
        for field in ('capacity', 'status', 'energy_now'):
            (r / 'power/BAT0' / field).write_text(str(states[0].get(field, '')))
        (r / 'power/usb-c/online').write_text(str(states[0].get('online', 0)))
        env = dict(os.environ, PATH=str(bindir) + ':' + os.environ['PATH'],
                   BAT_TEST=str(r), VIKIX_POWER_SUPPLY=str(r / 'power'),
                   VIKIX_BATTERY_LOW='15', VIKIX_BATTERY_CRITICAL='5',
                   VIKIX_BATTERY_LOG=str(r / 'log'), REAL_DATE=shutil.which('date'), TZ='UTC')
        env.update(settings)
        # Kill the entire test-owned process group on failure or timeout.
        proc = subprocess.Popen(['sh', watcher] + (['--once'] if once else []),
                                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True, start_new_session=True)
        try:
            out, err = proc.communicate(timeout=10)
        finally:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait(timeout=5)
        assert proc.returncode == (0 if once else -signal.SIGTERM), (label, proc.returncode, err)
        def lines(name):
            p = r / name
            return p.read_text().splitlines() if p.exists() else []
        assert len(lines('requests')) == requests, (label, lines('requests'), err)
        assert lines('sleeps') == list(map(str, sleeps)), (label, lines('sleeps'))
        if warnings is not None:
            assert lines('warnings') == warnings, (label, lines('warnings'))
        if once:
            assert '5% (Discharging)' in out, out
        print('battery:', label)
        return r, env

    run('discharge-and-recharge', [state(50), state(14), state(13), state(5),
        state(4), state(4, 'Charging'), state(40, 'Charging'), state(14)],
        2, [60, 15, 15, 120, 120, 60, 60, 15],
        ['Battery at 14%', 'Battery at 5%', 'Battery at 14%'])
    run('charger-online', [state(3, online=1), state(3, 'Full'), state(3, 'Unknown')],
        0, [60, 60, 60], [])
    run('charger-arrives-during-notification', [state(5, plug_on_notify=True)], 0, [15])
    run('suspend-failure-retries', [state(5, fail=1), state(4)], 2, [60, 120],
        ['Battery at 5%', 'Battery sleep failed'])
    run('notification-failure-still-sleeps', [state(5, notify_fail=1)], 1, [120])
    run('invalid-readings', [state(''), state('oops'), state(101)], 0, [60, 60, 60], [])
    run('diagnostic-never-sleeps', [state(5)], 0, [], once=True)
    run('custom-levels', [state(20), state(10)], 1, [15, 120],
        VIKIX_BATTERY_LOW='25', VIKIX_BATTERY_CRITICAL='10')

    # The history: a line when the charge or what it is doing changes, none
    # when it doesn't, and a sleep told by the clock with what it used.
    def ask(env, *words):
        return subprocess.run(['sh', watcher, *words], env=env, text=True, timeout=10,
                              capture_output=True, check=True).stdout
    r, env = run('history-and-sleep', [state(80, energy_now=56000000), state(80, energy_now=55900000),
        state(79, energy_now=55300000, asleep=7200), state(75, energy_now=52500000),
        state(75, 'Charging', energy_now=52500000, asleep=3600), state(90, 'Charging', energy_now=63000000)],
        0, [60] * 6, [])
    log = [l.split('\t') for l in (r / 'log').read_text().splitlines()]
    assert [l[1:] for l in log] == [
        ['level', '80', 'Discharging', '56000000'],
        ['level', '79', 'Discharging', '55300000'],
        ['sleep', '7200', '79', '75', '55300000', '52500000', 'Discharging', 'Discharging'],
        ['level', '75', 'Discharging', '52500000'],
        ['level', '75', 'Charging', '52500000'],
        ['sleep', '3600', '75', '90', '52500000', '63000000', 'Charging', 'Charging'],
        ['level', '90', 'Charging', '63000000']], log
    out = ask(env, 'sleeps').splitlines()
    assert len(out) == 2, out
    assert 'asleep 2.0 h  79% -> 75%  used 2.8 Wh: 1.40 W, 2.0% an hour' in out[0], out[0]
    assert out[1].endswith('75% -> 90%  on the charger for some of it'), out[1]
    out = ask(env, 'history')
    assert out.count('asleep until') == 2 and '  79%  Discharging' in out, out
    assert ask(dict(env, VIKIX_BATTERY_LOG=str(r / 'none')), 'sleeps') == 'no sleep on record yet\n'
    print('battery: the log, the sleeps and the history')

    # Health: from the energy files, from the charge files, and a battery
    # that says nothing; cycles left out at 0; the limit where there is one.
    bat = r / 'power/BAT0'
    (bat / 'capacity').write_text('90'); (bat / 'status').write_text('Discharging')
    (bat / 'energy_full').write_text('56000000'); (bat / 'energy_full_design').write_text('70000000')
    (bat / 'cycle_count').write_text('0')
    out = ask(env, 'health')
    assert 'health: holds 80% of what it held when new (56.0 of 70.0 Wh)' in out, out
    assert 'charged and emptied' not in out and 'charge limit' not in out, out
    (bat / 'cycle_count').write_text('212'); (bat / 'charge_control_end_threshold').write_text('80')
    out = ask(env, 'health')
    assert 'charged and emptied: about 212 times' in out and 'charge limit: stops charging at 80%' in out, out
    (bat / 'energy_full').unlink(); (bat / 'energy_full_design').unlink()
    assert 'health: this battery does not say' in ask(env, 'health')
    (bat / 'charge_full').write_text('4500000'); (bat / 'charge_full_design').write_text('5000000')
    assert 'holds 90% of what it held when new (4.5 of 5.0 Ah)' in ask(env, 'health')
    print('battery: health')

    # The log is kept in bounds, and an unknown word starts no watcher.
    (r / 'log').write_text(''.join(f'{i}\tlevel\t50\tDischarging\t1\n' for i in range(4500)))
    (r / 'step').write_text('0'); (r / 'clock').unlink()
    (r / 'states').write_text('[{"capacity": 50, "status": "Discharging"}]')
    subprocess.run(['sh', watcher], env=env, timeout=10, capture_output=True)
    n = len((r / 'log').read_text().splitlines())
    assert 3000 <= n <= 3002, n
    bad = subprocess.run(['sh', watcher, 'nonsense'], env=env, timeout=10, capture_output=True, text=True)
    assert bad.returncode == 2 and 'no such command' in bad.stderr, bad
    assert 'vikix-battery health' in ask(env, '-h')
    print('battery: the log trimmed, an unknown word refused, -h')
PYTEST
