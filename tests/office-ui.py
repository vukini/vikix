"""Office projection and action tests, with no real desktop or sessions."""
import importlib.util
from importlib.machinery import SourceFileLoader
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests/lib'))
import own_home
own_home.claim()   # never the real office: run by hand, these once wrote fixture tasks into it
sys.path.insert(0, str(ROOT / 'lib'))
import office
import handoff as H

spec = importlib.util.spec_from_loader('office_agents', SourceFileLoader('office_agents', str(ROOT / 'bin/vikix-agents')))
A = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = A
spec.loader.exec_module(A)


class Office(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = str(Path(self.temp.name) / 'desk with spaces')
        Path(self.folder).mkdir()
        self.rec = {'desk': {'worktree': self.folder, 'id': 'abc', 'project': 'Vikix'},
                    'task': {'text': 'Fix the picker'}, 'handoff': {}, 'checks': [], 'sessions': []}
        self.records, self.agents, self.desks, self.repos, self.common = [], [], [], {}, ''
        for name, replacement in {
            'handoff_module': lambda: H,
            'known_repos': lambda: self.repos, 'common_of': lambda folder: self.common,
            'desktop': lambda **kw: self.agents,
            'elsewhere': lambda known, **kw: [], 'seated': lambda agents: agents,
            'waits': lambda agents: {}, 'default_agent': lambda: 'codex',
            'projects': lambda: None, 'desks': lambda vp: self.desks,
        }.items():
            p = patch.object(A, name, replacement)
            p.start(); self.addCleanup(p.stop)
        p = patch.object(H, 'all_records', lambda **kw: self.records)
        p.start(); self.addCleanup(p.stop)

    def agent(self, pid=1, state='working', window='2', attention=''):
        return {'folder': self.folder, 'pid': pid, 'agent': 'codex', 'state': state,
                'doing': state, 'window': window, 'workspace': '4', 'attention': attention}

    def test_attention_is_the_desktops_and_needs_you(self):
        """What a desk's terminals need of you, as the desktop colours them: asks
        over gup over close, '' when nothing; gup and close put the desk in Needs
        you, since both are yours to do."""
        self.records = [self.rec]
        self.agents = [self.agent()]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual((row['attention'], row['group']), ('', 'Working'))
        self.agents = [self.agent(1, 'idle', attention='close')]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual((row['attention'], row['group']), ('close', 'Needs you'))
        self.agents = [self.agent(1, 'idle', attention='close'), self.agent(2, 'idle', attention='gup')]
        self.assertEqual(office.snapshot(A)['desks'][0]['attention'], 'gup')
        self.agents.append(self.agent(3, 'asks', attention='asks'))
        self.assertEqual(office.snapshot(A)['desks'][0]['attention'], 'asks')
        # A desktop from before the colours: the field is missing, nothing is said.
        old = self.agent(4, 'idle'); del old['attention']
        self.agents = [old]
        self.assertEqual(office.snapshot(A)['desks'][0]['attention'], '')

    def test_prompts_from_the_journal(self):
        """What an agent was asked (its prompt hook's note in the journal, a
        turn entry with a text) is on the snapshot's agents: the last prompt
        with a text, when, and the first; a desk with no task says the first
        on its board row, so a desk you prompted by hand is told by it."""
        self.rec = dict(self.rec, task={})
        self.records = [self.rec]
        self.agents = [self.agent()]
        turn = {'kind': 'turn', 'agent': 'codex', 'pid': 1, 'folder': self.folder, 'file': ''}
        A.journal_write([dict(turn, at=100, text='Fix the picker'), dict(turn, at=200, text='And the bar'),
                         dict(turn, at=300, text=''), dict(turn, at=150, text='other', pid=2)])
        self.addCleanup(lambda: os.path.exists(A.JOURNAL) and os.remove(A.JOURNAL))
        snap = office.snapshot(A)
        a = snap['desks'][0]['agents'][0]
        self.assertEqual((a['prompt'], a['prompt_at'], a['first_prompt']), ('And the bar', 200, 'Fix the picker'))
        rows = [r for section in snap['board']['sections'] for r in section['rows'] if r.get('desk') == snap['desks'][0]['id']]
        self.assertTrue(rows and rows[0]['line'].endswith('no task record · prompted: Fix the picker'), rows)

    def test_tasks_in_the_snapshot_and_a_record_adopted(self):
        """Version 2: the task records, the launch sequence, and each desk's
        task record with the worker's state as observed. A desk record from
        before, with a task and no task id, is adopted at the first snapshot
        (its gaps unknown) and its id written back; a second snapshot adopts
        nothing more."""
        snap = office.snapshot(A)
        self.assertEqual((snap['version'], 'tasks' in snap, 'sequence' in snap), (2, True, True))
        folder = str(Path(self.temp.name) / 'book-old')
        Path(folder).mkdir()
        words = f'The old task of {os.getpid()} {time.time()}'     # the state is shared with the other tests' snapshots
        rec = H.update('', folder, lambda r: H.set_task(r, words, 'claude 9'), branch='old', project='book')
        self.records = [rec]
        snap = office.snapshot(A)
        mine = [t for t in snap['tasks'] if t['text'] == words]
        self.assertEqual(len(mine), 1)
        task = mine[0]
        self.assertEqual((task['origin']['kind'], task['status']['value'], task['launch'], task['launch_words']),
                         ('unknown', 'ready', {}, 'not launched'))
        self.assertTrue(any(e['kind'] == 'adopted' for e in task['events']))
        rec = H.load(rec['desk']['id'])
        self.assertEqual(rec['task']['id'], task['id'])
        self.records = [rec]
        snap = office.snapshot(A)
        self.assertEqual(len([t for t in snap['tasks'] if t['text'] == words]), 1)
        row = snap['desks'][0]
        self.assertEqual((row['task_record']['id'], row['launch_seq']), (task['id'], None))
        self.assertEqual(row['worker_state']['sure'], 'unknown')
        # A launch gives the number and the worker's state is read from the agent's row.
        sys.path.insert(0, str(ROOT / 'lib'))
        import tasks as T
        T.launch(task['id'], 'codex', 'user', 'worker')
        self.agents = [self.agent(1, 'idle')]
        rec['desk']['worktree'] = self.folder
        row = office.snapshot(A)['desks'][0]
        # The number is the sequence's next (the state is shared with the other tests' launches).
        self.assertEqual((row['launch_seq'], row['worker_state']['state'], row['task_record']['status']['value']),
                         (T.load(task['id'])['launch']['seq'], 'idle', 'running'))
        self.assertGreater(row['launch_seq'], 0)

    def test_a_lost_worker_and_a_stopped_turn_in_the_snapshot(self):
        """A running task whose worker is gone with no exit noted is blocked
        on its worker by the snapshot that sees it (settle_lost), never
        while an agent is at the desk or the live agents are unknown; and a
        turn an API error ended (the watcher's file for the agent) is the
        worker's state, stopped, and a thing that needs you."""
        T = A.tasks_module()
        rec = H.update('', self.folder, lambda r: H.set_task(r, 'Fix the picker', 'user'), project='book', branch='picker')
        task = T.new(f'Fix the picker {os.getpid()} {time.time()}', 'book', 'user', desk=T.desk_of_record(rec))
        rec = H.update('', self.folder, lambda r: r['task'].update(id=task['id']))
        T.launch(task['id'], 'claude', 'user', 'worker')
        def old(r):   # launched ten minutes ago
            r['launch']['at'] -= 600; r['launches'][-1]['at'] -= 600
        T.update(task['id'], old)
        self.records = [rec]
        state = lambda: T.load(task['id'])['status']['value']
        # Its agent at the desk: running. The watcher's note of an API error: stopped, said.
        self.agents = [self.agent(1, 'idle')]
        self.agents[0]['agent'] = 'claude'
        self.assertEqual((office.snapshot(A)['desks'][0]['worker_state']['state'], state()), ('idle', 'running'))
        watch = Path(T.OFFICE, 'reconnect'); watch.mkdir(parents=True, exist_ok=True)
        note = watch / '1.json'
        self.addCleanup(lambda: note.exists() and note.unlink())
        note.write_text(json.dumps({'watcher': 9, 'agent': 1, 'folder': self.folder, 'stopped_at': 1791300000,
                                    'error': "You've hit your limit · resets 3pm", 'kind': 'rate_limit'}))
        snap = office.snapshot(A)
        w = snap['desks'][0]['worker_state']
        self.assertEqual((w['state'], w['kind'], w['why'], state()), ('stopped', 'rate_limit', "You've hit your limit · resets 3pm", 'running'))
        asks = [i for i in office.attention(snap) if i['kind'] == 'worker stopped' and i['task'] == task['id']]
        self.assertEqual([(i['since'], i['pid']) for i in asks], [(1791300000, 1)])
        self.assertIn("its turn ended on an API error (rate_limit): You've hit your limit", asks[0]['why'])
        # Working again: the conversation went on, whatever the file still says.
        self.agents = [self.agent(1, 'working')]
        self.assertNotEqual(office.snapshot(A)['desks'][0]['worker_state']['state'], 'stopped')
        note.unlink()
        # Nobody at the desk, the live agents unknown: nothing is settled.
        self.agents = []
        with patch.object(A, 'desktop', side_effect=OSError('no')):
            self.assertEqual(office.snapshot(A)['live_known'], False)
        self.assertEqual(state(), 'running')
        # Nobody at the desk, and that is known: blocked on its worker, said, once.
        snap = office.snapshot(A)
        got = T.load(task['id'])
        self.assertEqual((state(), got['blocked']['on'], snap['errors']), ('blocked', 'worker', []))
        self.assertRegex(got['blocked']['why'], r'^the worker left: (its process is gone, no exit noted|the machine restarted since its launch)$')
        asks = [i for i in office.attention(snap) if i['kind'] == 'worker stopped' and i['task'] == task['id']]
        self.assertEqual(len(asks), 1)
        office.snapshot(A)
        self.assertEqual([e['kind'] for e in T.events_read(task=task['id'])].count('exited'), 1)

    def test_board_sections_from_the_snapshot(self):
        """The board (phase 4): a row a task in the section its state says,
        the line every view shows (number, provider, place, how long, the
        state in a word), an idle worker on a running task said as such, a
        ready task without a desk in the Queue as not queued, a blocked one
        with how its worker stopped, a completed one with its release and
        how long it took, a desk with no task standing empty, a desk with an
        agent and no record in Running; the sorts; the text board."""
        T = A.tasks_module()
        rec = H.update('', self.folder, lambda r: H.set_task(r, 'Fix the picker', 'user'), project='book', branch='picker')
        task = T.new('Fix the picker', 'book', 'user', desk=T.desk_of_record(rec), worker={'use': 'codex'})
        rec = H.update('', self.folder, lambda r: r['task'].update(id=task['id']))
        T.launch(task['id'], 'codex', 'user', 'worker')
        self.records = [rec]
        self.agents = [self.agent(1, 'idle')]
        other = str(Path(self.temp.name) / 'empty desk')
        Path(other).mkdir()
        empty = H.update('', other, lambda r: None, project='book', branch='empty')
        self.records.append(empty)
        queued = T.new('Write the guide', 'book', 'user', topic='guide', priority='high')
        blocked = T.new('Fix the tests', 'book', 'user', topic='tests')
        T.launch(blocked['id'], 'claude', 'user', 'worker')
        T.exited(blocked['id'], code=1, by='vikix')
        done = T.new('The old one', 'book', 'user', topic='old')
        T.launch(done['id'], 'claude', 'user', 'worker')
        T.move(done['id'], 'ready for release', 'user')
        T.move(done['id'], 'completed', 'release', done=True)
        T.event('released', 'release', T.load(done['id']), data={'version': '0.72.70'})
        # A task running at a desk whose worktree is gone (removed by hand, its
        # record never closed): the snapshot blocks it on desk, and says so.
        lost = T.new('The lost one', 'book', 'user', desk={'id': '0123456789ab', 'worktree': str(Path(self.temp.name) / 'lost'), 'branch': 'lost'})
        T.launch(lost['id'], 'claude', 'user', 'worker')
        for t in (queued, blocked, done, lost):
            self.addCleanup(lambda tid=t['id']: T.load(tid)['status']['value'] in T.FINAL or T.move(tid, 'cancelled', 'user'))
        S = A.scheduler_module()
        S.mutate('add', queued['id'], None, 'user')
        with patch.object(A, 'agents_offered', return_value=[('codex', True, True, '')]):
            snap = office.snapshot(A)
        board = snap['board']
        self.assertEqual([x['name'] for x in board['sections']], list(office.BOARD_SECTIONS))
        by = {x['name']: x['rows'] for x in board['sections']}
        running = [r for r in by['Running'] if r['task'] == task['id']]
        self.assertEqual(len(running), 1)
        row = running[0]
        self.assertEqual((row['id'], row['desk'], row['seq'], row['provider'], row['state']), (self.folder, self.folder, row['seq'], 'codex', 'idle, task open'))
        self.assertTrue(row['line'].startswith(f"#{row['seq']} codex · book/picker · just now · idle, task open · Fix the picker"), row['line'])
        q = [r for r in by['Queue'] if r['task'] == queued['id']]
        self.assertEqual((len(q), q[0]['status'], q[0]['position'] is not None, q[0]['id']), (1, 'queued', True, 'task:' + queued['id']))
        self.assertIn('1. Write the guide · book, desk to make: guide · priority high', q[0]['line'])
        b = [r for r in by['Blocked'] if r['task'] == blocked['id']]
        self.assertEqual((len(b), b[0]['state']), (1, 'blocked on worker'))
        self.assertTrue(b[0]['detail'].startswith('worker stopped just now ago: exit 1') or b[0]['detail'].startswith('worker stopped'), b[0]['detail'])
        self.assertIn('exit 1', b[0]['detail'])
        g = [r for r in by['Blocked'] if r['task'] == lost['id']]
        self.assertEqual((len(g), g[0]['state'], T.load(lost['id'])['blocked']['on']), (1, 'blocked on desk', 'desk'))
        self.assertTrue(g[0]['detail'].startswith('desk removed: ') and g[0]['detail'].endswith('lost is gone, its branch lost'), g[0]['detail'])
        self.assertNotIn(lost['id'], [r['task'] for r in by['Running']])
        gone = [i for i in snap['attention'] if i['task'] == lost['id']]
        self.assertEqual([(i['kind'], i['actions']) for i in gone], [('desk removed', [])])
        c = [r for r in by['Completed'] if r['task'] == done['id']]
        self.assertEqual((len(c), c[0]['state'], c[0]['release']), (1, 'released 0.72.70', '0.72.70'))
        self.assertIn('took', c[0]['detail'])
        self.assertEqual([r['id'] for r in by['Desks'] if r['desk'] in (self.folder, other)], [other])
        self.assertEqual(next(r for r in by['Desks'] if r['id'] == other)['state'], 'stands empty')
        # An older completed task is the Archive's: not on the board unless every one is asked for.
        T.update(done['id'], lambda t: t.update(done=int(time.time()) - 2 * 86400))
        with patch.object(A, 'agents_offered', return_value=[('codex', True, True, '')]):
            snap = office.snapshot(A)
        self.assertEqual([r for r in next(x['rows'] for x in snap['board']['sections'] if x['name'] == 'Completed') if r['task'] == done['id']], [])
        every = office.board(snap, every=True)
        self.assertEqual(len([r for r in next(x['rows'] for x in every['sections'] if x['name'] == 'Completed') if r['task'] == done['id']]), 1)
        # An agent at a desk with no task record is in Running, said so; the sorts hold.
        self.records = [empty]
        self.agents = [dict(self.agent(2, 'working'), folder=other)]
        snap = office.snapshot(A)
        rows = next(x['rows'] for x in snap['board']['sections'] if x['name'] == 'Running')
        mine = next(r for r in rows if r['desk'] == other)
        self.assertEqual((mine['kind'], mine['state']), ('desk', 'no task record'))
        rows = [{'id': 'x', 'sort': {'launch': 2, 'created': 1, 'activity': 5, 'priority': 1, 'status': 'running', 'project': 'b', 'provider': 'codex'}},
                {'id': 'y', 'sort': {'launch': 1, 'created': 9, 'activity': 1, 'priority': 2, 'status': 'needs review', 'project': 'a', 'provider': 'claude'}}]
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'launch')], ['y', 'x'])
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'newest')], ['x', 'y'])
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'created')], ['y', 'x'])
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'activity')], ['x', 'y'])
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'priority')], ['x', 'y'])
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'project')], ['y', 'x'])
        self.assertEqual([r['id'] for r in office.board_sort(rows, 'provider')], ['y', 'x'])
        with self.assertRaises(ValueError):
            office.board_sort(rows, 'colour')
        text = office.board_text(snap, snap['board'])
        self.assertIn('Running (', text)
        self.assertIn('Queue (', text)
        self.assertIn('Desks standing empty (', text)
        # The Queue's count says what it counts: queued, ready to queue and proposals apart (2026-10-22).
        self.assertEqual(office.queue_count_words([]), 'empty')
        self.assertEqual(office.queue_count_words([{'status': 'ready'}]), 'none queued, 1 ready to queue')
        self.assertEqual(office.queue_count_words([{'status': 'queued'}, {'status': 'queued'}, {'status': 'backlog'}]),
                         '2 queued, 1 waiting for your approval')
        self.assertEqual(office.queue_words({'active': 2, 'at_once': 2, 'auto': False}),
                         '2 workers running, up to 2 at once · auto off: nothing starts by itself, queue start does')
        self.assertEqual(office.queue_words({'active': 0, 'at_once': 2, 'auto': True, 'paused': True}),
                         '0 workers running, up to 2 at once · auto on: the next starts when a slot is free · scheduler paused by you')

    def test_new_task_from_the_office(self):
        """The T form's backend: a task ready with the topic of the desk to
        make, or at a desk that stands (its record names it, the project
        the desk's), queued with --queue; what it refuses: no words, both a
        desk and a topic, a repository with neither, an open task at the
        desk, an agent."""
        T = A.tasks_module()
        made = []
        self.addCleanup(lambda: [T.move(t, 'cancelled', 'user') for t in made if T.load(t)['status']['value'] not in T.FINAL])
        class P:
            def __init__(self, full, path): self.full, self.path = full, path
        vp = type('VP', (), {'match': staticmethod(lambda name: P('book', self.temp.name) if name == 'book' else (_ for _ in ()).throw(SystemExit(1)))})()
        with patch.object(A, 'projects', return_value=vp), patch.object(A, 'git', lambda folder, *a: 'top' if a[:1] == ('rev-parse',) else ''),                 patch.object(A, 'desk_of', lambda f: f == self.folder), patch.object(A, 'project_of', lambda f, c: 'book'),                 patch.object(A, 'common_of', lambda f: ''), patch.object(A, 'by_me', lambda: ('user', None)):
            with self.assertRaisesRegex(ValueError, 'needs words'):
                office.new_task(A, ['book', '  '])
            with self.assertRaisesRegex(ValueError, 'topic'):
                office.new_task(A, ['book', 'A task with no place'])
            with self.assertRaisesRegex(ValueError, 'not both'):
                office.new_task(A, ['book', 'Two places', '--desk', self.folder, '--topic', 'x'])
            with self.assertRaisesRegex(ValueError, 'no project'):
                office.new_task(A, ['nowhere', 'A task', '--topic', 'x'])
            with self.assertRaisesRegex(ValueError, 'priority'):
                office.new_task(A, ['book', 'A task', '--topic', 'x', '--priority', 'urgent'])
            tid = office.new_task(A, ['book', 'Write chapter nine', '--topic', 'chapter nine', '--priority', 'high', '--use', 'codex', '--push'])
            made.append(tid)
            t = T.load(tid)
            self.assertEqual((t['status']['value'], t['topic'], t['priority'], t['worker']['use'], t['worker']['push'], t['desk']),
                             ('ready', 'chapter-nine', 'high', 'codex', True, {}))
            tid2 = office.new_task(A, ['book', 'Write chapter ten', '--topic', 'chapter-ten', '--after', tid, '--queue'])
            made.append(tid2)
            t2 = T.load(tid2)
            self.assertEqual((t2['status']['value'], t2['after']), ('queued', [tid]))
            # At a desk that stands: the project is the desk's, the desk's record names the task.
            tid3 = office.new_task(A, ['-', 'Sort the chapters', '--desk', self.folder])
            made.append(tid3)
            t3 = T.load(tid3)
            self.assertEqual((t3['project'], t3['desk']['worktree'], t3['status']['value']), ('book', self.folder, 'ready'))
            rec = H.load(t3['desk']['id'])
            self.assertEqual((rec['task']['text'], rec['task']['id']), ('Sort the chapters', tid3))
            with self.assertRaisesRegex(ValueError, 'open task already'):
                office.new_task(A, ['-', 'Another at the same desk', '--desk', self.folder])
            with self.assertRaisesRegex(ValueError, 'a project, or --desk'):
                office.new_task(A, ['-', 'Nowhere'])
            with self.assertRaisesRegex(ValueError, 'desk folder'):
                office.new_task(A, ['-', 'Nowhere', '--desk', '/nonexistent/desk'])
        with patch.object(A, 'by_me', lambda: ('claude 7', {'pid': 7})):
            with self.assertRaisesRegex(ValueError, 'only the user'):
                office.new_task(A, ['book', 'An agent tries', '--topic', 'x'])
        # The arm of vikix agents office, with its usage.
        with self.assertRaises(ValueError):
            office.main(A, ['--new-task'])

    def test_queued_desk_uses_saved_provider_not_observed_worker_state(self):
        T = A.tasks_module()
        rec = H.update('', self.folder, lambda r: H.set_task(r, 'Queued desk', 'user'), project='book')
        task = T.new('Queued desk', 'book', 'user', desk=T.desk_of_record(rec), worker={'use': 'codex'})
        rec = H.update('', self.folder, lambda r: r['task'].update(id=task['id']))
        T.move(task['id'], 'queued', 'user')
        self.addCleanup(lambda: T.move(task['id'], 'cancelled', 'user'))
        self.records = [rec]
        with patch.object(A, 'agents_offered', return_value=[('codex', True, True, '')]):
            snap = office.snapshot(A)
        row = next(r for r in snap['queue']['rows'] if r['id'] == task['id'])
        self.assertTrue(row['eligible'], row)
        self.assertEqual(T.load(task['id'])['worker']['use'], 'codex')
        self.assertEqual(snap['desks'][0]['worker_state']['sure'], 'unknown')

    def test_empty_and_incomplete(self):
        self.assertEqual(office.snapshot(A)['desks'], [])
        self.agents = [self.agent()]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual(row['group'], 'Working')
        self.assertEqual(row['status'], 'no handoff')
        self.assertIn('desk with spaces', row['title'])
        self.records = [{'desk': {}}, {'desk': {'worktree': self.folder}}]
        self.assertEqual(len(office.snapshot(A)['desks']), 1)

    def test_estimate_counted_down(self):
        # The agent's estimate, counted down from when it was written; '' without one.
        self.records = [self.rec]
        self.assertEqual(office.snapshot(A)['desks'][0]['estimate'], '')
        self.rec['handoff'] = {'status': {'value': 'working', 'at': int(time.time()) - 600},
                               'estimate': {'text': '40 min', 'minutes': 40, 'by': 'codex 1', 'at': int(time.time()) - 600}}
        self.assertEqual(office.snapshot(A)['desks'][0]['estimate'], '30 min left of 40 min')

    def test_groups_and_multiple_agents(self):
        self.records = [self.rec]
        self.assertEqual(office.snapshot(A)['desks'][0]['group'], 'Parked')
        self.agents = [self.agent(), self.agent(2, 'asks', '')]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual(row['group'], 'Needs you')
        self.assertEqual(len(row['agents']), 2)
        # A row is a desk: named for the place, the task a field of its own.
        self.assertEqual(row['title'], 'Vikix / desk with spaces')
        self.assertEqual(row['task']['text'], 'Fix the picker')
        self.agents = []
        self.rec['handoff'] = {'status': {'value': 'review'}}
        self.assertEqual(office.snapshot(A)['desks'][0]['group'], 'Needs you')
        self.rec['handoff']['status']['value'] = 'finished'
        self.assertEqual(office.snapshot(A)['desks'][0]['group'], 'Finished')
        # Parked (vikix agents park): kept aside, whatever the agent asked before; an
        # agent that comes and asks still needs you.
        self.rec['handoff']['status']['value'] = 'parked'
        self.rec['handoff']['next'] = {'text': 'Vid: say yes to the move'}
        self.assertEqual(office.snapshot(A)['desks'][0]['group'], 'Parked')
        self.agents = [self.agent(2, 'asks', '')]
        self.assertEqual(office.snapshot(A)['desks'][0]['group'], 'Needs you')
        self.agents = []
        Path(self.folder).rmdir()
        result = office.snapshot(A)
        self.assertEqual(result['desks'], [])
        self.assertEqual(result['archive'][0]['group'], 'Archived')
        self.assertEqual(result['archive'][0]['resume'], {})

    def test_closed_desk_is_shown_a_day_then_archived(self):
        # A desk closed today, its worktree gone: the Closed group, newest
        # first, saying who closed it; after a day, the Archive.
        self.records = [self.rec]
        Path(self.folder).rmdir()
        now = int(time.time())
        self.rec['desk']['closed'] = now - 3600
        self.rec['log'] = [{'at': now - 3600, 'by': 'release', 'what': 'desk closed'}]
        result = office.snapshot(A)
        self.assertEqual(result['archive'], [])
        row = result['desks'][0]
        self.assertEqual(row['group'], 'Closed')
        self.assertEqual(row['closed'], {'at': now - 3600, 'by': 'release'})
        self.assertEqual(row['next_action'], 'Closed by release 1 h ago: nothing to do')
        self.assertEqual(row['resume'], {})
        self.assertFalse(row['archived'])
        # Two closed desks: the later one first, whatever their names.
        later = {'desk': {'worktree': self.folder + ' later', 'id': 'def', 'project': 'Vikix', 'closed': now - 60},
                 'log': [{'at': now - 60, 'by': 'user', 'what': 'desk closed'}]}
        self.records = [self.rec, later]
        rows = office.snapshot(A)['desks']
        self.assertEqual([r['desk']['id'] for r in rows], ['def', 'abc'])
        self.assertEqual(rows[0]['next_action'], 'Closed by user just now: nothing to do')
        # An agent still in the folder: not closed to the Office, whatever the record says.
        self.records = [self.rec]
        self.agents = [self.agent()]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual(row['closed'], {})
        self.assertNotEqual(row['group'], 'Closed')
        self.agents = []
        # A day on, the Archive has it.
        self.rec['desk']['closed'] = now - office.CLOSED_SHOWN - 1
        result = office.snapshot(A)
        self.assertEqual(result['desks'], [])
        self.assertEqual(result['archive'][0]['group'], 'Archived')
        self.assertEqual(result['archive'][0]['closed'], {})
        # A closed record whose folder still stands is Finished, as before.
        Path(self.folder).mkdir()
        self.rec['desk']['closed'] = now - 3600
        self.assertEqual(office.snapshot(A)['desks'][0]['group'], 'Finished')

    def test_removed_review_record_is_archived_but_live_agent_is_not(self):
        self.records = [self.rec]
        self.rec['handoff'] = {'status': {'value': 'review'}}
        Path(self.folder).rmdir()
        result = office.snapshot(A)
        self.assertEqual(result['desks'], [])
        self.assertTrue(result['archive'][0]['archived'])
        self.agents = [self.agent()]
        self.assertEqual(office.snapshot(A)['archive'], [])
        self.assertEqual(len(office.snapshot(A)['desks']), 1)
        self.agents[0]['folder'] += ' (deleted)'
        self.assertEqual(office.snapshot(A)['archive'], [])
        self.assertEqual(len(office.snapshot(A)['desks']), 1)
        self.agents = []
        with patch.object(A, 'desktop', side_effect=RuntimeError('offline')):
            self.assertEqual(office.snapshot(A)['archive'], [])

    def test_archive_reopened_and_unreadable_folders(self):
        self.records = [self.rec]
        Path(self.folder).rmdir()
        self.assertEqual(len(office.snapshot(A)['archive']), 1)
        Path(self.folder).mkdir()
        self.assertEqual(office.snapshot(A)['archive'], [])
        with patch.object(office.os, 'lstat', side_effect=PermissionError):
            self.assertFalse(office.missing_folder(self.folder))

    def test_plain_folder_is_not_a_desk(self):
        # An agent started in ~ makes a row for its folder: a folder, not a desk.
        self.agents = [self.agent()]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual(row['kind'], 'folder')
        self.assertEqual(row['title'], office.short(self.folder))
        self.assertEqual(row['group'], 'Working')
        self.assertEqual(row['next_action'], 'Go to agent')
        self.assertEqual(row['resume'], {})
        self.assertEqual(row['now'], {})
        self.assertEqual(office.short(os.path.expanduser('~/x y')), '~/x y')
        # The same folder listed as a project's desk, or a worktree desks() missed: a desk.
        self.desks = [{'folder': self.folder, 'branch': 'topic', 'top': '/tmp/book'}]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual((row['kind'], row['title']), ('desk', 'book / topic'))
        self.assertIn('codex', row['resume'])
        self.desks = []
        with patch.object(A, 'desk_of', return_value=self.folder):
            self.assertEqual(office.snapshot(A)['desks'][0]['kind'], 'desk')
        # A record makes it a desk too, and the row keeps its identity.
        self.records = [self.rec]
        row = office.snapshot(A)['desks'][0]
        self.assertEqual((row['kind'], row['title']), ('desk', 'Vikix / desk with spaces'))

    def test_workers_before_newest_first(self):
        # The desk's history of workers (fold_worker), newest first, each one's summary cut to its first line.
        self.records = [self.rec]
        self.assertEqual(office.snapshot(A)['desks'][0]['workers'], [])
        self.rec['workers'] = [{'task': 'first', 'by': 'user', 'at': 1, 'ended': 2, 'status': 'finished',
                                'summary': 'done it\nand more', 'provider': 'claude', 'left': 'exited'},
                               'not a worker',
                               {'task': 'second', 'status': '', 'summary': '', 'ended': 'soon'}]
        workers = office.snapshot(A)['desks'][0]['workers']
        self.assertEqual([w['task'] for w in workers], ['second', 'first'])
        self.assertEqual(workers[1], {'task': 'first', 'status': 'finished', 'provider': 'claude', 'by': 'user',
                                      'at': 1, 'ended': 2, 'left': 'exited', 'summary': 'done it'})
        self.assertEqual((workers[0]['ended'], workers[0]['by'], workers[0]['summary']), (0, '', ''))
        # Nothing of it for a plain folder.
        self.records = []
        self.agents = [self.agent()]
        self.assertEqual(office.snapshot(A)['desks'][0]['workers'], [])

    def test_release_queue_and_the_desks_release(self):
        # .claude/release's notes in a repository's common git dir: the one whose
        # turn it is first, a dead process's skipped and left, anything else ignored.
        common = Path(self.temp.name) / 'repo.git'
        queue = common / office.QUEUE_DIR
        self.repos = {str(common): 'vikix'}
        snap = office.snapshot(A)
        self.assertEqual((snap['releases'], snap['releases_kept']), ([], False))
        queue.mkdir(parents=True)
        snap = office.snapshot(A)
        self.assertEqual((snap['releases'], snap['releases_kept']), ([], True))
        now = int(time.time())
        # Eight lines a note (the script's since 0.72.95): the step's start, its
        # number of the seven (0 waiting), the worktree the tests run in.
        (queue / str(os.getppid())).write_text(f'docs\nwaiting for its turn\n{now - 120}\nno version\na guide\n{now - 120}\n0\n/tmp/vikix-docs\n')
        (queue / str(os.getpid())).write_text(f'wifi\ntesting (quick)\n{now - 60}\n\nthe bar\n{now - 30}\n4\n{self.folder}\n')
        (queue / '999999').write_text('ghost\ntesting (quick)\n1\n\na release that died\n')
        (queue / 'lock').write_text('')
        snap = office.snapshot(A)
        self.assertEqual([(r['topic'], r['state'], r['kind'], r['summary'], r['project']) for r in snap['releases']],
                         [('wifi', 'testing (quick)', '', 'the bar', 'vikix'),
                          ('docs', 'waiting for its turn', 'no version', 'a guide', 'vikix')])
        testing, waiting = snap['releases']
        self.assertEqual((testing['since'], testing['step'], testing['steps'], testing['step_since'], testing['worktree']),
                         (now - 60, 4, 7, now - 30, self.folder))
        # No run of the runner in the worktree yet: the tests are starting, no estimate.
        self.assertEqual((testing['tests'], testing['tests_left'], testing['left'], testing['left_words'], testing['behind']),
                         ([], None, None, 'tests starting', []))
        self.assertTrue(testing['line'].startswith('step 4 of 7: testing (quick) · since '), testing['line'])
        self.assertTrue(testing['line'].endswith(' · tests starting'), testing['line'])
        # The waiting one is behind the one whose turn it is, and says so.
        self.assertEqual((waiting['step'], waiting['behind'], waiting['left'], waiting['left_words']), (0, ['wifi'], None, 'after wifi'))
        self.assertTrue(waiting['line'].endswith(' · no version · behind wifi · after wifi'), waiting['line'])
        self.assertTrue((queue / '999999').exists())
        self.assertEqual(snap['errors'], [])
        # The runner at work in the worktree (its plan, as test_runner_progress
        # fakes one): the release's tests, a row each, and how long is left,
        # the run's estimate plus the steps after; the waiting one says it too.
        slots = Path(self.temp.name) / 'slots'
        logs = Path(self.temp.name) / 'logs'
        logs.mkdir()
        (slots / 'runs').mkdir(parents=True)
        where = str(Path(self.folder) / 'tests')
        pid = os.getpid()
        (slots / 'runs' / str(pid)).write_text(str(logs))
        (logs / 'run').write_text(f'{where}\n2\n{now - 30}\n')
        (logs / 'plan').write_text('done\nactive\nqueued\n')
        (logs / 'done.done').write_text('0 10')
        (logs / 'active.started').write_text(str(now - 20))
        for name, seconds in [('active', 80), ('queued', 60)]:
            (logs / (name + '.expected')).write_text(str(seconds))
        realpath = os.path.realpath
        def resolve(path):
            return where if path == f'/proc/{pid}/cwd' else realpath(path)
        with patch.dict(os.environ, VIKIX_TEST_SLOTS_DIR=str(slots)), patch.object(A.os.path, 'realpath', resolve):
            testing, waiting = office.snapshot(A)['releases']
        self.assertEqual([(t['name'], t['state']) for t in testing['tests']], [('done', 'passed'), ('active', 'running'), ('queued', 'queued')])
        self.assertIn('1/3 done, 2 remaining', testing['tests_summary'])
        self.assertIsNotNone(testing['tests_left'])
        self.assertEqual(testing['left'], testing['tests_left'] + office.RELEASE_TAIL_SECONDS)
        self.assertTrue(testing['line'].endswith(f" · about {testing['left'] // 60} min left"), testing['line'])
        self.assertTrue(waiting['left_words'].startswith('after wifi, which has about '), waiting['left_words'])
        # Past the tests: under a minute; before them, the tests decide; a note of
        # five lines (a release script from before) has no step and says nothing of time.
        (queue / str(os.getpid())).write_text(f'wifi\nmerging\n{now - 60}\n\nthe bar\n{now - 1}\n5\n{self.folder}\n')
        r = office.snapshot(A)['releases'][0]
        self.assertEqual((r['left'], r['left_words'], r['tests']), (office.RELEASE_TAIL_SECONDS, 'under a minute left', []))
        (queue / str(os.getpid())).write_text(f'wifi\nlooking at origin\n{now - 60}\n\nthe bar\n{now - 1}\n2\n{self.folder}\n')
        r = office.snapshot(A)['releases'][0]
        self.assertEqual((r['left'], r['left_words']), (None, 'how long: the tests decide; their estimate comes as they start'))
        (queue / str(os.getpid())).write_text(f'wifi\ntesting (quick)\n{now - 60}\n\nthe bar\n')
        r = office.snapshot(A)['releases'][0]
        self.assertEqual((r['step'], r['step_since'], r['worktree'], r['tests'], r['left_words']), (None, None, '', [], ''))
        self.assertTrue(r['line'].startswith('testing (quick) · since '), r['line'])
        (queue / str(os.getpid())).write_text(f'wifi\ntesting (quick)\n{now - 60}\n\nthe bar\n{now - 30}\n4\n{self.folder}\n')
        # The desk whose branch is being released says so, step and all; another
        # repository's branch of the same name doesn't.
        self.desks = [{'folder': self.folder, 'branch': 'wifi', 'top': str(Path(self.temp.name) / 'repo')}]
        self.common = str(common)
        row = office.snapshot(A)['desks'][0]
        self.assertTrue(row['release'].startswith('step 4 of 7: testing (quick) · since '), row['release'])
        self.common = '/elsewhere/.git'
        self.assertEqual(office.snapshot(A)['desks'][0]['release'], '')
        self.desks[0]['branch'] = 'other'
        self.common = str(common)
        self.assertEqual(office.snapshot(A)['desks'][0]['release'], '')
        # A plain folder has no branch to release.
        self.desks = []
        self.agents = [self.agent()]
        self.assertEqual(office.snapshot(A)['desks'][0]['release'], '')
        # An unreadable queue is said, not an empty office.
        with patch.object(A, 'known_repos', side_effect=OSError('no')):
            snap = office.snapshot(A)
        self.assertEqual(snap['releases'], [])
        self.assertTrue(any(e.startswith('Release queue unknown') for e in snap['errors']))

    def test_no_release_stalls_or_ends_unsaid(self):
        """How releases ended (.claude/release keeps a line an end), a note
        whose process is gone, and a release long at one step: each in the
        snapshot, and a thing that needs you while it is the last word on a
        branch that stands."""
        common = Path(self.temp.name) / 'repo.git'
        queue = common / office.QUEUE_DIR
        queue.mkdir(parents=True)
        (common / 'refs' / 'heads').mkdir(parents=True)
        self.repos = {str(common): 'vikix'}
        now = int(time.time())
        ended = lambda: office.snapshot(A)['releases_ended']
        asks = lambda: [(i['title'], i['why'], i['since'], i.get('told')) for i in office.attention(office.snapshot(A)) if i['kind'] == 'release stopped']
        self.assertEqual((ended(), asks()), ([], []))
        log = '/r/.git/vikix-release-tests/wifi-1.log'
        (common / office.ENDED_FILE).write_text(
            f'{now - 3 * 86400}\told\trefused\t4\tlong ago\t-\t{now - 3 * 86400}\n'
            f'{now - 7200}\twifi\trefused\t4\tthe tests failed (all they said: {log}). Nothing merged\t{log}\t{now - 7300}\n'
            f'{now - 3600}\tdocs\trefused\t1\tnothing main has not\t-\t{now - 3600}\n'
            f'{now - 1800}\tdocs\treleased\t7\tVikix 0.9.1: a guide\t-\t{now - 1900}\n'
            'not a line\n'
            f'{now - 900}\tgone\tstopped\t4\tended with no word of its own\t-\t{now - 950}\n')
        for branch in ('wifi', 'docs', 'old'):
            (common / 'refs' / 'heads' / branch).write_text('0' * 40 + '\n')
        rows = ended()
        # The latest first, two days of them; only the last word on a branch that stands asks.
        self.assertEqual([(r['topic'], r['outcome'], r['step'], r['asks'], r['log']) for r in rows],
                         [('gone', 'stopped', 4, False, ''), ('docs', 'released', 7, False, ''),
                          ('docs', 'refused', 1, False, ''), ('wifi', 'refused', 4, True, log)])
        self.assertRegex(rows[3]['line'], r'^refused \d\d:\d\d at step 4 of 7: the tests failed ')
        self.assertRegex(rows[1]['line'], r'^released \d\d:\d\d: Vikix 0\.9\.1: a guide$')
        got = asks()
        self.assertEqual(len(got), 1)
        self.assertEqual((got[0][0], got[0][2], got[0][3]), ('vikix / wifi', now - 7200, True))
        self.assertTrue(got[0][1].startswith('release of wifi refused ') and got[0][1].endswith(f'({log})'), got[0][1])
        # A packed branch stands too.
        (common / 'packed-refs').write_text('# pack-refs\n' + '0' * 40 + ' refs/heads/gone\n')
        self.assertEqual([i[0] for i in asks()], ['vikix / wifi', 'vikix / gone'])   # the one waiting longest first
        (common / 'packed-refs').unlink()
        # The desk whose branch it is, when it stands: the item is that desk's.
        self.desks = [{'folder': self.folder, 'branch': 'wifi', 'top': str(Path(self.temp.name) / 'repo')}]
        self.common = str(common)
        item = [i for i in office.attention(office.snapshot(A)) if i['kind'] == 'release stopped'][0]
        self.assertEqual((item['desk'], item['id']), (self.folder, f'release stopped:{self.folder}:{now - 7200}'))
        self.desks = []
        # Released again and under way: it asks nothing; released: nothing.
        (queue / str(os.getpid())).write_text(f'wifi\ntesting (quick)\n{now - 60}\n\nthe bar\n{now - 30}\n4\n{self.folder}\n')
        self.assertEqual(asks(), [])
        # Two hours at the tests is long for the step: said on its line, and a thing that needs you.
        (queue / str(os.getpid())).write_text(f'wifi\ntesting (quick)\n{now - 8000}\n\nthe bar\n{now - 7800}\n4\n{self.folder}\n')
        r = office.snapshot(A)['releases'][0]
        self.assertEqual((r['long'], r['stalled']), (True, 'testing (quick) for 2 h 10 min: long for this step'))
        self.assertTrue(r['line'].endswith(' · long for this step'), r['line'])
        self.assertEqual([(i[1], i[2], i[3]) for i in asks()],
                         [('release of wifi: testing (quick) for 2 h 10 min: long for this step (.claude/release --queue)', now - 7800, None)])
        # Waiting for a lock no release holds is said at once, as the script's note says it.
        (queue / str(os.getpid())).write_text(f'wifi\nwaiting for a lock no release holds: left open by 77 (Xvfb)\n{now - 60}\n\nthe bar\n{now - 60}\n0\n{self.folder}\n')
        r = office.snapshot(A)['releases'][0]
        self.assertEqual((r['waiting'], r['long'], r['stalled']), (True, False, 'waiting for a lock no release holds: left open by 77 (Xvfb)'))
        self.assertEqual(len(asks()), 1)
        (queue / str(os.getpid())).unlink()
        # A note whose process is gone: a release that stopped with no word, said from here until the script clears it.
        (queue / '999999').write_text(f'wifi\ntesting (quick)\n{now - 60}\n\nthe bar\n{now - 30}\n4\n{self.folder}\n')
        top = ended()[0]
        self.assertEqual((top['topic'], top['outcome'], top['step'], top['asks'], top['told']), ('wifi', 'stopped', 4, True, False))
        self.assertIn('its process ended with no word', top['why'])
        self.assertTrue((queue / '999999').exists())
        self.assertEqual([i[3] for i in asks()], [False])
        self.assertEqual(office.snapshot(A)['errors'], [])
        # What the script told already isn't told again; the rest is, once.
        told = []
        with patch.object(office.subprocess, 'run', lambda cmd, **k: told.append(cmd) or type('R', (), {'returncode': 0})()), \
                patch.object(office.shutil, 'which', lambda n: '/bin/' + n), patch.dict(os.environ, {'DISPLAY': ':7'}):
            state = Path(self.temp.name) / 'told'
            office.notify_attention([{'id': 'a', 'kind': 'release stopped', 'why': 'refused', 'told': True},
                                     {'id': 'b', 'kind': 'release stopped', 'why': 'stopped', 'told': False}], str(state))
            office.notify_attention([{'id': 'a', 'kind': 'release stopped', 'why': 'refused', 'told': True}], str(state))
        self.assertEqual([c[-1] for c in told], ['stopped'])

    def test_plans_in_the_snapshot(self):
        # The plans the runner has (lib/plan.py): none, so an empty list and no
        # Plan line on the desk; a view that can't be made is an error, not an empty office.
        self.agents = [self.agent()]
        snap = office.snapshot(A)
        self.assertEqual(snap['plans'], [])
        self.assertEqual(snap['desks'][0]['plan'], '')
        with patch.object(office, 'plan_rows', side_effect=OSError('no plans')):
            snap = office.snapshot(A)
        self.assertEqual(snap['plans'], [])
        self.assertEqual(snap['plans_done'], [])
        self.assertTrue(any(e.startswith('Plans unknown') for e in snap['errors']))
        # A plan done (every desk released) is the Archive's, plans_done, not
        # among the plans under way; the desk's Plan line comes from either.
        rows = [{'id': 'a', 'name': 'book', 'state': 'running', 'desks': []},
                {'id': 'b', 'name': 'guide', 'state': 'done', 'desks': []},
                {'id': 'c', 'name': 'cover', 'state': 'draft', 'desks': []}]
        with patch.object(office, 'plan_rows', return_value=(rows, {os.path.realpath(self.agents[0]['folder']): 'guide: done'})):
            snap = office.snapshot(A)
        self.assertEqual([p['name'] for p in snap['plans']], ['book', 'cover'])
        self.assertEqual([p['name'] for p in snap['plans_done']], ['guide'])
        self.assertEqual(snap['desks'][0]['plan'], 'guide: done')

    def test_first_handoff_keeps_selection_identity(self):
        self.agents = [self.agent()]
        before = office.snapshot(A)['desks'][0]['id']
        self.records = [self.rec]
        self.assertEqual(before, office.snapshot(A)['desks'][0]['id'])

    def test_process_discovery_failure_is_unknown(self):
        with patch.object(A, 'elsewhere', side_effect=RuntimeError('process discovery failed')):
            result = office.snapshot(A)
        self.assertFalse(result['live_known'])
        self.assertIn('process discovery failed', result['errors'][0])

    def test_unknown_is_not_stopped(self):
        self.records = [self.rec]
        with patch.object(A, 'desktop', side_effect=RuntimeError('delayed desktop')):
            result = office.snapshot(A)
        self.assertFalse(result['live_known'])
        self.assertEqual(result['desks'][0]['group'], 'Needs you')
        self.assertIn('delayed desktop', result['errors'][0])

    def test_stale_checks_and_session_availability(self):
        self.records = [self.rec]
        self.rec['checks'] = [{'name': 'tests', 'commit': 'old', 'dirty': 0, 'ok': True}]
        self.rec['sessions'] = [{'provider': 'codex', 'id': 'abcd'}]
        with patch.object(H, 'observe', return_value={'commit': 'new', 'dirty': 0}), \
             patch.object(H, 'session_store', return_value=(False, 'missing')):
            row = office.snapshot(A)['desks'][0]
        self.assertTrue(row['checks'][0]['freshness'].startswith('stale'))
        self.assertFalse(row['sessions'][0]['available'])
        self.assertEqual(row['resume']['codex']['mode'], 'fresh')

    def test_conflicts_asked_only_of_a_desk_ready_for_release(self):
        """The row's conflicts (merge-tree, through release_conflicts) are
        asked for a standing desk whose task is ready for release and no
        release runs on; '' for every other desk, and when git can't say."""
        T = A.tasks_module()
        asked = []
        def conflicts(folder):
            asked.append(folder)
            return ('main', ['lib/man.py'])
        self.records = [self.rec]
        # A desk that can be released: a repository, with the script, on a branch.
        self.common = '/repo/.git'
        self.rec['desk']['branch'] = 'wifi'
        Path(self.folder, '.claude').mkdir()
        Path(self.folder, '.claude', 'release').write_text('# stand-in')
        with patch.object(A, 'release_conflicts', conflicts), patch.object(A, 'desk_of', lambda f: f):
            self.assertEqual(office.snapshot(A)['desks'][0]['conflicts'], '')
            self.assertEqual(asked, [])
            task = T.new('Fix the picker', 'Vikix', 'user', desk={'id': 'abc', 'worktree': self.folder, 'branch': 'wifi'})
            self.rec['task'] = {'text': 'Fix the picker', 'id': task['id']}
            T.move(task['id'], 'running', 'user'); T.move(task['id'], 'ready for release', 'user')
            row = office.snapshot(A)['desks'][0]
            self.assertEqual((row['conflicts'], row['no_release'], asked),
                             ('conflicts with main in lib/man.py', '', [os.path.realpath(self.folder)]))
            # A desk with no road to a release (no repository here) says so
            # on its row, and git isn't asked for conflicts: Done, not Release.
            self.common = ''
            row = office.snapshot(A)['desks'][0]
            self.assertEqual((row['no_release'], row['conflicts'], len(asked)), ('no git repository at this desk', '', 1))
            self.assertEqual([(i['why'], i['actions']) for i in office.attention(office.snapshot(A)) if i['kind'] == 'release'],
                             [('no git repository at this desk: nothing to release, mark it done', ['done', 'go'])])
            self.common = '/repo/.git'
            self.assertEqual([(i['kind'], i['actions']) for i in office.attention(office.snapshot(A)) if i['kind'] == 'release'],
                             [('release', ['go'])])
            with patch.object(A, 'release_conflicts', lambda f: ('main', [])):
                self.assertEqual(office.snapshot(A)['desks'][0]['conflicts'], '')
            with patch.object(A, 'release_conflicts', lambda f: None):
                self.assertEqual(office.snapshot(A)['desks'][0]['conflicts'], '')

    def test_release_conflicts_from_git(self):
        """release_conflicts against a repository: the desk's branch and the
        own folder's main changing the same lines names the file; a branch
        that merges names none; a folder that is no desk of a repository is None."""
        repo = Path(self.temp.name) / 'repo'
        desk = Path(self.temp.name) / 'repo-topic'
        def git(where, *args):
            subprocess.run(['git', '-C', str(where), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', *args],
                           check=True, capture_output=True)
        repo.mkdir()
        git(repo, 'init', '-q', '-b', 'main')
        (repo / 'f').write_text('a\nb\n'); (repo / 'g').write_text('z\n')
        git(repo, 'add', 'f', 'g'); git(repo, 'commit', '-q', '-m', 'base')
        git(repo, 'worktree', 'add', '-q', '-b', 'topic', str(desk))
        (repo / 'f').write_text('A\nb\n'); git(repo, 'commit', '-q', '-am', 'main moved on')
        (desk / 'g').write_text('q\n'); git(desk, 'commit', '-q', '-am', 'another file')
        self.assertEqual(A.release_conflicts(str(desk)), ('main', []))
        (desk / 'f').write_text('AA\nb\n'); git(desk, 'commit', '-q', '-am', 'the same lines')
        self.assertEqual(A.release_conflicts(str(desk)), ('main', ['f']))
        self.assertIsNone(A.release_conflicts(self.folder))

    def test_unreadable_working_tree_is_not_fresh(self):
        self.assertTrue(H.freshness({'commit': 'same', 'dirty': 0},
                                   {'commit': 'same', 'dirty': None}).startswith('unknown'))

    def test_untracked_content_changes_make_checks_stale(self):
        def git(*args):
            subprocess.run(['git', '-C', self.folder, *args], check=True, capture_output=True)
        git('init')
        git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '--allow-empty', '-m', 'fixture')
        path = Path(self.folder) / 'new file.py'
        path.write_text('first')
        before = H.observe(self.folder)
        self.assertEqual(H.freshness(before, H.observe(self.folder)), 'fresh')
        path.write_text('other')
        self.assertTrue(H.freshness(before, H.observe(self.folder)).startswith('stale'))

    def test_worker_actions_from_the_office(self):
        # Pause, unpause, a note and the tests, on the desk's folder; the row says what stands.
        state = str(Path(self.temp.name) / 'state')
        self.agents = [self.agent()]
        with patch.object(A, 'STATE', state), patch.object(A, 'desk_of', lambda f: f), \
             patch.object(A, 'live_agents', lambda: []), patch.object(A, 'runner_of', lambda f: (None, None, False)):
            with self.assertRaises(ValueError):
                office.main(A, ['--pause', str(Path(self.temp.name) / 'nowhere')])
            office.main(A, ['--pause', self.folder])
            self.assertTrue(os.path.exists(A.pause_path(self.folder)))
            row = office.snapshot(A)['desks'][0]
            self.assertTrue(row['paused'])
            self.assertEqual(row['group'], 'Parked')
            self.assertTrue(row['next_action'].startswith('Paused: vikix agents go'))
            office.main(A, ['--unpause', self.folder])
            self.assertFalse(os.path.exists(A.pause_path(self.folder)))
            office.main(A, ['--tell', self.folder, 'look at the picker again'])
            self.assertEqual([n['text'] for n in A.inbox_peek(self.folder)], ['look at the picker again'])
            self.assertEqual(office.snapshot(A)['desks'][0]['notes'], 1)
            with self.assertRaises(RuntimeError):
                office.main(A, ['--tell', self.folder, 'the key is sk-ant-abcdefghijklmnopqrst'])
            with self.assertRaises(RuntimeError):
                office.main(A, ['--test', self.folder])
            with self.assertRaises(ValueError):
                office.main(A, ['--tell', self.folder])
            # Review by…: the provider checked, the review started apart from the Office; the row says who reads.
            started = []
            with patch.object(A, 'review_start', lambda f, p, extra='': started.append((f, p))), \
                    patch.object(A, 'reviewer_program', lambda p: '/bin/' + p if p == 'codex' else ''), \
                    patch.object(A, 'git', lambda f, *a: 'abc123\n'):
                with self.assertRaises(ValueError):
                    office.main(A, ['--review', self.folder, 'aider'])
                with self.assertRaises(RuntimeError):
                    office.main(A, ['--review', self.folder, 'claude'])
                self.assertEqual(office.snapshot(A)['reviewers'], ['codex'])
                office.main(A, ['--review', self.folder, 'codex'])
                self.assertEqual(started, [(self.folder, 'codex')])
                with patch.object(A, 'reviewer_running', lambda f: {'pid': 9, 'at': 1, 'provider': 'codex', 'worktree': '/tmp/r'}):
                    with self.assertRaises(RuntimeError):
                        office.main(A, ['--review', self.folder, 'codex'])
                    self.assertEqual(office.snapshot(A)['desks'][0]['reviewing']['provider'], 'codex')

    def test_form_new_desk_and_worker_from_the_office(self):
        # The form's offer, and the two forms' words handed to vikix agents desk and worker as they are.
        class P:
            def __init__(self, full, path):
                self.full, self.path = full, Path(path)

        class VP:
            def discover(self): return ['x']
            def rows(self, projects, everything):
                return [(P('vikix', '/home/u/src/vikix'), 'vikix', '', '', 'the next step'),
                        (P('notes', '/home/u/notes'), 'notes', '', '', '')]
            def read_config(self): return [Path('/home/u/src')], Path('/home/u/src/project-logs'), 2
        calls = []
        with patch.object(A, 'projects', lambda: VP()), \
             patch.object(A, 'git', lambda folder, *a: '/home/u/src/vikix\n' if 'vikix' in folder else None), \
             patch.object(A, 'agents_offered', lambda: [('codex', False, True, 'OpenAI'), ('claude', True, True, 'Anthropic'),
                                                        ('aider', False, False, 'Aider')]), \
             patch.object(A, 'desk', lambda argv: calls.append(('desk', argv)) or 0), \
             patch.object(A, 'worker', lambda argv: calls.append(('worker', argv)) or 0), \
             patch.object(A, 'desk_of', lambda f: f), patch.dict(os.environ, {'DISPLAY': ''}):
            offer = office.form(A)
            self.assertEqual([(p['name'], p['short'], p['repo'], p['next']) for p in offer['projects']],
                             [('vikix', '/home/u/src/vikix', True, 'the next step'), ('notes', '/home/u/notes', False, '')])
            # Yours first; local only for one that can and is installed.
            self.assertEqual([(a['name'], a['yours'], a['installed'], a['local']) for a in offer['agents']],
                             [('claude', True, True, False), ('codex', False, True, True), ('aider', False, False, False)])
            self.assertEqual((offer['default'], offer['display']), ('codex', False))
            office.main(A, ['--desk', 'vikix', 'wifi', '--task', ' fix the wifi ', '--use', 'codex', '--local', '--push', '--no-tests'])
            self.assertEqual(calls[-1], ('desk', ['vikix', 'wifi', '--task', 'fix the wifi', '--use', 'codex', '--local', '--push', '--no-tests']))
            # No task: the desk alone, so the worker's words are dropped and the desk's setting kept.
            office.main(A, ['--desk', 'notes', '', '--use', 'codex', '--push', '--no-tests'])
            self.assertEqual(calls[-1], ('desk', ['notes', '--no-tests']))
            office.main(A, ['--desk', 'vikix', 'wifi', '--task', '  '])
            self.assertEqual(calls[-1], ('desk', ['vikix', 'wifi']))
            office.main(A, ['--worker', self.folder, 'sort them', '--local'])
            self.assertEqual(calls[-1], ('worker', [self.folder, 'sort them', '--local']))
            office.main(A, ['--worker', self.folder, '--no-tests'])
            self.assertEqual(calls[-1], ('worker', [self.folder, '--no-tests']))
            # The mode (Codex's) rides along as the form sends it; the backend offers the list and the house default.
            office.main(A, ['--worker', self.folder, 'sort them', '--use', 'codex', '--mode', 'supervised'])
            self.assertEqual(calls[-1], ('worker', [self.folder, 'sort them', '--use', 'codex', '--mode', 'supervised']))
            self.assertEqual(offer['modes'], ['supervised', 'autonomous', 'unrestricted'])
            self.assertIn(offer['mode'], offer['modes'])
            n = len(calls)
            for bad in (['--desk'], ['--desk', 'vikix', 'wifi', '--here'], ['--desk', 'vikix', 'wifi', '--use'],
                        ['--desk', 'vikix', 'wifi', '--task'], ['--worker', str(Path(self.temp.name) / 'nowhere'), 'x'],
                        ['--worker', self.folder, 'x', '--fresh'], ['--worker', self.folder, 'x', '--mode']):
                with self.assertRaises(ValueError, msg=bad):
                    office.main(A, bad)
            self.assertEqual(len(calls), n)

    def test_form_new_project_from_the_office(self):
        # The New project form: the offer says where a project goes and the GitHub
        # account; --project hands vikix project new the words for each Where.
        class VP:
            def discover(self): return []
            def rows(self, projects, everything): return []
            def read_config(self): return [Path('/home/u/src')], Path('/home/u/src/project-logs'), 2
        words = []
        with patch.object(A, 'projects', lambda: VP()), patch.object(A, 'agents_offered', lambda: []), \
             patch.object(office, 'github_account', lambda: 'tester'), \
             patch.object(office, 'run_project', lambda api, w: words.append(w) or 0):
            offer = office.form(A)
            self.assertEqual((offer['root'], offer['logs'], offer['github']), ('/home/u/src', '/home/u/src/project-logs', 'tester'))
            self.assertIsInstance(offer['gh'], bool)
            office.main(A, ['--project', 'my-book', '--where', 'public', '--title', ' A Book ', '--next', 'an outline',
                            '--description', 'A book.', '--log-apart'])
            self.assertEqual(words[-1], ['new', 'my-book', '--github', 'public', '--title', 'A Book', '--next', 'an outline',
                                         '--description', 'A book.', '--log-apart'])
            office.main(A, ['--project', 'my-book', '--where', 'private'])
            self.assertEqual(words[-1], ['new', 'my-book', '--github', 'private'])
            office.main(A, ['--project', 'my-book', '--where', 'local', '--description', 'd'])
            self.assertEqual(words[-1], ['new', 'my-book', '--git', '--description', 'd'])
            office.main(A, ['--project', 'notes.2', '--where', 'folder', '--next', 'n'])
            self.assertEqual(words[-1], ['new', 'notes.2', '--next', 'n'])
            n = len(words)
            for bad in (['--project'], ['--project', 'my-book'], ['--project', 'bad name', '--where', 'local'],
                        ['--project', '-x', '--where', 'local'], ['--project', 'my-book', '--where', 'bare'],
                        ['--project', 'my-book', '--where'], ['--project', 'my-book', '--where', 'local', '--title'],
                        ['--project', 'my-book', '--where', 'local', '--push'],
                        ['--project', 'my-book', '--where', 'folder', '--description', 'd']):
                with self.assertRaises(ValueError, msg=bad):
                    office.main(A, bad)
            self.assertEqual(len(words), n)
        # The account: gh's answer; none without gh, when it fails, or when it hangs.
        class R:
            def __init__(self, code, out): self.returncode, self.stdout = code, out
        with patch.object(office.shutil, 'which', lambda c: '/usr/bin/gh'), \
             patch.object(office.subprocess, 'run', lambda *a, **kw: R(0, 'vukini\n')):
            self.assertEqual(office.github_account(), 'vukini')
        with patch.object(office.shutil, 'which', lambda c: '/usr/bin/gh'), \
             patch.object(office.subprocess, 'run', lambda *a, **kw: R(1, '')):
            self.assertIsNone(office.github_account())
        with patch.object(office.shutil, 'which', lambda c: None):
            self.assertIsNone(office.github_account())
        def hangs(*a, **kw): raise subprocess.TimeoutExpired('gh', 8)
        with patch.object(office.shutil, 'which', lambda c: '/usr/bin/gh'), patch.object(office.subprocess, 'run', hangs):
            self.assertIsNone(office.github_account())
        # run_project: vikix project's words as they are, its refusal as the error the Office shows.
        with patch.object(office.subprocess, 'run', lambda *a, **kw: type('R', (), {'returncode': 1, 'stdout': '', 'stderr': 'vikix project: x already has a log\n'})()):
            with self.assertRaises(RuntimeError) as e:
                office.run_project(A, ['new', 'x'])
            self.assertIn('already has a log', str(e.exception))

    def test_form_new_plan_from_the_office(self):
        # The New plan form: the offer names the templates and where a plan goes;
        # --plan hands lib/plan.py's new_plan the form's words and answers with the
        # file alone; what plan new refuses is refused, never written.
        import plan
        made = []
        tasks = [{'name': 'build', 'text': 'EDIT: words', 'desk': 'topic', 'after': [], 'agent': '', 'local': False, 'push': False,
                  'no_tests': False, 'release': '', 'mode': '', 'acceptance': [], 'index': 0}]
        with patch.object(plan, 'templates', lambda: [{'name': 'build-chain', 'file': '/x/build-chain.toml', 'about': 'one desk', 'yours': False, 'error': '',
                                                       'at_once': 1, 'gate': 'me', 'tasks': tasks},
                                                      {'name': 'bad', 'file': '/x/bad.toml', 'about': '', 'yours': True, 'error': 'not TOML',
                                                       'at_once': None, 'gate': None, 'tasks': []}]), \
             patch.object(plan, 'PLANS_HOME', '/home/u/.config/vikix/plans'), \
             patch.object(plan, 'new_plan', lambda *a: made.append(a) or '/home/u/.config/vikix/plans/' + a[1] + '.toml'), \
             patch.object(A, 'agents_offered', lambda: []):
            class VP:
                def discover(self): return []
                def rows(self, projects, everything): return []
                def read_config(self): return [Path('/home/u/src')], Path('/home/u/src/project-logs'), 2
            with patch.object(A, 'projects', lambda: VP()), patch.object(office, 'github_account', lambda: None):
                offer = office.form(A)
            self.assertEqual([t['name'] for t in offer['templates']], ['build-chain'])
            self.assertEqual(offer['templates'][0]['tasks'], tasks)
            self.assertEqual(offer['plans_folder'], '/home/u/.config/vikix/plans')
            import io
            from contextlib import redirect_stdout
            out = io.StringIO()
            with redirect_stdout(out):
                office.main(A, ['--plan', 'build-chain', ' chapters ', 'vikix', '--at-once', '2', '--gate', 'me'])
            self.assertEqual(made[-1], ('build-chain', 'chapters', 'vikix', 2, 'me', None))
            self.assertEqual(out.getvalue(), '/home/u/.config/vikix/plans/chapters.toml\n')
            with redirect_stdout(io.StringIO()):
                office.main(A, ['--plan', 'build-chain', 'cover', 'vikix'])
            self.assertEqual(made[-1], ('build-chain', 'cover', 'vikix', None, None, None))
            # The form's tasks: JSON on stdin with --tasks, handed on as they are.
            with redirect_stdout(io.StringIO()), patch.object(sys, 'stdin', io.StringIO('[{"name": "build", "task": "Build it.", "after": ["a"]}]')):
                office.main(A, ['--plan', 'build-chain', 'cover', 'vikix', '--gate', 'none', '--tasks'])
            self.assertEqual(made[-1], ('build-chain', 'cover', 'vikix', None, 'none', [{'name': 'build', 'task': 'Build it.', 'after': ['a']}]))
            n = len(made)
            for bad in (['--plan'], ['--plan', 'build-chain', 'x'], ['--plan', 'build-chain', 'x', 'vikix', '--at-once', 'two'],
                        ['--plan', 'build-chain', 'x', 'vikix', '--run'], ['--plan', 'build-chain', '', 'vikix']):
                with self.assertRaises(ValueError, msg=bad):
                    office.main(A, bad)
            for text in ('not json', '{"name": "a"}'):
                with patch.object(sys, 'stdin', io.StringIO(text)), self.assertRaises(ValueError, msg=text):
                    office.main(A, ['--plan', 'build-chain', 'x', 'vikix', '--tasks'])
            self.assertEqual(len(made), n)
            # plan new's refusal (a file there, a bad template) is the backend's error, in its words.
            def refuse(*a):
                raise plan.PlanError('x is there already')
            with patch.object(plan, 'new_plan', refuse), self.assertRaises(RuntimeError) as got:
                office.main(A, ['--plan', 'build-chain', 'x', 'vikix'])
            self.assertIn('is there already', str(got.exception))

    def test_drafts_in_the_snapshot(self):
        # A plan file not run yet (~/.config/vikix/plans) is a draft in the Office's
        # plans: its state, its EDIT: lines as what needs you, no runner's note.
        import plan
        self.agents = [self.agent()]
        home = Path(self.temp.name) / 'plans'
        home.mkdir()
        (home / 'chapters.toml').write_text('project = "vikix"\n[[task]]\nname = "build"\ndesk = "chapters"\ntask = "EDIT: words"\n')
        (home / 'ready.toml').write_text('project = "vikix"\n[[task]]\nname = "build"\ndesk = "ready"\ntask = "Build it."\n')
        (home / 'broken.toml').write_text('project = 1\n')
        (home / 'notes.txt').write_text('not a plan')
        fake_view = lambda api, p, note: {'views': {t: {'folder': '/w/' + t, 'line': '', 'released': False, 'tasks': []}
                                                     for t in p['desks']}, 'needs': []}
        with patch.object(plan, 'PLANS_HOME', str(home)), patch.object(plan, 'notes', lambda: []), \
             patch.object(plan, 'plan_view', fake_view):
            snap = office.snapshot(A)
        by = {p['name']: p for p in snap['plans']}
        self.assertEqual(set(by), {'chapters', 'ready', 'broken'})
        self.assertTrue(all(p['draft'] and p['state'] == 'draft' and p['pid'] == 0 for p in by.values()))
        self.assertEqual(by['chapters']['edit'], ['build'])
        self.assertEqual(by['chapters']['needs'], ["still the template's words (EDIT: lines) at build: write them first"])
        self.assertEqual((by['ready']['edit'], by['ready']['needs'], by['ready']['project']), ([], [], 'vikix'))
        self.assertEqual([d['topic'] for d in by['ready']['desks']], ['ready'])
        self.assertIn('project = "NAME"', by['broken']['error'])
        # The desk's Plan line names a draft's desk too, by the task's state.
        self.assertEqual(snap['desks'][0]['plan'], '')

    def test_close_desk_from_the_office(self):
        # The desk's folder and --force alone reach vikix agents close; anything else is refused.
        calls = []
        with patch.object(A, 'close', lambda argv: calls.append(argv) or 0), patch.object(A, 'desk_of', lambda f: f):
            office.main(A, ['--close-desk', self.folder])
            office.main(A, ['--close-desk', self.folder, '--force'])
            self.assertEqual(calls, [[self.folder], [self.folder, '--force']])
            for bad in (['--close-desk'], ['--close-desk', str(Path(self.temp.name) / 'nowhere')],
                        ['--close-desk', self.folder, '--now'], ['--close-desk', self.folder, '--force', 'x']):
                with self.assertRaises(ValueError, msg=bad):
                    office.main(A, bad)
            self.assertEqual(len(calls), 2)
            # A project that is a folder of notes: no worktree, nothing to close, said so.
            with patch.object(A, 'desk_of', lambda f: None), patch.object(A, 'common_of', lambda f: ''), \
                    patch.object(A, 'project_folder_p', lambda f: f == self.folder):
                with self.assertRaisesRegex(ValueError, 'no git repository at this desk: nothing to close'):
                    office.main(A, ['--close-desk', self.folder])
            self.assertEqual(len(calls), 2)

    def test_tests_off_keeps_the_tester_away_and_shows(self):
        # --no-tests is the desk's: a hand-in runs nothing by itself, the row says so, and a worker without it has the tests again.
        desks = str(Path(self.temp.name) / 'desks')
        started = []
        with patch.object(H, 'DESKS', desks), patch.object(A, 'common_of', lambda f: ''), \
             patch.object(A, 'git', lambda *a: ''), patch.object(A, 'project_of', lambda f, c: 'Vikix'), \
             patch.object(A, 'runner_of', lambda f: (f, f + '/tests/run.sh', True)), \
             patch.object(A, 'tester_running', lambda f: 0), patch.object(A, 'tester_start', started.append), \
             patch.object(A, 'desk_of', lambda f: f), patch.object(A, 'live_agents', lambda: []), \
             patch.dict(os.environ, {'DISPLAY': ''}):
            os.environ.pop('VIKIX_TESTER', None)
            A.desk_record(self.folder, task='Fix it', change=lambda rec: A.tests_set(rec, False))
            self.assertTrue(A.tests_off(self.folder))
            A.handoff_apply(self.folder, {'status': 'review'}, 'claude 7')
            self.assertEqual(started, [])
            self.records = [H.load(H.desk_id('', self.folder))]
            row = office.snapshot(A)['desks'][0]
            self.assertTrue(row['tests_off'])
            self.assertIn('not run by themselves', H.render(self.records[0]))
            # A new worker on a task, without --no-tests: the tests again.
            A.desk_record(self.folder, change=lambda rec: (H.start_worker(rec, 'Then this', 'user'), A.tests_set(rec, True)))
            self.assertFalse(A.tests_off(self.folder))
            A.handoff_apply(self.folder, {'status': 'review'}, 'claude 7')
            self.assertEqual(started, [self.folder])
            self.records = [H.load(H.desk_id('', self.folder))]
            self.assertFalse(office.snapshot(A)['desks'][0]['tests_off'])

    def test_runner_progress(self):
        slots = Path(self.temp.name) / 'slots'
        logs = Path(self.temp.name) / 'logs'
        logs.mkdir()
        (slots / 'runs').mkdir(parents=True)
        where = str(Path(self.folder) / 'tests')
        pid = os.getpid()
        (slots / 'runs' / str(pid)).write_text(str(logs))
        (logs / 'run').write_text(f'{where}\n2\n100\n')
        (logs / 'plan').write_text('done\nactive\nqueued\nsoak\n')
        (logs / 'done.done').write_text('0 10')
        (logs / 'active.started').write_text('100')
        for name, seconds in [('active', 100), ('queued', 60), ('soak', 30)]:
            (logs / (name + '.expected')).write_text(str(seconds))
        realpath = os.path.realpath
        def resolve(path):
            return where if path == f'/proc/{pid}/cwd' else realpath(path)
        with patch.dict(os.environ, VIKIX_TEST_SLOTS_DIR=str(slots)), patch.object(A.os.path, 'realpath', resolve):
            run = A.test_progress(self.folder, now=120)[0]
            self.assertEqual((run['completed'], run['remaining'], run['eta']), (1, 3, 110))
            self.assertEqual([r['state'] for r in run['tests']], ['passed', 'running', 'queued', 'queued'])
            self.assertEqual((run['tests'][0]['elapsed'], run['tests'][1]['expected']), (10, 100))
            self.assertIn('1/4 done, 3 remaining', run['summary'])
            self.assertIn('running: active', run['summary'])
            run = A.test_progress(self.folder, now=501)[0]
            self.assertIsNone(run['eta'])
            self.assertTrue(run['tests'][1]['stalled'])
            self.assertFalse(run['tests'][2]['stalled'])
            (logs / 'active.expected').unlink()
            self.assertFalse(A.test_progress(self.folder, now=501)[0]['tests'][1]['stalled'])
            self.assertTrue(A.test_progress(self.folder, now=1001)[0]['tests'][1]['stalled'])
            self.records = [self.rec]
            with patch.object(A, 'tester_running', lambda f: 0):
                row = office.snapshot(A)['desks'][0]
                self.assertEqual(row['group'], 'Testing')
                self.assertTrue(row['tester']['direct'])
            # A second run remains separate; stale and incomplete notes vanish.
            (slots / 'runs' / '999999999').write_text(str(logs))
            (slots / 'runs' / '123.tmp').write_text('unfinished')
            self.assertEqual(len(A.test_progress(self.folder)), 1)
            (logs / 'run').write_text('partial')
            self.assertEqual(A.test_progress(self.folder), [])

    def test_testing_group_and_skip(self):
        # A desk whose tests run is in Testing, whatever else it does, with the tester's state
        # for the Office's box; --skip ends the run through tester_skip, its refusal said.
        self.records = [self.rec]
        self.agents = [self.agent(1, 'idle', attention='close')]
        state = {'pid': 4242, 'at': 1791300000, 'name': 'tests/run.sh --changed abc1234', 'log': '/tmp/x.log',
                 'tail': ['=== lint (3s)', 'all passed: lint'], 'waiting': ''}
        skipped = []
        with patch.object(A, 'tester_running', lambda f: 4242), patch.object(A, 'tester_state', lambda f: state), \
             patch.object(A, 'desk_of', lambda f: f), patch.object(A, 'tester_skip', lambda f, by: skipped.append((f, by)) or 'said'):
            row = office.snapshot(A)['desks'][0]
            self.assertEqual((row['group'], row['testing'], row['tester']), ('Testing', 4242, state))
            office.main(A, ['--skip', self.folder])
            self.assertEqual(skipped, [(self.folder, 'user')])
        with patch.object(A, 'tester_running', lambda f: 0), patch.object(A, 'desk_of', lambda f: f):
            row = office.snapshot(A)['desks'][0]
            self.assertEqual((row['group'], row['tester']), ('Needs you', {}))
            def refuse(f, by):
                raise H.HandoffError('no tester is at work there')
            with patch.object(A, 'tester_skip', refuse), self.assertRaises(RuntimeError):
                office.main(A, ['--skip', self.folder])
        # A skipped check is ok and marked: the plan takes the hand-in as checked, the release never counts it.
        rec = {'desk': {'worktree': self.folder}, 'checks': []}
        with patch.object(H, 'observe', lambda f: {'commit': 'c1', 'branch': 'b', 'dirty': 0, 'fingerprint': 'f'}):
            H.add_check(rec, 'tests/run.sh --changed abc1234', True, 'user', self.folder, 'skipped by user', skipped=True)
        self.assertEqual((rec['checks'][0]['ok'], rec['checks'][0]['skipped']), (True, True))
        self.assertEqual(rec['log'][-1]['what'], 'check skipped: tests/run.sh --changed abc1234')
        self.assertIsNone(H.fresh_check(rec, 'c1'))
        self.assertEqual(H.check_word(rec['checks'][0]), 'skipped')
        self.assertIn('  skipped  tests/run.sh --changed abc1234  (user,',
                      H.render(dict(self.rec, task={'text': 'Fix the picker', 'by': 'user', 'at': 1791300000}, checks=rec['checks'])))

    def test_focus_only_integer_and_failure(self):
        with patch.object(office.subprocess, 'run') as run:
            with self.assertRaises(ValueError): office.focus(A, '1) (quit)')
            run.assert_not_called()
            run.return_value.returncode = 0
            run.return_value.stdout = ''
            run.return_value.stderr = ''
            office.focus(A, '123')
            self.assertIn('(find 123 (vikix-agents)', run.call_args.args[0][1])
            self.assertNotIn('shell', run.call_args.kwargs)
            run.return_value.returncode = 1
            run.return_value.stderr = 'no desktop window'
            with self.assertRaisesRegex(RuntimeError, 'no desktop window'): office.focus(A, '123')

    def test_close_refuses_stale_or_non_agent_process(self):
        with patch.object(office.os, 'pidfd_open', return_value=42), \
             patch.object(office.os, 'close') as close, \
             patch.object(office, 'process_start', return_value='new'), \
             patch.object(office.signal, 'pidfd_send_signal') as send:
            with self.assertRaises(ValueError): office.close_agent(A, '1;bad', '100')
            with self.assertRaisesRegex(RuntimeError, 'ended or changed'):
                office.close_agent(A, '123', '100')
            send.assert_not_called()
            close.assert_called_once_with(42)
        with patch.object(office.os, 'pidfd_open', return_value=42), \
             patch.object(office.os, 'close'), \
             patch.object(office, 'process_start', return_value='100'), \
             patch.object(A, 'cmdline', return_value=['/bin/bash']), \
             patch.object(office.signal, 'pidfd_send_signal') as send:
            with self.assertRaisesRegex(RuntimeError, 'ended or changed'):
                office.close_agent(A, '123', '100')
            send.assert_not_called()

    def test_close_owned_process_and_keep_files(self):
        # An owned stand-in exercises real pidfd delivery, never a live agent.
        child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])
        try:
            start = office.process_start(A, child.pid)
            with patch.object(A, 'agent_name', return_value='codex'):
                office.main(A, ['--close-agent', str(child.pid), start])
            self.assertEqual(child.wait(timeout=5), -15)
            self.assertTrue(Path(self.folder).is_dir())
        finally:
            if child.poll() is None:
                child.kill()
            child.wait(timeout=5)

    def test_close_reports_still_exiting_without_force(self):
        with patch.object(office.os, 'pidfd_open', return_value=42), \
             patch.object(office.os, 'close'), \
             patch.object(office, 'process_start', return_value='100'), \
             patch.object(A, 'cmdline', return_value=['codex']), \
             patch.object(office.signal, 'pidfd_send_signal') as send, \
             patch.object(office.select, 'poll') as poll, patch('builtins.print') as output:
            poll.return_value.poll.return_value = []
            office.close_agent(A, '123', '100')
            send.assert_called_once_with(42, office.signal.SIGTERM)
            self.assertIn('still exiting', output.call_args.args[0])

    def test_changed_conversation_is_not_resumed(self):
        with patch.object(A, 'desk_for', return_value=(self.folder, self.rec)), \
             patch.object(A, 'protection_lines', return_value=([], [])), \
             patch.object(A, 'die', side_effect=ValueError), \
             patch.object(H, 'render', return_value='handoff'), \
             patch.object(H, 'resume_plan', return_value={'mode': 'resumed', 'session': {'id': 'changed'}}), \
             patch.object(A, 'open_at') as start:
            with self.assertRaises(ValueError):
                A.resume([self.folder, '--use', 'codex', '--expect-session', 'chosen'])
            start.assert_not_called()

    def test_resume_guard_and_path_with_spaces(self):
        with patch.object(A, 'desk_for', return_value=(self.folder, self.rec)) as resolve, \
             patch.object(A, 'protection_lines', return_value=([], [])), \
             patch.object(A, 'die', side_effect=ValueError), \
             patch.object(H, 'render', return_value='handoff'), \
             patch.object(H, 'resume_plan', return_value={'mode': 'fresh', 'why': 'gone'}), \
             patch.object(A, 'open_at') as start:
            with self.assertRaises(ValueError):
                A.resume([self.folder, '--use', 'codex', '--require-saved'])
            resolve.assert_called_once_with([self.folder])
            start.assert_not_called()
        with patch.object(A, 'desk_for', return_value=(self.folder, None)), \
             patch.object(A, 'protection_lines', return_value=([self.agent()], [])), \
             patch.object(A, 'die', side_effect=ValueError), patch.object(A, 'open_at') as start:
            with self.assertRaises(ValueError): A.resume([self.folder, '--fresh'])
            start.assert_not_called()


