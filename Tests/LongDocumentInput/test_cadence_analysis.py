from pathlib import Path
import importlib.util,copy,unittest
spec=importlib.util.spec_from_file_location('cadence',Path(__file__).with_name('cadence_analysis.py'));m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
def dataset():
 rows=[]
 for build in [270,274]:
  for cross in ['forward','reverse']:
   for repeat in range(3):
    for on in [False,True]:
     used=2.0+0.2*on+(.001*repeat if build==274 else 0)
     rows.append(dict(plannedInputSeconds=8.5,build=build,cross=cross,repeat=repeat,on=on,inputMatched=True,clockMatched=True,cadenceMatched=True,captureFiles=0,timingEvidenceMatched=True,phaseMs=[1.0]*368,holdsMs=[3.0]*368,gapsMs=[20.0]*367,meanGapMs=20.0,p95GapMs=20.0,input=dict(cpuSeconds=used,cpuPercent=used/8.5*100,writtenBytesDelta=0),idle=dict(cpuSeconds=.5,cpuPercent=10.0,writtenBytesDelta=0),metrics=dict(postToHandledMs=[2.0]*368),verificationMs=10))
 return rows
def trial(gap=.02):
 posts=[6.501+i*gap for i in range(368)]
 sender=dict(downSequenceUptime=posts,upSequenceUptime=[p+.003 for p in posts],plannedDownUptime=[6.5+i*gap for i in range(368)],controlledCadence=True,postedDowns=368,postedUps=368,finishedUptime=posts[-1]+.004)
 sender.update(edgeTiming=[dict(guardBegan=p-.0001,guardEnded=p-.00002,preparedAt=p-.00001,postedAt=p,down=down,modifier=False) for i,p0 in enumerate(posts) for down,p in [(True,p0),(False,p0+.003)]],waitTiming=[dict(target=6.5+i*gap,began=p-.001,ended=p-.0002) for i,p in enumerate(posts)],senderCPUSeconds=.1)
 row=dict(sender=sender,receiverOriginalReceiptTimes=[p+.001 for p in posts],receiverOriginalHandledTimes=[p+.002 for p in posts],receiverStages=dict(captureMode=1,axMeasured=False,windowClipped=False,clipped=False,intervals=[dict(kind=1,ordinal=i+1,began=p+.0005,ended=p+.003) for i,p in enumerate(posts)]),passed=True,wholeUTF16Exact=True,selectionMatched=True,sourceMatched=True,originalKeyDowns=368,repairKeyDowns=0,receiverTimingClipped=False,productMonitoringBefore=dict(allExpectedTapsActive=True),productMonitoringAfter=dict(allExpectedTapsActive=True),confirmAfterLastPostMs=10)
 def point(t,c):return dict(time=t,readBegan=t-.00001,readEnded=t+.00001,cpuSeconds=c,readBytes=0,writtenBytes=0,logicalWrites=0,wakeups=0)
 cpu=dict(plan=dict(keyCount=368,gap=gap,firstDown=6.5,idleStart=1,inputStart=6,end=14.5 if gap==.02 else 22),idleStart=point(1,1),inputStart=point(6,1.5),end=point(14.5 if gap==.02 else 22,3.5),sameProcess=True)
 return row,cpu
