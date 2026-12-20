import copy,itertools,math,statistics,unittest
import verified_transport_analysis as m
from test_paced_transport_analysis import paced


def observed(rate=.3):
    r,c=paced(rate);s=r['sender'];delta=20
    for k in ['downSequenceUptime','upSequenceUptime','plannedDownUptime','scheduledDownUptime']:s[k]=[v+delta for v in s[k]]
    s['finishedUptime']+=delta
    for e in s['edgeTiming']:
        for k in ['guardBegan','guardEnded','preparedAt','postedAt']:e[k]+=delta
    for w in s['waitTiming']:
        for k in ['target','began','ended']:w[k]+=delta
    for k in ['receiverOriginalReceiptTimes','receiverOriginalHandledTimes']:r[k]=[v+delta for v in r[k]]
    for w in r['receiverStages']['intervals']:
        for k in ['began','ended']:w[k]+=delta
    for k in ['idleStart','inputStart','firstDown','end']:c['plan'][k]+=delta
    seen=set()
    for p in c['samples']+[c[k] for k in ['idleStart','inputStart','end']]:
        if id(p) not in seen:
            for k in ['time','readBegan','readEnded']:p[k]+=delta
            seen.add(id(p))
    first=r['receiverOriginalHandledTimes'][-1]+.0003
    r['receiverFinalProof']=dict(enabled=True,verified=True,clockValid=True,firstMatchUptime=first,lastObservationUptime=first+.15,observations=8,invalidations=0)
    warm=dict(completed=True,seconds=12,keysPosted=0,observedOriginalDowns=0,observedRepairDowns=0,beganUptime=8,endedUptime=20)
    return r,c,warm


def dataset(extra=0):
    rows=[]
    for build in [270,274]:
        for cross in ['forward','reverse']:
            for repeat in range(6):
                for on in [False,True]:
                    r=m.assess_trial(*observed(.3+.02*on+(extra if build==274 and on else 0)))
                    r.update(name=f'{build}-{cross}-{repeat}-{on}',build=build,cross=cross,repeat=repeat,on=on,captureFiles=0);rows.append(r)
    return rows