class ArchivePurge(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name) / 'removed desk'
        self.folder.mkdir()
        self.records_dir = Path(self.temp.name) / 'records'
        for name, value in {'DESKS': str(self.records_dir)}.items():
            p = patch.object(H, name, value)
            p.start(); self.addCleanup(p.stop)
        for name, value in {
            'handoff_module': lambda: H, 'desktop': lambda **kw: [],
            'elsewhere': lambda known, **kw: [], 'seated': lambda a: a,
            'waits': lambda a: {}, 'default_agent': lambda: 'codex',
            'projects': lambda: [], 'desks': lambda p: [], 'known_repos': lambda: {},
        }.items():
            p = patch.object(A, name, value)
            p.start(); self.addCleanup(p.stop)
        self.rec = H.update('', str(self.folder), lambda r: H.set_task(r, 'Old task', 'user'))
        self.path = Path(H.record_path(self.rec['desk']['id']))
        self.folder.rmdir()
        self.token = office.snapshot(A)['archive_token']

    def test_purge_only_archived_records(self):
        active = Path(self.temp.name) / 'active'
        active.mkdir()
        keep = H.update('', str(active), lambda r: H.set_task(r, 'Keep me', 'user'))
        office.main(A, ['--purge-archive', self.token])
        self.assertFalse(self.path.exists())
        self.assertTrue(Path(H.record_path(keep['desk']['id'])).exists())
        self.assertTrue(active.is_dir())
        self.assertEqual(office.snapshot(A)['archive'], [])

    def test_forget_one_record_by_id_only(self):
        with self.assertRaises(ValueError): office.main(A, ['--forget', '../etc/passwd'])
        with self.assertRaisesRegex(RuntimeError, 'No such record'): office.forget_record(A, '0123456789ab')
        keep = H.update('', str(Path(self.temp.name) / 'other gone'), lambda r: H.set_task(r, 'Keep me', 'user'))
        office.main(A, ['--forget', self.rec['desk']['id']])
        self.assertFalse(self.path.exists())
        self.assertTrue(Path(str(self.path) + '.lock').exists())
        self.assertTrue(Path(H.record_path(keep['desk']['id'])).exists())
        self.assertEqual(office.snapshot(A)['archive'][0]['desk']['id'], keep['desk']['id'])

    def test_forget_refuses_standing_desk_and_agent_in_it(self):
        did = self.rec['desk']['id']
        self.folder.mkdir()
        with self.assertRaisesRegex(RuntimeError, 'is there: a desk that stands is closed'):
            office.forget_record(A, did)
        self.folder.rmdir()
        gone = [{'agent': 'codex', 'pid': 7, 'folder': str(self.folder) + ' (deleted)'}]
        with patch.object(A, 'live_agents', return_value=gone):
            with self.assertRaisesRegex(RuntimeError, 'codex 7 still at work'):
                office.forget_record(A, did)
        self.assertTrue(self.path.exists())

    def test_changed_record_requires_new_confirmation(self):
        H.update('', str(self.folder), lambda r: H.set_task(r, 'Changed task', 'user'))
        with self.assertRaisesRegex(RuntimeError, 'Archive changed'):
            office.purge_archive(A, self.token)
        self.assertTrue(self.path.exists())

    def test_reopened_desk_and_unknown_discovery_are_not_purged(self):
        self.folder.mkdir()
        with self.assertRaises(RuntimeError): office.purge_archive(A, self.token)
        self.folder.rmdir()
        with patch.object(A, 'desktop', side_effect=RuntimeError('offline')):
            with self.assertRaises(RuntimeError): office.purge_archive(A, self.token)
        self.assertTrue(self.path.exists())

    def test_concurrent_update_and_recheck(self):
        import fcntl
        with open(str(self.path) + '.lock', 'w') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaisesRegex(RuntimeError, 'being updated'):
                office.purge_archive(A, self.token)
        before = office.snapshot(A)
        after = dict(before, archive_token='changed')
        with patch.object(office, 'snapshot', side_effect=[before, after]):
            with self.assertRaisesRegex(RuntimeError, 'changed'):
                office.purge_archive(A, self.token)
        self.assertTrue(self.path.exists())


