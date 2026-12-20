import Foundation
var checks=0
func check(_ value:@autoclosure()->Bool){checks+=1;precondition(value(),"stage timing check \(checks)")}
for full in [false,true] {
    let trace=LongStageTiming(enabled:true,full:full);trace.start()
    // Deliberately exceed the old shared20k bound before later key events.
    for i in 0..<(LongStageTiming.auxiliaryCapacity+41500){trace.append(12,Double(i),Double(i)+0.1)}
    for key in 1...368 {
        trace.append(1,Double(key),Double(key)+0.01,key:key)
        for _ in 0..<30{trace.append(13,Double(key),Double(key)+0.1)}
    }
    let windows=trace.intervals.filter{$0.kind==1}.sorted{$0.key<$1.key}
    check(windows.count==368);check(windows.map(\.key)==Array(1...368))
    check(!trace.windowClipped);check(trace.auxiliaryClipped==full)
    check(trace.intervals.count<=LongStageTiming.windowCapacity+LongStageTiming.auxiliaryCapacity);check(trace.omittedCounts[1]==0)
    check(trace.omittedCounts[12]==(full ? 41500:0))
    check(trace.omittedCounts[13]==(full ? 11040:0))
    check(trace.json["axMeasured"] as? Bool==full)
    trace.stop();let count=trace.intervals.count;trace.append(1,1,2);check(trace.intervals.count==count)
    trace.start();check(trace.intervals.isEmpty && !trace.clipped)
    for i in 1...1600{trace.append(1,Double(i),Double(i)+1,key:i)}
    check(trace.windowClipped);check(trace.omittedCounts[1]==100)
    check(trace.intervals.filter{$0.kind==1}.count==1500)
}
let saturated=LongStageTiming(enabled:true,full:true);saturated.start()
for i in 0..<(LongStageTiming.auxiliaryCapacity+500){saturated.append(12,Double(i),Double(i)+1)}
for i in 1...1600{saturated.append(1,Double(i),Double(i)+1,key:i)}
check(saturated.intervals.count==LongStageTiming.windowCapacity+LongStageTiming.auxiliaryCapacity);check(saturated.windowClipped && saturated.auxiliaryClipped)
check(saturated.omittedCounts[12]==500 && saturated.omittedCounts[1]==100)
for enabled in [false,true] {
    for full in [false,true] {
        let trace=LongStageTiming(enabled:enabled,full:full);trace.start();var calls=0
        let result=trace.ax(12){trace.ax(13){calls+=1;return 7}}
        check(calls==1 && result==7)
        check(trace.intervals.count==(enabled && full ? 1:0))
        check(trace.axCalls[2]==(enabled && full ? 1:0))
        check(trace.axCalls[3]==(enabled && full ? 1:0))
        trace.measure(3){calls+=1};trace.measure(1){calls+=1};check(calls==3)
        check(trace.intervals.filter{$0.kind==1}.count==(enabled ? 1:0))
        check(trace.json["captureMode"] as? Int==(enabled ? (full ? 2:1):0))
    }
}
print("PASS \(checks) capacity flood/reserved368-key timeline, explicit omission, reset/stop, mode/nesting and unchanged work checks; no AX/TIS/events")
