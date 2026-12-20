import Foundation

// Test-sender calibration only. Each query is fresh; its answer never permits
// posting. The complete original safety guard must still run afterwards.
enum LongFocusPrefetch {
    struct Evidence {let target,began,queryEnded,readyAt:Double;let calls:Int}
    static func run(target:Double,budget:Double=0.010,limit:Int=256,
                    now:()->Double,wait:(Double)->Bool,query:()->Bool,cancelled:()->Bool)->Evidence? {
        guard target.isFinite,budget.isFinite,budget>0,budget<=0.01,limit>0,limit<=256,
              wait(target-budget),!cancelled() else{return nil}
        let began=now()
        var calls=0
        repeat {
            guard !cancelled(),query() else{return nil}
            calls+=1
        }while calls<limit && now()<target
        let queryEnded=now()
        guard wait(target),!cancelled() else{return nil}
        return .init(target:target,began:began,queryEnded:queryEnded,readyAt:now(),calls:calls)
    }
}
