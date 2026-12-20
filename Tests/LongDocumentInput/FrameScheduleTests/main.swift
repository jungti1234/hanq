import Foundation
@main enum FrameScheduleTests {
 static func main(){
  var checks=0
  func check(_ value:Bool){checks+=1;precondition(value)}
  for endAnchored in [false,true] {
  for hz in [25.0,50,59.94,60,75,90,120,144,240] {
   let schedule=LongFrameSchedule.make(firstDown:100,period:1/hz,endAnchored:endAnchored)!
   check(schedule.targets.count==368 && schedule.targets[0]==100)
   check(abs((schedule.targets.last!-100)/367-0.04)<=0.00003)
   for i in 1..<368 {
    let target=schedule.targets[i]
    check(target-schedule.targets[i-1]>=0.03-1e-9)
    let reference=endAnchored ? schedule.targets.last!:100
    check(abs((target-reference)*hz-((target-reference)*hz).rounded())<1e-9)
    check(schedule.due(i,last:schedule.targets[i-1])==target)
    check(abs(schedule.due(i,last:target+1)!-(target+1.03))<1e-9)
   }
   check(schedule.due(0,last:nil)==100)
   check(schedule.due(-1,last:nil)==nil && schedule.due(368,last:100)==nil)
   check(schedule.due(0,last:100)==nil && schedule.due(1,last:nil)==nil)
   check(schedule.due(1,last:Double.nan)==nil && schedule.due(1,last:-1)==nil)
  }
  }
  let encoded=14.68;var moved=encoded
  for _ in 0..<8{moved=moved.nextUp}
  check(LongFrameSchedule.sameEncodedValue(encoded,moved))
  check(!LongFrameSchedule.sameEncodedValue(encoded,moved.nextUp))
  check(!LongFrameSchedule.sameEncodedValue(encoded,Double.nan))
  check(!LongFrameSchedule.sameEncodedValue(encoded,Double.infinity))
  let thirty=LongFrameSchedule.make(firstDown:100,period:1.0/30,endAnchored:true)!
  check(abs(thirty.targets.last!-thirty.targets[0]-LongFrameSchedule.activeSeconds)<1e-8)
  for period in [0,-1,0.003,0.025,0.05,0.1,Double.nan,Double.infinity]{check(LongFrameSchedule.make(firstDown:100,period:period)==nil)}
  for first in [-1,0,Double.nan,Double.infinity,Double.greatestFiniteMagnitude]{check(LongFrameSchedule.make(firstDown:first,period:1/60)==nil)}
  for delay in [0.0,0.016,0.032] {
   let schedule=LongFrameSchedule.make(firstDown:100,period:1.0/60,endAnchored:true,tracksActualStart:true)!
   let first=100+delay+0.001
   var prior=first
   for i in 1..<368 {
    let due=schedule.due(i,last:prior,actualFirst:first)!
    check(due>=prior+0.03-1e-9)
    if i<367{check(due==max(schedule.targets[i],prior+0.03))}
    prior=due+0.001
   }
   check(abs((prior-first)/367*1000-40)<0.03)
   check(abs(schedule.due(367,last:first+14,actualFirst:first)!-first-LongFrameSchedule.activeSeconds)<1e-8)
   check(schedule.due(367,last:first+15,actualFirst:nil)==nil)
   check(schedule.due(367,last:first-1,actualFirst:first)==nil)
   check(schedule.due(367,last:first+15,actualFirst:first)==first+15.03)
  }
  check(LongFrameSchedule.make(firstDown:100,period:1.0/60,tracksActualStart:true)==nil)
  for count in [368,1472] {
   let p=LongCadencePlan.make(now:100,gap:0.04,keyCount:count)
   check(p.valid && p.keyCount==count && p.inputSeconds==(count==368 ? 16:64))
   check(abs(p.end-p.inputStart-p.inputSeconds)<1e-8)
   for hz in [30.0,50,59.94,60,75,90,120,144,240] {
    let q=LongFrameSchedule.make(firstDown:100,period:1/hz,endAnchored:true,tracksActualStart:true,keyCount:count)!
    check(q.targets.count==count && q.targets.last! < p.end)
    check(abs(q.targets.last!-q.targets[0]-Double(count-1)*0.04)<1e-8)
    let first=100.032
    var last=first
    for index in 1..<count {
     let target=q.due(index,last:last,actualFirst:first)!
     check(target>=last+0.03-1e-9)
     if index==count-1{check(abs(target-first-Double(count-1)*0.04)<1e-8)}
     last=target+0.0002
    }
    check(q.due(count,last:last,actualFirst:first)==nil)
   }
  }
  for count in [-1,0,367,369,1471,1473,1501] {
   check(!LongCadencePlan.make(now:100,gap:0.04,keyCount:count).valid)
   check(LongFrameSchedule.make(firstDown:100,period:1/60,keyCount:count)==nil)
  }
  check(!LongCadencePlan.make(now:100,gap:0.02,keyCount:1472).valid)
  print("PASS \(checks) predetermined frame targets, average rate, whole cycles, anti-burst and invalid timing; no AX/keys/source actions")
 }
}
