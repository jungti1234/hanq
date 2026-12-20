import copy,math,unittest
import display_phase_analysis as m

def valid():
 period=1/60;samples=[100+i*period for i in range(20)];reference=samples[-1];now=100.4;base=reference+period*.5+math.ceil((now+6.5-reference-period*.5)/period)*period-6.5
 p=dict(passed=True,clockVerified=True,callbackStopped=True,clipped=False,targetPhaseFraction=.5,samples=samples,period=period,reference=reference,base=base,selectionUptime=now,firstDown=base+6.5,finishedUptime=now+.0001,clockBrackets=[[99,99.000001,99.000002]]*12)
 return p,dict(firstDown=base+6.5,idleStart=base+1)
class DisplayPhase(unittest.TestCase):
 def test_valid(self):self.assertTrue(m.evidence(*valid())['matched'])
 def test_false_evidence(self):
  for key,value in [('passed',False),('clockVerified',False),('callbackStopped',False),('clipped',True),('targetPhaseFraction',.4),('period',float('nan')),('reference',98),('base',101),('firstDown',110),('selectionUptime',float('inf')),('finishedUptime',102),('samples',[1]*20),('clockBrackets',[[0,1,2]]*12)]:
   with self.subTest(key=key):
    p,plan=valid();p[key]=value;self.assertFalse(m.evidence(p,plan)['matched'])
 def test_missing(self):
  p,plan=valid()
  for key in p:
   d=copy.deepcopy(p);del d[key];self.assertFalse(m.evidence(d,plan)['matched'],key)
 def test_different_plan(self):
  p,plan=valid();plan['firstDown']+=.001;self.assertFalse(m.evidence(p,plan)['matched'])

class SerializedPeriodTests(unittest.TestCase):
 def test_actual_foundation_round_trip(self):
  self.assertTrue(m.same_serialized_period(.016666499897837646,.01666649989783764))
 def test_only_final_bits_not_a_timing_margin(self):
  import math
  first=1/60;value=first
  for _ in range(8):value=math.nextafter(value,math.inf)
  self.assertTrue(m.same_serialized_period(first,value))
  self.assertFalse(m.same_serialized_period(first,math.nextafter(value,math.inf)))
  self.assertFalse(m.same_serialized_period(first,first+1e-12))
 def test_invalid_serialized_periods(self):
  for value in [None,'0.016',True,0,-1,.001,.1,float('nan'),float('inf')]:
   self.assertFalse(m.same_serialized_period(1/60,value))


class EndpointAlignmentTests(unittest.TestCase):
 def sample(self):
  p,plan=valid();offset=367*.04;p['targetPhaseFraction']=.45;p['alignedOffsetSeconds']=offset
  origin=p['reference']+p['period']*.45
  base=origin+math.ceil((p['selectionUptime']+6.5+offset-origin)/p['period'])*p['period']-offset-6.5
  p['base']=base;p['firstDown']=base+6.5;plan['firstDown']=p['firstDown']
  return p,plan
 def test_correct_endpoint_phase(self):
  p,plan=self.sample();self.assertTrue(m.evidence(p,plan,target_phase=.45,aligned_offset=367*.04)['matched'])
  self.assertFalse(m.evidence(p,plan,target_phase=.45)['matched'])
 def test_missing_or_changed_offset_rejected(self):
  for offset in [None,0,-1,17,float('nan'),float('inf')]:
   p,plan=self.sample();p['alignedOffsetSeconds']=offset
   self.assertFalse(m.evidence(p,plan,target_phase=.45,aligned_offset=367*.04)['matched'])
 def test_only_serialization_rounding_of_offset(self):
  first=367*.04;value=first
  for _ in range(8):value=math.nextafter(value,math.inf)
  self.assertTrue(m.same_serialized_offset(first,value))
  self.assertFalse(m.same_serialized_offset(first,math.nextafter(value,math.inf)))
 def test_predeclared_phase_override(self):
  p,plan=self.sample();p.update(targetPhaseFraction=.35,phaseSelectionSchema=1,phaseOverrideRequested=True)
  offset=367*.04;origin=p['reference']+p['period']*.35
  p['base']=origin+math.ceil((p['selectionUptime']+6.5+offset-origin)/p['period'])*p['period']-offset-6.5
  p['firstDown']=plan['firstDown']=p['base']+6.5
  self.assertTrue(m.evidence(p,plan,target_phase=.35,aligned_offset=offset)['matched'])
  self.assertFalse(m.evidence(p,plan,target_phase=.45,aligned_offset=offset)['matched'])
  for key,value in [('phaseSelectionSchema',None),('phaseSelectionSchema',2),('phaseOverrideRequested',None),('phaseOverrideRequested',False)]:
   wrong=copy.deepcopy(p);wrong[key]=value
   self.assertFalse(m.evidence(wrong,plan,target_phase=.35,aligned_offset=offset)['matched'])

if __name__=='__main__':unittest.main()
