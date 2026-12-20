import Foundation
import Darwin

// Real monotonic-clock exercise. No AppKit, AX, TIS, event creation or posting.
struct ClockRun:Codable {
    let precise:Bool,count:Int
    let wakeErrorsMs,guardTimesMs,phasesMs,gapsMs:[Double]
    let cpuSeconds:Double
    let passed:Bool
}
func run(_ precise:Bool,gap:Double)->ClockRun {
    let old=qos_class_self()
    if precise{precondition(pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0)==0)}
    defer{_ = pthread_set_qos_class_self_np(old,0)}
    let plan=LongCadencePlan.make(now:ProcessInfo.processInfo.systemUptime-6.4,gap:gap),cpu=clockCPU()
    var wakes:[Double]=[],guards:[Double]=[],phases:[Double]=[],posts:[Double]=[]
    for i in 0..<368 {
        let scheduled=plan.firstDown+Double(i)*plan.gap
        let target=plan.due(i,last:posts.last)
        if precise{precondition(LongDeadlineWait.wait(until:target))}
        else{Thread.sleep(forTimeInterval:max(0,target-ProcessInfo.processInfo.systemUptime))}
        wakes.append((ProcessInfo.processInfo.systemUptime-target)*1000)
        let v=LongGuardedEdge.perform(now:{ProcessInfo.processInfo.systemUptime},validate:{
            // Synthetic bounded guard work with real clock. No OS validation
            // is pretended; actual safety guards require a separate fixture.
            let end=ProcessInfo.processInfo.systemUptime+0.0002+Double(i%5)*0.00002
            while ProcessInfo.processInfo.systemUptime<end {}
            return true
        },prepare:{1},post:{_,at in posts.append(at)},down:true,modifier:false)!
        guards.append((v.guardEnded-v.guardBegan)*1000);phases.append((v.postedAt-scheduled)*1000)
        if precise{precondition(LongDeadlineWait.wait(until:ProcessInfo.processInfo.systemUptime+0.002))}
        else{Thread.sleep(forTimeInterval:0.002)}
    }
    let gaps=zip(posts,posts.dropFirst()).map{($1-$0)*1000}
    let mean=gaps.reduce(0,+)/Double(gaps.count)
    return .init(precise:precise,count:posts.count,wakeErrorsMs:wakes,guardTimesMs:guards,phasesMs:phases,gapsMs:gaps,cpuSeconds:clockCPU()-cpu,passed:posts.count==368 && abs(mean-gap*1000)<=0.03 && gaps.min()!>=gap*750-0.2 && phases.min()!>=(-0.05) && phases.max()!<=12)
}
let gap=CommandLine.arguments.dropFirst().first=="--40ms" ? 0.04:0.02
let values=[run(false,gap:gap),run(true,gap:gap),run(true,gap:gap),run(true,gap:gap)]
let data=try JSONEncoder().encode(values);print(String(data:data,encoding:.utf8)!)
// The old timer is a descriptive control; do not require it to fail.
exit(values.filter{$0.precise}.allSatisfy{$0.passed} ? 0:1)
