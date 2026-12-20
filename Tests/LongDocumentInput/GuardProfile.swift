import Foundation
import Darwin

// Separate test-sender profiling only. Never caches a safety result or skips
// work, including when disabled or full. No text, key codes, AX or OS actions.
final class LongGuardProfile {
    struct Sample { let stage:Int,begin:Double,end:Double,cpuSeconds:Double? }
    static func threadCPU()->Double? {
        var t=timespec();guard clock_gettime(CLOCK_THREAD_CPUTIME_ID,&t)==0 else{return nil}
        return Double(t.tv_sec)+Double(t.tv_nsec)/1e9
    }
    let enabled:Bool,capacity:Int,scope:String
    private let now:()->Double
    private(set) var samples:[Sample]=[]
    private(set) var clipped=false
    init(enabled:Bool,capacity:Int=9000,scope:String="1 runloop,2 product identity,3 local state,4 front app,5 fresh focus safety,6 secure/post access",now:@escaping()->Double={ProcessInfo.processInfo.systemUptime}) {
        precondition(capacity>0);self.enabled=enabled;self.capacity=capacity;self.now=now;self.scope=scope
    }
    func reset(){samples.removeAll(keepingCapacity:true);clipped=false}
    func record(_ stage:Int,begin:Double,end:Double,cpuSeconds:Double?=nil) {
        guard enabled else{return}
        if samples.count<capacity{samples.append(.init(stage:stage,begin:begin,end:end,cpuSeconds:cpuSeconds))}
        else{clipped=true}
    }
    func measure<T>(_ stage:Int,_ work:()->T)->T {
        guard enabled else{return work()}
        let begin=now(),cpuBegin=Self.threadCPU()
        defer {
            let end=now()
            let cpuEnd=Self.threadCPU()
            let used=cpuBegin.flatMap{a in cpuEnd.flatMap{z in z>=a ? z-a:nil}}
            record(stage,begin:begin,end:end,cpuSeconds:used)
        }
        return work()
    }
    var json:[String:Any] {
        ["enabled":enabled,"clipped":clipped,
         "scope":"separate sender profiling, excluded from ordinary CPU;"+scope+"; wall time and caller-thread CPU when available; nested stages overlap parents",
         "samples":samples.map{["stage":$0.stage,"begin":$0.begin,"end":$0.end,"cpuSeconds":$0.cpuSeconds ?? -1,"cpuValid":$0.cpuSeconds != nil] as [String:Any]}]
    }
}
