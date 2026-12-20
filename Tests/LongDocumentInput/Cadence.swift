import Foundation

// Fixture-only, predeclared display phase. No live adaptation to AX latency,
// CPU measurements or successful runs; each key retains its final fresh guard.
enum LongFramePhaseSelection {
    static func fraction(raw:String?,frameGrid:Bool)->Double? {
        guard let raw else{return frameGrid ? 0.45:0.5}
        guard frameGrid,let value=Double(raw),value.isFinite,[0.35,0.45].contains(value) else{return nil}
        return value
    }
    static func proofMatches(_ proof:[String:Any],raw:String?)->Bool {
        guard let expected=fraction(raw:raw,frameGrid:true),let value=proof["targetPhaseFraction"] as? Double,
              LongFrameSchedule.sameEncodedValue(value,expected) else{return false}
        if raw != nil {
            return proof["phaseSelectionSchema"] as? Int==1 && proof["phaseOverrideRequested"] as? Bool==true
        }
        return proof["phaseOverrideRequested"] as? Bool != true
    }
}

// Fixture-only fixed timing. No OS actions and no content/key identities.
struct LongCadencePlan:Codable {
    let schema:Int,keyCount:Int
    let gap,idleStart,inputStart,firstDown,end:Double
    static func make(now:Double,gap:Double=0.02,keyCount:Int=368)->Self{.init(schema:1,keyCount:keyCount,gap:gap,idleStart:now+1,inputStart:now+6,firstDown:now+6.5,end:now+6+(keyCount==1472 ? 64:(gap==0.02 ? 8.5:16)))}
    var inputSeconds:Double{keyCount==1472 ? 64:(gap==0.02 ? 8.5:16)}
    var valid:Bool{schema==1 && (keyCount==368 || (keyCount==1472 && gap==0.04)) && [0.02,0.04].contains(gap) && [idleStart,inputStart,firstDown,end].allSatisfy{$0.isFinite && $0>0} && abs(inputStart-idleStart-5)<0.00001 && abs(firstDown-inputStart-0.5)<0.00001 && abs(end-inputStart-inputSeconds)<0.00001}
    // A late guard may stretch a gap; never send an unbounded catch-up burst.
    func due(_ index:Int,last:Double?,actualFirst:Double?=nil)->Double{max((actualFirst ?? firstDown)+Double(index)*gap,last.map{$0+gap*0.75} ?? firstDown)}
}

// Independent test stimulus only: round each nominal40ms position to whole
// display cycles. Every target is fixed before sending, never chosen from an
// observed AX response. Keep the same average rate and anti-burst spacing.
struct LongFrameSchedule {
    static let activeSeconds=Double(367)*0.04
    static func span(keyCount:Int)->Double{Double(keyCount-1)*0.04}
    let targets:[Double],period:Double,endAnchored:Bool,tracksActualStart:Bool
    static func sameEncodedValue(_ a:Double,_ z:Double)->Bool {
        a.isFinite && z.isFinite && abs(a-z)<=8*max(a.ulp,z.ulp)
    }
    static func make(firstDown:Double,period:Double,endAnchored:Bool=false,tracksActualStart:Bool=false,keyCount:Int=368)->Self? {
        guard [368,1472].contains(keyCount),firstDown.isFinite,firstDown>0,period.isFinite,(0.004...0.05).contains(period),!tracksActualStart || endAnchored else{return nil}
        let activeSeconds=span(keyCount:keyCount)
        let last=firstDown+activeSeconds
        let targets=(0..<keyCount).map{ index -> Double in
            // Fix the finite368-key span exactly. Only intermediate targets
            // are rounded back from the aligned final target. No observed
            // response or input timestamp participates in choosing this grid.
            if endAnchored{return index==0 ? firstDown:last-(Double(keyCount-1-index)*0.04/period).rounded()*period}
            return firstDown+(Double(index)*0.04/period).rounded()*period
        }
        let gaps=zip(targets,targets.dropFirst()).map{$1-$0}
        guard targets.allSatisfy({$0.isFinite}),gaps.allSatisfy({$0>=0.03-1e-9}),
              abs((targets.last!-targets[0])/Double(keyCount-1)-0.04)<=0.00003 else{return nil}
        guard !endAnchored || abs(targets.last!-targets[0]-activeSeconds)<1e-8 else{return nil}
        return .init(targets:targets,period:period,endAnchored:endAnchored,tracksActualStart:tracksActualStart)
    }
    func due(_ index:Int,last:Double?,actualFirst:Double?=nil)->Double? {
        guard targets.indices.contains(index),(index==0)==(last==nil),
              last.map({$0.isFinite && $0>0}) ?? true else{return nil}
        var target=targets[index]
        if tracksActualStart,index==targets.count-1 {
            guard let actualFirst,actualFirst.isFinite,actualFirst>=targets[0],
                  let last,actualFirst<=last else{return nil}
            target=actualFirst+Self.span(keyCount:targets.count)
        }
        return max(target,last.map{$0+0.03} ?? target)
    }
}

