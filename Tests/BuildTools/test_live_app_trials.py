import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import live_app_trials as trials
from app_backups import write


def fixture(name, status='accepted'):
    return dict(status=status, pair={'signed': name})


class LiveTrialsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        tmpdir = patch.object(trials, 'TMP', self.root)
        tmpdir.start()
        self.addCleanup(tmpdir.stop)
        self.target = self.root / 'active.app'
        self.runner = trials.Trials(self.root, self.target)

    def test_current_and_two_distinct_predecessors(self):
        rows = [fixture(n) for n in ('a', 'b', 'c', 'd', 'c', 'd')]
        self.assertEqual([role for _, role in trials.plan(rows)],
                         ['current', 'rollback', 'duplicate', 'duplicate', 'rollback', 'old'])

    def test_pinned_and_unfinished_outside_rollbacks(self):
        rows = [fixture(n) for n in ('a', 'b', 'c')]
        rows.extend(fixture('d', flag) for flag in ('pinned', 'pending', 'armed', 'retired'))
        self.assertEqual([item['pair']['signed'] for item, _ in trials.plan(rows)], ['c', 'b', 'a'])

    def test_pending_never_reenrolled(self):
        row = self.runner.start('one')
        for folder in trials.paths(row):
            self.assertFalse(folder.exists())
        with self.assertRaises(ValueError):
            self.runner.start('one')
        self.runner.pin('one')
        with self.assertRaises(ValueError):
            self.runner.arm('one', self.root / 'old')
        with self.assertRaises(ValueError):
            self.runner.accept('one', self.root, self.root, None)

    def test_replaced_root_or_symlink(self):
        row = self.runner.start('one')
        folder = trials.work(row, 'build')
        folder.rename(self.root / 'aside')
        folder.mkdir(mode=0o700)
        with self.assertRaises(ValueError):
            trials.paths(row)
        folder.rmdir()
        folder.symlink_to(self.root / 'aside')
        with self.assertRaises(ValueError):
            trials.paths(row)

    def test_registry_is_per_installation(self):
        self.runner.start('one')
        with self.assertRaises(ValueError):
            trials.Trials(self.root, self.root / 'other.app').load()

    def test_wrong_pid_or_number_of_products(self):
        with patch.dict(trials.PREP) as api:
            from unittest.mock import Mock
            api['MacOS'] = Mock()
            right = dict(pid=123, app=str(self.target), helper=False)
            for rows in ([], [right, right], [dict(right, pid=666)], [dict(right, app='elsewhere')]):
                api['MacOS']().processes.return_value = rows
                with self.assertRaises(ValueError):
                    trials.one_main(self.target, 123)
            api['MacOS']().processes.return_value = [right, dict(right, helper=True)]
            trials.one_main(self.target, 123)

    def test_failed_prior_approval_or_path(self):
        f = self.root / 'proof'
        identity = dict(path=str(self.target), cdhash='aa')
        baseline = dict(kind='hanq-app-test-preflight', status='permissions_ready', main_pid=3,
                        permission_result=dict(ax=True, post=True), app=identity)
        with patch.dict(trials.PREP, app_identity=lambda _: identity):
            for wrong in [dict(status='failed'), dict(permission_result=dict(ax=False, post=True)),
                          dict(permission_result=dict(ax=True, post=False)), dict(app=dict(identity, path='stale')),
                          dict(app=dict(identity, cdhash='bb'))]:
                write(f, dict(baseline, **wrong))
                with self.assertRaises(ValueError):
                    trials.approved(self.target, f, self.target)
            write(f, baseline)
            self.assertEqual(trials.approved(self.target, f, self.target), baseline)

    def test_retained_quit_is_scoped_to_one_settled_handoff(self):
        live = self.root / 'hanq-candidate-live-evidence'
        live.mkdir(mode=0o700)
        row = dict(id='specific', status='armed', pair=dict(signed='new'),
                   before=dict(pid=42, app=dict(build='7'), sha256='old'))
        disk = dict(submitted=2, saved=2, rejected=0, incompleteFiles=0, pendingBytes=0)
        state = dict(build=7, pid=42, latchedMenuEntry=1, pendingInputSurvivesQuit=False, disk=disk)
        write(live / 'checkpoint.json', state)
        with self.assertRaises(ValueError):
            trials.check_quit(row, live)
        with patch.object(trials.backup, 'inspect', return_value=row['before']['app']), \
                patch.object(trials, 'one_main') as check:
            def decide(pid):
                trials.allow_retained_quit(row, live, self.target, approved_pid=pid)
            with self.assertRaises(ValueError):
                decide(41)
            for field in ('pendingBytes', 'rejected', 'incompleteFiles', 'saved'):
                write(live / 'checkpoint.json', dict(state, disk=dict(disk, **{field: 1})))
                with self.assertRaises(ValueError):
                    decide(42)
            write(live / 'checkpoint.json', state)
            decide(42)
            check.assert_called_with(self.target, 42)
            with self.assertRaises(FileExistsError):
                decide(42)
        trials.check_quit(row, live)
        for changed in (dict(id='other'), dict(pair=dict(signed='other')),
                        dict(before=dict(row['before'], sha256='older'))):
            with self.assertRaises(ValueError):
                trials.check_quit(dict(row, **changed), live)
        for change in (dict(latchedMenuEntry=0), dict(latchedMenuEntry=2), dict(latchedMenuEntry=None),
                       dict(pid=43), dict(pendingInputSurvivesQuit=True), dict(timeNS=2)):
            write(live / 'checkpoint.json', dict(state, **change))
            with self.assertRaises(ValueError):
                trials.check_quit(row, live)

    def test_native_menu_flag(self):
        for ok in (False, 0):
            self.assertTrue(trials.empty_retained_flag(ok))
        for unknown in (True, 1, 2, None, '', '0', 0.0, []):
            self.assertFalse(trials.empty_retained_flag(unknown))

    def test_pending_input_and_diagnostic_failures(self):
        row = dict(before=dict(pid=4, app=dict(build='7')))
        disk = dict(submitted=3, saved=3, rejected=0, incompleteFiles=0, pendingBytes=0)
        for change in [dict(saved=1), dict(pendingBytes=1), dict(rejected=1), dict(incompleteFiles=1), {}]:
            write(self.root / 'checkpoint.json', dict(pid=4, build=7, disk=dict(disk, **change),
                                                     latchedMenuEntry=not change))
            with self.assertRaisesRegex(ValueError, 'Unsettled'):
                trials.verify_handoff(row, self.root, self.target)

    def test_unsigned_or_different_certificate(self):
        good = dict(certificateSHA1='c', designatedRequirement='id')
        for wrong in [dict(certificateSHA1=None), dict(certificateSHA1='d'),
                      dict(designatedRequirement='cdhash x')]:
            with patch.object(trials, 'signature', side_effect=[good, dict(good, **wrong)]):
                with self.assertRaises(ValueError):
                    trials.continuity(None, None)

    def test_no_delete_on_changed_file_or_open_app(self):
        app = self.root / 'test.app'
        app.mkdir()
        (app / 'sample').write_text('original')
        expected = trials.backup.bundle(app)[0]
        with patch.object(trials.backup, 'inspect', return_value=expected), \
                patch.object(trials.backup, 'idle', side_effect=ValueError('busy')):
            with self.assertRaisesRegex(ValueError, 'busy'):
                self.runner.retire(app, expected['digest'], expected, lambda: None)
        with patch.object(trials.backup, 'inspect', return_value=expected), patch.object(trials.backup, 'idle'):
            def change():
                (app / 'sample').write_text('changed')
            with self.assertRaises(ValueError):
                self.runner.retire(app, expected['digest'], expected, change)
        self.assertEqual((app / 'sample').read_text(), 'changed')