class Verified(unittest.TestCase):
    def test_unchanged(self):self.assertTrue(m.assess_all(dataset())['passed'])
    def test_explicit_new_candidate_same_criteria(self):
        old=dataset();new=copy.deepcopy(old)
        for r in new:
            if r['build']==274:r['build']=275
        self.assertEqual(m.assess_all(old)['checks'],m.assess_all(new,candidate_build=275)['checks'])
        self.assertTrue(m.assess_all(new,candidate_build=275)['passed'])
    def test_common_safety_fix_build_labels_keep_all_criteria(self):
        old=dataset();new=copy.deepcopy(old)
        for r in new:r['build']={270:278,274:279}[r['build']]
        before=m.assess_all(old);after=m.assess_all(new,candidate_build=279,baseline_build=278)
        self.assertEqual(before['checks'],after['checks'])
        self.assertEqual(before['diagnosticContrast'],after['diagnosticContrast'])
        self.assertTrue(after['passed'])
    def test_wrong_candidate_identity_rejected(self):
        with self.assertRaises(AssertionError):m.assess_all(dataset(),candidate_build=275)
    def test_baseline_as_candidate_rejected(self):
        with self.assertRaises(AssertionError):m.assess_all(dataset(),candidate_build=270)
    def test_direct_body_proof_not_sender_dwell(self):
        r,c,w=observed();r['confirmAfterLastPostMs']=100
        out=m.assess_trial(r,c,w)
        self.assertAlmostEqual(out['verificationMs'],2.3,places=5);self.assertGreater(out['toolVerificationMs'],100)
    def test_body_proof_before_handling_rejected(self):
        r,c,w=observed();r['receiverFinalProof']['firstMatchUptime']=r['receiverOriginalHandledTimes'][-1]-.001
        out=m.assess_trial(r,c,w);self.assertFalse(out['directFinalProofMatched']);self.assertIsNone(out['verificationMs'])
    def test_disabled_proof_cannot_borrow_poll_time(self):
        r,c,w=observed();r['receiverFinalProof']['enabled']=False
        self.assertFalse(m.assess_trial(r,c,w)['timingEvidenceMatched'])
    def test_proof_after_actual_poll_time_rejected(self):
        r,c,w=observed();r['receiverFinalProof']['firstMatchUptime']+=1
        self.assertFalse(m.assess_trial(r,c,w)['directFinalProofMatched'])
    def test_short_warmup_rejected(self):
        r,c,w=observed();w['endedUptime']=19
        self.assertFalse(m.assess_trial(r,c,w)['settlingMatched'])
    def test_warmup_overlapping_cpu_rejected(self):
        r,c,w=observed();w['endedUptime']=c['plan']['idleStart']
        self.assertFalse(m.assess_trial(r,c,w)['settlingMatched'])
    def test_warmup_with_keys_rejected(self):
        r,c,w=observed();w['keysPosted']=1
        self.assertFalse(m.assess_trial(r,c,w)['settlingMatched'])
    def test_unexpected_warmup_input_rejected(self):
        r,c,w=observed();w['observedOriginalDowns']=2
        self.assertFalse(m.assess_trial(r,c,w)['settlingMatched'])
    def test_full48_required(self):
        with self.assertRaises(AssertionError):m.assess_all(dataset()[:-1])
    def test_duplicate_identity_rejected(self):
        rows=dataset();rows[-1]['name']=rows[0]['name']
        with self.assertRaises(AssertionError):m.assess_all(rows)
    def test_new12_not_old6(self):
        with self.assertRaises(AssertionError):m.upper95([dict(lower=0,upper=0)]*6)
    def test_zero_width_t_upper(self):
        values=[i/1000 for i in range(12)];v=m.upper95([dict(lower=x,upper=x) for x in values])
        self.assertEqual(v['measurementAllowance'],0)
        self.assertAlmostEqual(v['conservativeUpper95'],statistics.mean(values)+1.796*statistics.stdev(values)/math.sqrt(12))
    def test_all_measurement_error_vertices_enclosed(self):
        intervals=[dict(lower=i*.003,upper=i*.003+.001*(i%3+1)) for i in range(12)]
        upper=m.upper95(intervals)['conservativeUpper95']
        for bits in itertools.product([0,1],repeat=12):
            v=[p['upper' if b else 'lower'] for p,b in zip(intervals,bits)]
            self.assertLessEqual(statistics.mean(v)+1.796*statistics.stdev(v)/math.sqrt(12),upper+1e-12)
    def test_external_profiler_never_ordinary_acceptance(self):
        rows=dataset();rows[0]['externalProfiler']=True
        with self.assertRaises(AssertionError):m.assess_all(rows)
    def test_cpu_margin_unchanged(self):self.assertFalse(m.assess_all(dataset(.01))['checks']['extraDiagnosticCPUUpper95Within05PP'])
    def test_actual_gap_margin_unchanged(self):
        rows=dataset();rows[-1]['rate']['gapsMs']=[v+2 for v in rows[-1]['rate']['gapsMs']]
        self.assertFalse(m.assess_all(rows)['checks']['cadencePairs'])
    def test_io_margin_unchanged(self):
        rows=dataset();rows[0]['idle']['writtenBytesDelta']=8192
        self.assertFalse(m.assess_all(rows)['checks']['noOrdinaryPhysicalWrites'])
    def test_latency_margin_unchanged(self):
        rows=dataset();rows[-1]['metrics']['viewReceiptToHandledMs'][0]=60
        self.assertFalse(m.assess_all(rows)['checks']['latency'])
    def test_real_body_latency_over50_rejected(self):
        rows=dataset();rows[-1]['verificationMs']=51
        self.assertFalse(m.assess_all(rows)['checks']['candidateVerificationWithin50ms'])
    def test_missing_receiver_proof_rejected(self):
        rows=dataset();rows[-1]['directFinalProofMatched']=False
        self.assertFalse(m.assess_all(rows)['checks']['directFinalProof'])


if __name__=='__main__':unittest.main()
