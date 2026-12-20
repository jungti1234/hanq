import AppKit
import CoreVideo
import Darwin

// Test fixture timing only. No AX/text/key/source operations. The temporary
// display callback is stopped before the normal CPU plan is published.
struct LongDisplayPhase {
    let reference,period:Double
    static func make(frames:[Double])->Self? {
        guard frames.count>=8,frames.allSatisfy({$0.isFinite && $0>0}) else{return nil}
        let gaps=zip(frames,frames.dropFirst()).map{$1-$0}
        guard gaps.allSatisfy({$0>0}) else{return nil}
        let period=gaps.sorted()[gaps.count/2]
        guard (0.004...0.05).contains(period),gaps.allSatisfy({abs($0-period)<=0.0001}) else{return nil}
        return .init(reference:frames.last!,period:period)
    }
    func base(now:Double,fraction:Double=0.5,alignedOffset:Double=0)->Double? {
        guard now.isFinite,now>0,reference.isFinite,period.isFinite,
              (0.004...0.05).contains(period),fraction.isFinite,(0..<1).contains(fraction),
              alignedOffset.isFinite,((0...16).contains(alignedOffset) || alignedOffset==LongFrameSchedule.span(keyCount:1472)),
              reference<=now+period*2,now-reference<0.2 else{return nil}
        // Preserve firstDown=inputStart+0.5 and all original window lengths.
        // Choose the first future plan whose firstDown is halfway through a
        // display cycle by default. The independent frame schedule selects
        // its explicit phase; every edge still validates after its own wait.
        let desired=now+6.5+alignedOffset,origin=reference+period*fraction
        let first=origin+ceil((desired-origin)/period)*period-alignedOffset
        let base=first-6.5
        guard base>=now-0.00000001,base-now<=period+0.00000001 else{return nil}
        return base
    }
}
final class LongDisplayCalibration {
    private let lock=NSLock()
    private var frames:[Double]=[]
    private var clipped=false
    private var link:CVDisplayLink?
    private let scale:Double
    private let clockVerified:Bool
    private let clockBrackets:[[Double]]
    init(){
        var timebase=mach_timebase_info_data_t()
        let status=mach_timebase_info(&timebase)
        scale=status==KERN_SUCCESS && timebase.numer>0 && timebase.denom>0 ? Double(timebase.numer)/Double(timebase.denom)/1e9:0
        var verified=scale>0
        var brackets:[[Double]]=[]
        for _ in 0..<12 {
            let before=ProcessInfo.processInfo.systemUptime
            let raw=Double(mach_absolute_time())*scale
            let after=ProcessInfo.processInfo.systemUptime
            verified=verified && before-0.000001<=raw && raw<=after+0.000001
            brackets.append([before,raw,after])
        }
        clockVerified=verified
        clockBrackets=brackets
    }
    func collect(display:CGDirectDisplayID,completion:@escaping (LongDisplayPhase?,[String:Any])->Void){
        precondition(Thread.isMainThread)
        guard clockVerified,CVDisplayLinkCreateWithCGDisplay(display,&link)==kCVReturnSuccess,let link else{
            completion(nil,["passed":false,"reason":"display_or_clock_unavailable"]);return
        }
        let callback=CVDisplayLinkSetOutputCallback(link,{_,_,output,_,_,context in
            let owner=Unmanaged<LongDisplayCalibration>.fromOpaque(context!).takeUnretainedValue()
            owner.lock.lock();defer{owner.lock.unlock()}
            if owner.frames.count<256{owner.frames.append(Double(output.pointee.hostTime)*owner.scale)}else{owner.clipped=true}
            return kCVReturnSuccess
        },Unmanaged.passUnretained(self).toOpaque())
        guard callback==kCVReturnSuccess,CVDisplayLinkStart(link)==kCVReturnSuccess else{
            completion(nil,["passed":false,"reason":"display_callback_unavailable"]);return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4){[self] in
            let stopped=CVDisplayLinkStop(link)==kCVReturnSuccess
            lock.lock();let samples=frames,overflow=clipped;lock.unlock()
            let phase=overflow || !stopped ? nil:LongDisplayPhase.make(frames:samples)
            completion(phase,["passed":phase != nil,"clockVerified":clockVerified,"clipped":overflow,
                "samples":samples,"callbackStopped":stopped,"displayID":display,
                "clockBrackets":clockBrackets,"machToSeconds":scale,
                "period":phase?.period ?? 0,"reference":phase?.reference ?? 0,"targetPhaseFraction":0.5,
                "scope":"fixture start alignment only; callback stopped before idle/input CPU windows; no safety result cached"])
        }
    }
}
