"""Decisions and attention, in a temporary office; invoked by tasks.sh."""
import concurrent.futures
import importlib.util
from importlib.machinery import SourceFileLoader
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests/lib'))
import own_home
own_home.claim()   # never the real office: run by hand, these once wrote fixture tasks into it
sys.path.insert(0, str(ROOT / 'lib'))
import tasks as T
import office
import handoff as H


class Decisions(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        for mod, key, value in ((T, 'OFFICE', self.temp.name), (T, 'TASKS', self.temp.name + '/tasks'),
                                (H, 'EVENTS_DIR', self.temp.name)):
            p = patch.object(mod, key, value); p.start(); self.addCleanup(p.stop)
        self.task = T.new('Test the picker', 'book', 'user', desk={'id': 'abc', 'worktree': '/test/desk', 'branch': 'test'})
        self.tid = self.task['id']
        T.move(self.tid, 'running', 'user')

    def ask(self, **kw):
        return T.ask(self.tid, 'Keep it?', 'codex 42', **kw)

    def test_blocking_answers_and_inbox_once(self):
        a = self.ask(blocks=True, choices=[{'label': 'keep', 'consequence': 'one more test'}], recommended='keep')
        b = self.ask(blocks=True)
        self.assertEqual(T.load(self.tid)['status']['value'], 'needs decision')
        T.handoff_move(self.tid, 'working', 'codex 42')
        self.assertEqual(T.load(self.tid)['status']['value'], 'needs decision')
        T.answer(a['id'], 'keep')
        self.assertEqual(T.load(self.tid)['status']['value'], 'needs decision')
        T.answer(b['id'], 'Other words')
        self.assertEqual(T.load(self.tid)['status']['value'], 'running')
        self.assertEqual(len(T.decision_notes('abc')), 2)
        self.assertEqual(T.decision_notes('other', take=True), [])
        self.assertEqual(len(T.decision_notes('abc', take=True)), 2)
        self.assertEqual(T.decision_notes('abc', take=True), [])
        self.assertEqual(T.answer(a['id'], 'keep')['answer']['text'], 'keep')
        self.assertEqual(T.decision_notes('abc'), [])
        with self.assertRaises(T.TaskError): T.answer(a['id'], 'drop')
        self.assertTrue(T.decision(a['id'])['answer']['delivered'])

    def test_nonblocking_and_worker_exit(self):
        a = self.ask()
        self.assertEqual(T.load(self.tid)['status']['value'], 'running')
        T.move(self.tid, 'blocked', 'vikix', blocked_on='worker')
        T.answer(a['id'], 'yes')
        self.assertEqual(T.load(self.tid)['status']['value'], 'blocked')

    def test_question_after_worker_exit_does_not_restart_it(self):
        T.move(self.tid, 'blocked', 'vikix', blocked_on='worker')
        d = self.ask(blocks=True)
        self.assertEqual(T.load(self.tid)['status']['value'], 'blocked')
        T.answer(d['id'], 'yes')
        self.assertEqual(T.load(self.tid)['status']['value'], 'blocked')

    def test_review_answers_and_stale_reviews(self):
        from types import SimpleNamespace
        T.move(self.tid, 'needs review', 'codex 42')
        rec = {'task': {'id': self.tid}, 'desk': {}, 'checks': [{'ok': True}]}
        api = SimpleNamespace(by_me=lambda: ('user', None), desk_for=lambda _: ('/test/desk', rec),
                              tasks_module=lambda: T, handoff_module=lambda: SimpleNamespace(
                                  observe=lambda _: {}, freshness=lambda *_: 'stale: changed'))
        with self.assertRaisesRegex(ValueError, 'current code'):
            office.review_action(api, '/test/desk', True)
        self.assertEqual(T.load(self.tid)['status']['value'], 'needs review')
        d = self.ask(blocks=True)
        self.assertEqual(T.load(self.tid)['status']['value'], 'needs decision')
        T.answer(d['id'], 'yes')
        self.assertEqual(T.load(self.tid)['status']['value'], 'running')

    def test_release_passes_words_as_arguments(self):
        from types import SimpleNamespace
        from unittest.mock import Mock
        folder = Path(self.temp.name, 'desk with spaces'); (folder / '.claude').mkdir(parents=True)
        (folder / '.claude' / 'release').write_text('# stand-in')
        api = SimpleNamespace(by_me=lambda: ('user', None), common_of=lambda _: '/repo/.git',
                              desk_for=lambda _: (str(folder), {'desk': {'branch': 'topic'}}),
                              tasks_module=lambda: T, open_terminal=Mock(), release_conflicts=lambda _: ('main', []))
        office.release_action(api, str(folder), 'literal $(touch bad); words')
        where, argv = api.open_terminal.call_args.args
        self.assertEqual(where, str(folder))
        self.assertEqual(argv[-2:], ['topic', 'literal $(touch bad); words'])
        self.assertFalse(Path(self.temp.name, 'bad').exists())
        api.by_me = lambda: ('codex 42', {'pid': 42})
        with self.assertRaises(ValueError): office.release_action(api, str(folder), 'summary')
        self.assertEqual(api.open_terminal.call_count, 1)
        # A branch that changed the same lines as main is refused before any
        # terminal opens, with the script's own words; git unable to say is no refusal.
        api.by_me = lambda: ('user', None)
        api.release_conflicts = lambda _: ('main', ['lib/man.py'])
        with self.assertRaisesRegex(ValueError, r'topic and main changed the same lines \(lib/man.py\): in .* run git rebase main'):
            office.release_action(api, str(folder), 'summary')
        self.assertEqual(api.open_terminal.call_count, 1)
        api.release_conflicts = lambda _: None
        office.release_action(api, str(folder), 'summary')
        self.assertEqual(api.open_terminal.call_count, 2)
        # A desk with no road to a release is refused with the road and what
        # to do instead, before a terminal opens: no repository (a folder of
        # notes), no script, no branch.
        api.common_of = lambda _: ''
        with self.assertRaisesRegex(ValueError, 'no git repository at this desk: nothing to release, mark it done'):
            office.release_action(api, str(folder), 'summary')
        api.common_of = lambda _: '/repo/.git'
        (folder / '.claude' / 'release').unlink()
        with self.assertRaisesRegex(ValueError, r'no release script in the project \(.claude/release\): merge its branch by hand'):
            office.release_action(api, str(folder), 'summary')
        (folder / '.claude' / 'release').write_text('# stand-in')
        api.desk_for = lambda _: (str(folder), {'desk': {'branch': ''}})
        with self.assertRaisesRegex(ValueError, 'the desk is on no branch'):
            office.release_action(api, str(folder), 'summary')
        self.assertEqual(api.open_terminal.call_count, 2)

    def test_done_without_a_release(self):
        """A desk with nothing to release: the item offers Done (and the row
        says so); done_action and task done complete the accepted task on the
        user's word, refusing a task not accepted yet and an agent's word;
        accepting the review at a desk that is no repository completes it at once."""
        from types import SimpleNamespace
        t = T.load(self.tid)
        t['status'] = {'value': 'ready for release', 'by': 'user', 'at': 10}
        row = {'id': '/test/desk', 'task_record': t, 'agents': [], 'release': '', 'no_release': 'no git repository at this desk'}
        snap = {'tasks': [t], 'desks': [row], 'live_known': True}
        self.assertEqual([(i['kind'], i['why'], i['actions']) for i in office.attention(snap, now=5000)],
                         [('release', 'no git repository at this desk: nothing to release, mark it done', ['done', 'go'])])
        self.assertEqual(office.board_row(t, row, 5000, {})['state'],
                         'accepted, no git repository at this desk: nothing to release, mark it done')
        row['no_release'] = 'no release script in the project (.claude/release)'
        self.assertEqual([i['why'] for i in office.attention(snap, now=5000)],
                         ['no release script in the project (.claude/release): merge its branch by hand, then mark it done or close the desk'])
        # The road comes before conflicts: nothing to rebase for.
        row['conflicts'] = 'conflicts with main in lib/man.py'
        self.assertEqual([i['actions'] for i in office.attention(snap, now=5000)], [['done', 'go']])
        # done_action: the user's word, for an accepted task only.
        rec = {'task': {'id': self.tid}, 'desk': {'branch': ''}}
        api = SimpleNamespace(by_me=lambda: ('codex 42', {'pid': 42}), common_of=lambda _: '',
                              desk_for=lambda _: ('/test/desk', rec), tasks_module=lambda: T)
        with self.assertRaisesRegex(ValueError, 'only the user'):
            office.done_action(api, '/test/desk')
        api.by_me = lambda: ('user', None)
        with self.assertRaisesRegex(ValueError, 'not accepted yet'):
            office.done_action(api, '/test/desk')
        self.assertEqual(T.load(self.tid)['status']['value'], 'running')
        T.move(self.tid, 'ready for release', 'user')
        office.done_action(api, '/test/desk')
        done = T.load(self.tid)
        self.assertEqual((done['status']['value'], done['status']['reason']),
                         ('completed', 'done without a release: no git repository at this desk'))
        self.assertTrue(done.get('done'))
        self.assertEqual([e['kind'] for e in T.events_read(task=self.tid, limit=1)], ['completed'])
        # Accepting the review at a desk that is no repository completes the task at once.
        other = T.new('Write the review', 'notes', 'user', desk={'id': 'def', 'worktree': '/test/notes', 'branch': ''})
        T.move(other['id'], 'running', 'user'); T.move(other['id'], 'needs review', 'codex 42')
        rec = {'task': {'id': other['id']}, 'desk': {'branch': '', 'tests': 'off'}, 'checks': []}
        applied = []
        api = SimpleNamespace(by_me=lambda: ('user', None), common_of=lambda _: '',
                              desk_for=lambda _: ('/test/notes', rec), tasks_module=lambda: T,
                              handoff_module=lambda: SimpleNamespace(observe=lambda _: {}, freshness=lambda *_: 'fresh'),
                              handoff_apply=lambda folder, data, by: (applied.append(data), T.handoff_move(other['id'], data['status'], by)))
        office.review_action(api, '/test/notes', True)
        self.assertEqual(applied[0]['status'], 'finished')
        self.assertEqual(T.load(other['id'])['status']['value'], 'completed')
        self.assertEqual([e['kind'] for e in T.events_read(task=other['id'], limit=2)], ['completed', 'accepted'])
        # At a repository the accepted task waits for its release, as before.
        third = T.new('Fix the picker', 'book', 'user', desk={'id': 'ghi', 'worktree': '/test/repo', 'branch': 'fix'})
        T.move(third['id'], 'running', 'user'); T.move(third['id'], 'needs review', 'codex 42')
        rec = {'task': {'id': third['id']}, 'desk': {'branch': 'fix', 'tests': 'off'}, 'checks': []}
        api.common_of = lambda _: '/repo/.git'
        api.handoff_apply = lambda folder, data, by: T.handoff_move(third['id'], data['status'], by)
        office.review_action(api, '/test/repo', True)
        self.assertEqual(T.load(third['id'])['status']['value'], 'ready for release')

    def test_an_acceptance_belongs_to_one_commit(self):
        """What the user accepts is the desk's commit: kept with the status,
        it holds while the desk stands there, and a commit or an edit after
        it asks again: the item is the review again with no Release, Release
        refuses, the worker's finished asks for the review, and accepting
        again binds the commit there now. Files uncommitted are refused: a
        commit is accepted. The worker's own finished is nobody's acceptance."""
        from types import SimpleNamespace
        one = {'commit': 'a' * 40, 'fingerprint': 'f0', 'dirty': 0, 'branch': 'test'}
        two = dict(one, commit='b' * 40)
        seen = {'now': one}
        T.move(self.tid, 'needs review', 'codex 42')
        rec = {'task': {'id': self.tid}, 'desk': {'branch': 'test', 'tests': 'off'}, 'checks': []}
        folder = Path(self.temp.name, 'desk'); (folder / '.claude').mkdir(parents=True)
        (folder / '.claude' / 'release').write_text('# stand-in')
        opened = []
        api = SimpleNamespace(by_me=lambda: ('user', None), common_of=lambda _: '/repo/.git',
                              desk_for=lambda _: (str(folder), rec), tasks_module=lambda: T,
                              handoff_module=lambda: SimpleNamespace(observe=lambda _: seen['now'], freshness=lambda *_: 'fresh'),
                              handoff_apply=lambda f, data, by: T.handoff_move(self.tid, data['status'], by, None, seen['now']),
                              release_conflicts=lambda _: None, open_terminal=lambda *a: opened.append(a))
        # Uncommitted files: nothing is accepted.
        seen['now'] = dict(one, dirty=2, fingerprint='f2')
        with self.assertRaisesRegex(ValueError, '2 files at the desk are not committed: what you accept is a commit'):
            office.review_action(api, str(folder), True)
        self.assertEqual(T.load(self.tid)['status']['value'], 'needs review')
        seen['now'] = one
        office.review_action(api, str(folder), True)
        t = T.load(self.tid)
        self.assertEqual((t['status']['value'], t['status']['accepted']['commit'], t['status']['accepted']['by']),
                         ('ready for release', 'a' * 40, 'user'))
        self.assertEqual([(e['kind'], e['data'].get('commit')) for e in T.events_read(task=self.tid, limit=1)], [('accepted', 'a' * 12)])
        self.assertEqual(T.accepted_state(t, one), ('holds', 'accepted at aaaaaaa'))
        self.assertIn('Accepted: at aaaaaaa (user, ', T.render(t))
        # It holds: the row says the commit, Release is offered and opens.
        row = {'id': str(folder), 'task_record': t, 'agents': [], 'release': '', 'accepted': {'state': 'holds', 'words': 'accepted at aaaaaaa'}}
        snap = {'tasks': [t], 'desks': [row], 'live_known': True}
        self.assertEqual(office.board_row(t, row, 5000, {})['state'], 'accepted at aaaaaaa, not yet released')
        self.assertEqual([(i['kind'], i['actions']) for i in office.attention(snap, now=5000)], [('release', ['release', 'go'])])
        with self.assertRaisesRegex(ValueError, 'no longer waiting for review'):
            office.review_action(api, str(folder), True)
        office.release_action(api, str(folder), 'summary')
        self.assertEqual(len(opened), 1)
        # A commit after it: changed, in words; the item is the review again, Release refuses.
        seen['now'] = two
        state, words = T.accepted_state(t, two)
        self.assertEqual((state, words), ('changed', 'accepted at aaaaaaa, the desk is at bbbbbbb now'))
        self.assertEqual(T.accepted_state(t, dict(one, fingerprint='f9', dirty=1)),
                         ('changed', 'accepted at aaaaaaa, with uncommitted changes since'))
        self.assertEqual(T.accepted_state(t, {})[0], 'unknown')
        row['accepted'] = {'state': state, 'words': words}
        self.assertEqual([(i['kind'], i['why'], i['actions']) for i in office.attention(snap, now=5000)],
                         [('review', 'accepted at aaaaaaa, the desk is at bbbbbbb now: accept it again, or send it back', ['accept', 'back', 'go', 'tell'])])
        self.assertEqual(office.board_row(t, row, 5000, {})['state'],
                         'accepted at aaaaaaa, the desk is at bbbbbbb now: accept it again, or send it back')
        with self.assertRaisesRegex(ValueError, 'accepted at aaaaaaa, the desk is at bbbbbbb now: accept it again first'):
            office.release_action(api, str(folder), 'summary')
        self.assertEqual(len(opened), 1)
        # Accepted again, from ready for release: the commit there now, nothing moved.
        office.review_action(api, str(folder), True)
        t = T.load(self.tid)
        self.assertEqual((t['status']['value'], t['status']['accepted']['commit']), ('ready for release', 'b' * 40))
        self.assertEqual(T.accepted_state(t, two)[0], 'holds')
        # The worker's finished after another commit: the review is asked again, and the acceptance is gone with the status.
        T.handoff_move(self.tid, 'finished', 'codex 42', None, two)
        self.assertEqual(T.load(self.tid)['status']['value'], 'ready for release')
        T.handoff_move(self.tid, 'finished', 'codex 42', None, one)
        t = T.load(self.tid)
        self.assertEqual((t['status']['value'], t['status']['reason']),
                         ('needs review', 'accepted at bbbbbbb, the desk is at aaaaaaa now: your acceptance was for that commit'))
        self.assertIsNone(T.accepted(t))
        self.assertEqual(T.events_read(task=self.tid, limit=1)[0]['kind'], 'review asked')
        # The worker's own finished makes it ready, accepted by nobody: said so, and yours to accept.
        T.move(self.tid, 'running', 'codex 42'); T.handoff_move(self.tid, 'finished', 'codex 42', None, one)
        t = T.load(self.tid)
        self.assertEqual((t['status']['value'], T.accepted(t), T.accepted_state(t, one)), ('ready for release', None, ('none', '')))
        row = {'id': str(folder), 'task_record': t, 'agents': [], 'release': '', 'accepted': {'state': 'none', 'words': ''}}
        self.assertEqual(office.board_row(t, row, 5000, {})['state'], "finished on the worker's word, not yet released")
        seen['now'] = one
        office.review_action(api, str(folder), True)
        self.assertEqual(T.accepted(T.load(self.tid))['commit'], 'a' * 40)
        # Only the release's own rebase carries it, and only from the commit accepted.
        self.assertFalse(T.accepted_carry(self.tid, 'c' * 40, 'd' * 40))
        self.assertTrue(T.accepted_carry(self.tid, 'a' * 40, 'd' * 40))
        bound = T.accepted(T.load(self.tid))
        self.assertEqual((bound['commit'], bound['carried']['from'], bound['by']), ('d' * 40, 'a' * 40, 'user'))
        self.assertEqual(T.events_read(task=self.tid, limit=1)[0]['kind'], 'carried')
        # An agent accepts nothing.
        api.by_me = lambda: ('codex 42', {'pid': 42})
        with self.assertRaisesRegex(ValueError, 'only the user'):
            office.review_action(api, str(folder), True)

    def test_validation_and_user_only(self):
        for kw in ({'recommended': 'missing'}, {'choices': [{'label': 'a'}, {'label': 'a'}]},
                   {'choices': [{'label': 'x', 'surprise': True}]}, {'blocks': 'false'},
                   {'context': 'sk-ant-api03-' + 'X' * 90}):
            with self.assertRaises(T.TaskError): self.ask(**kw)
        a = self.ask()
        with self.assertRaises(T.TaskError): T.answer(a['id'], 'yes', 'codex 42')
        with self.assertRaises(T.TaskError): T.decision('../bad')
        self.assertEqual(len(T.decisions(self.tid)), 1)

    def test_concurrent_limit_and_answers(self):
        def ask(_):
            try: return self.ask()
            except T.TaskError: return None
        with concurrent.futures.ThreadPoolExecutor(max_workers=15) as pool:
            rows = list(pool.map(ask, range(20)))
        self.assertEqual(len([d for d in rows if d]), 10)
        did = next(d for d in rows if d)['id']
        with concurrent.futures.ThreadPoolExecutor(max_workers=10) as pool:
            list(pool.map(lambda _: T.answer(did, 'yes'), range(10)))
        with concurrent.futures.ThreadPoolExecutor(max_workers=10) as pool:
            deliveries = list(pool.map(lambda _: T.decision_notes('abc', take=True), range(10)))
        self.assertEqual(sum(len(notes) for notes in deliveries), 1)
        self.assertEqual(T.decision_notes('abc', take=True), [])

    def test_attention_order_freshness_and_uncertainty(self):
        d = self.ask()
        t = T.load(self.tid)
        t['questions'] = [d]
        t['activity'] = 1
        row = {'id': '/test/desk', 'task_record': t, 'worker_state': {'sure': 'unknown'}, 'agents': [],
               'checks': [{'name': 'tests/run.sh keys', 'ok': False, 'freshness': 'fresh', 'at': 20}]}
        snap = {'tasks': [t], 'desks': [row], 'live_known': True}
        kinds = [i['kind'] for i in office.attention(snap, now=5000)]
        self.assertEqual(kinds, ['decision', 'tests failed', 'uncertain'])
        row['checks'][0]['freshness'] = 'stale: code moved'
        self.assertNotIn('tests failed', [i['kind'] for i in office.attention(snap, now=5000)])
        row['worker_state']['sure'] = 'reliable'
        self.assertNotIn('uncertain', [i['kind'] for i in office.attention(snap, now=5000)])
        snap['live_known'] = False
        self.assertIn('discovery unavailable', [i['kind'] for i in office.attention(snap)])

    def test_a_worker_gone_with_no_exit_noted(self):
        """A crash, a closed terminal or a restart of the machine leaves no
        exit line: the running task is blocked on its worker, saying so,
        from what is observed (settle_lost), and taken up again with a
        launch of its own number, never put back to be started by itself."""
        p = patch.object(T, 'LAUNCHING', self.temp.name + '/launching'); p.start(); self.addCleanup(p.stop)
        there, gone, stands = (lambda wt: True), (lambda wt: False), (lambda wt: True)
        state = lambda tid=None: T.load(tid or self.tid)['status']['value']
        # No launch on record (an older task adopted): nothing says a worker was started.
        self.assertEqual((T.settle_lost(gone, exists=stands, booted=0), state()), ([], 'running'))
        T.launch(self.tid, 'claude', 'user', 'worker')
        at = T.load(self.tid)['launch']['at']
        seq = T.load(self.tid)['launch']['seq']
        # A worker at the desk; one just started; a desk gone (settle_gone's); a launch of the scheduler's pending.
        self.assertEqual(T.settle_lost(there, exists=stands, now=at + 500, booted=0), [])
        self.assertEqual(T.settle_lost(gone, exists=stands, now=at + T.LOST_AFTER - 1, booted=0), [])
        self.assertEqual(T.settle_lost(gone, exists=lambda wt: False, now=at + 500, booted=0), [])
        os.makedirs(T.LAUNCHING); Path(T.LAUNCHING, self.tid).write_text('{}')
        self.assertEqual(T.settle_lost(gone, exists=stands, now=at + 500, booted=0), [])
        Path(T.LAUNCHING, self.tid).unlink()
        self.assertEqual(state(), 'running')
        # Gone, with nothing noted: blocked on its worker, the launch ended, the events written, once.
        self.assertEqual(T.settle_lost(gone, exists=stands, now=at + 500, booted=at - 9), [self.tid])
        rec = T.load(self.tid)
        self.assertEqual((state(), rec['blocked']), ('blocked', {'on': 'worker', 'why': 'the worker left: its process is gone, no exit noted'}))
        self.assertTrue(rec['launches'][-1]['ended'] and rec['launch']['ended'])
        self.assertEqual(rec['launches'][-1]['left'], 'its process is gone, no exit noted')
        kinds = [e['kind'] for e in T.events_read(task=self.tid)]
        self.assertEqual((kinds.count('exited'), kinds.count('blocked')), (1, 1))
        self.assertEqual(T.settle_lost(gone, exists=stands, now=at + 900, booted=0), [])
        self.assertEqual([e['kind'] for e in T.events_read(task=self.tid)].count('exited'), 1)
        # The Office says it, as a worker stopped.
        row = {'id': '/test/desk', 'task_record': rec, 'agents': []}
        items = office.attention({'tasks': [rec], 'desks': [row]})
        self.assertEqual([(i['kind'], i['why']) for i in items], [('worker stopped', 'the worker left: its process is gone, no exit noted')])
        self.assertEqual(T.worker_state(None, rec)['state'], 'exited')
        # Taken up again (vikix agents resume): running, a launch more, its own number; the first one's end kept.
        T.launch(self.tid, 'claude', 'user', 'resume')
        rec = T.load(self.tid)
        self.assertEqual((state(), len(rec['launches']), rec['launch']['seq'] > seq, bool(rec['launches'][0]['ended'])), ('running', 2, True, True))
        # The machine restarted since the launch: said as that.
        at = rec['launch']['at']
        self.assertEqual(T.settle_lost(gone, exists=stands, now=at + 500, booted=at + 60), [self.tid])
        self.assertEqual(T.load(self.tid)['blocked']['why'], 'the worker left: the machine restarted since its launch')
        # A task in review needs no worker: left as it is.
        other = T.new('Another', 'book', 'user', desk={'id': 'abd', 'worktree': '/test/other', 'branch': 'other'})
        T.move(other['id'], 'running', 'user'); T.launch(other['id'], 'codex', 'user', 'worker')
        T.move(other['id'], 'needs review', 'codex 7')
        self.assertEqual((T.settle_lost(gone, exists=stands, now=at + 9000, booted=0), state(other['id'])), ([], 'needs review'))

    def test_a_turn_an_api_error_ended_is_said(self):
        """A usage limit or a login run out ends the turn and leaves the
        worker at its prompt: its state is stopped, with the error's own
        words, and the Office asks for you."""
        T.launch(self.tid, 'claude', 'user', 'worker')
        rec = T.load(self.tid)
        agent = {'agent': 'claude', 'pid': 42, 'state': 'idle',
                 'stopped': {'why': 'rate_limit', 'words': "You've hit your limit · resets 3pm", 'at': 1791300000}}
        w = T.worker_state(agent, rec)
        self.assertEqual((w['state'], w['sure'], w['why'], w['kind']), ('stopped', 'reliable', "You've hit your limit · resets 3pm", 'rate_limit'))
        row = {'id': '/test/desk', 'task_record': rec, 'agents': [agent], 'worker_state': w}
        items = [i for i in office.attention({'tasks': [rec], 'desks': [row]}) if i['kind'] == 'worker stopped']
        self.assertEqual(len(items), 1)
        self.assertEqual((items[0]['since'], items[0]['pid']), (1791300000, 42))
        self.assertTrue(items[0]['why'].startswith("its turn ended on an API error (rate_limit): You've hit your limit · resets 3pm; speak to it"), items[0]['why'])
        self.assertEqual(office.board_row(dict(rec, worker_state=w), row, 1791300100, {})['state'], "stopped by an API error: You've hit your limit · resets 3pm")
        # The network's is taken up by itself, and says so.
        agent['stopped'] = {'why': 'network', 'words': 'Connection error', 'at': 1791300000}
        w = T.worker_state(agent, rec)
        items = [i for i in office.attention({'tasks': [rec], 'desks': [dict(row, worker_state=w)]}) if i['kind'] == 'worker stopped']
        self.assertTrue(items[0]['why'].endswith('taken up again by itself when the network is back'), items[0]['why'])
        # Paused or held comes first; an agent with no such note is as before.
        self.assertEqual(T.worker_state({'agent': 'claude', 'state': 'idle'}, rec)['state'], 'idle')

    def test_release_under_way_asks_nothing(self):
        """A task ready for release has a Release item until the release is
        started, in the Office or by the agent: under way, the item goes and
        the board's row says the step; released and not pushed, gup is yours."""
        t = T.load(self.tid)
        t['status'] = {'value': 'ready for release', 'by': 'user', 'at': 10}
        row = {'id': '/test/desk', 'task_record': t, 'agents': [], 'release': ''}
        snap = {'tasks': [t], 'desks': [row], 'live_known': True}
        self.assertEqual([(i['kind'], i['actions']) for i in office.attention(snap, now=5000)], [('release', ['release', 'go'])])
        self.assertEqual(office.board_row(t, row, 5000, {})['state'], 'accepted, not yet released')
        row['release'] = 'step 4 of 7: testing (changed) · since 07:07'
        self.assertEqual([i['kind'] for i in office.attention(snap, now=5000)], [])
        self.assertEqual(office.board_row(t, row, 5000, {})['state'], 'under release: step 4 of 7: testing (changed) · since 07:07')
        row['attention'] = 'gup'
        self.assertEqual([(i['kind'], i['why'], i['actions']) for i in office.attention(snap, now=5000)],
                         [('release', 'run gup to push and update', ['go'])])
        # A branch main would conflict with (the row's conflicts, from merge-tree)
        # has no Release button: the item and the row say to rebase at the desk first.
        row['attention'], row['release'] = '', ''
        row['conflicts'] = 'conflicts with main in lib/man.py'
        self.assertEqual([(i['kind'], i['why'], i['actions']) for i in office.attention(snap, now=5000)],
                         [('release', 'conflicts with main in lib/man.py: rebase at the desk first (git rebase there), then release', ['go'])])
        self.assertEqual(office.board_row(t, row, 5000, {})['state'], 'accepted, conflicts with main in lib/man.py: rebase at the desk first')
        row['attention'] = 'gup'
        self.assertEqual([i['why'] for i in office.attention(snap, now=5000)], ['run gup to push and update'])

    def test_mcp_register_read_and_no_answer_tool(self):
        from types import SimpleNamespace
        spec = importlib.util.spec_from_loader('decision_mcp', SourceFileLoader('decision_mcp', str(ROOT / 'bin/vikix-mcp')))
        m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
        api = SimpleNamespace(tasks_module=lambda: T, desk_for=lambda _: ('/test/desk', {'task': {'id': self.tid}}),
                              by_me=lambda: ('codex 42', {'folder': '/test/desk'}), attention_notify_decision=lambda _: None)
        with patch.object(m, 'office', return_value=api):
            d = json.loads(m.t_decide({'question': 'Keep it?', 'blocks': True}))
            self.assertEqual(json.loads(m.t_decision({'id': d['id']}))['question'], 'Keep it?')
            T.answer(d['id'], 'yes')
            self.assertEqual(json.loads(m.t_decision({'id': d['id']}))['answer']['text'], 'yes')
            with self.assertRaises(m.ToolError): m.t_decision({'id': '../bad'})
        names = [tool[0] for tool in m.TOOLS]
        self.assertIn('decide', names)
        self.assertIn('decision', names)
        self.assertNotIn('answer', names)
        self.assertFalse(next(t for t in m.TOOLS if t[0] == 'decide')[4]['readOnlyHint'])
        self.assertTrue(next(t for t in m.TOOLS if t[0] == 'decision')[4]['readOnlyHint'])

    def test_answer_retries_after_task_write_failed(self):
        d = self.ask(blocks=True)
        with patch.object(T, 'update', side_effect=OSError('disk temporarily unavailable')):
            with self.assertRaises(OSError): T.answer(d['id'], 'yes')
        self.assertEqual(T.decision(d['id'])['answer']['text'], 'yes')
        T.answer(d['id'], 'yes')
        self.assertEqual(T.load(self.tid)['status']['value'], 'running')
        self.assertEqual(len(T.decision_notes('abc', take=True)), 1)

    def test_answered_provider_question_stays_resolved_until_new_note(self):
        d = self.ask()
        T.answer(d['id'], 'yes')
        d = T.decision(d['id'])
        task = T.load(self.tid); task['questions'] = [d]
        a = {'pid': 42, 'agent': 'claude', 'state': 'done', 'note_kind': 'reply',
             'said': 'Keep it?', 'attention_since': d['at']}
        snap = {'live_known': True, 'tasks': [task], 'desks': [{'id': '/desk', 'task_record': task, 'agents': [a]}]}
        self.assertNotIn('question', [i['kind'] for i in office.attention(snap)])
        a['attention_since'] = d['answer']['at'] + 1
        self.assertIn('question', [i['kind'] for i in office.attention(snap)])

    def test_sessions_without_tasks_still_show_permissions(self):
        snap = {'live_known': True, 'tasks': [], 'desks': [
            {'id': '/home/test', 'title': 'Session', 'agents': [{'pid': 42, 'agent': 'codex', 'state': 'asks'}]}]}
        rows = office.attention(snap)
        self.assertEqual(rows[0]['kind'], 'permission')
        self.assertIsNone(rows[0]['task'])
        self.assertIsNone(rows[0]['since'])
        self.assertEqual(rows[0]['worker'], 'codex 42')

    def test_titles_count_changes_not_first_sightings(self):
        a = {'pid': 42, 'process_start': '100', 'title': 'Working on chapter one'}
        data = {'at': 100, 'live_known': True, 'desks': [{'agents': [a]}]}
        self.assertEqual(office.title_activity(a, {}, 100), 0)
        office.remember_titles(data, self.temp.name)
        first = office.title_observations(self.temp.name)
        self.assertEqual(office.title_activity(a, first, 200), 0)
        a['title'] = 'Working on chapter two'
        self.assertEqual(office.title_activity(a, first, 200), 200)
        data['at'] = 200
        office.remember_titles(data, self.temp.name)
        self.assertEqual(office.title_activity(a, office.title_observations(self.temp.name), 300), 200)
        self.assertNotIn('chapter', Path(self.temp.name, 'attention-titles.json').read_text())

    def test_notifications_once(self):
        rows = [{'id': 'one', 'kind': 'decision', 'why': 'Keep it?'}]
        with patch.dict(os.environ, DISPLAY=':test'), patch.object(office.shutil, 'which', return_value='/stub'), \
             patch.object(office.subprocess, 'run') as run:
            run.return_value.returncode = 0
            office.notify_attention(rows, self.temp.name)
            office.notify_attention(rows, self.temp.name)
            self.assertEqual(run.call_count, 1)


if __name__ == '__main__':
    unittest.main()
