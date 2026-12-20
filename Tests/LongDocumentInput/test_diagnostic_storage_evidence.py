import copy,unittest
import diagnostic_storage_evidence as m
class StorageEvidence(unittest.TestCase):
 def sample(self):return dict(directory='/synthetic',device=1,inode=2,statusName='.storage-synthetic.status',ownershipValidated=True,status=dict(attempts=10,saved=8,limited=0,retired=0,unavailable=2,encodingFailures=0))
 def test_no_attempts(self):
  a=self.sample();self.assertTrue(m.compare(a,a)['noCaptureAttempts'])
 def test_failed_capture_without_new_file_is_still_cost(self):
  a=self.sample();z=copy.deepcopy(a);z['status']['attempts']+=1;z['status']['unavailable']+=1
  r=m.compare(a,z);self.assertTrue(r['matched']);self.assertFalse(r['noCaptureAttempts']);self.assertEqual(r['deltas']['saved'],0)
 def test_all_attempt_outcomes_rejected(self):
  for k in m.COUNTERS[1:]:
   a=self.sample();z=copy.deepcopy(a);z['status']['attempts']+=1;z['status'][k]+=1;self.assertFalse(m.compare(a,z)['noCaptureAttempts'],k)
 def test_changed_store_or_invalid_ownership_rejected(self):
  for k,v in [('directory','/other'),('inode',3),('statusName','other'),('ownershipValidated',False)]:
   a=self.sample();z=copy.deepcopy(a);z[k]=v;self.assertFalse(m.compare(a,z)['matched'])
 def test_counter_reset_rejected(self):
  a=self.sample();z=copy.deepcopy(a);z['status']['attempts']=0;self.assertFalse(m.compare(a,z)['matched'])
