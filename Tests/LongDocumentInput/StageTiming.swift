import Foundation

// Timing only; no text, keys, AX/TIS queries or event posting. Critical window
// entries have a reserved bound so auxiliary profiling cannot evict them.
final class LongStageTiming {
    struct Interval {let kind:Int,key:Int;let began:Double,ended:Double}
    static let fullRequested=ProcessInfo.processInfo.environment["HANQ_LONG_STAGE_TIMING"]=="1"
    static let requested=fullRequested || ProcessInfo.processInfo.environment["HANQ_LONG_WINDOW_TIMING"]=="1"
    static let windowCapacity=1500,auxiliaryCapacity=80000
    private let enabled:Bool,full:Bool
    private(set) var active=false
    private var windows:[Interval]=[],auxiliary:[Interval]=[]
    private(set) var windowClipped=false,auxiliaryClipped=false
    private(set) var omittedCounts=[Int](repeating:0,count:17)
    private(set) var axCalls=[Int](repeating:0,count:8)
    private var axDepth=0
    var windowKeys=0,currentKey=0
    var clipped:Bool{windowClipped || auxiliaryClipped}
    var intervals:[Interval]{windows+auxiliary}
    init(enabled:Bool=LongStageTiming.requested,full:Bool=LongStageTiming.fullRequested){self.enabled=enabled;self.full=full}
    func start(){
        guard enabled else{return}
        windows.removeAll(keepingCapacity:true);windows.reserveCapacity(Self.windowCapacity)
        auxiliary.removeAll(keepingCapacity:true)
        if full{auxiliary.reserveCapacity(Self.auxiliaryCapacity)}
        axCalls=[Int](repeating:0,count:8);omittedCounts=[Int](repeating:0,count:17)
        axDepth=0;windowKeys=0;currentKey=0;windowClipped=false;auxiliaryClipped=false;active=true
    }
    func stop(){active=false}
    func append(_ kind:Int,_ began:Double,_ ended:Double,key:Int?=nil){
        guard active,kind==1 || full else{return}
        guard (0..<17).contains(kind) else{auxiliaryClipped=true;return}
        let item=Interval(kind:kind,key:key ?? currentKey,began:began,ended:ended)
        if kind==1 {
            guard windows.count<Self.windowCapacity else{windowClipped=true;omittedCounts[kind]+=1;return}
            windows.append(item)
        }else{
            guard auxiliary.count<Self.auxiliaryCapacity else{auxiliaryClipped=true;omittedCounts[kind]+=1;return}
            auxiliary.append(item)
        }
    }
    func measure<T>(_ kind:Int,_ work:()->T)->T {
        guard active,kind==1 || full else{return work()}
        let began=ProcessInfo.processInfo.systemUptime,key=currentKey
        defer{append(kind,began,ProcessInfo.processInfo.systemUptime,key:key)}
        return work()
    }
    func ax<T>(_ kind:Int,_ work:()->T)->T {
        guard active,full else{return work()}
        guard (10...16).contains(kind) else{return work()}
        axCalls[kind-10]+=1;let outer=axDepth==0;axDepth+=1
        defer{axDepth-=1}
        return outer ? measure(kind,work):work()
    }
    var json:[String:Any] {
        ["enabled":enabled,"captureMode":enabled ? (full ? 2:1):0,"axMeasured":enabled && full,
         "clipped":clipped,"windowClipped":windowClipped,"auxiliaryClipped":auxiliaryClipped,
         "omittedCounts":omittedCounts,"windowKeyDowns":windowKeys,"axAccessorCounts":axCalls,
         "intervals":intervals.sorted{$0.began<$1.began}.map{["kind":$0.kind,"ordinal":$0.key,"began":$0.began,"ended":$0.ended] as [String:Any]},
         "scope":full ? "separate profiling only;1 window.sendEvent,3 interpretKeyEvents,4 insertText,5 setMarkedText,6 unmarkText;10...16 outer AX accessors; overlapping wall time, not exclusive CPU; auxiliary omission never evicts window timing":"CPU/latency mode: window.sendEvent only; AX and IME stage profiling disabled, counts unmeasured; actual AX/IME operations unchanged"]
    }
}
