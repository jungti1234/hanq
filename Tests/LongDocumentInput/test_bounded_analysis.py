import copy, unittest
import bounded_analysis as m
from test_cadence_analysis import trial


def measured(rate=.3):
    row, cpu = trial(.04)
    cpu['plan']['keyCount'] = 368
    cpu.update(method='bounded-counter-v1', sourceChanges=0)
    times = [.9, .9995, 1.0005, 5.9995, 6.0005, 21.9995, 22.0005, 22.03]
    cpu['samples'] = [dict(time=t, readBegan=t-.00001, readEnded=t+.00001,
                           cpuSeconds=rate*t, readBytes=0, writtenBytes=0, logicalWrites=0, wakeups=0) for t in times]
    for key, t in [('idleStart', 1), ('inputStart', 6), ('end', 22)]:
        cpu[key] = next(p for p in cpu['samples'] if p['readBegan'] >= t)
    return row, cpu


def dataset(extra=0):
    rows = []
    for build in [270, 274]:
        for cross in ['forward', 'reverse']:
            for repeat in range(3):
                for on in [False, True]:
                    rate=.3+.02*on+(extra if build==274 and on else 0)
                    r=m.assess_trial(*measured(rate))
                    r.update(build=build,cross=cross,repeat=repeat,on=on,captureFiles=0)
                    rows.append(r)
    return rows


class T(unittest.TestCase):
    def prefetched(self):
        r,c=measured();s=r['sender'];s['prefetchEnabled']=True;s['prefetchBudgetSeconds']=.010;s['prefetchLimit']=256
        s['prefetchTiming']=[dict(target=w['target'],began=w['target']-.010,queryEnded=w['began'],readyAt=w['ended'],calls=10,cpuSeconds=.0001) for w in s['waitTiming']]
        return r,c
    def test_prefetch_evidence_positive(self):
        r,c=self.prefetched();out=m.assess_trial(r,c)
        self.assertTrue(out['timingEvidenceMatched']);self.assertEqual(out['prefetch']['calls'],3680)
    def test_prefetch_missing_record_rejected(self):
        r,c=self.prefetched();r['sender']['prefetchTiming'].pop()
        self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
    def test_prefetch_after_final_guard_rejected(self):
        r,c=self.prefetched();r['sender']['prefetchTiming'][0]['readyAt']+=.001
        self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
    def test_prefetch_count_over_bound_rejected(self):
        r,c=self.prefetched();r['sender']['prefetchTiming'][0]['calls']=257
        self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
    def test_prefetch_cpu_not_hidden(self):
        r,c=self.prefetched();r['sender']['prefetchTiming'][0]['cpuSeconds']=1
        self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
    def test_unchanged_pass(self):
        out=m.assess_all(dataset());self.assertTrue(out['passed']);self.assertGreater(out['diagnosticContrast']['measurementAllowance'],0)
    def test_extra_cpu_fails(self):
        self.assertFalse(m.assess_all(dataset(.01))['checks']['extraDiagnosticCPUUpper95Within05PP'])
    def test_ambiguity_not_midpoint_pass(self):
        rows=dataset()
        for r in rows:
            x=r['cpuBounds']['input'];x['lower']-=.1;x['upper']+=.1
        out=m.assess_all(rows)
        self.assertLess(out['diagnosticContrast']['centerMean'],.08)
        self.assertFalse(out['checks']['extraDiagnosticCPUUpper95Within05PP'])
    def test_idle_conservative_endpoints(self):
        rows=dataset()
        for r in rows:
            if r['build']==274:r['cpuBounds']['idle']['percentUpper']+=.4
        self.assertFalse(m.assess_all(rows)['checks']['idleWithin03PP'])
    def test_missing_sample_rejected(self):
        r,c=measured();c['samples']=[p for p in c['samples'] if p['time']>1]
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_changed_method_rejected(self):
        r,c=measured();c['method']='legacy'
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_wrong_duration_rejected(self):
        r,c=measured();c['plan']['end']+=1
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_wrong_count_rejected(self):
        r,c=measured();r['sender']['postedUps']=367
        self.assertFalse(m.assess_trial(r,c)['inputMatched'])
    def test_profile_rejected(self):
        r,c=measured();r['receiverStages']['captureMode']=2
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_guard_profile_rejected(self):
        r,c=measured();r['sender']['guardProfile']=dict(enabled=True)
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_receiver_work_profile_rejected(self):
        r,c=measured();r['receiverWork']=dict(enabled=True)
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_window_missing_rejected(self):
        r,c=measured();r['receiverStages']['intervals'].pop()
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_identity_rejected(self):
        r,c=measured();c['sameProcess']=False
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_source_change_rejected(self):
        r,c=measured();c['sourceChanges']=1
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_counter_decrease_rejected(self):
        r,c=measured();c['samples'][3]['cpuSeconds']=0
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_write_in_boundary_gap_counted(self):
        r,c=measured()
        for p in c['samples']:
            if p['time']>=22:p['writtenBytes']=4096
        out=m.assess_trial(r,c)
        self.assertEqual(out['input']['writtenBytesDelta'],4096)
    def test_final_latency_gate_unchanged(self):
        rows=dataset();rows[-1]['verificationMs']=51
        self.assertFalse(m.assess_all(rows)['checks']['candidateVerificationWithin50ms'])
    def test_capture_gate_unchanged(self):
        rows=dataset();rows[0]['captureFiles']=1
        self.assertFalse(m.assess_all(rows)['checks']['noOrdinaryCaptures'])
    def test_pair_rate_and_aligned_phases(self):
        rows=dataset();rows[-1]['rate']['phaseMs'][10]+=15
        self.assertFalse(m.assess_all(rows)['checks']['cadencePairs'])
    def test_all_rows_required(self):
        with self.assertRaises(AssertionError):m.assess_all(dataset()[:-1])
    def test_slow_read_preserves_evidence_and_failed_gate(self):
        r,c=measured();c['samples'][0]['readEnded']+=.002
        out=m.assess_trial(r,c)
        self.assertTrue(out['inputMatched'])
        self.assertFalse(out['clockMatched'])
        self.assertFalse(out['readDurationWithin1ms'])
        self.assertGreater(out['maximumReadDurationMs'],1)
        self.assertTrue(out['cadenceMatched'])
        self.assertIn('input',out['cpuBounds'])


if __name__=='__main__':unittest.main()
