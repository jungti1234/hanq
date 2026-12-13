"""Manage only copies produced by newly enrolled, successful local app trials."""
from pathlib import Path
import os
import re
import shutil
import runpy
import tempfile
import uuid

import app_backups as backup
from live_app_store import Store, TMP, require, signature
from compiler_session import fingerprint, record

PREP = runpy.run_path(str(Path(__file__).with_name('prepare-app-test.py')))


def approved(app, previous_record, target):
    proof = backup.read(previous_record)
    identity = PREP['app_identity'](app)
    result = proof['permission_result']
    require(proof['kind'] == 'hanq-app-test-preflight' and proof['status'] == 'permissions_ready'
            and proof['app'] == dict(identity, path=str(target))
            and result['ax'] is True and result['post'] is True and proof['main_pid'] > 1,
            'Missing approval or previous app mismatch')
    return proof


def continuity(old, new):
    a, b = signature(old), signature(new)
    require(a['certificateSHA1'] and a['certificateSHA1'] == b['certificateSHA1']
            and a['designatedRequirement'] == b['designatedRequirement']
            and 'cdhash' not in a['designatedRequirement'], 'Certificate continuity not verified')


def one_main(target, pid):
    mains = [p for p in PREP['MacOS']().processes() if not p['helper']]
    require(len(mains) == 1 and mains[0]['app'] == str(target) and mains[0]['pid'] == pid,
            'Expected exactly one live trial at the approved path')


def private_root(path, prefix):
    pattern = r'hanq-(?:[0-9]+-)?candidate-live-' if prefix == 'candidate-live-' else re.escape(prefix)
    require(path.parent == TMP and re.fullmatch(pattern + r'[a-zA-Z0-9_-]+', path.name),
            'Outside trial workspace')
    return backup.owned(path, True)


def work(row, role):
    root = Path(row[role]['root'])
    require(private_root(root, 'hanq-live-' + role + '-') == row[role]['node'], 'Changed run root')
    return root


def paths(row):
    return (work(row, 'build') / 'source/build/candidate/HanQ.app', work(row, 'sign') / 'HanQ.app')


def verify_pair(row):
    original, signed = paths(row)
    for name, app in [('original', original), ('signed', signed)]:
        require(backup.inspect(app) == row[name] and row[name]['digest'] == row['pair'][name],
                'Trial app changed')
    source = original.parents[2]
    manifest = backup.read(original / 'Contents/Resources/HanQBuild.json')
    require(manifest['sourceSHA256'] and not manifest['development'], 'Not a production-mode candidate')
    for key, expected in manifest['sourceSHA256'].items():
        f = source / key
        require(not Path(key).is_absolute() and '..' not in Path(key).parts and f.resolve() == f
                and fingerprint(f) == expected, 'Changed build input')


def empty_retained_flag(value):
    # The native menu probe encodes BOOL as a JSON integer on some systems.
    return value is False or (type(value) is int and value == 0)


def settled_checkpoint(row, live):
    before = row['before']
    checkpoint = backup.read(live / 'checkpoint.json')
    disk = checkpoint['disk']
    require(checkpoint['pid'] == before['pid'] and str(checkpoint['build']) == before['app']['build']
            and disk['pendingBytes'] == 0 and disk['submitted'] == disk['saved']
            and not disk['rejected'] and not disk['incompleteFiles'], 'Unsettled handoff')
    return checkpoint


def retained_release(row, live, checkpoint):
    # No text or events. This decision belongs to a single pre-quit checkpoint.
    flag = checkpoint.get('latchedMenuEntry')
    require((flag is True or (type(flag) is int and flag == 1))
            and checkpoint.get('pendingInputSurvivesQuit') is False, 'Unsettled handoff')
    return dict(decision='allow-retained-input-loss', trial=row['id'], pid=row['before']['pid'],
                before=row['before']['sha256'], candidate=row['pair']['signed'],
                checkpoint=fingerprint(live / 'checkpoint.json'))


def allow_retained_quit(row, live, target, *, approved_pid):
    """Call only after explicit user confirmation, before terminating this PID."""
    private_root(live, 'candidate-live-')
    require(row['status'] == 'armed' and approved_pid == row['before']['pid']
            and backup.inspect(target) == row['before']['app'], 'Different live source')
    one_main(target, approved_pid)
    checkpoint = settled_checkpoint(row, live)
    release = retained_release(row, live, checkpoint)
    record(live, 'retained-quit.json', release)


