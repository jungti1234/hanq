import AppKit
import Carbon

// Guarded fixed-case HID sender. A request can bind only the one owned fixture
// process. Cancel/focus/secure-input failures release only this sender's keys.
@main struct LongSender {
    static func main() {
        LongSenderExecution.run(enabled:LongSenderExecution.enabled,prepare:initializeOwnedInputFocus,work:runMain)
    }
    static func runMain() {
        guard CommandLine.arguments.count==2 else{exit(2)}
        initializeOwnedInputFocus()
        let root=URL(fileURLWithPath:CommandLine.arguments[1]),mirror=KeyboardStateMirror.shared
        guard CGPreflightPostEventAccess(),mirror.start() else{exit(2)}
        let source=CGEventSource(stateID:.privateState)!
        let transitEnabled=ProcessInfo.processInfo.environment["HANQ_LONG_TRANSIT_PROFILE"]=="1"
        var originalEventTimestamps:[UInt64]=[]
        var transitEdges:[[String:Any]]=[],postReturnTimes:[Double]=[],holdWaitTiming:[[String:Double]]=[]
        let productRecord=(try? JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("product.json"))) as? [String:Any])
        let product:LongProductIdentity? = {
            guard let pid=productRecord?["main_pid"] as? Int,let app=productRecord?["app"] as? [String:Any],let path=app["path"] as? String else{return nil}
            return LongProductIdentity(pid:pid,path:path+"/Contents/MacOS/HanQ")
        }()
        if FileManager.default.fileExists(atPath:root.appendingPathComponent("product.json").path),product==nil{exit(2)}
        var receiver:NSRunningApplication?,signals:[DispatchSourceSignal]=[]
        var receiverIdentity:LongProductIdentity?
        let lock=NSLock();var stopped=false
        let guardProfile=LongGuardProfile(enabled:ProcessInfo.processInfo.environment["HANQ_LONG_GUARD_PROFILE"]=="1")
        let focusProfile=LongGuardProfile(enabled:guardProfile.enabled,capacity:4500,scope:"1 AX trust,2 secure input,3 front app,4 fresh AX keyboard owner copy,5 AX owner PID")
        let localProfile=LongGuardProfile(enabled:guardProfile.enabled,capacity:4500,scope:"1 cancellation,2 quit file,3 mirror ready,4 fresh receiver kernel identity")
        func cancelled()->Bool {lock.lock();defer{lock.unlock()};return stopped}
        for number in [SIGINT,SIGTERM] {
            signal(number,SIG_IGN);let s=DispatchSource.makeSignalSource(signal:number,queue:.global())
            s.setEventHandler{lock.lock();stopped=true;lock.unlock()};s.resume();signals.append(s)
        }
        func safe(_ app:NSRunningApplication,keyboardOwnerOnly:Bool=false)->Bool {
            var focusFailure=0,focusAXStatus:Int32=0
            guardProfile.measure(1){CFRunLoopRunInMode(.defaultMode,0.00001,false)}
            let productAlive=guardProfile.measure(2){product?.alive ?? true}
            var checks=guardProfile.measure(3){["notCancelled":localProfile.measure(1){!cancelled()},"noQuit":localProfile.measure(2){!FileManager.default.fileExists(atPath:root.appendingPathComponent("quit").path)},"productAlive":productAlive,"mirrorReady":localProfile.measure(3){mirror.ready},"receiverAlive":localProfile.measure(4){receiverIdentity?.alive == true}]}
            checks["frontMatches"]=guardProfile.measure(4){NSWorkspace.shared.frontmostApplication?.processIdentifier==app.processIdentifier}
            let onFocusTiming:((Int,Double,Double)->Void)?=guardProfile.enabled ? {focusProfile.record($0,begin:$1,end:$2)}:nil
            checks["keyboardFocusMatches"]=guardProfile.measure(5){ownedInputFocusMatches(app.processIdentifier,keyboardOwnerOnly:keyboardOwnerOnly,onTiming:onFocusTiming,onFailure:{reason,status in focusFailure=reason;focusAXStatus=status})}
            let access=guardProfile.measure(6){["secureInputOff":!IsSecureEventInputEnabled(),"postAllowed":CGPreflightPostEventAccess()]}
            checks.merge(access){_,new in new}
            if checks.values.contains(false){
                var evidence:[String:Any]=checks
                evidence["focusFailure"]=focusFailure;evidence["focusAXStatus"]=focusAXStatus
                if let data=try? JSONSerialization.data(withJSONObject:evidence,options:[.sortedKeys]){try? data.write(to:root.appendingPathComponent("sender-guard.json"),options:.atomic)}
            }
            return checks.values.allSatisfy{$0}
        }
        func run(_ request:[String:Any])->[String:Any] {
            guardProfile.reset()
            focusProfile.reset();localProfile.reset()
            guard let pid=request["pid"] as? Int,let keys=request["keys"] as? [[String:Any]],let gap=request["gap"] as? Double,(0.004...0.1).contains(gap),keys.count<=1500 else{return ["passed":false,"reason":"invalid_request"]}
            if receiver==nil {
                receiver=NSRunningApplication(processIdentifier:pid_t(pid))
                receiverIdentity=LongProductIdentity(pid:pid,path:root.appendingPathComponent("LongDocument.app/Contents/MacOS/LongDocument").path)
            }
            guard let app=receiver,app.processIdentifier==pid_t(pid),app.bundleIdentifier=="taek.in.hanq.long-document-fixture",
                  !app.isTerminated,receiverIdentity?.alive == true else{return ["passed":false,"reason":"owned_identity"]}
            if request["warmupGuards"] as? Bool==true {
                guard keys.isEmpty else{return ["passed":false,"reason":"invalid_guard_warmup"]}
                let oldQoS=qos_class_self()
                guard pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0)==0 else{return ["passed":false,"reason":"warmup_qos_unavailable"]}
                defer{_ = pthread_set_qos_class_self_np(oldQoS,0)}
                let keyboardOwnerOnly=ProcessInfo.processInfo.environment["HANQ_LONG_KEYBOARD_OWNER_FOCUS"]=="1"
                let began=ProcessInfo.processInfo.systemUptime
                var elapsed:[Double]=[],wakeErrors:[Double]=[]
                for _ in 0..<16 {
                    let target=ProcessInfo.processInfo.systemUptime+0.002
                    guard LongDeadlineWait.wait(until:target,cancelled:cancelled) else{return ["passed":false,"reason":"warmup_cancelled"]}
                    wakeErrors.append(ProcessInfo.processInfo.systemUptime-target)
                    let began=ProcessInfo.processInfo.systemUptime
                    guard safe(app,keyboardOwnerOnly:keyboardOwnerOnly) else{return ["passed":false,"reason":"warmup_guard"]}
                    elapsed.append(ProcessInfo.processInfo.systemUptime-began)
                }
                return ["passed":true,"warmupGuards":16,"keyboardOwnerOnly":keyboardOwnerOnly,"postedDowns":0,"postedUps":0,"guardSeconds":elapsed,"wakeErrorsSeconds":wakeErrors,"beganUptime":began,"finishedUptime":ProcessInfo.processInfo.systemUptime,"guardProfile":guardProfile.json]
            }
            let plan:LongCadencePlan? = {
                guard request["controlledCadence"] as? Bool==true,
                      let data=try? Data(contentsOf:root.appendingPathComponent("cpu-plan.json")),let p=try? JSONDecoder().decode(LongCadencePlan.self,from:data),p.valid,
                      keys.count==p.keyCount,gap==p.gap,p.firstDown>ProcessInfo.processInfo.systemUptime else{return nil}
                return p
            }()
            if request["controlledCadence"] as? Bool==true && plan==nil{return ["passed":false,"reason":"invalid_cadence_plan"]}
            let holdOption=ProcessInfo.processInfo.environment["HANQ_LONG_KEY_HOLD_MS"]
            guard let pacing=LongControlledPacing.make(controlledGap:plan?.gap,rawHold:holdOption,
                requestedAnchor:ProcessInfo.processInfo.environment["HANQ_LONG_ACTUAL_ANCHOR"]=="1") else{return ["passed":false,"reason":"invalid_controlled_timing"]}
            let keyHold=pacing.hold,actualAnchor=pacing.anchor
            let phaseGridRequested=ProcessInfo.processInfo.environment["HANQ_LONG_PHASE_GRID"]=="1"
            let phaseGrid=phaseGridRequested && plan != nil
            if phaseGrid && (plan?.gap != 0.04 || actualAnchor || ProcessInfo.processInfo.environment["HANQ_LONG_DISPLAY_PHASE"] != "1") {return ["passed":false,"reason":"invalid_display_grid_options"]}
            let frameGridRequested=ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_GRID"]=="1"
            let frameEndRequested=ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_END"]=="1"
            let actualEndRequested=ProcessInfo.processInfo.environment["HANQ_LONG_ACTUAL_END"]=="1"
            let delayedFirstRequested=ProcessInfo.processInfo.environment["HANQ_LONG_DELAY_FIRST_32MS"]=="1"
            if plan != nil,(actualEndRequested || delayedFirstRequested),!frameEndRequested{return ["passed":false,"reason":"invalid_actual_endpoint_options"]}
            if frameEndRequested,plan != nil,!frameGridRequested{return ["passed":false,"reason":"invalid_frame_end_options"]}
            var frameSchedule:LongFrameSchedule?
            if frameGridRequested,let plan {
                guard plan.gap==0.04,!actualAnchor,!phaseGridRequested,
                      ProcessInfo.processInfo.environment["HANQ_LONG_DISPLAY_PHASE"]=="1",
                      let data=try? Data(contentsOf:root.appendingPathComponent("display-phase.json")),
                      let proof=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                      proof["passed"] as? Bool==true,proof["callbackStopped"] as? Bool==true,
                      LongFramePhaseSelection.proofMatches(proof,raw:ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_PHASE"]),let period=proof["period"] as? Double,
                      LongFrameSchedule.sameEncodedValue(proof["alignedOffsetSeconds"] as? Double ?? 0,frameEndRequested ? LongFrameSchedule.span(keyCount:plan.keyCount):0),
                      let schedule=LongFrameSchedule.make(firstDown:plan.firstDown,period:period,endAnchored:frameEndRequested,tracksActualStart:actualEndRequested,keyCount:plan.keyCount) else{return ["passed":false,"reason":"invalid_frame_grid_options"]}
                frameSchedule=schedule
            }
            // Opt-in for the fixed transport comparison only. Each edge still
            // resolves the actual keyboard-accepting app freshly. Source changes
            // and ordinary recovery requests keep the full focused UI query.
            let keyboardOwnerOnly=plan?.gap==0.04 && ProcessInfo.processInfo.environment["HANQ_LONG_KEYBOARD_OWNER_FOCUS"]=="1"
            let prefetchEnabled=plan?.gap==0.04 && ProcessInfo.processInfo.environment["HANQ_LONG_EDGE_PREFETCH"]=="1"
            let modifierLeadRequested=ProcessInfo.processInfo.environment["HANQ_LONG_MODIFIER_PREPARATION"]=="1"
            if modifierLeadRequested && prefetchEnabled{return ["passed":false,"reason":"incompatible_timing_options"]}
            let oldQoS=qos_class_self()
            if plan != nil, pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0) != 0{return ["passed":false,"reason":"cadence_qos_unavailable"]}
            defer{if plan != nil{_ = pthread_set_qos_class_self_np(oldQoS,0)}}
            var held=PostedKeys(),times:[Double]=[],upTimes:[Double]=[],downCount=0,upCount=0,lastPostedDown=0.0
            var edgeTiming:[LongEdgeTiming]=[],waitTiming:[[String:Double]]=[]
            var prefetchTiming:[[String:Any]]=[],modifierPreparationTiming:[[String:Any]]=[]
            let cpuBegan=clockCPU()
            defer {
                for key in held.takeReleases() {
                    if let e=CGEvent(keyboardEventSource:source,virtualKey:key.code,keyDown:false){if key.modifier{e.type = .flagsChanged};e.flags=[];mirror.releasePosted(e,to:app.isTerminated ? nil:app.processIdentifier)}
                }
            }
            func edge(_ code:Int,_ down:Bool,_ flags:CGEventFlags,_ modifier:Bool=false)->Bool {
                let timing=LongGuardedEdge.perform(now:{ProcessInfo.processInfo.systemUptime},validate:{safe(app,keyboardOwnerOnly:keyboardOwnerOnly)},prepare:{()->CGEvent? in
                guard (0...127).contains(code),let e=CGEvent(keyboardEventSource:source,virtualKey:CGKeyCode(code),keyDown:down) else{return nil}
                if modifier{e.type = .flagsChanged};e.flags=flags
                // CGEvent defaults keyCode 51 to U+0008. Match real macOS
                // backward delete (U+007F), as the existing native probes do.
                if code==51 {var character:UniChar=0x7f;e.keyboardSetUnicodeString(stringLength:1,unicodeString:&character)}
                if down{held.record(UInt16(code),down:true,modifier:modifier)}
                return e
                },post:{e,postedAt in
                if transitEnabled,plan != nil,down,!modifier{originalEventTimestamps.append(e.timestamp)}
                e.post(tap:.cghidEventTap)
                if transitEnabled,plan != nil{postReturnTimes.append(ProcessInfo.processInfo.systemUptime)}
                if down{lastPostedDown=postedAt}
                if !down{held.record(UInt16(code),down:false)}
                if !modifier{if down{downCount+=1}else{upCount+=1;upTimes.append(postedAt)}}
                },down:down,modifier:modifier)
                guard let timing else{return false}
                if plan != nil{edgeTiming.append(timing)}
                if transitEnabled,plan != nil,transitEdges.count<4000{
                    transitEdges.append(["guardBegan":timing.guardBegan,"guardEnded":timing.guardEnded,
                        "preparedAt":timing.preparedAt,"postedAt":timing.postedAt,"postReturnedAt":postReturnTimes.last ?? -1,
                        "down":down,"modifier":modifier])
                }
                return true
            }
            var next=ProcessInfo.processInfo.systemUptime
            for (ordinal,key) in keys.enumerated() {
                guard let code=key["code"] as? Int,let shift=key["shift"] as? Bool,let command=key["command"] as? Bool,let rc=key["rightCommand"] as? Bool,let ro=key["rightOption"] as? Bool else{return ["passed":false,"reason":"invalid_key"]}
                let target:Double
                if let frameSchedule {
                    guard let due=frameSchedule.due(ordinal,last:times.last,actualFirst:times.first) else{return ["passed":false,"reason":"invalid_frame_grid_sequence"]}
                    target=due+(ordinal==0 && delayedFirstRequested ? 0.032:0)
                }else{target=plan.map{$0.due(ordinal,last:times.last,actualFirst:actualAnchor ? times.first:nil)} ?? next}
                let now=ProcessInfo.processInfo.systemUptime
                var flags:CGEventFlags=shift ? CGEventFlags(rawValue:CGEventFlags.maskShift.rawValue|0x02):[]
                let lead=LongModifierPreparation.eligible(requested:modifierLeadRequested,gap:plan?.gap,shift:shift,command:command,rightCommand:rc,rightOption:ro)
                if lead {
                    guard let timing=LongModifierPreparation.perform(target:target,now:{ProcessInfo.processInfo.systemUptime},wait:{LongDeadlineWait.wait(until:$0,cancelled:cancelled)},modifier:{edge(56,true,flags,true)}) else{return ["passed":false,"reason":"modifier_preparation_guard_or_cancelled"]}
                    waitTiming.append(["target":target,"began":timing.keyWaitBegan,"ended":timing.keyWaitEnded])
                    modifierPreparationTiming.append(["ordinal":ordinal,"target":target,"modifierWaitBegan":timing.modifierWaitBegan,"modifierWaitEnded":timing.modifierWaitEnded,"keyWaitBegan":timing.keyWaitBegan,"keyWaitEnded":timing.keyWaitEnded])
                }else{
                    if plan != nil {
                        if prefetchEnabled {
                            let cpuBefore=clockCPU()
                            guard let warm=LongFocusPrefetch.run(target:target,now:{ProcessInfo.processInfo.systemUptime},wait:{LongDeadlineWait.wait(until:$0,cancelled:cancelled)},query:{ownedInputFocusMatches(app.processIdentifier)},cancelled:cancelled) else{return ["passed":false,"reason":"prefetch_guard_or_cancelled"]}
                            prefetchTiming.append(["target":warm.target,"began":warm.began,"queryEnded":warm.queryEnded,"readyAt":warm.readyAt,"calls":warm.calls,"cpuSeconds":clockCPU()-cpuBefore])
                            waitTiming.append(["target":target,"began":warm.queryEnded,"ended":warm.readyAt])
                        }else{
                            guard LongDeadlineWait.wait(until:target,cancelled:cancelled) else{return ["passed":false,"reason":"cadence_cancelled"]}
                            waitTiming.append(["target":target,"began":now,"ended":ProcessInfo.processInfo.systemUptime])
                        }
                    }else if now<target{Thread.sleep(forTimeInterval:target-now)}
                    if shift{guard edge(56,true,flags,true) else{return ["passed":false,"reason":"shift_guard"]}}
                }
                if command{flags.formUnion(CGEventFlags(rawValue:CGEventFlags.maskCommand.rawValue|0x08));guard edge(55,true,flags,true) else{return ["passed":false,"reason":"command_guard"]}}
                if rc{flags=CGEventFlags(rawValue:CGEventFlags.maskCommand.rawValue|0x10)}
                if ro{flags=CGEventFlags(rawValue:CGEventFlags.maskAlternate.rawValue|0x40)}
                guard edge(code,true,flags,rc || ro) else{return ["passed":false,"reason":"down_guard"]}
                times.append(lastPostedDown)
                if plan != nil {
                    let upTarget=pacing.explicit ? lastPostedDown+keyHold:ProcessInfo.processInfo.systemUptime+0.002
                    let holdBegan=transitEnabled ? ProcessInfo.processInfo.systemUptime:0
                    guard LongDeadlineWait.wait(until:upTarget,cancelled:cancelled) else{return ["passed":false,"reason":"cadence_cancelled"]}
                    if transitEnabled{holdWaitTiming.append(["ordinal":Double(ordinal),"began":holdBegan,"target":upTarget,"ended":ProcessInfo.processInfo.systemUptime])}
                }else{Thread.sleep(forTimeInterval:0.002)}
                guard edge(code,false,(rc || ro) ? []:flags,rc || ro) else{return ["passed":false,"reason":"up_guard"]}
                if command{guard edge(55,false,shift ? CGEventFlags(rawValue:CGEventFlags.maskShift.rawValue|0x02):[],true) else{return ["passed":false,"reason":"command_release"]}}
                if shift{guard edge(56,false,[],true) else{return ["passed":false,"reason":"shift_release"]}}
                next=max(next+(key["gap"] as? Double ?? gap),ProcessInfo.processInfo.systemUptime)
            }
            let intervals=zip(times,times.dropFirst()).map{($1-$0)*1000}.sorted()
            func percentile(_ n:Double)->Double {intervals.isEmpty ? 0:intervals[min(intervals.count-1,Int(Double(intervals.count-1)*n))]}
            let maximumGap:Double=intervals.last ?? 0.0
            let timingObjects=edgeTiming.map{["guardBegan":$0.guardBegan,"guardEnded":$0.guardEnded,"preparedAt":$0.preparedAt,"postedAt":$0.postedAt,"down":$0.down,"modifier":$0.modifier] as [String:Any]}
            return ["passed":true,"plannedKeys":keys.count,"postedDowns":downCount,"postedUps":upCount,"nominalGapMs":gap*1000,"downIntervalsMs":intervals,"controlledCadence":plan != nil,"keyboardOwnerOnly":keyboardOwnerOnly,"modifierPreparationRequested":modifierLeadRequested,"modifierPreparationLeadSeconds":LongModifierPreparation.leadSeconds,"modifierPreparationTiming":modifierPreparationTiming,"plannedDownUptime":plan.map{p in (0..<p.keyCount).map{p.firstDown+Double($0)*p.gap}} ?? [],"upSequenceUptime":upTimes,"downSequenceUptime":times,"originalEventTimestamps":originalEventTimestamps,"edgeTiming":timingObjects,"waitTiming":waitTiming,"senderCPUSeconds":clockCPU()-cpuBegan,"p50GapMs":percentile(0.5),"p95GapMs":percentile(0.95),"maxGapMs":maximumGap,"finishedUptime":ProcessInfo.processInfo.systemUptime,"guardProfile":guardProfile.json,"focusProfile":focusProfile.json,"localProfile":localProfile.json,"prefetchEnabled":prefetchEnabled,"prefetchTiming":prefetchTiming,"prefetchBudgetSeconds":0.010,"prefetchLimit":256,"keyHoldMinimumSeconds":keyHold,"explicitKeyHold":pacing.explicit,"actualAnchorEnabled":actualAnchor,"scheduledDownUptime":waitTiming.map{$0["target"]!},"frameGridEnabled":frameSchedule != nil,"frameGridEndEnabled":frameSchedule?.endAnchored ?? false,"actualEndEnabled":frameSchedule?.tracksActualStart ?? false,"firstDelayInjected32ms":frameSchedule != nil && delayedFirstRequested,"frameGridPeriod":frameSchedule?.period ?? 0,"framePlannedDownUptime":frameSchedule?.targets ?? [],"plannedDownScope":frameSchedule != nil ? "nominal40ms grid only; prescribed frame-rounded targets are framePlannedDownUptime; anti-burst actual waits are scheduledDownUptime":(actualAnchor ? "original request grid only; actual waits anchored to first actual down; see scheduledDownUptime":"original absolute request grid")]
        }
        let began=ProcessInfo.processInfo.systemUptime
        while !cancelled(),!FileManager.default.fileExists(atPath:root.appendingPathComponent("quit").path),ProcessInfo.processInfo.systemUptime-began<1200 {
            let request=root.appendingPathComponent("request.json")
            if let data=try? Data(contentsOf:request),let value=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
                try? FileManager.default.removeItem(at:request)
                var result=run(value)
                if transitEnabled {
                    let profile:[String:Any] = ["originalEventTimestamps":originalEventTimestamps,"edges":transitEdges,
                        "holdWaitTiming":holdWaitTiming,"runPassed":result["passed"] as? Bool ?? false,
                        "actualTextStored":false,"keysPostedByObserver":0,
                        "scope":"profile-only observed post-call return and wait intervals; includes caller descheduling; not exact kernel enqueue time; event values untouched"]
                    try? JSONSerialization.data(withJSONObject:profile,options:[.sortedKeys]).write(to:root.appendingPathComponent("sender-transit.json"),options:.atomic)
                }
                result["execution"]=LongSenderExecution.evidence
                result["phaseGridRequested"]=ProcessInfo.processInfo.environment["HANQ_LONG_PHASE_GRID"]=="1"
                result["frameGridRequested"]=ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_GRID"]=="1"
                result["frameGridEndRequested"]=ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_END"]=="1"
                result["actualEndRequested"]=ProcessInfo.processInfo.environment["HANQ_LONG_ACTUAL_END"]=="1"
                guard JSONSerialization.isValidJSONObject(result) else{exit(3)}
                if let data=try? JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]){try? data.write(to:root.appendingPathComponent("done.json"),options:.atomic)}
            }
            Thread.sleep(forTimeInterval:0.002)
        }
        mirror.stop();Thread.sleep(forTimeInterval:0.05)
    }
}
