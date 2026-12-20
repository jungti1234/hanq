import copy, unittest
import transport_analysis as m
from test_bounded_analysis import measured


def raw(rate=.3):
    r,c=measured(rate)
    for name in ['productMonitoringBefore','productMonitoringAfter']:
        r[name]['tapLatency']=[dict(tapID=i,point=1,enabled=True,valid=True,minimumMicros=1,averageMicros=2,maximumMicros=3) for i in range(6)]
    return r,c


def dataset(extra=0):
    rows=[]
    for build in [270,274]:
        for cross in ['forward','reverse']:
            for repeat in range(3):
                for on in [False,True]:
                    r=m.assess_trial(*raw(.3+.02*on+(extra if build==274 and on else 0)))
                    r.update(build=build,cross=cross,repeat=repeat,on=on,captureFiles=0)
                    rows.append(r)
    return rows


class Transport(unittest.TestCase):
    def test_unchanged(self):self.assertTrue(m.assess_all(dataset())['passed'])
    def test_cpu_gate_unchanged(self):self.assertFalse(m.assess_all(dataset(.01))['checks']['extraDiagnosticCPUUpper95Within05PP'])
    def test_receipt_duration_separate(self):
        out=m.assess_trial(*raw())
        self.assertAlmostEqual(out['metrics']['viewReceiptToHandledMs'][0],1)
        self.assertFalse(out['internalHanQAllKeyLatencyMeasured'])
    def test_receive_processing_regression_fails(self):
        rows=dataset()
        for r in rows:
            if r['build']==274:r['metrics']['viewReceiptToHandledMs']=[40]*368
        self.assertFalse(m.assess_all(rows)['checks']['latency'])
    def test_absolute_os_offset_not_product_gate(self):
        a=m.assess_trial(*raw());z=copy.deepcopy(a)
        z['rate']['phaseMs']=[v+15 for v in z['rate']['phaseMs']]
        self.assertTrue(m.pair(a,z)['passed'])
        self.assertGreater(m.pair(a,z)['descriptivePhaseDifferenceMs']['maximum'],12)
    def test_planned_slot_lateness_not_actual_rate_gate(self):
        r,c=raw();s=r['sender'];delta=.06
        for k in ['downSequenceUptime','upSequenceUptime']:s[k]=[t+delta for t in s[k]]
        s['finishedUptime']+=delta
        for e in s['edgeTiming']:
            for k in ['guardBegan','guardEnded','preparedAt','postedAt']:e[k]+=delta
        for w in s['waitTiming']:
            for k in ['began','ended']:w[k]+=delta
        for k in ['receiverOriginalReceiptTimes','receiverOriginalHandledTimes']:r[k]=[t+delta for t in r[k]]
        for w in r['receiverStages']['intervals']:
            for k in ['began','ended']:w[k]+=delta
        out=m.assess_trial(r,c)
        self.assertFalse(out['previousPlannedSlotCadenceMatched'])
        self.assertFalse(out['rate']['previousPlannedSlotRateMatched'])
        self.assertTrue(out['cadenceMatched'] and out['clockMatched'] and out['inputMatched'])
        self.assertTrue(m.pair(out,out)['passed'])
    def test_actual_speed_difference_fails(self):
        a=m.assess_trial(*raw());z=copy.deepcopy(a);z['rate']['meanGapMs']+=.04
        self.assertFalse(m.pair(a,z)['passed'])
    def test_gap_distribution_difference_fails(self):
        a=m.assess_trial(*raw());z=copy.deepcopy(a);z['rate']['gapsMs']=[v+2 for v in z['rate']['gapsMs']]
        self.assertFalse(m.pair(a,z)['passed'])
    def test_hold_difference_fails(self):
        a=m.assess_trial(*raw());z=copy.deepcopy(a);z['holdsMs']=[10]*368
        self.assertFalse(m.pair(a,z)['passed'])
    def test_slow_read_retained_in_uncertainty(self):
        r,c=raw();c['samples'][0]['readEnded']+=.002
        out=m.assess_trial(r,c)
        self.assertFalse(out['readDurationWithin1ms']);self.assertTrue(out['clockMatched'])
        self.assertEqual(len(c['samples']),8)
    def test_cpu_uncertainty_cannot_pass_by_center(self):
        rows=dataset()
        for r in rows:r['cpuBounds']['input']['lower']-=.1;r['cpuBounds']['input']['upper']+=.1
        self.assertFalse(m.assess_all(rows)['checks']['extraDiagnosticCPUUpper95Within05PP'])
    def test_prefetch_excluded(self):
        r,c=raw();r['sender']['prefetchEnabled']=True
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_negative_handling_rejected(self):
        r,c=raw();r['receiverOriginalHandledTimes'][0]=r['receiverOriginalReceiptTimes'][0]-.001
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_changed_tap_identity_unavailable(self):
        r,c=raw();r['productMonitoringAfter']['tapLatency'][0]['tapID']=99
        self.assertFalse(m.assess_trial(r,c)['tapSnapshots']['available'])
    def test_io_not_relaxed(self):
        rows=dataset();rows[0]['input']['writtenBytesDelta']=4096
        self.assertFalse(m.assess_all(rows)['checks']['noOrdinaryPhysicalWrites'])
    def test_capture_not_relaxed(self):
        rows=dataset();rows[0]['captureFiles']=1
        self.assertFalse(m.assess_all(rows)['checks']['noOrdinaryCaptures'])
    def test_confirmation_not_relaxed(self):
        rows=dataset();rows[-1]['verificationMs']=51
        self.assertFalse(m.assess_all(rows)['checks']['candidateVerificationWithin50ms'])
    def test_missing_rows_rejected(self):
        with self.assertRaises(AssertionError):m.assess_all(dataset()[:-1])


if __name__=='__main__':unittest.main()
