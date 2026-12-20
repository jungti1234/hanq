"""Independent fourfold stimulus: same numeric rate, CPU and latency gates."""
import copy,math,unittest
from test_frame_grid_analysis import complete_frame_sample
from test_verified_transport_analysis import dataset
import verified_transport_analysis as verified
import transport_analysis

def sample():
 r,c,w=complete_frame_sample(end_anchored=True);old=copy.deepcopy(r);s=r['sender'];o=old['sender'];n=1472;first=c['plan']['firstDown'];period=1/60;last=first+(n-1)*.04
 targets=[first]+[last-math.floor((n-1-i)*.04/period+.5)*period for i in range(1,n)]
 s.update(postedDowns=n,postedUps=n,framePlannedDownUptime=targets,scheduledDownUptime=targets,plannedDownUptime=[first+i*.04 for i in range(n)])
 for k in ['downSequenceUptime','upSequenceUptime']:s[k]=[o[k][i%368]+targets[i]-o['scheduledDownUptime'][i%368] for i in range(n)]
 s['waitTiming']=[];s['edgeTiming']=[];r['receiverStages']['intervals']=[]
 for i,t in enumerate(targets):
  j=i%368;delta=t-o['scheduledDownUptime'][j]
  wait=copy.deepcopy(o['waitTiming'][j])
  for k in ['target','began','ended']:wait[k]+=delta
  s['waitTiming'].append(wait)
  for e in o['edgeTiming'][j*2:j*2+2]:
   e=copy.deepcopy(e)
   for k in ['guardBegan','guardEnded','preparedAt','postedAt']:e[k]+=delta
   s['edgeTiming'].append(e)
  v=copy.deepcopy(old['receiverStages']['intervals'][j]);v['ordinal']=i+1
  for k in ['began','ended']:v[k]+=delta
  r['receiverStages']['intervals'].append(v)
 for k in ['receiverOriginalReceiptTimes','receiverOriginalHandledTimes']:r[k]=[old[k][i%368]+targets[i]-o['scheduledDownUptime'][i%368] for i in range(n)]
 delta=s['downSequenceUptime'][-1]-o['downSequenceUptime'][-1]
 for k in ['firstMatchUptime','lastObservationUptime']:r['receiverFinalProof'][k]+=delta
 s['finishedUptime']+=delta;r['originalKeyDowns']=n;c['plan']['keyCount']=n;c['plan']['end']=c['plan']['inputStart']+64
 start=c['plan']['inputStart'];seen=set()
 for p in c['samples']+[c[k] for k in ['idleStart','inputStart','end']]:
  if id(p) in seen:continue
  seen.add(id(p));t=p['time'];dt=3*(t-start) if t>start+.01 else 0
  for k in ['time','readBegan','readEnded']:p[k]+=dt
  p['cpuSeconds']=p['time']*.3
 return r,c,w

class LongCorpus(unittest.TestCase):
 def test_complete_amount_and_window(self):
  out=verified.assess_trial(*sample(),pacing='frame-grid-end')
  self.assertEqual(out['plannedInputSeconds'],64)
  self.assertEqual(len(out['metrics']['postToHandledMs']),1472)
  for k in ['inputMatched','clockMatched','cadenceMatched','timingEvidenceMatched','directFinalProofMatched','settlingMatched']:self.assertTrue(out[k],k)
  self.assertTrue(transport_analysis.pair(out,out)['passed'])
 def test_truncation_never_accepted(self):
  r,c,w=sample();r['receiverOriginalHandledTimes'].pop()
  with self.assertRaises(AssertionError):verified.assess_trial(r,c,w,pacing='frame-grid-end')
 def test_stale_guard_never_accepted(self):
  r,c,w=sample();r['sender']['edgeTiming'][-1]['guardBegan']-=.01
  self.assertFalse(verified.assess_trial(r,c,w,pacing='frame-grid-end')['timingEvidenceMatched'])
 def test_unsupported_amount_rejected(self):
  r,c,w=sample();c['plan']['keyCount']=1471
  with self.assertRaises(AssertionError):verified.assess_trial(r,c,w,pacing='frame-grid-end')
 def test_same_numeric_cpu_and_latency_gates(self):
  old=dataset();long=copy.deepcopy(old)
  for row in long:
   row['plannedInputSeconds']=64;row['gapsMs']=[40.]*1471
   for k in ['cpuSeconds']:row['input'][k]*=4
   for k in ['lower','upper']:row['cpuBounds']['input'][k]*=4
  a,z=verified.assess_all(old),verified.assess_all(long)
  self.assertEqual(a['checks'],z['checks'])
  self.assertAlmostEqual(a['diagnosticContrast']['upperPP'],z['diagnosticContrast']['upperPP'])
  for x,y in zip(a['groups'],z['groups']):self.assertAlmostEqual(x['inputCPUSeconds'],y['inputCPUSecondsPer368Keys'])
  for row in long:
   if row['build']==274 and row['on']:
    for k in ['lower','upper']:row['cpuBounds']['input'][k]+=.4
  self.assertFalse(verified.assess_all(long)['checks']['extraDiagnosticCPUUpper95Within05PP'])
 def test_latency_limit_not_scaled_with_amount(self):
  rows=dataset()
  for row in rows:
   row['plannedInputSeconds']=64;row['gapsMs']=[40.]*1471
   if row['build']==274:row['metrics']['postToHandledMs']=[100.]*1472
  self.assertFalse(verified.assess_all(rows)['checks']['latency'])
