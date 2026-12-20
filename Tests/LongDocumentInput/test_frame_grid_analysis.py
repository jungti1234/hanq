import copy,math,unittest
import frame_grid_analysis as frame

class FrameGridTests(unittest.TestCase):
 def sample(self,period=1/60,end_anchored=False):
  first=100.;targets=[first+math.floor(i*.04/period+.5)*period for i in range(368)]
  if end_anchored:
   last=first+367*.04;targets=[first]+[last-math.floor((367-i)*.04/period+.5)*period for i in range(1,368)]
  posts=[t+.0002 for t in targets];ups=[p+.0252 for p in posts]
  sender=dict(frameGridRequested=True,frameGridEnabled=True,frameGridEndRequested=end_anchored,frameGridEndEnabled=end_anchored,phaseGridRequested=False,actualAnchorEnabled=False,explicitKeyHold=True,keyHoldMinimumSeconds=.025,frameGridPeriod=period,framePlannedDownUptime=list(targets),scheduledDownUptime=list(targets),downSequenceUptime=posts,upSequenceUptime=ups,waitTiming=[dict(target=t) for t in targets],edgeTiming=[dict(down=False,modifier=False,guardBegan=p+.025) for p in posts])
  return sender,dict(firstDown=first,gap=.04,keyCount=368)
 def test_supported_periods(self):
  for hz in [25,50,59.94,60,75,90,120,144,240]:
   s,p=self.sample(1/hz);self.assertTrue(frame.evidence(s,p)['matched'],hz)
 def test_unsupported_period_or_plan(self):
  for period in [0,-1,.003,.025,.05,.1,float('nan'),float('inf')]:
   s,p=self.sample();s['frameGridPeriod']=period;self.assertFalse(frame.evidence(s,p)['matched'])
  for k,v in [('gap',.02),('keyCount',367),('firstDown',float('nan'))]:
   s,p=self.sample();p[k]=v;self.assertFalse(frame.evidence(s,p)['matched'])
 def test_exact_opt_in_and_hold(self):
  for k,v in [('frameGridRequested',False),('frameGridEnabled',False),('phaseGridRequested',True),('actualAnchorEnabled',True),('explicitKeyHold',False),('keyHoldMinimumSeconds',.002)]:
   s,p=self.sample();s[k]=v;self.assertFalse(frame.evidence(s,p)['matched'],k)
 def test_prescribed_targets_and_fresh_up_guard(self):
  for field in ['framePlannedDownUptime','scheduledDownUptime','downSequenceUptime','upSequenceUptime']:
   s,p=self.sample();s[field]=s[field][:-1];self.assertFalse(frame.evidence(s,p)['matched'],field)
  s,p=self.sample();s['framePlannedDownUptime'][4]+=.001;self.assertFalse(frame.evidence(s,p)['matched'])
  s,p=self.sample();s['scheduledDownUptime'][4]+=.001;self.assertFalse(frame.evidence(s,p)['matched'])
  s,p=self.sample();s['waitTiming'][4]['target']+=.001;self.assertFalse(frame.evidence(s,p)['matched'])
  s,p=self.sample();s['upSequenceUptime'][4]=s['downSequenceUptime'][4]+.024;self.assertFalse(frame.evidence(s,p)['matched'])
  s,p=self.sample();s['edgeTiming'][4]['guardBegan']=s['downSequenceUptime'][4]+.024;self.assertFalse(frame.evidence(s,p)['matched'])
 def test_late_response_never_shifts_following_grid(self):
  s,p=self.sample();s['downSequenceUptime'][2]=s['framePlannedDownUptime'][2]+.02
  s['upSequenceUptime'][2]=s['downSequenceUptime'][2]+.0252
  s['edgeTiming'][2]['guardBegan']=s['downSequenceUptime'][2]+.025
  # Minimum spacing delays only key3; key4 returns to its prescribed target.
  s['scheduledDownUptime'][3]=s['downSequenceUptime'][2]+.03;s['waitTiming'][3]['target']=s['scheduledDownUptime'][3]
  s['downSequenceUptime'][3]=s['scheduledDownUptime'][3]+.0002;s['upSequenceUptime'][3]=s['downSequenceUptime'][3]+.0252;s['edgeTiming'][3]['guardBegan']=s['downSequenceUptime'][3]+.025
  self.assertTrue(frame.evidence(s,p)['matched'])
  bad=copy.deepcopy(s);bad['scheduledDownUptime'][4]+=.001;bad['waitTiming'][4]['target']+=.001
  self.assertFalse(frame.evidence(bad,p)['matched'])


