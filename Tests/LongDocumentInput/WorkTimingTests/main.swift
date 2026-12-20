import Foundation
var n=0
func check(_ b:Bool){n+=1;precondition(b,"work timing \(n)")}
for enabled in [false,true] {
 var t=0.0,c=0.0,work=0,clockCalls=0
 let p=LongWorkTiming(enabled:enabled,capacity:2,observeLoop:false,now:{t+=0.001;clockCalls+=1;return t},cpu:{c+=0.0001;clockCalls+=1;return c})
 p.start()
 for k in 1...4{let v=p.measure(k%2+1){work+=1;return k};check(v==k)}
 check(work==4);check(p.spans.count==(enabled ? 2:0));check(p.clipped==enabled);check(enabled || clockCalls==0)
 check(p.spans.allSatisfy{$0.ended>=$0.began && $0.cpuSeconds != nil})
 p.stop();let before=clockCalls;p.measure(1){work+=1};check(clockCalls==before)
 p.start();check(p.spans.isEmpty && !p.clipped);p.stop()
}
let p=LongWorkTiming(enabled:true,capacity:8,observeLoop:false,minimumLoopSeconds:0)
p.start();p.append(1,began:2,ended:1,cpuBegan:0,cpuEnded:0);check(p.clipped && p.spans.isEmpty)
p.start();p.append(2,began:1,ended:2,cpuBegan:2,cpuEnded:1);check(p.spans.count==1 && p.spans[0].cpuSeconds==nil)
p.start();p.activity(.afterWaiting);p.activity(.beforeSources);p.activity(.beforeWaiting);check(p.spans.count==1 && p.spans[0].kind==3)
p.activity(.beforeWaiting);check(p.spans.count==1);p.stop()
let short=LongWorkTiming(enabled:true,capacity:1,observeLoop:false)
short.start()
for i in 0..<20{short.append(3,began:Double(i),ended:Double(i)+0.0001,cpuBegan:0,cpuEnded:0.00001)}
check(short.spans.isEmpty && !short.clipped && short.shortCounts[3]==20 && short.counts[3]==20)
check(abs(short.totalWall[3]-0.002)<0.000001 && short.invalidCPUCounts[3]==0)
short.append(3,began:30,ended:30.005,cpuBegan:0,cpuEnded:0.001)
check(short.spans.count==1 && !short.clipped)
short.append(3,began:40,ended:40.005,cpuBegan:0,cpuEnded:0.001)
check(short.clipped && short.overflowCounts[3]==1 && short.counts[3]==22)
check(LongGuardProfile.threadCPU() != nil)
print("PASS \(n) bounded separate work profiling, disabled no clock, overflow/reset/invalidCPU/loop spans; no AX, keys or source actions")
