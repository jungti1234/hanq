import Foundation
var checks=0
func check(_ value:@autoclosure()->Bool){checks+=1;if !value(){fatalError("final proof check \(checks)")}}
let p=LongFinalProof()
p.observe(at:1,handled:0,complete:false,matches:true);check(p.first==nil);check(p.clockValid)
p.observe(at:2,handled:1.9,complete:true,matches:false);check(p.first==nil)
p.observe(at:3,handled:2.9,complete:true,matches:true);check(p.first==3)
p.observe(at:4,handled:2.9,complete:true,matches:true);check(p.first==3)
p.observe(at:5,handled:2.9,complete:true,matches:false);check(p.first==nil);check(p.invalidations==1)
p.observe(at:6,handled:2.9,complete:true,matches:true);check(p.first==6)
p.observe(at:7,handled:2.9,complete:false,matches:true);check(p.first==nil);check(p.invalidations==2)
for bad in [Double.nan,Double.infinity,-1] {
 let q=LongFinalProof();q.observe(at:bad,handled:1,complete:true,matches:true)
 check(q.first==nil);check(!q.clockValid);check(JSONSerialization.isValidJSONObject(q.json))
}
for handled in [0.0,Double.nan,Double.infinity,2.0] {
 let q=LongFinalProof();q.observe(at:1,handled:handled,complete:true,matches:true)
 check(q.first==nil);check(!q.clockValid)
}
let q=LongFinalProof();q.observe(at:2,handled:1,complete:true,matches:true)
q.observe(at:1.5,handled:1,complete:true,matches:true);check(!q.clockValid);check(q.first==nil)
q.observe(at:3,handled:1,complete:true,matches:true);check(q.first==nil)
// A delayed sender JSON file cannot move a receiver proof's first equality.
let r=LongFinalProof();r.observe(at:10.012,handled:10.010,complete:true,matches:true)
r.observe(at:10.080,handled:10.010,complete:true,matches:true)
check(abs(r.first!-10.012)<1e-10);check(r.last==10.080);check(r.observations==2)
check(JSONSerialization.isValidJSONObject(r.json));check(r.json["verified"] as? Bool==true)
print("PASS \(checks) final UTF16/caret/source proof-state, invalidation and monotonic-time checks; no OS keys/AX/source actions")