# End-to-end analysis uses the same complete body/caret/source/CPU/timestamp
# model as the existing protocol tests; only the prescribed timing changes.
def complete_frame_sample(end_anchored=False):
 from test_verified_transport_analysis import observed
 r,c,w=observed();s=r['sender'];period=1/60
 targets=[c['plan']['firstDown']+math.floor(i*.04/period+.5)*period for i in range(368)]
 if end_anchored:
  last=c['plan']['firstDown']+367*.04;targets=[c['plan']['firstDown']]+[last-math.floor((367-i)*.04/period+.5)*period for i in range(1,368)]
 delta=[z-a for a,z in zip(s['scheduledDownUptime'],targets)]
 for key in ['downSequenceUptime','upSequenceUptime']:
  s[key]=[a+d for a,d in zip(s[key],delta)]
 for i,v in enumerate(s['waitTiming']):
  for key in ['target','began','ended']:v[key]+=delta[i]
 for down in [False,True]:
  edges=[e for e in s['edgeTiming'] if e['down']==down and not e['modifier']]
  for i,e in enumerate(edges):
   for key in ['guardBegan','guardEnded','preparedAt','postedAt']:e[key]+=delta[i]
 for key in ['receiverOriginalReceiptTimes','receiverOriginalHandledTimes']:
  r[key]=[a+d for a,d in zip(r[key],delta)]
 for v in r['receiverStages']['intervals']:
  for key in ['began','ended']:v[key]+=delta[v['ordinal']-1]
 for key in ['firstMatchUptime','lastObservationUptime']:r['receiverFinalProof'][key]+=delta[-1]
 s['finishedUptime']+=delta[-1]
 s.update(frameGridRequested=True,frameGridEnabled=True,frameGridEndRequested=end_anchored,frameGridEndEnabled=end_anchored,frameGridPeriod=period,phaseGridRequested=False,actualAnchorEnabled=False,framePlannedDownUptime=targets,scheduledDownUptime=targets)
 return r,c,w

class CompleteFrameTests(unittest.TestCase):
 def test_complete_existing_safety_and_numeric_rate(self):
  import verified_transport_analysis as verified
  r,c,w=complete_frame_sample();out=verified.assess_trial(r,c,w,pacing='frame-grid')
  for k in ['inputMatched','clockMatched','cadenceMatched','timingEvidenceMatched','directFinalProofMatched','settlingMatched']:
   self.assertTrue(out[k],k)
  self.assertEqual(out['stimulusCadence'],'frame-grid')
 def test_guard_cannot_precede_wait(self):
  import verified_transport_analysis as verified
  r,c,w=complete_frame_sample();down=[e for e in r['sender']['edgeTiming'] if e['down'] and not e['modifier']][3]
  down['guardBegan']=r['sender']['waitTiming'][3]['ended']-.001
  self.assertFalse(verified.assess_trial(r,c,w,pacing='frame-grid')['timingEvidenceMatched'])
 def test_old_pacing_never_accepts_new_schedule(self):
  import verified_transport_analysis as verified
  for pacing in ['actual-first','display-grid']:
   r,c,w=complete_frame_sample()
   with self.assertRaises(AssertionError):verified.assess_trial(r,c,w,pacing=pacing)


class EndAnchoredFrameTests(unittest.TestCase):
 def test_endpoint_span_centered_at_all_supported_periods(self):
  for hz in [25,30,50,59.94,60,75,90,120,144,240]:
   s,p=FrameGridTests().sample(1/hz,end_anchored=True)
   proof=frame.evidence(s,p,end_anchored=True)
   self.assertTrue(proof['matched'],hz)
   self.assertAlmostEqual(proof['plannedMeanGapMs'],40,places=10)
   self.assertFalse(frame.evidence(s,p)['matched'])
 def test_legacy_flags_cannot_be_reinterpreted_as_endpoint_mode(self):
  s,p=FrameGridTests().sample()
  self.assertFalse(frame.evidence(s,p,end_anchored=True)['matched'])
 def test_complete_endpoint_protocol_keeps_all_existing_gates(self):
  import verified_transport_analysis as verified
  r,c,w=complete_frame_sample(end_anchored=True)
  out=verified.assess_trial(r,c,w,pacing='frame-grid-end')
  for k in ['inputMatched','clockMatched','cadenceMatched','timingEvidenceMatched','directFinalProofMatched','settlingMatched']:self.assertTrue(out[k],k)
  self.assertAlmostEqual(out['meanGapMs'],40,places=10)
  self.assertFalse(verified.assess_trial(r,c,w,pacing='frame-grid')['timingEvidenceMatched'])
 def test_endpoint_or_recorded_grid_change_rejected(self):
  for index in [0,1,367]:
   s,p=FrameGridTests().sample(end_anchored=True);s['framePlannedDownUptime'][index]+=.001
   self.assertFalse(frame.evidence(s,p,end_anchored=True)['matched'])



