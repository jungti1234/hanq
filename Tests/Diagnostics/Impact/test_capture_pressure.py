"""Checks for the paired capture profile. No keyboard, apps or production logs."""
import hashlib
import json
from pathlib import Path
import struct
import tempfile
import sys
import unittest
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parent))
from capture_pressure import captures, summarize


def fixture(reject=0):
    # Event sequences 1...3 fit the independent manual reference. All
    # automatic windows open after observation 1, before observations 2 and 3.
    rows = []
    triggers = [5] * (64 - reject) + [6] * 16 + [1]
    for incident, trigger in enumerate(triggers, 1):
        after = 3 if trigger == 1 else 1
        request = dict(trigger=trigger, requestID=str(UUID(int=incident)), afterSequence=after,
                       milliseconds=after)
        for phase in (0, 1):
            frames = range(after + 1, 4) if phase else range(1, after + 1)
            rows.append(dict(phase=phase, incident=incident, trigger=trigger,
                             frames=[dict(sequence=s, milliseconds=s) for s in frames],
                             coverage=dict(frames=len(frames), encodingFailures=0, requestedFromMilliseconds=0, requestedThroughMilliseconds=after),
                             capturePreservation=dict(requests=[request], closed=bool(phase),
                                                      endedOnShutdown=bool(phase), postOmittedFrames=0),
                             captureBacklog=dict(requested={'1': 1, '5': 64, '6': 16},
                                                 requestOverflow={}, windowOverflow={'5': reject},
                                                 discardedOnDisable={})))
    return rows


class CapturePressureTests(unittest.TestCase):
    def test_shared_dependencies_and_digest(self):
        with tempfile.TemporaryDirectory(dir='/private/tmp') as tmp:
            path = Path(tmp) / 'Shared-v1'
            path.mkdir(mode=0o700)
            owner, run = (str(UUID(int=i)) for i in (1, 2))
            (path / 'owner-v1.json').write_text(json.dumps(dict(owner=owner)))
            base, pre, post = [path / f'shared-{UUID(int=i)}.hqdiag' for i in (3, 4, 5)]

            def write(file, phase, role, edits):
                body = json.dumps(dict(fields=[], frames=[], changes=edits)).encode()
                header = dict(schema=1, owner=owner, runID=run, role=role, phase=phase,
                              incident=1, trigger=5, frameCount=0, ownFrameCount=0, ranges=[],
                              rawBytes=len(body), compressed=False, digest=hashlib.sha256(body).hexdigest())
                if role == 0:
                    header['metadataBase'] = base.name
                h = json.dumps(header).encode()
                file.write_bytes(b'HQSHR001' + struct.pack('<I',len(h)) + h + body)

            write(base, 0, 1, [dict(path=[], value=dict(runID=run, phase=0, incident=1, trigger=5))])
            write(pre, 0, 0, [])
            write(post, 1, 0, [dict(path=['phase'], value=1)])
            self.assertEqual(sorted(v['phase'] for v in captures(path)), [0, 1])
            post.write_bytes(post.read_bytes()[:-1] + b'x')
            with self.assertRaisesRegex(ValueError, 'digest'):
                list(captures(path))

    def test_distinct_pairs_not_phase_count(self):
        for rejected, passed in ((50, False), (18, False), (17, True), (0, True)):
            report = summarize(fixture(rejected), 1024)
            self.assertEqual(report['accepted'], 81 - rejected)
            self.assertEqual(report['saved_pairs'], 81 - rejected)
            self.assertEqual(report['saved_phases'], 2 * (81 - rejected))
            self.assertEqual(report['rejected'], rejected)
            self.assertEqual(report['admission_and_pairs_pass'], passed)
            self.assertTrue(report['automatic_observations_intact'])

    def test_early_rejections_are_separate(self):
        data = fixture(2)
        for row in data:
            b = row['captureBacklog']
            b.update(requestOverflow={'5': 1}, windowOverflow={'5': 1})
            b['requested']['5'] = 63
        report = summarize(data, 1024)
        self.assertEqual((report['accepted'], report['rejected']), (79, 2))

    def test_missing_capture_is_not_a_rejection(self):
        data = fixture()
        result = summarize(data[2:-3] + data[-2:], 1024)
        self.assertEqual((result['accepted'], result['saved_pairs'], result['rejected']), (81, 79, 0))
        self.assertEqual((result['missing_both'], result['missing_post']), (1, 1))
        self.assertFalse(result['admission_and_pairs_pass'])
        self.assertIsNone(result['actual_auto_post_omissions'])

    def test_tail_loss_and_inflated_counter(self):
        data = fixture()
        data[1]['frames'].pop()
        data[1]['coverage']['frames'] -= 1
        data[1]['capturePreservation']['postOmittedFrames'] = 2
        report = summarize(data, 1024)
        self.assertEqual(report['actual_auto_post_omissions'], 1)
        self.assertEqual(report['reported_auto_post_omissions'], 2)
        self.assertFalse(report['automatic_observations_intact'])
        self.assertFalse(report['per_incident_counts_match'])
        data[1]['capturePreservation']['postOmittedFrames'] = 1
        self.assertTrue(summarize(data, 1024)['per_incident_counts_match'])

    def test_equal_totals_can_mask_misassigned_counts(self):
        data = fixture()
        data[1]['frames'].pop()
        data[1]['coverage']['frames'] -= 1
        data[3]['capturePreservation']['postOmittedFrames'] = 1
        report = summarize(data, 1024)
        self.assertEqual(report['actual_auto_post_omissions'], report['reported_auto_post_omissions'])
        self.assertFalse(report['per_incident_counts_match'])

    def test_incomplete_reference_is_unknown(self):
        data = fixture()
        data[-2]['frames'].pop(1)
        data[-2]['coverage']['frames'] -= 1
        report = summarize(data, 1024)
        self.assertIsNone(report['actual_auto_post_omissions'])
        self.assertIsNone(report['automatic_observations_intact'])

    def test_writer_loss(self):
        writer = dict(saved=162, submitted=162, rejected=0, failures=0, pendingBytes=1, incompleteFiles=0)
        self.assertFalse(summarize(fixture(), 1024, writer)['admission_and_pairs_pass'])
        writer['pendingBytes'] = 0
        self.assertTrue(summarize(fixture(), 1024, writer)['admission_and_pairs_pass'])

    def test_duplicate_phase_or_request(self):
        data = fixture()
        with self.assertRaises(ValueError):
            summarize(data + [data[0]], 1024)
        data[2]['capturePreservation']['requests'] = data[0]['capturePreservation']['requests']
        with self.assertRaises(ValueError):
            summarize(data, 1024)


if __name__ == '__main__':
    unittest.main()
