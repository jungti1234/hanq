import copy,unittest
import transit_profile_analysis as m
class Linking(unittest.TestCase):
 def fixture(self,tagged=True):
  n=368;posts=[100+i*.04 for i in range(n)];ids=list(range(1,n+1));tags=[0x4852000000000000+i if tagged else 0 for i in ids];points=[]
  for i,t in enumerate(posts):
   for stage in range(5):points.append(dict(location=stage,eventTimestamp=ids[i] if stage<2 or not tagged else ids[i]+10000,eventTag=tags[i] if stage>0 else 0,observedUptime=t+.001*(stage+1),sourcePID=7))
  row=dict(sender=dict(downSequenceUptime=posts,originalEventTimestamps=ids),receiverOriginalEventTimestamps=[i+10000 if tagged else i for i in ids],receiverOriginalEventTags=tags,receiverOriginalReceiptTimes=[t+.007 for t in posts],receiverOriginalHandledTimes=[t+.009 for t in posts],receiverStages=dict(intervals=[dict(kind=1,ordinal=i+1,began=t+.006) for i,t in enumerate(posts)]))
  profile=dict(points=points,modifiesEvents=False,keysPosted=0,sourceChanges=0,actualTextStored=False,producerIdentityValid=True,allOwnTapsEnabled=True,disabled=0,clipped=False)
  return row,profile
 def test_real_identity_not_ordinal_guess(self):
  for tagged in [True,False]:self.assertTrue(m.analyze(*self.fixture(tagged))['linkedAll'])
 def test_changed_or_duplicate_event_refuses_link(self):
  for duplicate in [False,True]:
   r,p=self.fixture()
   if duplicate:p['points'].append(copy.deepcopy(p['points'][0]))
   else:r['receiverOriginalEventTags'][0]+=1
   self.assertFalse(m.analyze(r,p)['linkedAll'])
 def test_negative_notification_jitter_is_retained(self):
  r,p=self.fixture();p['points'][1]['observedUptime']=p['points'][0]['observedUptime']-.001
  result=m.analyze(r,p);self.assertTrue(result['linkedAll']);self.assertGreater(result['negativeNotificationSpans'],0);self.assertLess(result['stages']['HIDObservers']['minimum'],0)
 def test_disabled_or_clipped_is_not_complete(self):
  for k,v in [('disabled',1),('clipped',True),('producerIdentityValid',False),('allOwnTapsEnabled',False)]:
   r,p=self.fixture();p[k]=v;self.assertFalse(m.analyze(r,p)['linkedAll'])
 def os_fixture(self):
  r,p=self.fixture();p['producerPID']=7
  ids=[int((t+.0002)*1e9) for t in r['sender']['downSequenceUptime']]
  for point in p['points']:point['eventTimestamp']=ids[(point['eventTag']-0x4852000000000000-1) if point['eventTag'] else p['points'].index(point)//5]
  r['receiverOriginalEventTimestamps']=ids;r['sender']['originalEventTimestamps']=[0]*368
  side=dict(runPassed=True,actualTextStored=False,edges=[dict(down=True,modifier=False,postedAt=t,postReturnedAt=t+.0001) for t in r['sender']['downSequenceUptime']])
  return r,p,side
 def test_zero_prepost_requires_unique_producer_time_association(self):
  r,p,side=self.os_fixture()
  with self.assertRaises(AssertionError):m.analyze(r,p)
  value=m.analyze(r,p,side);self.assertTrue(value['linkedAll']);self.assertIsNotNone(value['timestampAssociation'])
 def test_post_return_is_not_OS_enqueue_boundary(self):
  r,p,side=self.os_fixture();self.assertTrue(m.analyze(r,p,side)['linkedAll'])
 def test_ambiguous_foreign_late_and_inconsistent_edges_refused(self):
  for mutation in range(5):
   r,p,side=self.os_fixture()
   if mutation==0:p['points'].append(copy.deepcopy(p['points'][0]))
   if mutation==1:p['points'][0]['sourcePID']=8
   if mutation==2:p['points'][0]['eventTimestamp']=int((r['sender']['downSequenceUptime'][0]+.031)*1e9)
   if mutation==3:side['edges'][0]['postedAt']+=.001
   if mutation==4:p['points'][0]['eventTimestamp']=p['points'][5]['eventTimestamp']
   with self.assertRaises(AssertionError):m.analyze(r,p,side)
