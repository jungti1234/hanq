import itertools,random,statistics,math,unittest
import cpu_bounds as m

class Bounds(unittest.TestCase):
 def test_monotone_truth_enclosed(self):
  rng=random.Random(274)
  for _ in range(1000):
   rates=[rng.random()*2 for _ in range(100)]
   def true(t):
    i=min(99,int(t));return sum(rates[:i])+rates[i]*(t-i)
   points=[dict(readBegan=t-.001,readEnded=t+.001,cpuSeconds=true(t)) for t in range(100)]
   a,z=sorted(rng.sample(range(1,98),2));a+=.2;z+=.8
   v=m.window(points,a,z);truth=true(z)-true(a)
   self.assertLessEqual(v['lower'],truth);self.assertGreaterEqual(v['upper'],truth)
 def test_late_boundary_is_interval_not_fake(self):
  p=[dict(readBegan=t,readEnded=t+.00001,cpuSeconds=t*.3) for t in [0,.999,1.006,1.999,2.006,3]]
  v=m.window(p,1,2);self.assertLessEqual(v['lower'],.3);self.assertGreaterEqual(v['upper'],.3)
  self.assertGreater(v['upper']-v['lower'],0)
 def test_missing_boundary_rejected(self):
  with self.assertRaises(AssertionError):m.bracket([dict(readBegan=2,readEnded=3,cpuSeconds=1)],1)
 def test_counter_decrease_rejected(self):
  with self.assertRaises(AssertionError):m.bracket([dict(readBegan=0,readEnded=1,cpuSeconds=2),dict(readBegan=2,readEnded=3,cpuSeconds=1)],1.5)
 def test_overlapping_reads_rejected(self):
  with self.assertRaises(AssertionError):m.bracket([dict(readBegan=0,readEnded=2,cpuSeconds=1),dict(readBegan=1,readEnded=3,cpuSeconds=2)],1.5)
 def test_all_error_vertices_enclosed(self):
  rng=random.Random(270)
  for _ in range(100):
   intervals=[]
   for _ in range(6):
    x=rng.uniform(-1,1);d=rng.random()*.1;intervals.append(dict(lower=x-d,upper=x+d))
   upper=m.upper95(intervals)['conservativeUpper95']
   for bits in itertools.product([0,1],repeat=6):
    values=[p['upper' if b else 'lower'] for p,b in zip(intervals,bits)]
    actual=statistics.mean(values)+2.016*statistics.stdev(values)/math.sqrt(6)
    self.assertLessEqual(actual,upper+1e-12)
 def test_zero_width_matches_standard(self):
  values=[.01,.02,.015,.03,-.01,.005];v=m.upper95([dict(lower=x,upper=x) for x in values])
  self.assertEqual(v['measurementAllowance'],0)
  self.assertAlmostEqual(v['conservativeUpper95'],statistics.mean(values)+2.016*statistics.stdev(values)/math.sqrt(6))
 def test_interval_contrast(self):
  p=[dict(lower=x,upper=x+.1) for x in [1,2,3,4]];v=m.diagnostic_contrast(*p)
  for bits in itertools.product([0,1],repeat=4):
   x=[p[i]['upper' if bits[i] else 'lower'] for i in range(4)];d=x[3]-x[2]-x[1]+x[0]
   self.assertLessEqual(v['lower'],d+1e-12);self.assertGreaterEqual(v['upper'],d-1e-12)
 def test_rate_and_old_status_separate(self):
  planned=[1+i*.04 for i in range(368)];posts=[t+.001 for t in planned];posts[8]+=.013;posts[9]+=.004
  v=m.cadence(posts,planned);self.assertTrue(v['rateMatched']);self.assertFalse(v['legacy12msMatched'])
 def test_crossing_slot_rejected(self):
  planned=[1+i*.04 for i in range(368)];posts=[t+.001 for t in planned];posts[8]+=.04
  self.assertFalse(m.cadence(posts,planned)['rateMatched'])
 def test_distribution_difference_rejected(self):
  planned=[1+i*.04 for i in range(368)];a=m.cadence([t+.001 for t in planned],planned)
  z=m.cadence([t+(.001 if i%2 else .006) for i,t in enumerate(planned)],planned)
  self.assertFalse(m.pair(a,z,[3]*368,[3]*368)['passed'])
 def test_identical_rate_distribution_passes(self):
  planned=[1+i*.04 for i in range(368)];a=m.cadence([t+.001 for t in planned],planned)
  self.assertTrue(m.pair(a,a,[3]*368,[3]*368)['passed'])
 def test_same_distribution_reordered_keys_rejected(self):
  planned=[1+i*.04 for i in range(368)]
  a=m.cadence([t+(.001 if i%2 else .005) for i,t in enumerate(planned)],planned)
  z=m.cadence([t+(.005 if i%2 else .001) for i,t in enumerate(planned)],planned)
  self.assertFalse(m.pair(a,z,[3]*368,[3]*368)['passed'])
 def test_nonfinite_counter_rejected(self):
  with self.assertRaises(AssertionError):m.bracket([dict(readBegan=0,readEnded=1,cpuSeconds=float('nan'))],.5)
 def test_invalid_hold_rejected(self):
  planned=[1+i*.04 for i in range(368)];a=m.cadence([t+.001 for t in planned],planned)
  with self.assertRaises(AssertionError):m.pair(a,a,[-1]*368,[3]*368)

if __name__=='__main__':unittest.main()