class T(unittest.TestCase):
 def test_profiling_excluded(self):
  r,c=trial();r['receiverStages']['captureMode']=2;r['receiverStages']['axMeasured']=True
  with self.assertRaises(AssertionError):m.assess_trial(r,c)
 def test_clipped_window_excluded(self):
  r,c=trial();r['receiverStages']['windowClipped']=True
  with self.assertRaises(AssertionError):m.assess_trial(r,c)
 def test_clipped_auxiliary_not_silent(self):
  r,c=trial();r['receiverStages']['clipped']=True
  with self.assertRaises(AssertionError):m.assess_trial(r,c)
 def test_40ms_trial(self):
  v=m.assess_trial(*trial(.04));self.assertTrue(v['clockMatched'] and v['cadenceMatched'] and v['inputMatched'] and v['timingEvidenceMatched']);self.assertEqual(v['plannedInputSeconds'],16)
 def test_mixed_duration_rejected(self):
  d=dataset();d[0]['plannedInputSeconds']=16
  with self.assertRaises(AssertionError):m.assess_all(d)
 def test_40ms_window(self):
  d=dataset()
  for r in d:r['plannedInputSeconds']=16;r['meanGapMs']=40;r['input']['cpuPercent']=r['input']['cpuSeconds']/16*100
  self.assertTrue(m.assess_all(d)['passed'])
 def test_timing_evidence_positive(self):self.assertTrue(m.timing_evidence(trial()[0]['sender'])['matched'])
 def test_timing_evidence_missing(self):
  r,_=trial();r['sender']['edgeTiming']=[];self.assertFalse(m.timing_evidence(r['sender'])['matched'])
 def test_timing_evidence_guard_after_post(self):
  r,_=trial();e=r['sender']['edgeTiming'][0];e['guardEnded']=e['postedAt']+.001;self.assertFalse(m.timing_evidence(r['sender'])['matched'])
 def test_timing_evidence_wait_after_guard(self):
  r,_=trial();r['sender']['waitTiming'][0]['ended']+=.001;self.assertFalse(m.timing_evidence(r['sender'])['matched'])
 def test_timing_evidence_fake_post(self):
  r,_=trial();r['sender']['edgeTiming'][0]['postedAt']+=.0001;self.assertFalse(m.timing_evidence(r['sender'])['matched'])
 def test_timing_evidence_no_up(self):
  r,_=trial();r['sender']['edgeTiming'].pop();self.assertFalse(m.timing_evidence(r['sender'])['matched'])
 def test_all_rejects_missing_timing(self):
  d=dataset();d[0]['timingEvidenceMatched']=False;self.assertFalse(m.assess_all(d)['passed'])
 def test_trial_positive(self):
  v=m.assess_trial(*trial());self.assertTrue(v['inputMatched'] and v['clockMatched'] and v['cadenceMatched']);self.assertAlmostEqual(v['input']['cpuSeconds'],2)
 def test_trial_boundary_late(self):
  r,c=trial();c['end']['time']+=.01;self.assertFalse(m.assess_trial(r,c)['clockMatched'])
 def test_trial_count_mismatch(self):
  r,c=trial();r['sender']['downSequenceUptime'].pop()
  with self.assertRaises(AssertionError):m.assess_trial(r,c)
 def test_trial_not_all_keys_inside(self):
  r,c=trial();c['end']['time']=7;self.assertFalse(m.assess_trial(r,c)['clockMatched'])
 def test_trial_wrong_plan(self):
  r,c=trial();r['sender']['plannedDownUptime'][3]+=.01;self.assertFalse(m.assess_trial(r,c)['cadenceMatched'])
 def test_positive(self):self.assertTrue(m.assess_all(dataset())['passed'])
 def test_extra_cpu(self):
  d=dataset()
  for r in d:
   if r['build']==274 and r['on']:r['input']['cpuSeconds']+=.1;r['input']['cpuPercent']+=.1/8.5*100
  self.assertFalse(m.assess_all(d)['checks']['extraDiagnosticCPUUpper95Within05PP'])
 def test_uncertainty_not_mean_only(self):
  v=m.contrast([-.1,.1,-.1,.1,-.1,.1]);self.assertAlmostEqual(v['mean'],0);self.assertGreater(v['upper95'],.0425)
 def test_cadence(self):
  d=dataset();d[-1]['phaseMs'][20]=20
  self.assertFalse(m.assess_all(d)['checks']['cadencePairs'])
 def test_clock(self):
  d=dataset();d[0]['clockMatched']=False;self.assertFalse(m.assess_all(d)['checks']['fixedWindows'])
 def test_input_failure(self):
  d=dataset();d[0]['inputMatched']=False;self.assertFalse(m.assess_all(d)['checks']['exactInput'])
 def test_capture(self):
  d=dataset();d[0]['captureFiles']=1;self.assertFalse(m.assess_all(d)['checks']['noOrdinaryCaptures'])
 def test_latency(self):
  d=dataset();d[-1]['metrics']['postToHandledMs']=[100]*368;self.assertFalse(m.assess_all(d)['checks']['latency'])
 def test_fixed_count(self):
  with self.assertRaises(AssertionError):m.assess_all(dataset()[:-1])
if __name__=='__main__':unittest.main()