class Launcher(unittest.TestCase):
    """No connection attempt reaches a real server or saved desktop."""
    def setUp(self):
        self.client = patch.object(office.shutil, 'which', return_value='/test/emacsclient')
        self.run = patch.object(office.subprocess, 'run')
        self.spawn = patch.object(office.subprocess, 'Popen')
        self.client.start()
        self.called = self.run.start()
        self.spawned = self.spawn.start()
        self.addCleanup(self.client.stop)
        self.addCleanup(self.run.stop)
        self.addCleanup(self.spawn.stop)

    def tearDown(self):
        self.spawned.assert_not_called()

    def test_uses_existing_server_even_with_alternate_editor_configured(self):
        self.called.return_value = subprocess.CompletedProcess([], 0, 'nil', '')
        with patch.dict(os.environ, {'ALTERNATE_EDITOR': 'emacs', 'DISPLAY': ':91'}), \
             patch.object(A, 'VIKIX_DIR', '/tmp/Office desk "quoted"'):
            office.launch(A)
        self.called.assert_called_once()
        args = self.called.call_args.args[0]
        self.assertEqual(args[:3], ['emacsclient', '--alternate-editor=false', '--eval'])
        quoted = json.dumps('/tmp/Office desk "quoted"/config/emacs/vikix-office.el')
        self.assertEqual(args[3], '(progn (load ' + quoted + ' nil t) (vikix-office-open \":91\"))')
        self.assertNotIn('-nw', args)
        self.assertNotIn('shell', self.called.call_args.kwargs)

    def test_open_already_asks_the_desktop_to_go_to_its_window(self):
        # vikix-office-open answers the existing frame's X window id: the
        # desktop is asked to show that window, by its number alone.
        self.called.return_value = subprocess.CompletedProcess([], 0, '"62914563"\n', '')
        with patch.dict(os.environ, {'DISPLAY': ':91'}):
            office.launch(A)
        self.assertEqual(self.called.call_count, 2)
        args = self.called.call_args.args[0]
        self.assertEqual(args, [A.EVAL, '(vikix-show-window-id 62914563)'])
        self.assertNotIn('shell', self.called.call_args.kwargs)

    def test_a_frame_made_now_asks_nothing_of_the_desktop(self):
        # nil: the frame is new and takes the focus as it opens.
        for answer in ('nil\n', '', '"7) (quit)"\n', '"-3"\n', '""\n'):
            self.called.reset_mock()
            self.called.return_value = subprocess.CompletedProcess([], 0, answer, '')
            with patch.dict(os.environ, {'DISPLAY': ':91'}):
                office.launch(A)
            self.assertEqual(self.called.call_count, 1, answer)

    def test_a_desktop_that_does_not_answer_costs_nothing(self):
        self.called.side_effect = [subprocess.CompletedProcess([], 0, '"62914563"\n', ''),
                                   subprocess.CompletedProcess([], 1, '', 'error: no window')]
        with patch.dict(os.environ, {'DISPLAY': ':91'}):
            office.launch(A)
        self.assertEqual(self.called.call_count, 2)

    def test_no_display_opens_in_this_terminal(self):
        # A headless server or SSH: -nw in the foreground, the Office in the
        # selected frame as the frame's own, no timeout on the session.
        self.called.return_value = subprocess.CompletedProcess([], 0, '', '')
        env = {k: v for k, v in os.environ.items() if k != 'DISPLAY'}
        with patch.dict(os.environ, env, clear=True), patch.object(A, 'VIKIX_DIR', '/tmp/Office desk "quoted"'):
            office.launch(A)
        self.called.assert_called_once()
        args = self.called.call_args.args[0]
        self.assertEqual(args[:4], ['emacsclient', '--alternate-editor=false', '-nw', '--eval'])
        quoted = json.dumps('/tmp/Office desk "quoted"/config/emacs/vikix-office.el')
        self.assertEqual(args[4], '(progn (load ' + quoted + ' nil t) (vikix-office-open-here t))')
        kwargs = self.called.call_args.kwargs
        self.assertNotIn('timeout', kwargs)
        self.assertNotIn('capture_output', kwargs)   # the terminal is the Office's
        self.assertNotIn('stdout', kwargs)
        self.assertNotIn('stdin', kwargs)

    def test_tty_forces_the_terminal_with_a_display(self):
        self.called.return_value = subprocess.CompletedProcess([], 0, '', '')
        with patch.dict(os.environ, {'DISPLAY': ':91'}):
            office.main(A, ['--tty'])
        args = self.called.call_args.args[0]
        self.assertIn('-nw', args)
        self.assertIn('(vikix-office-open-here t)', args[-1])
        with self.assertRaises(ValueError):
            office.main(A, ['--tty', 'more'])

    def test_terminal_without_a_server_is_the_same_honest_message(self):
        self.called.return_value = subprocess.CompletedProcess([], 1, '', 'emacsclient: no socket')
        env = {k: v for k, v in os.environ.items() if k != 'DISPLAY'}
        with patch.dict(os.environ, env, clear=True):
            with self.assertRaisesRegex(RuntimeError, 'could not open in the existing Emacs.*no socket'):
                office.launch(A)
        self.called.assert_called_once()
        self.assertEqual(self.called.call_args.args[0][1], '--alternate-editor=false')

    def test_failed_connection_or_lisp_error_is_reported(self):
        for code, stdout, stderr, expected in ((1, '', 'no server', 'no server'),
                                              (1, 'Lisp error', '', 'Lisp error'),
                                              (1, '', '', 'emacsclient failed')):
            with self.subTest(expected=expected), patch.dict(os.environ, {'DISPLAY': ':91'}):
                self.called.reset_mock()
                self.called.return_value = subprocess.CompletedProcess([], code, stdout, stderr)
                with self.assertRaisesRegex(RuntimeError, expected):
                    office.launch(A)
                self.called.assert_called_once()

    def test_timeout_does_not_start_another_emacs(self):
        self.called.side_effect = subprocess.TimeoutExpired('emacsclient', 8)
        with patch.dict(os.environ, {'DISPLAY': ':91'}), \
             self.assertRaisesRegex(RuntimeError, 'did not answer within 8 seconds'):
            office.launch(A)
        self.called.assert_called_once()

    def test_client_execution_error_does_not_start_another_emacs(self):
        self.called.side_effect = OSError('cannot execute client')
        with self.assertRaisesRegex(RuntimeError, 'cannot execute client'):
            office.launch(A)
        self.called.assert_called_once()

    def test_missing_client_is_reported_when_emacs_is_installed(self):
        with patch.object(office.shutil, 'which', side_effect=lambda name: '/test/emacs' if name == 'emacs' else None):
            with self.assertRaisesRegex(RuntimeError, 'emacsclient is not available'):
                office.launch(A)
        self.called.assert_not_called()

    def test_without_emacs_the_existing_agent_menu_remains(self):
        with patch.object(office.shutil, 'which', return_value=None):
            office.launch(A)
        self.called.assert_called_once()
        args = self.called.call_args.args[0]
        self.assertEqual(args[0], A.EVAL)
        self.assertIn('(run-with-timer 0 nil', args[1])
        self.assertIn('(run-commands "vikix-agents-pick")', args[1])


if __name__ == '__main__':
    unittest.main()
