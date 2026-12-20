import copy,unittest
import paced_transport_analysis as m
from test_transport_analysis import raw


def paced(rate=.3):
    r,c=raw(rate);s=r['sender'];posts=[6.501]+[6.501+i*.04+.001 for i in range(1,368)]
    s.update(downSequenceUptime=posts,upSequenceUptime=[p+.0255 for p in posts],finishedUptime=posts[-1]+.026,
        actualAnchorEnabled=True,explicitKeyHold=True,keyHoldMinimumSeconds=.025,
        scheduledDownUptime=[6.5]+[posts[0]+i*.04 for i in range(1,368)])
    s['waitTiming']=[dict(target=t,began=t-.001,ended=t+.0001) for t in s['scheduledDownUptime']]
    s['edgeTiming']=[dict(guardBegan=p-.0007 if down else p-.0004,guardEnded=p-.0001,preparedAt=p-.00005,postedAt=p,down=down,modifier=False) for at in posts for down,p in [(True,at),(False,at+.0255)]]
    r['receiverOriginalReceiptTimes']=[p+.001 for p in posts];r['receiverOriginalHandledTimes']=[p+.002 for p in posts]
    r['receiverStages']['intervals']=[dict(kind=1,ordinal=i+1,began=p+.0005,ended=p+.003) for i,p in enumerate(posts)]
    return r,c


def dataset():
    out=[]
    for build in [270,274]:
        for cross in ['forward','reverse']:
            for repeat in range(3):
                for on in [False,True]:
                    r=m.assess_trial(*paced(.3+.02*on));r.update(build=build,cross=cross,repeat=repeat,on=on,captureFiles=0);out.append(r)
    return out


class Paced(unittest.TestCase):
    def test_unchanged(self):self.assertTrue(m.assess_all(dataset())['passed'])
    def test_scheduled_anchor_proof(self):
        r,c=paced();o=m.assess_trial(r,c);self.assertTrue(o['pacedInputEvidence']['matched']);self.assertEqual(o['pacedInputEvidence']['upGuardBeforeReceiverHandled'],0)
    def test_wrong_scheduled_target_rejected(self):
        r,c=paced();r['sender']['scheduledDownUptime'][5]+=.001
        self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
    def test_wrong_wait_target_rejected(self):
        r,c=paced();r['sender']['waitTiming'][5]['target']-=.001
        self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
    def test_wrong_declared_hold_rejected(self):
        r,c=paced();r['sender']['keyHoldMinimumSeconds']=.002
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_no_actual_anchor_rejected(self):
        r,c=paced();r['sender']['actualAnchorEnabled']=False
        with self.assertRaises(AssertionError):m.assess_trial(r,c)
    def test_up_guard_before_hold_end_rejected(self):
        r,c=paced();r['sender']['edgeTiming'][1]['guardBegan']-=.001
        self.assertFalse(m.assess_trial(r,c)['pacedInputEvidence']['matched'])
    def test_missing_scheduled_record_rejected(self):
        r,c=paced();r['sender']['scheduledDownUptime'].pop()
        self.assertFalse(m.assess_trial(r,c)['pacedInputEvidence']['matched'])
    def test_all_paced_rows_required(self):
        rows=dataset();rows[-1]['pacedInputEvidence']['matched']=False
        self.assertFalse(m.assess_all(rows)['passed'])
    def test_cpu_limit_unchanged(self):
        rows=dataset()
        for r in rows:
            if r['build']==274 and r['on']:r['cpuBounds']['input']['upper']+=.2
        self.assertFalse(m.assess_all(rows)['checks']['extraDiagnosticCPUUpper95Within05PP'])
    def test_processing_limit_unchanged(self):
        rows=dataset();rows[-1]['metrics']['viewReceiptToHandledMs'][0]=40
        self.assertFalse(m.assess_all(rows)['checks']['latency'])


if __name__=='__main__':unittest.main()
