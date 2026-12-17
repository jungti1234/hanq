"""Audit one completed shared-store capture trial, without changing its files."""
from collections import Counter, defaultdict
from copy import deepcopy
import json
from pathlib import Path
import sys
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'scripts'))
import shared_diagnostic as shared


def require(ok, why):
    if not ok:
        raise ValueError(why)


def captures(directory):
    """Expand each phase once. Keep only the identities of reused packets."""
    owner_file = directory / 'owner-v1.json'
    require(directory.is_dir() and not directory.is_symlink() and not owner_file.is_symlink(),
            'unsafe or absent shared store')
    owner = json.loads(owner_file.read_bytes())['owner']
    require(not any(directory.glob('.shared-partial-*')), 'unfinished shared write')
    files = {p: shared.read(p) for p in directory.glob('*.hqdiag')}
    require(files and all(h['owner'] == owner for h, _ in files.values()), 'empty or foreign store')
    require(len({h['runID'] for h, _ in files.values()}) == 1, 'mixed capture runs')

    def load(path):
        header, payload = files[path]
        # expand applies changes in place. Never let sibling metadata branches
        # share the objects being edited; immutable frame packets can be shared.
        return header, dict(payload, changes=deepcopy(payload['changes']))

    identities = {}

    def decode(packet, fields):
        # The fields objects are retained for the lifetime of this trial.
        key = id(fields), packet
        if key not in identities:
            frame = shared.unpack(packet, fields)
            identities[key] = {k: frame[k] for k in ('sequence', 'milliseconds')}
        return identities[key]

    for path, (header, _) in files.items():
        require(header.get('role') in (0, 1, None), 'unknown shared file role')
        if header.get('role') == 1:
            require(header['frameCount'] == 0, 'unexpected metadata frames')
            continue
        value = shared.expand(path, load=load, decode=decode)
        require(all(header[k] == value[k] for k in ('runID', 'incident', 'phase', 'trigger')),
                'capture metadata identity mismatch')
        yield value


def counts(values):
    require(all(type(v) is int and v >= 0 for v in values.values()), 'invalid counter')
    return Counter({int(k): v for k, v in values.items()})


