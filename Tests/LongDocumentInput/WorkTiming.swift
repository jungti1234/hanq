import Foundation
import CoreFoundation

// Separate receiver profiling. No content, focus result, keys or OS input actions.
// Keeps drawing/layout and non-waiting main-loop spans distinct from key handling.
final class LongWorkTiming {
    static let requested=ProcessInfo.processInfo.environment["HANQ_LONG_WORK_TIMING"]=="1"
    struct Span {let kind:Int,began:Double,ended:Double,cpuSeconds:Double?}
    let enabled:Bool,capacity:Int,minimumLoopSeconds:Double
    private let observeLoop:Bool,now:()->Double,cpu:()->Double?
    private(set) var active=false,clipped=false
    private(set) var spans:[Span]=[]
    private(set) var counts=[Int](repeating:0,count:4),shortCounts=[Int](repeating:0,count:4),overflowCounts=[Int](repeating:0,count:4),invalidCPUCounts=[Int](repeating:0,count:4)
    private(set) var totalWall=[Double](repeating:0,count:4),totalCPU=[Double](repeating:0,count:4)
    private var observer:CFRunLoopObserver?,loopBegin:Double?,loopCPU:Double?
    init(enabled:Bool=LongWorkTiming.requested,capacity:Int=16000,observeLoop:Bool=true,minimumLoopSeconds:Double=0.0002,
         now:@escaping()->Double={ProcessInfo.processInfo.systemUptime},cpu:@escaping()->Double?={LongGuardProfile.threadCPU()}) {
        precondition(capacity>0 && minimumLoopSeconds.isFinite && (0...0.001).contains(minimumLoopSeconds));self.enabled=enabled;self.capacity=capacity;self.observeLoop=observeLoop;self.minimumLoopSeconds=minimumLoopSeconds;self.now=now;self.cpu=cpu
    }
    func start(){
        guard enabled else{return};stop();spans.removeAll(keepingCapacity:true);spans.reserveCapacity(capacity);clipped=false;active=true
        counts=[Int](repeating:0,count:4);shortCounts=counts;overflowCounts=counts;invalidCPUCounts=counts;totalWall=[Double](repeating:0,count:4);totalCPU=totalWall
        guard observeLoop else{return}
        observer=CFRunLoopObserverCreateWithHandler(nil,CFRunLoopActivity.allActivities.rawValue,true,0){[weak self] _,activity in self?.activity(activity)}
        if let observer{CFRunLoopAddObserver(CFRunLoopGetMain(),observer,.commonModes)}
    }
    func activity(_ activity:CFRunLoopActivity){
        guard active else{return}
        if activity == .beforeWaiting || activity == .exit {
            if let began=loopBegin{append(3,began:began,ended:now(),cpuBegan:loopCPU,cpuEnded:cpu())}
            loopBegin=nil;loopCPU=nil
        }else if loopBegin==nil {
            loopBegin=now();loopCPU=cpu()
        }
    }
    func stop(){
        if active,let began=loopBegin{append(3,began:began,ended:now(),cpuBegan:loopCPU,cpuEnded:cpu())}
        active=false;loopBegin=nil;loopCPU=nil
        if let observer{CFRunLoopRemoveObserver(CFRunLoopGetMain(),observer,.commonModes)}
        observer=nil
    }
    func append(_ kind:Int,began:Double,ended:Double,cpuBegan:Double?,cpuEnded:Double?){
        guard active else{return}
        guard [1,2,3].contains(kind),began.isFinite,ended.isFinite,ended>=began else{clipped=true;return}
        let used:Double? = {guard let a=cpuBegan,let z=cpuEnded,a.isFinite,z.isFinite,z>=a else{return nil};return z-a}()
        counts[kind]+=1;totalWall[kind]+=ended-began
        if let used{totalCPU[kind]+=used}else{invalidCPUCounts[kind]+=1}
        // Fixed trace retention threshold only. Account for every short span
        // in aggregates; never discard a slow span silently or change a guard.
        if kind==3 && ended-began<minimumLoopSeconds{shortCounts[kind]+=1;return}
        guard spans.count<capacity else{overflowCounts[kind]+=1;clipped=true;return}
        spans.append(.init(kind:kind,began:began,ended:ended,cpuSeconds:used))
    }
    func measure<T>(_ kind:Int,_ work:()->T)->T {
        guard active else{return work()}
        let began=now(),startCPU=cpu()
        defer{append(kind,began:began,ended:now(),cpuBegan:startCPU,cpuEnded:cpu())}
        return work()
    }
    var json:[String:Any]{[
        "enabled":enabled,"clipped":clipped,"capacity":capacity,
        "minimumLoopTraceSeconds":minimumLoopSeconds,"counts":counts,"shortCounts":shortCounts,"overflowCounts":overflowCounts,"invalidCPUCounts":invalidCPUCounts,"totalWallSeconds":totalWall,"totalThreadCPUSeconds":totalCPU,
        "spans":spans.map{["kind":$0.kind,"began":$0.began,"ended":$0.ended,"cpuSeconds":$0.cpuSeconds ?? -1,"cpuValid":$0.cpuSeconds != nil] as [String:Any]},
        "scope":"separate receiver profiling only;1 drawing,2 layout,3 main-loop work between waits; nested/overlapping wall and thread CPU; short loop spans counted/aggregated without individual timestamps; not product CPU or complete exclusive attribution"
    ]}
}