def check_quit(row, live):
    checkpoint = settled_checkpoint(row, live)
    path = live / 'retained-quit.json'
    if empty_retained_flag(checkpoint.get('latchedMenuEntry')):
        require(not os.path.lexists(path), 'Unexpected retained input decision')
        return
    require(os.path.lexists(path) and backup.read(path) == retained_release(row, live, checkpoint),
            'Unsettled handoff')


def verify_handoff(row, live, target):
    before = row['before']
    check_quit(row, live)
    ident = backup.read(live / 'identity.json')
    prev = live / ('previous-' + before['app']['build'] + '.app')
    require(ident['previousCopy'] == str(prev) and ident['certificateContinuity'] is True
            and backup.inspect(prev) == before['app'] and ident['signingRecord'] == str(work(row, 'sign') / 'signed.json')
            and ident['source'] == str(work(row, 'build') / 'source'), 'Wrong swap or previous bundle')
    old_record = Path(before['record'])
    require(fingerprint(old_record) == before['sha256'], 'Previous approval changed')
    old = approved(prev, old_record, target)
    require(ident['previous'] == old['app'], 'Previous identity changed')
    new = approved(target, live / 'preflight/record.json', target)
    proof = backup.read(live / 'proof.json')
    pid = new['main_pid']
    require(new['previous_record'] == str(old_record) and new['steps']['fresh_permission_check'] == 'passed'
            and new['launched_pid'] == pid == proof['pid'] and pid != old['main_pid']
            and proof['app'] == str(target) and proof['fresh'] and proof['helperPID'] > 1
            and proof['helperPID'] != pid and all(proof[k] is True for k in ('matchedHelper', 'ax', 'post'))
            and str(proof['build']) == str(ident['build']) == row['signed']['build']
            and ident['new'] == dict(new['app'], path=str(paths(row)[1])), 'Invalid launch or permission proof')
    continuity(prev, target)
    current = backup.inspect(target)
    require(current['digest'] == row['pair']['signed'], 'Different installed app')
    one_main(target, pid)
    return current, pid, prev


def plan(rows):
    """Keep current plus two different successful predecessors, independently of pins."""
    seen = set()
    for row in reversed(rows):
        if row['status'] != 'accepted':
            continue
        key = row['pair']['signed']
        if key not in seen and len(seen) < 3:
            seen.add(key)
            yield row, 'current' if len(seen) == 1 else 'rollback'
        else:
            yield row, 'duplicate' if key in seen else 'old'


