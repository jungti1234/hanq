import Foundation
var n=0
func check(_ b:Bool){n+=1;precondition(b,"guard profile \(n)")}
for enabled in [false,true] {
 var time=0.0,calls=0
 let p=LongGuardProfile(enabled:enabled,capacity:2,now:{time+=0.001;return time})
 for i in 0..<6 {let v=p.measure(i){calls+=1;return i%2==0};check(v==(i%2==0))}
 check(calls==6);check(p.samples.count==(enabled ? 2:0));check(p.clipped==enabled)
 check(p.samples.allSatisfy{$0.begin<$0.end});check((p.json["enabled"] as? Bool)==enabled)
 p.reset();check(p.samples.isEmpty && !p.clipped)
 var order:[Int]=[]
 let value=p.measure(1){order.append(1);return p.measure(2){order.append(2);return false}}
 check(!value && order==[1,2])
}
print("PASS \(n) guard profiling preserves work/results/order when disabled/full/reset/nested; no OS actions")
