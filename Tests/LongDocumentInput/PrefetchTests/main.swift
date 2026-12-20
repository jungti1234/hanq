import Foundation
var n=0
func check(_ x:Bool){n+=1;precondition(x,"prefetch \(n)")}
for cost in [0.0001,0.0003,0.002,0.009] {
 var t=1.0,calls=0,order:[Int]=[]
 let result=LongFocusPrefetch.run(target:1.04,now:{t},wait:{t=max(t,$0);return true},query:{calls+=1;t+=cost;return true},cancelled:{false})
 check(result != nil);check(calls>0 && calls<=256);check(result!.readyAt>=1.04);check(result!.queryEnded>=result!.began)
 let edge=LongGuardedEdge.perform(now:{t},validate:{order.append(1);t+=0.001;return false},prepare:{()->Int? in order.append(2);return 1},post:{_,_ in order.append(3)},down:true,modifier:false)
 check(edge==nil && order==[1])
}
for reject in [true,false] {
 var t=1.0,calls=0
 let result=LongFocusPrefetch.run(target:1.04,limit:3,now:{t},wait:{t=max(t,$0);return true},query:{calls+=1;t+=0.000001;return !reject},cancelled:{false})
 check(reject ? result==nil:result != nil);check(calls==(reject ? 1:3))
}
for budget in [0.0,-1.0,Double.nan,0.011] {
 var calls=0
 check(LongFocusPrefetch.run(target:1,budget:budget,now:{1},wait:{_ in true},query:{calls+=1;return true},cancelled:{false})==nil);check(calls==0)
}
var calls=0
check(LongFocusPrefetch.run(target:1,now:{1},wait:{_ in true},query:{calls+=1;return true},cancelled:{true})==nil);check(calls==0)
print("PASS \(n) bounded fresh prefetch/waits/cancel/reject/overshoot; final guard rejection cannot prepare/post; no OS AX/keys/source")
