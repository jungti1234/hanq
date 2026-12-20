import copy,unittest
import phase_grid_analysis as m
import paced_transport_analysis as legacy
from test_paced_transport_analysis import paced

def grid():
 r,c=paced();s=r['sender'];s.update(actualAnchorEnabled=False,phaseGridRequested=True)
 s['scheduledDownUptime']=[c['plan']['firstDown']+i*.04 for i in range(368)]
 s['waitTiming']=[dict(target=t,began=t-.001,ended=t+.0001) for t in s['scheduledDownUptime']]
 return r,c
class Grid(unittest.TestCase):
 def test_valid(self):self.assertTrue(m.assess_trial(*grid())['timingEvidenceMatched'])
 def test_legacy_does_not_accept_new_protocol(self):
  with self.assertRaises(AssertionError):legacy.assess_trial(*grid())
 def test_requires_explicit_new_protocol(self):
  r,c=grid();r['sender']['phaseGridRequested']=False
  with self.assertRaises(AssertionError):m.assess_trial(r,c)
 def test_reject_actual_anchor(self):
  r,c=grid();r['sender']['actualAnchorEnabled']=True
  with self.assertRaises(AssertionError):m.assess_trial(r,c)
 def test_stale_or_wrong_target_rejected(self):
  r,c=grid();r['sender']['scheduledDownUptime'][2]+=.001;self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
 def test_min_hold_not_relaxed(self):
  r,c=grid();r['sender']['edgeTiming'][1]['guardBegan']-=.001;self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
 def test_short_hold_rejected(self):
  r,c=grid();r['sender']['upSequenceUptime'][0]-=.001;self.assertFalse(m.assess_trial(r,c)['timingEvidenceMatched'])
 def test_numeric_criteria_unchanged(self):
  r,c=grid();out=m.assess_trial(r,c);self.assertEqual(out['rate'],__import__('transport_analysis').assess_trial(r,c)['rate']);self.assertEqual(out['cpuBounds'],__import__('transport_analysis').assess_trial(r,c)['cpuBounds'])
if __name__=='__main__':unittest.main()
