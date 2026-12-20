import Foundation

// Fixture-only observation of full result equality, not a product completion
// signal. No text, key values or selection coordinates enter this object.
final class LongFinalProof {
    private(set) var first:Double?
    private(set) var last=0.0,observations=0,invalidations=0,clockValid=true
    func observe(at time:Double,handled:Double,complete:Bool,matches:Bool) {
        observations+=1
        guard time.isFinite,time>=last else{clockValid=false;first=nil;return}
        last=time
        guard complete,matches else{if first != nil{invalidations+=1};first=nil;return}
        guard clockValid,handled.isFinite,handled>0,time>=handled else{clockValid=false;first=nil;return}
        if first==nil{first=time}
    }
    var json:[String:Any] {[
        "enabled":true,"verified":first != nil,"clockValid":clockValid,
        "firstMatchUptime":first ?? 0,"lastObservationUptime":last,
        "observations":observations,"invalidations":invalidations,
        "scope":"owned fixture full UTF16/caret/source equality observed after last original keyDown handler; final ordinary verification still required"
    ]}
}