def summarize(values, keys, writer=None):
    # The harness requests a boundary every 16 keys and a recovery every 64,
    # followed by one manual mark. No rejected request UUID is inferred.
    expected = Counter({5: (keys + 15) // 16, 6: (keys + 63) // 64, 1: 1})
    phases = defaultdict(dict)
    by_id = {}
    backlog = defaultdict(Counter)
    for v in values:
        phase, incident = v['phase'], v['incident']
        require(phase in (0, 1) and phase not in phases[incident], 'duplicate or unknown phase')
        protection = v['capturePreservation']
        require(len(protection['requests']) == 1, 'unexpected merged requests')
        req = protection['requests'][0]
        rid = str(UUID(req['requestID']))
        require(by_id.setdefault(rid, incident) == incident, 'reused request ID')
        require(req['trigger'] == v['trigger'], 'trigger mismatch')
        if phase == 1:
            require(protection['closed'] and not protection.get('endedForLowSpace')
                    and not protection.get('endedForStorageAccess'), 'capture interrupted')
        for key in ('requested', 'requestOverflow', 'windowOverflow', 'discardedOnDisable'):
            backlog[key] |= counts(v['captureBacklog'][key])
        frames = v['frames']
        require(len(frames) == v['coverage']['frames'], 'coverage count mismatch')
        require(all(a['sequence'] < b['sequence'] for a, b in zip(frames, frames[1:])),
                'duplicate or unordered frames')
        phases[incident][phase] = v
    require(phases, 'no capture phases')
    pre = {i for i, pair in phases.items() if 0 in pair}
    post = {i for i, pair in phases.items() if 1 in pair}
    for i in pre & post:
        require(phases[i][0]['capturePreservation']['requests'] ==
                phases[i][1]['capturePreservation']['requests'], 'pre/post request mismatch')

    received = backlog['requested']
    rejected = backlog['requestOverflow'] + backlog['windowOverflow']
    seen = Counter(next(iter(pair.values()))['trigger'] for pair in phases.values())
    known = (received + backlog['requestOverflow'] == expected
             and not backlog['discardedOnDisable'] and not (rejected + seen - expected))
    accepted = sum((expected - rejected).values()) if known else None
    phase_count = len(pre) + len(post)
    writer_ok = writer is None or (
        writer['saved'] == writer['submitted'] == phase_count and
        all(writer[k] == 0 for k in ('rejected', 'failures', 'pendingBytes', 'incompleteFiles')))
    paired = known and len(pre & post) == accepted and writer_ok

    # The final manual mark is a separate memory budget and spans the entire
    # short run. Compare each auto window to this continuous sequence. Never
    # equate interior gaps or the writer's own omission count with actual loss.
    manual = [pair for pair in phases.values() if len(pair) == 2 and pair[0]['trigger'] == 1]
    reference = None
    if len(manual) == 1:
        before, after = manual[0][0], manual[0][1]
        close = after['capturePreservation']
        timeline = before['frames'] + after['frames']
        if (timeline and close['endedOnShutdown'] and close['postOmittedFrames'] == 0
                and close['requests'][0]['afterSequence'] == len(before['frames'])
                and all(f['sequence'] == n for n, f in enumerate(timeline, 1))
                and all(not v['coverage']['encodingFailures'] for v in (before, after))):
            reference = {f['sequence']: f['milliseconds'] for f in timeline}

    rows = []
    for i, pair in sorted(phases.items()):
        req = next(iter(pair.values()))['capturePreservation']['requests'][0]
        row = dict(incident=i, request_id=req['requestID'], trigger=req['trigger'],
                   after_sequence=req['afterSequence'], pre=None, post=None,
                   missing_pre_frames=None, missing_post_frames=None, reported_post_omissions=None)
        rows.append(row)
        if 0 in pair:
            row['pre'] = len(pair[0]['frames'])
        if 1 not in pair:
            continue
        close = pair[1]['capturePreservation']
        row.update(post=len(pair[1]['frames']), reported_post_omissions=close['postOmittedFrames'])
        if (req['trigger'] == 1 or reference is None or 0 not in pair
                or not close['endedOnShutdown'] or req['afterSequence'] > len(reference)
                or pair[0]['coverage']['requestedFromMilliseconds'] != 0):
            continue
        boundary = req['afterSequence']
        for phase in (0, 1):
            actual = {f['sequence']: f['milliseconds'] for f in pair[phase]['frames']}
            if phase == 0:
                wanted = {s for s, ms in reference.items() if s <= boundary and
                          ms <= pair[0]['coverage']['requestedThroughMilliseconds']}
            else:
                wanted = {s for s, ms in reference.items() if s > boundary and ms <= req['milliseconds'] + 3000}
            require(actual.keys() <= wanted and all(reference[s] == ms for s, ms in actual.items()),
                    'frame outside manual reference')
            key = 'missing_pre_frames' if phase == 0 else 'missing_post_frames'
            row[key] = len(wanted) - len(actual)

    automatic = [r for r in rows if r['trigger'] != 1]
    measured = (known and len(pre & post) == accepted and bool(automatic)
                and all(r['missing_post_frames'] is not None for r in automatic))
    agrees = (all(r['missing_post_frames'] == r['reported_post_omissions']
                  for r in automatic) if measured else None)
    intact = (all(r['missing_pre_frames'] == r['missing_post_frames'] == 0
                  for r in automatic) if measured else None)
    return dict(injected=sum(expected.values()), injected_by_trigger=dict(expected),
                requested_by_trigger=dict(received), request_overflow=dict(backlog['requestOverflow']),
                window_overflow=dict(backlog['windowOverflow']),
                rejected=sum(rejected.values()) if known else None, accepted=accepted,
                saved_ids=len(by_id), saved_pairs=len(pre & post), saved_phases=phase_count,
                missing_pre=len(post - pre), missing_post=len(pre - post),
                missing_both=accepted-len(by_id) if known else None,
                writer_matches_files=writer_ok if writer is not None else None,
                admission_and_pairs_pass=paired and len(pre & post) >= 64 and len(manual) == 1,
                manual_reference_last_sequence=len(reference) if reference else None,
                actual_auto_post_omissions=sum(r['missing_post_frames'] for r in automatic) if measured else None,
                reported_auto_post_omissions=sum(r['reported_post_omissions'] for r in automatic) if pre == post else None,
                per_incident_counts_match=agrees, automatic_observations_intact=intact, incidents=rows)


def audit(trial, keys, writer=None):
    return summarize(captures(trial / 'incidents' / 'Shared-v1'), keys, writer)


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('trial', type=Path, help='capture-NN-on folder with result.json and incidents/')
    path = parser.parse_args().trial
    result = json.loads((path / 'result.json').read_bytes())
    require(result['profile'] == 'capture' and result['diagnostics'] is True, 'not a capture ON trial')
    print(json.dumps(audit(path, result['keys'], result.get('capture_writer')), indent=2))
