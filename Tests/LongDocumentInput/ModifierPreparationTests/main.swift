import Foundation
var n=0
func check(_ b:Bool){n+=1;precondition(b,"modifier preparation \(n)")}
for requested in [false,true] {for gap:Double? in [nil,0.02,0.04] {for shift in [false,true] {for cmd in [false,true] {for rc in [false,true] {for ro in [false,true] {
 check(LongModifierPreparation.eligible(requested:requested,gap:gap,shift:shift,command:cmd,rightCommand:rc,rightOption:ro)==(requested && gap==0.04 && shift && !cmd && !rc && !ro))
}}}}}}
for rejected in 0...3 {
 var time=1.0,order:[Int]=[],waits=0
 let result=LongModifierPreparation.perform(target:2,now:{time},wait:{target in
  waits+=1;order.append(waits==1 ? 1:3)
  if rejected==waits{return false};time=max(time,target);return true
 },modifier:{order.append(2);time+=0.001;return rejected != 3})
 check((result != nil)==(rejected==0))
 if let result{check(order==[1,2,3]);check(abs(result.modifierWaitEnded-1.992)<1e-8);check(result.keyWaitBegan>=result.modifierWaitEnded);check(result.keyWaitEnded>=2)}
 else{check(order==(rejected==1 ? [1]:(rejected==2 ? [1,2,3]:[1,2])))}
}
var calls=0
check(LongModifierPreparation.perform(target:.nan,now:{0},wait:{_ in calls+=1;return true},modifier:{calls+=1;return true})==nil && calls==0)
print("PASS \(n) modifier eligibility, fresh-edge ordering, waits before guards, cancellation/rejection and invalid timing; no AX, keys or source actions")