// An explicit common short hold for the controlled40ms comparison only.
// Waits happen BEFORE the original fresh key-up guard, never after it.
enum LongControlledKeyHold {
    static func seconds(raw:String?,controlledGap:Double?)->Double? {
        guard let raw else{return 0.002}
        guard controlledGap==0.04,let milliseconds=Double(raw),milliseconds.isFinite,
              (2...25).contains(milliseconds) else{return nil}
        return milliseconds/1000
    }
}

struct LongControlledPacing {
    let hold:Double,explicit:Bool,anchor:Bool
    static func make(controlledGap:Double?,rawHold:String?,requestedAnchor:Bool)->Self? {
        // Baseline setup requests share the sender's environment but are not
        // controlled trials. Keep their existing2ms behavior unchanged.
        guard let controlledGap else{return .init(hold:0.002,explicit:false,anchor:false)}
        guard let hold=LongControlledKeyHold.seconds(raw:rawHold,controlledGap:controlledGap),
              !requestedAnchor || controlledGap==0.04 else{return nil}
        return .init(hold:hold,explicit:rawHold != nil,anchor:requestedAnchor)
    }
}

// Controlled sender only: prepare a required Shift edge before the letter's
// deadline, then wait BEFORE the letter's independent fresh guard. No guard
// result survives a wait, no extra safety query is added, and no key-up moves.
enum LongModifierPreparation {
    static let leadSeconds=0.008
    struct Timing {let modifierWaitBegan,modifierWaitEnded,keyWaitBegan,keyWaitEnded:Double}
    static func eligible(requested:Bool,gap:Double?,shift:Bool,command:Bool,rightCommand:Bool,rightOption:Bool)->Bool {
        requested && gap==0.04 && shift && !command && !rightCommand && !rightOption
    }
    static func perform(target:Double,now:()->Double,wait:(Double)->Bool,modifier:()->Bool)->Timing? {
        guard target.isFinite else{return nil}
        let a=now();guard wait(target-leadSeconds) else{return nil};let z=now()
        guard modifier() else{return nil}
        let b=now();guard wait(target) else{return nil}
        return .init(modifierWaitBegan:a,modifierWaitEnded:z,keyWaitBegan:b,keyWaitEnded:now())
    }
}


// Controlled fixture only. Large sender evidence must not block AppKit's AX
// reply handling. The complete original timestamps and data are retained.
enum LongSenderEvidenceLoader {
    static func file(_ url:URL)->[String:Any]? {
        guard let data=try? Data(contentsOf:url) else{return nil}
        return (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
    }
    static func load(_ url:URL,read:@escaping(URL)->[String:Any]?=file,
                     completion:@escaping([String:Any]?,[String:Any])->Void) {
        let began=ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos:.userInitiated).async {
            let offMain = !Thread.isMainThread
            let value=read(url),ended=ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                completion(value,["beganUptime":began,"readEndedUptime":ended,
                    "deliveredUptime":ProcessInfo.processInfo.systemUptime,
                    "readOffMainThread":offMain,"deliveredOnMainThread":Thread.isMainThread])
            }
        }
    }
}
