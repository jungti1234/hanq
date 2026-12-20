import copy,unittest
import modifier_preparation_analysis as m
from test_paced_transport_analysis import paced

def sender():
    r,c=paced();s=r['sender'];original=s['edgeTiming'];edges=[];entries=[]
    for i in range(368):
        down,up=original[i*2:i*2+2]
        if i%23==0:
            target=s['waitTiming'][i]['target'];t=target-.008
            md=dict(guardBegan=t+.00001,guardEnded=t+.00002,preparedAt=t+.00003,postedAt=t+.00004,down=True,modifier=True)
            z=up['postedAt'];mu=dict(guardBegan=z+.00001,guardEnded=z+.00002,preparedAt=z+.00003,postedAt=z+.00004,down=False,modifier=True)
            v=dict(ordinal=i,target=target,modifierWaitBegan=t-.001,modifierWaitEnded=t,keyWaitBegan=md['postedAt']+.00001,keyWaitEnded=s['waitTiming'][i]['ended'])
            s['waitTiming'][i]['began']=v['keyWaitBegan'];entries.append(v);edges.extend([md,down,up,mu])
        else:edges.extend([down,up])
    s.update(edgeTiming=edges,modifierPreparationRequested=True,modifierPreparationLeadSeconds=.008,modifierPreparationTiming=entries)
    return s
class ModifierProof(unittest.TestCase):
    def test_valid_and_default(self):
        self.assertTrue(m.evidence(sender())['matched']);self.assertTrue(m.evidence({})['matched'])
    def test_missing_or_stale_evidence_is_not_accepted(self):
        changes=[lambda s:s['modifierPreparationTiming'].pop(),lambda s:s.update(modifierPreparationLeadSeconds=.009),lambda s:s['edgeTiming'].pop(),lambda s:s['modifierPreparationTiming'][0].update(ordinal=23),lambda s:s['modifierPreparationTiming'][0].update(keyWaitBegan=1000),lambda s:s['edgeTiming'][1].update(guardBegan=0),lambda s:s['modifierPreparationTiming'][0].update(modifierWaitEnded=0),lambda s:s['waitTiming'][0].update(began=0),lambda s:s['modifierPreparationTiming'][0].update(target=float('nan'))]
        for change in changes:
            s=sender();change(s)
            with self.subTest(change=change):self.assertFalse(m.evidence(s)['matched'])
