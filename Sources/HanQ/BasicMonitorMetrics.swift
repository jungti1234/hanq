import Foundation
import Darwin

/// Opt-in investigation only. No text, keys, source IDs, AX objects or target
/// identifiers enter this collector. Regions/events are a closed vocabulary.
/// CPU intervals are synchronous, same-thread and inclusive of nested regions.
/// AX wall minus thread CPU is non-running time, NOT pure remote-server latency.
final class BasicMonitorMetrics {
    enum Mode:String { case disabled, counts, full }
    enum Region:Int,CaseIterable {
        case onsetTick,onsetSample,onsetSnapshot,onsetOutside
        case mismatchSample,mismatchFollow,mismatchSnapshot,mismatchConsume,mismatchIdleCompletion
        case snapshotWorker,focusDiscovery,focusVerification,applicationObject
        case applicationPID,applicationTermination,inputSource,textEquality,textCoordinates
        case axFocus,axOwner,axBatch,axSingle,axValue,axRange,axSelectedText,axSelection
        case workerQueue,completionQueue,onsetObservationQueue
    }
    enum Event:Int,CaseIterable {
        case onsetTimer,onsetImmediateRequested,onsetImmediateCoalesced
        case mismatchTimer,mismatchSampleSynchronous,mismatchSampleAsynchronous
        case idleRequestAttempt,idleRequestBlocked,idleRequestIssued,idleReplyConsumed,idleReplyRejected
        case workerRequested,workerCompleted
    }
    struct Span {
        fileprivate let region:Region
        fileprivate let wall:UInt64
        fileprivate let cpu:UInt64?
        fileprivate let thread:pthread_t
    }
    struct QueueStamp { fileprivate let wall:UInt64 }
    private enum Field:Int,CaseIterable {
        case calls,finished,measured,wall,cpu,nonrunning,maxWall,maxCPU,maxNonrunning
        case cpuFailure,crossedBoundary,maxUpdateLoss,cpuExceedsWall,threadMismatch
    }
    private static let bounds:[Int64]=[1_000,2_000,5_000,10_000,20_000,50_000,100_000,200_000,500_000,
        1_000_000,2_000_000,5_000_000,10_000_000,20_000_000,50_000_000,100_000_000,200_000_000,
        500_000_000,1_000_000_000,2_000_000_000,5_000_000_000,10_000_000_000,60_000_000_000]
    private static let regionCount=Region.allCases.count
    private static let eventCount=Event.allCases.count
    private static let stride=Field.allCases.count+bounds.count*3
    // Deprecated Apple OSAtomic primitives remain available on the macOS 13
    // deployment target. Stable raw storage avoids Swift Array/ARC data races.
    // No locks, queue submissions, allocation or file output on the hot path.
    private let cells:UnsafeMutablePointer<Int64>
    private let enabled=UnsafeMutablePointer<Int64>.allocate(capacity:1)
    let mode:Mode
    private let output:URL?
    private var started=false
    private var began:UInt64=0,ended:UInt64=0
    private var cpuBegan:UInt64?,cpuEnded:UInt64?
    private var signals:[DispatchSourceSignal]=[]
    private let control=DispatchQueue(label:"hanq.basic-monitor-profile",qos:.utility)
    static let shared:BasicMonitorMetrics = {
        let args=CommandLine.arguments
        func value(_ name:String)->String? {
            guard let i=args.firstIndex(of:name),i+1<args.count else{return nil};return args[i+1]
        }
        guard let name=value("--profile-basic-monitor"),let mode=Mode(rawValue:name),mode != .disabled,
              let path=value("--profile-basic-monitor-output"),path.hasPrefix("/"),
              !FileManager.default.fileExists(atPath:path) else{return BasicMonitorMetrics(mode:.disabled)}
        return BasicMonitorMetrics(mode:mode,output:URL(fileURLWithPath:path))
    }()
    init(mode:Mode,output:URL?=nil) {
        self.mode=mode;self.output=output
        let count=Self.regionCount*Self.stride+Self.eventCount
        cells = .allocate(capacity:count);cells.initialize(repeating:0,count:count)
        enabled.initialize(to:0)
    }
    deinit { cells.deallocate();enabled.deallocate() }
    private static func wall()->UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func cpu(_ clock:clockid_t=CLOCK_THREAD_CPUTIME_ID)->UInt64? {
        var t=timespec()
        guard clock_gettime(clock,&t)==0,t.tv_sec>=0,t.tv_nsec>=0 else{return nil}
        return UInt64(t.tv_sec)*1_000_000_000+UInt64(t.tv_nsec)
    }
    private func active()->Bool { mode != .disabled && OSAtomicAdd64Barrier(0,enabled)==1 }
    private func index(_ region:Region,_ field:Field)->Int {
        region.rawValue*Self.stride+field.rawValue
    }
    private func add(_ index:Int,_ amount:Int64=1) { OSAtomicAdd64Barrier(amount,cells.advanced(by:index)) }
    private func get(_ index:Int)->Int64 { OSAtomicAdd64Barrier(0,cells.advanced(by:index)) }
    private func maximum(_ index:Int,_ value:Int64,_ loss:Int) {
        var old=get(index)
        // Bounded CAS retry: instrumentation never waits for another thread.
        for _ in 0..<8 {
            if value<=old{return}
            if OSAtomicCompareAndSwap64Barrier(old,value,cells.advanced(by:index)){return}
            old=get(index)
        }
        add(loss)
    }
    @discardableResult func start()->Bool {
        guard mode != .disabled,!started else{return false};started=true
        began=Self.wall();cpuBegan=Self.cpu(CLOCK_PROCESS_CPUTIME_ID)
        OSAtomicCompareAndSwap64Barrier(0,1,enabled)
        return true
    }
    func stop() {
        guard OSAtomicCompareAndSwap64Barrier(1,0,enabled) else{return}
        cpuEnded=Self.cpu(CLOCK_PROCESS_CPUTIME_ID);ended=Self.wall()
    }
    func count(_ event:Event) {
        guard active() else{return}
        add(Self.regionCount*Self.stride+event.rawValue)
    }
    func begin(_ region:Region)->Span? {
        guard active() else{return nil}
        add(index(region,.calls))
        guard mode == .full else{return Span(region:region,wall:0,cpu:nil,thread:pthread_self())}
        let wall=Self.wall(),cpu=Self.cpu()
        return Span(region:region,wall:wall,cpu:cpu,thread:pthread_self())
    }
    func end(_ span:Span?) {
        guard let span else{return}
        let cpu=mode == .full ? Self.cpu():nil
        let wall=mode == .full ? Self.wall():0
        let row=index(span.region,.calls)
        add(row+Field.finished.rawValue)
        guard active() else{add(row+Field.crossedBoundary.rawValue);return}
        guard mode == .full else{return}
        guard pthread_equal(span.thread,pthread_self()) != 0 else{add(row+Field.threadMismatch.rawValue);return}
        guard let before=span.cpu,let after=cpu,after>=before,wall>=span.wall else{add(row+Field.cpuFailure.rawValue);return}
        record(span.region,wall:wall-span.wall,cpu:after-before)
    }
    func measured<T>(_ region:Region,_ operation:()->T)->T {
        let span=begin(region);defer{end(span)};return operation()
    }
    func queued()->QueueStamp? {
        guard active() else{return nil};return QueueStamp(wall:mode == .full ? Self.wall():0)
    }
    func dequeued(_ stamp:QueueStamp?,_ region:Region) {
        guard let stamp,active() else{return}
        add(index(region,.calls));add(index(region,.finished))
        if mode == .full {
            let now=Self.wall();guard now>=stamp.wall else{return}
            record(region,wall:now-stamp.wall,cpu:nil)
        }
    }
    private func record(_ region:Region,wall:UInt64,cpu:UInt64?) {
        let row=index(region,.calls),loss=row+Field.maxUpdateLoss.rawValue
        func scalar(_ field:Field,_ value:UInt64) { add(row+field.rawValue,Int64(min(value,UInt64(Int64.max)))) }
        func histogram(_ value:UInt64,_ lane:Int) {
            let bucket=Self.bounds.firstIndex{value<=UInt64($0)} ?? (Self.bounds.count-1)
            add(row+Field.allCases.count+lane*Self.bounds.count+bucket)
        }
        add(row+Field.measured.rawValue);scalar(.wall,wall);histogram(wall,0)
        maximum(row+Field.maxWall.rawValue,Int64(min(wall,UInt64(Int64.max))),loss)
        if let cpu {
            let nonrunning=wall>=cpu ? wall-cpu:0
            scalar(.cpu,cpu);scalar(.nonrunning,nonrunning);histogram(cpu,1);histogram(nonrunning,2)
            maximum(row+Field.maxCPU.rawValue,Int64(min(cpu,UInt64(Int64.max))),loss)
            maximum(row+Field.maxNonrunning.rawValue,Int64(min(nonrunning,UInt64(Int64.max))),loss)
            if cpu>wall{add(row+Field.cpuExceedsWall.rawValue)}
        }
    }
    /// Invoke after stop, outside measured CPU/I/O windows. A boundary-straddling
    /// span is counted but excluded from duration totals. Pending is explicit.
    func report()->[String:Any] {
        let seconds=ended>=began && began>0 ? Double(ended-began)/1e9:0
        var rows:[[String:Any]]=[]
        for region in Region.allCases {
            let row=index(region,.calls)
            var fields:[String:Any]=["region":String(describing:region)]
            for field in Field.allCases {fields[String(describing:field)]=get(row+field.rawValue)}
            fields["pendingAtExport"]=get(row+Field.calls.rawValue)-get(row+Field.finished.rawValue)
            fields["callsPerSecond"]=seconds>0 ? Double(get(row))/seconds:0
            fields["cpuMsPerSecond"]=seconds>0 ? Double(get(row+Field.cpu.rawValue))/1e6/seconds:0
            for lane in 0..<3 {
                let counts=Self.bounds.indices.map{get(row+Field.allCases.count+lane*Self.bounds.count+$0)}
                fields[["wallHistogram","cpuHistogram","nonrunningHistogram"][lane]]=counts
            }
            rows.append(fields)
        }
        var events:[String:Int64]=[:]
        for (i,event) in Event.allCases.enumerated(){events[String(describing:event)]=get(Self.regionCount*Self.stride+i)}
        let processCPU:Any = cpuBegan.flatMap{a in cpuEnded.flatMap{b in b>=a ? Double(b-a)/1e9:nil}}.map{$0 as Any} ?? NSNull()
        return ["schemaVersion":1,"mode":mode.rawValue,"started":started,"stopped":ended>0,
            "startMonotonicNs":began,"endMonotonicNs":ended,"seconds":seconds,"processCPUSeconds":processCPU,
            "regionTimesInclusive":true,"nestedRegionsMustNotBeSummed":true,
            "nonrunningIncludesSchedulerAndIPC":true,"queueRegionsHaveNoCPUTime":true,
            "histogramUpperBoundsNs":Self.bounds,"regions":rows,"events":events]
    }
    /// Only an explicit profiling launch installs these otherwise-unused controls.
    /// The original product and permission helpers keep their normal signal policy.
    func installControls() {
        guard mode != .disabled,output != nil,signals.isEmpty else{return}
        signal(SIGUSR1,SIG_IGN);signal(SIGUSR2,SIG_IGN)
        for number in [SIGUSR1,SIGUSR2] {
            let source=DispatchSource.makeSignalSource(signal:number,queue:control)
            source.setEventHandler{[weak self] in
                guard let self else{return}
                if number==SIGUSR1 {
                    if self.start(){self.control.asyncAfter(deadline:.now()+180){[weak self] in self?.finishAndExport()}}
                } else {self.finishAndExport()}
            }
            signals.append(source);source.resume()
        }
    }
    private var exported=false
    private func finishAndExport() {
        guard started,!exported else{return};exported=true;stop()
        // Give already-running probes time to record their explicit boundary
        // exclusion; never block an input callback or extend any product deadline.
        control.asyncAfter(deadline:.now()+0.2){[self] in
            guard let output,let data=try? JSONSerialization.data(withJSONObject:report(),options:[.prettyPrinted,.sortedKeys]) else{return}
            let fd=open(output.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard fd>=0 else{return};defer{close(fd)}
            data.withUnsafeBytes{buffer in
                var offset=0
                while offset<buffer.count {
                    let n=Darwin.write(fd,buffer.baseAddress!.advanced(by:offset),buffer.count-offset)
                    if n<0 && errno==EINTR{continue};if n<=0{return};offset+=n
                }
            }
        }
    }
}