class Trials:
    def __init__(self, root, target):
        self.store = Store(root)
        self.target = Path(target)
        self.index = self.store.root / 'trials.json'

    def load(self):
        key = dict(schema=1, root=self.store.node, target=str(self.target))
        data = backup.read(self.index) if os.path.lexists(self.index) else dict(key, rows=[])
        require(all(data[n] == v for n, v in key.items()) and self.target.resolve() == self.target,
                'Different installation or registry')
        return data

    def start(self, unit):
        require(re.fullmatch('[a-z0-9][a-z0-9-]*', unit), 'Invalid unit')
        with self.store.lock():
            data = self.load()
            require(all(row['unit'] != unit for row in data['rows']), 'Duplicate unit')
            row = dict(id=uuid.uuid4().hex, unit=unit, status='pending')
            for role in ('build', 'sign'):
                folder = Path(tempfile.mkdtemp(prefix='hanq-live-' + role + '-', dir=TMP))
                row[role] = dict(root=str(folder), node=backup.owned(folder, True))
                record(folder, 'owner.json', dict(trial=row['id'], registry=self.store.node))
            data['rows'].append(row)
            backup.write(self.index, data)
            return row

    def pin(self, unit):
        with self.store.lock():
            data = self.load()
            row = find(data, unit)
            require(row['status'] != 'retired', 'Already archived')
            row['status'] = 'pinned'
            backup.write(self.index, data)

    def arm(self, unit, old_record):
        """Capture the live inode and approval before the existing guarded swap."""
        data = self.load()
        row = find(data, unit)
        require(row['status'] == 'pending', 'Run is not pending')
        original, signed = paths(row)
        pair = self.store.save(original, signed)
        with self.store.lock():
            require(self.load() == data, 'Trial changed while archiving')
            old = approved(self.target, old_record, self.target)
            one_main(self.target, old['main_pid'])
            continuity(self.target, signed)
            row.update(status='armed', pair=pair, original=backup.inspect(original), signed=backup.inspect(signed),
                       before=dict(app=backup.inspect(self.target), record=str(old_record),
                                   sha256=fingerprint(old_record), pid=old['main_pid']))
            verify_pair(row)
            backup.write(self.index, data)
            return pair

    def accept(self, unit, live, receipt, verify_tests):
        """Called after test review, never by preflight or by listing the registry."""
        with self.store.lock():
            data = self.load()
            row = find(data, unit)
            require(row['status'] == 'armed', 'Not an armed trial')
            live_node = private_root(live, 'candidate-live-')
            verify_pair(row)
            current, pid, moved = verify_handoff(row, live, self.target)
            proof = fingerprint(receipt)
            require(verify_tests(row, live, receipt) is True, 'Trial was not accepted')
            require(fingerprint(receipt) == proof, 'Changed during verification')
            kept = {}
            for name, src in [('previous', Path(row['before']['record'])),
                              ('current', live / 'preflight/record.json')]:
                dst = self.store.root / (row['id'] + '-' + name + '.json')
                digest = fingerprint(src)
                if not os.path.lexists(dst):
                    with src.open('rb') as incoming, dst.open('xb') as copy:
                        shutil.copyfileobj(incoming, copy)
                        copy.flush()
                        os.fsync(copy.fileno())
                require(fingerprint(dst) == digest == fingerprint(src), 'Approval archive mismatch')
                kept[name] = digest
            require(kept['previous'] == row['before']['sha256'], 'Earlier permission record changed')
            require(approved(self.target, self.store.root / (row['id'] + '-current.json'),
                             self.target)['main_pid'] == pid, 'Wrong archived launch')
            self.store.check(row['pair'])
            # No pre-existing install or unreviewed run can enter automatic retirement.
            old = next((x for x in reversed(data['rows']) if x.get('installed') == row['before']['app']
                        and x['status'] == 'accepted' and x.get('pid') == row['before']['pid']), None)
            if old:
                verify_pair(old)
            require(self.load() == data, 'Trial changed during review')
            row.update(status='accepted', installed=current, pid=pid, receipt=str(receipt), proof=proof,
                       approvals=kept,
                       previous=str(moved), previousStatus='protected')
            data['rows'].remove(row)
            data['rows'].append(row)
            backup.write(self.index, data)
            if os.path.lexists(self.store.root / 'KEEP') or os.path.lexists(live / 'KEEP'):
                return []

            def unchanged(victim):
                one_main(self.target, pid)
                require(backup.inspect(self.target) == current and self.load() == data
                        and not os.path.lexists(self.store.root / 'KEEP') and not os.path.lexists(live / 'KEEP')
                        and private_root(live, 'candidate-live-') == live_node,
                        'Target, live trial or retention changed')
                self.guard(victim, require_pair=False)
                for r, role in plan(data['rows']):
                    if role in ('current', 'rollback'):
                        self.guard(r)

            removed = []
            # A modified, pinned or missing fallback stops the entire batch.
            unchanged(row)
            for item, role in list(plan(data['rows'])):
                if role in ('duplicate', 'old'):
                    self.guard(item)
            if old:
                self.guard(old)
                removed.append(self.retire(moved, old['signed']['digest'], row['before']['app'],
                                           lambda: unchanged(old)))
                row['previousStatus'] = 'retired'
                backup.write(self.index, data)
            for item, role in list(plan(data['rows'])):
                if role not in ('duplicate', 'old'):
                    continue
                self.guard(item)
                original, signed = paths(item)
                # Both restored artifacts were verified together. Keep the recovery index even on interruption.
                for app, name in [(original, 'original'), (signed, 'signed')]:
                    removed.append(self.retire(app, item['pair'][name], item[name], lambda: unchanged(item)))
                item['status'] = 'retired'
                backup.write(self.index, data)
            return removed

    def guard(self, row, require_pair=True):
        if require_pair:
            verify_pair(row)
        for role in ('sign', 'build'):
            folder = work(row, role)
            require(not os.path.lexists(folder / 'KEEP') and
                    backup.read(folder / 'owner.json') == dict(trial=row['id'], registry=self.store.node),
                    'Protected or changed run')
        require(fingerprint(Path(row['receipt'])) == row['proof'], 'Changed test receipt')
        self.store.check(row['pair'])
        for name in ('previous', 'current'):
            require(fingerprint(self.store.root / (row['id'] + '-' + name + '.json')) == row['approvals'][name],
                    'Changed approval archive')

    def retire(self, path, digest, expected, unchanged):
        info, files = backup.bundle(path)
        require(info['digest'] == digest and backup.inspect(path) == expected, 'Unexpected trial copy')
        backup.idle(path)
        unchanged()
        backup.idle(path)
        backup.unlink_bundle(path, files)
        return dict(path=str(path), digest=digest, allocated=info['bytes'])


def find(data, unit):
    row, = [item for item in data['rows'] if item['unit'] == unit]
    return row
