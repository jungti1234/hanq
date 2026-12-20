import Foundation
var n=0
func check(_ v:@autoclosure()->Bool){n+=1;if !v(){fatalError("cadence plan check \(n)")}}
for start in [1.0,100.0,4000000.0] {
 let p=LongCadencePlan.make(now:start);check(p.valid);check(p.keyCount==368);check(abs(p.end-p.inputStart-8.5)<1e-6)
 var last:Double?,times:[Double]=[]
 for i in 0..<p.keyCount {let due=p.due(i,last:last);let at=due+0.001;times.append(at);last=at;check(due>=p.firstDown+Double(i)*p.gap)}
 check(abs((times.last!-times.first!)-Double(p.keyCount-1)*p.gap)<1e-6)
 last=nil
 for i in 0..<p.keyCount {
  let due=p.due(i,last:last),at=due+(i==50 ? 0.04:0.001)
  if let last{check(at-last>=p.gap*0.75)}
  last=at
 }
 check(last!<p.end)
}
for gap in [0.0,0.008,0.04,Double.nan,Double.infinity] {check(!LongCadencePlan(schema:1,keyCount:368,gap:gap,idleStart:1,inputStart:6,firstDown:6.5,end:14.5).valid)}
check(!LongCadencePlan(schema:1,keyCount:367,gap:0.02,idleStart:1,inputStart:6,firstDown:6.5,end:14.5).valid)
let slow=LongCadencePlan.make(now:1,gap:0.04)
check(slow.valid);check(slow.inputSeconds==16)
var previous:Double?
for i in 0..<368 {
 let due=slow.due(i,last:previous),posted=due+(i==50 ? 0.019:0.001)
 if let previous{check(posted-previous>=0.03)}
 previous=posted
}
check(previous!<slow.end)
// Injected wait overshoot must never become an early/faked post or bypass a
// fresh guard. Neither these tests nor this helper posts any OS event.
for delay in [0.0,0.0001,0.001,0.010,0.070] {
 var time=1.0,order:[Int]=[],posted:[Double]=[]
 check(LongDeadlineWait.wait(until:1.02,now:{time+=0.00001;return time},sleepUntil:{time=max(time,$0)+delay}))
 let e=LongGuardedEdge.perform(now:{time},validate:{order.append(1);time+=0.002;return true},prepare:{order.append(2);return 7},post:{_,at in order.append(3);posted.append(at)},down:true,modifier:false)
 check(e != nil);check(order==[1,2,3]);check(posted.count==1 && posted[0]>=1.02+0.002)
 check(e!.guardEnded-e!.guardBegan>0.00199)
}
for valid in [true,false] {
 var prepared=0,posted=0
 let v=LongGuardedEdge.perform(now:{1},validate:{valid},prepare:{()->Int? in prepared+=1;return nil},post:{_,_ in posted+=1},down:true,modifier:false)
 check(v==nil);check(posted==0);check(prepared==(valid ? 1:0))
}
var sleeps=0
check(!LongDeadlineWait.wait(until:2,now:{1},sleepUntil:{_ in sleeps+=1},cancelled:{true}));check(sleeps==0)
check(!LongDeadlineWait.wait(until:Double.nan));check(!LongDeadlineWait.wait(until:Double.infinity))
for spin in [-0.001,Double.nan,0.003]{check(!LongDeadlineWait.wait(until:1,spin:spin))}
check(LongControlledKeyHold.seconds(raw:nil,controlledGap:nil)==0.002)
check(LongControlledKeyHold.seconds(raw:"25",controlledGap:0.04)==0.025)
for value in ["", "nan", "inf", "-1", "1.99", "25.01", "100"] {check(LongControlledKeyHold.seconds(raw:value,controlledGap:0.04)==nil)}
for gap:Double? in [nil,0.02,0.008] {check(LongControlledKeyHold.seconds(raw:"25",controlledGap:gap)==nil)}
for raw in ["25", "bad", "nan"] {
 let setup=LongControlledPacing.make(controlledGap:nil,rawHold:raw,requestedAnchor:true)
 check(setup != nil);check(setup!.hold==0.002);check(!setup!.explicit && !setup!.anchor)
}
let controlled=LongControlledPacing.make(controlledGap:0.04,rawHold:"25",requestedAnchor:true)
check(controlled != nil);check(controlled!.hold==0.025 && controlled!.explicit && controlled!.anchor)
check(LongControlledPacing.make(controlledGap:0.02,rawHold:"25",requestedAnchor:true)==nil)
check(LongControlledPacing.make(controlledGap:0.04,rawHold:"bad",requestedAnchor:true)==nil)
for delay in [0.001,0.025,0.060] {
 var actual:[Double]=[]
 for i in 0..<368 {
  let due=slow.due(i,last:actual.last,actualFirst:actual.first)
  let posted=due+(i==0 ? delay:0.0001)
  if let previous=actual.last{check(posted-previous>=0.03)}
  actual.append(posted)
 }
 check(abs((actual.last!-actual.first!)/367-0.04)<0.000001)
 check(actual.last!<slow.end)
}
print("PASS \(n) absolute schedule, fixed windows/count, late-guard spacing and invalid-plan checks; no OS keys/AX/source changes")