def complete_actual_endpoint_sample(injected=False):
 r,c,w=complete_frame_sample(end_anchored=True);s=r['sender'];old=list(s['downSequenceUptime']);posts=[];dues=[]
 for i in range(368):
  if i==0:due=s['framePlannedDownUptime'][0]+(.032 if injected else 0)
  else:due=max(posts[0]+367*.04 if i==367 else s['framePlannedDownUptime'][i],posts[-1]+.03)
  dues.append(due);posts.append(due+.001)
 delta=[z-a for a,z in zip(old,posts)]
 for key in ['downSequenceUptime','upSequenceUptime']:s[key]=[a+d for a,d in zip(s[key],delta)]
 for i,v in enumerate(s['waitTiming']):
  for key in ['target','began','ended']:v[key]+=delta[i]
 for down in [False,True]:
  edges=[e for e in s['edgeTiming'] if e['down']==down and not e['modifier']]
  for i,e in enumerate(edges):
   for key in ['guardBegan','guardEnded','preparedAt','postedAt']:e[key]+=delta[i]
 for key in ['receiverOriginalReceiptTimes','receiverOriginalHandledTimes']:r[key]=[a+d for a,d in zip(r[key],delta)]
 for v in r['receiverStages']['intervals']:
  for key in ['began','ended']:v[key]+=delta[v['ordinal']-1]
 for key in ['firstMatchUptime','lastObservationUptime']:r['receiverFinalProof'][key]+=delta[-1]
 s['finishedUptime']+=delta[-1]
 s.update(actualEndRequested=True,actualEndEnabled=True,firstDelayInjected32ms=injected,scheduledDownUptime=dues)
 return r,c,w

class ActualEndpointTests(unittest.TestCase):
 def test_late_first_start_keeps_real_rate_and_all_existing_evidence(self):
  import verified_transport_analysis as verified
  for delayed in [False,True]:
   r,c,w=complete_actual_endpoint_sample(delayed);out=verified.assess_trial(r,c,w,pacing='frame-grid-actual-end')
   for k in ['inputMatched','clockMatched','cadenceMatched','timingEvidenceMatched','directFinalProofMatched','settlingMatched']:self.assertTrue(out[k],(delayed,k))
   self.assertEqual(out['firstDelayInjected32ms'],delayed)
   self.assertAlmostEqual(out['meanGapMs'],40+.001/367*1000,places=8)
 def test_fixed_endpoint_mode_does_not_accept_new_reference(self):
  import verified_transport_analysis as verified
  r,c,w=complete_actual_endpoint_sample(True)
  self.assertFalse(verified.assess_trial(r,c,w,pacing='frame-grid-end')['timingEvidenceMatched'])
 def test_actual_first_timestamp_must_match_final_target(self):
  r,c,w=complete_actual_endpoint_sample();r['sender']['scheduledDownUptime'][-1]+=.001
  self.assertFalse(frame.evidence(r['sender'],c['plan'],end_anchored=True,actual_end=True)['matched'])
 def test_false_delay_metadata_rejected(self):
  r,c,w=complete_actual_endpoint_sample(True);r['sender']['firstDelayInjected32ms']=False
  self.assertFalse(frame.evidence(r['sender'],c['plan'],end_anchored=True,actual_end=True)['matched'])
 def test_disabled_or_mixed_options_rejected(self):
  for key in ['actualEndRequested','actualEndEnabled','frameGridEndRequested','frameGridEndEnabled']:
   r,c,w=complete_actual_endpoint_sample();r['sender'][key]=False
   self.assertFalse(frame.evidence(r['sender'],c['plan'],end_anchored=True,actual_end=True)['matched'])

if __name__=='__main__':unittest.main()
