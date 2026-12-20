import Foundation
import Darwin

func clockCPU()->Double {
    var usage=rusage();getrusage(RUSAGE_SELF,&usage)
    return Double(usage.ru_utime.tv_sec+usage.ru_stime.tv_sec)+Double(usage.ru_utime.tv_usec+usage.ru_stime.tv_usec)/1e6
}

// Test sender only. Real-time scheduling and product priorities are unchanged.
struct LongDeadlineWait {
    static let spinSeconds=0.00025
    static func wait(until target:Double,spin:Double=spinSeconds,now:()->Double={ProcessInfo.processInfo.systemUptime},
                     sleepUntil:(Double)->Void=strictSleep,cancelled:()->Bool={false})->Bool {
        guard target.isFinite,spin.isFinite,spin>0,spin<=0.002 else{return false}
        while true {
            if cancelled(){return false}
            let remaining=target-now()
            if remaining<=0{return true}
            if remaining>spin{sleepUntil(target-spin)}
        }
    }
    private static func strictSleep(_ deadline:Double) {
        // A strict timer avoids intentional timer coalescing. It is not a
        // real-time guarantee: actual wake times remain independently checked.
        let remaining=max(0,deadline-ProcessInfo.processInfo.systemUptime)
        guard remaining>0 else{return}
        let signal=DispatchSemaphore(value:0)
        let timer=DispatchSource.makeTimerSource(flags:.strict,queue:.global(qos:.userInteractive))
        timer.setEventHandler{signal.signal()}
        timer.schedule(deadline:.now()+remaining,leeway:.nanoseconds(0))
        timer.resume();signal.wait();timer.cancel()
    }
}

struct LongEdgeTiming:Codable {
    let guardBegan,guardEnded,preparedAt,postedAt:Double
    let down,modifier:Bool
}

enum LongGuardedEdge {
    // No wait or work can be inserted between validation/preparation/posting
    // by this helper. A rejected validation never prepares or posts an event.
    static func perform<Event>(now:()->Double,validate:()->Bool,prepare:()->Event?,
                               post:(Event,Double)->Void,down:Bool,modifier:Bool)->LongEdgeTiming? {
        let began=now()
        guard validate() else{return nil}
        let ended=now()
        guard let event=prepare() else{return nil}
        let prepared=now(),at=now()
        post(event,at)
        return .init(guardBegan:began,guardEnded:ended,preparedAt:prepared,postedAt:at,down:down,modifier:modifier)
    }
}
