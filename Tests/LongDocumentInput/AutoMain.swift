import AppKit
import Carbon

struct LongTrial {
    let name:String,source:String,inserted:String,keys:[LongKey]
    var gap=0.008,bodyCount=10000,stale=false,forced=false,replaceAll=false
    var expectedSource:String?=nil
}
func longTrials()->[LongTrial] {
    var rows:[LongTrial]=[]
    let env=ProcessInfo.processInfo.environment
    let longCorpus=env["HANQ_LONG_CORPUS_FOURFOLD"]=="1"
    guard env["HANQ_LONG_CORPUS_FOURFOLD"]==nil || (longCorpus && env["HANQ_LONG_CONTROLLED_CADENCE"]=="1" && env["HANQ_LONG_CASE"]=="continuous sentence 40ms") else{return []}
    for gap in [0.040,0.020,0.008] {
        let repetitions=longCorpus && gap==0.04 ? 32:8
        rows.append(.init(name:"continuous sentence \(Int(gap*1000))ms",source:longTwoSet,inserted:String(repeating:longSentence,count:repetitions),keys:Array(repeating:longSentenceKeys,count:repetitions).flatMap{$0},gap:gap))
    }
    if ProcessInfo.processInfo.environment["HANQ_LONG_ASCII_CONTROL"]=="1" {
        // Same fixed physical sequence, using ABC to separate Korean IME work.
        // This never derives an expectation from observed editor contents.
        let ascii=[0:"a",1:"s",2:"d",3:"f",4:"h",5:"g",12:"q",13:"w",14:"e",15:"r",32:"u",37:"l",40:"k",46:"m",47:".",49:" "]
        guard rows.allSatisfy({$0.keys.allSatisfy{ascii[$0.code] != nil}}) else{return []}
        return rows.map{trial in
            let expected=trial.keys.map{key in key.shift ? ascii[key.code]!.uppercased():ascii[key.code]!}.joined()
            return LongTrial(name:trial.name,source:longABC,inserted:expected,keys:trial.keys,gap:trial.gap)
        }
    }
    for item in lateLayoutCases where item.name=="final" {
        let word=item.keys.map{LongKey(code:Int($0.0),shift:$0.1)}
        rows.append(.init(name:"layout continuous \(item.sourceID)",source:item.sourceID,inserted:String(repeating:item.joined,count:32),keys:Array(repeating:word,count:32).flatMap{$0}))
    }
    var staleKeys=Array(repeating:longSentenceKeys,count:4).flatMap{$0};staleKeys[0].gap=0.08
    rows.append(.init(name:"temporarily unreadable AX role then normal continuous",source:longTwoSet,inserted:String(repeating:longSentence,count:4),keys:staleKeys,stale:true))
    let ganSpace=longGan+[LongKey(code:49)]
    rows.append(.init(name:"forced Roman then continuous",source:longTwoSet,inserted:"아 "+String(repeating:"간 ",count:24),keys:[LongKey(code:2),LongKey(code:40),LongKey(code:49)]+Array(repeating:ganSpace,count:24).flatMap{$0},forced:true))
    let toggle=LongKey(code:54,rightCommand:true)
    rows.append(.init(name:"fast Korean English Korean",source:longTwoSet,inserted:"간abc간",keys:longGan+[toggle]+longABCKeys+[toggle]+longGan))
    rows.append(.init(name:"Select All switch replacement",source:longTwoSet,inserted:"abc",keys:longGan+[LongKey(code:0,command:true),toggle]+longABCKeys,replaceAll:true,expectedSource:longABC))
    rows.append(.init(name:"forced Roman and immediate switch",source:longTwoSet,inserted:"아ab",keys:[LongKey(code:2),LongKey(code:40),toggle]+Array(longABCKeys.prefix(2)),forced:true,expectedSource:longABC))
    rows.append(.init(name:"committed syllable delete retype first switch",source:longTwoSet,inserted:"ㅁabc",keys:longGan+[LongKey(code:51),LongKey(code:0),toggle]+longABCKeys,gap:0.04,expectedSource:longABC))
    let roman=[17,40,2,37,2,45,38,3,14,46].enumerated().map{LongKey(code:$0.element,shift:$0.offset==0)}
    var conversion=LongKey(code:61,rightOption:true)
    if let raw=ProcessInfo.processInfo.environment["HANQ_LONG_MANUAL_SWITCH_GAP_MS"] {
        guard let ms=Double(raw),(0...200).contains(ms) else{return []};conversion.gap=ms/1000
    }
    rows.append(.init(name:"manual conversion immediate switch",source:longABC,inserted:"싸이월드간",keys:roman+Array(repeating:LongKey(code:123,shift:true),count:9)+[LongKey(code:123,shift:true,gap:0.08)]+[conversion,toggle]+longGan,expectedSource:longTwoSet))
    return rows
}
final class LongAuto:NSObject,NSApplicationDelegate {
    let root:URL,sourceState=LongSourceState(),trials:[LongTrial]
    var longCorpusEnabled:Bool {ProcessInfo.processInfo.environment["HANQ_LONG_CORPUS_FOURFOLD"]=="1"}
    let singleParagraph=ProcessInfo.processInfo.environment["HANQ_LONG_SINGLE_PARAGRAPH"]=="1"
    var window:NSWindow!,field=longField(.zero),retired:[LongField]=[]
    var rows:[[String:Any]]=[],index=0,done=false,productTimer:Timer?
    var controlled:LongCadencePlan?
    var finalProof:LongFinalProof?
    var senderEvidenceLoad:[String:Any]=[:]
    var probePreparation:[[String:Any]]=[]
    var probeEnabled:Bool {ProcessInfo.processInfo.environment["HANQ_390_PROBE"]=="1"}
    var productPID:Int?,monitoringBefore:[String:Any]=[:]
    let status=NSTextField(wrappingLabelWithString:"")
    init(_ root:URL){
        self.root=root;let all=longTrials(),env=ProcessInfo.processInfo.environment
        if env["HANQ_LONG_CASE"]=="native delete prefix"{trials=[LongTrial(name:"native committed delete prefix",source:longTwoSet,inserted:"ㅁ",keys:longGan+[LongKey(code:51),LongKey(code:0)],gap:0.04)]}
        else if let name=env["HANQ_LONG_CASE"] {trials=all.filter{$0.name==name}}
        else if let raw=env["HANQ_LONG_CASES"] {
            if let data=raw.data(using:.utf8),let names=(try? JSONSerialization.jsonObject(with:data)) as? [String],
               !names.isEmpty,Set(names).count==names.count,Set(names).isSubset(of:Set(all.map(\.name))) {
                trials=all.filter{names.contains($0.name)}
            }else{trials=[]}
        }
        else if env["HANQ_LONG_NORMAL_ONLY"]=="1"{trials=Array(all.prefix(3))}
        else if env["HANQ_LONG_RECOVERY_ONLY"]=="1"{trials=Array(all.dropFirst(3))}
        else{trials=all}
    }
    var now:Double {ProcessInfo.processInfo.systemUptime}
    func later(_ seconds:Double,_ action:@escaping()->Void){
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds){
            if !self.done,FileManager.default.fileExists(atPath:self.root.appendingPathComponent("quit").path){self.finish("controller_cancelled");return}
            action()
        }
    }
    func applicationDidFinishLaunching(_ note:Notification) {
        longInstallMenus();window=LongTimingWindow(contentRect:NSRect(x:170,y:150,width:820,height:550),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="한Q 긴 본문 자동 입력 검증"
        status.frame=NSRect(x:20,y:492,width:780,height:40);window.contentView!.addSubview(status)
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        longWrite(root,"ready.json",["pid":getpid(),"cases":trials.count,"syntheticHID":true,"physicalKeys":false,"bodyCount":10000,"actualTextStored":false,"initialSource":sourceState.original.map(longSourceID) ?? "","initialManageableEnabled":sourceState.initiallyEnabled,"initialSelectableIncludingOSManaged":sourceState.initiallySelectable])
        guard !trials.isEmpty else{finish("empty_trial_plan");return}
        if let data=try? Data(contentsOf:root.appendingPathComponent("product.json")),let record=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let pid=record["main_pid"] as? Int,let identity=record["app"] as? [String:Any],let path=identity["path"] as? String {
            let product=LongProductIdentity(pid:pid,path:path+"/Contents/MacOS/HanQ")
            productPID=pid
            productTimer=Timer.scheduledTimer(withTimeInterval:0.05,repeats:true){[weak self] _ in
                guard let self,!self.done else{return}
                if !product.alive {
                    longWrite(self.root,"product-exit.json",["pid":pid,"uptime":self.now,"caseIndex":self.index,"originalKeyDowns":self.field.observedOriginalDowns,"repairKeyDowns":self.field.observedRepairDowns])
                    self.finish("product_exited")
                }
            }
        }else if FileManager.default.fileExists(atPath:root.appendingPathComponent("product.json").path){
            finish("invalid_product_record");return
        }
        later(0.4){self.awaitInitialFocus(deadline:self.now+2,attempt:0)}
    }
    func awaitInitialFocus(deadline:Double,attempt:Int) {
        guard !done else{return}
        let checks:[String:Bool]=["active":NSApp.isActive,"keyWindow":NSApp.keyWindow?.isKeyWindow==true,
            "frontMatches":NSWorkspace.shared.frontmostApplication?.processIdentifier==getpid(),"secureOff":!IsSecureEventInputEnabled()]
        let ready=checks.values.allSatisfy{$0}
        longWrite(root,"initial-focus-readiness.json",["ready":ready,"checks":checks,"attempts":attempt+1,
            "uptime":now,"deadline":deadline,"keysPosted":0,"sourceChanges":0,
            "scope":"initial read-only readiness; original activation once; next() rechecks; no repeated activation or safety cache"])
        if ready || now>=deadline{next();return}
        later(0.05){self.awaitInitialFocus(deadline:deadline,attempt:attempt+1)}
    }
    func finish(_ reason:String) {
        guard !done else{return};done=true;productTimer?.invalidate();field.forceRoman=false;field.staleRole=false
        let restored=sourceState.restore(),passed=reason=="completed" && rows.count==trials.count && rows.allSatisfy{$0["passed"] as? Bool==true} && restored
        try? Data().write(to:root.appendingPathComponent("quit"))
        var result:[String:Any] = ["passed":passed,"reason":reason,"cases":rows,"plannedCases":trials.map(\.name),"singleParagraph":singleParagraph,"restored":restored,"restoredSource":longSource(),"enabledAfter":LongSourceState.enabled(),"selectableAfterIncludingOSManaged":LongSourceState.enabled(false),"physicalKeys":false,"actualTextStored":false]
        if controlled != nil,!passed {
            field.stageTiming.stop();field.workTiming.stop()
            result["abortObservation"]=["observedAt":now,"originalDowns":field.observedOriginalDowns,"repairDowns":field.observedRepairDowns,
                "receiverOriginalReceiptTimes":field.originalReceiptTimes,"receiverOriginalHandledTimes":field.originalHandledTimes,
                "receiverOriginalEventTimestamps":field.originalEventTimestamps,"receiverOriginalEventTags":field.originalEventTags,
                "receiverStages":field.stageTiming.json,"receiverWork":field.workTiming.json,
                "scope":"partial metadata after source-cleanup attempt; not a complete input result; no text or key contents"]
        }
        let backgroundResult=controlled != nil && passed
        if !backgroundResult{longWrite(root,"results.json",result)}
        status.stringValue=passed ? "전체 통과 · 원래 입력 소스 복원":"중단: \(reason) · 원래 소스 복원 \(restored)"
        if !restored,sourceState.needsCleanup {
            status.stringValue="중단: \(reason) · 다른 앱의 소스는 바꾸지 않았습니다. 이 창으로 돌아와 복원 버튼을 누르세요."
            _=OwnedInputSourceCleanup(window:window,restore:{self.sourceState.restore()},completed:{
                longWrite(self.root,"cleanup.json",["restoredAfterReturn":true,"originalTestPassed":false]);NSApp.terminate(nil)
            })
        }
        if passed {
            func terminateAfterPublication(){
                // Profiling only, after restoration; no new keys are admitted.
                if let raw=ProcessInfo.processInfo.environment["HANQ_LONG_POST_RESTORE_HOLD_SECONDS"],let hold=Double(raw),(0.1...35).contains(hold) {
                    DispatchQueue.main.asyncAfter(deadline:.now()+hold){NSApp.terminate(nil)}
                }else{NSApp.terminate(nil)}
            }
            if backgroundResult {
                let root=self.root
                DispatchQueue.global(qos:.userInitiated).async {
                    longWrite(root,"results.json",result)
                    DispatchQueue.main.async{terminateAfterPublication()}
                }
            }else{terminateAfterPublication()}
        }
    }
    func monitoringState()->[String:Any] {
        productPID.map{LongProductIdentity.monitoringState(pid:$0)} ?? ["allExpectedTapsActive":true,"controlWithoutProduct":true]
    }
    func awaitMonitoring(deadline:Double,completion:@escaping()->Void) {
        guard !done else{return}
        guard NSApp.isActive,window.firstResponder === field else{finish("focus_lost_during_monitoring_warmup");return}
        let state=monitoringState()
        if state["allExpectedTapsActive"] as? Bool==true {monitoringBefore=state;completion();return}
        if now>=deadline {longWrite(root,"monitoring-unavailable.json",state);finish("product_monitoring_unavailable");return}
        status.stringValue="입력 감시 준비 확인 중 · 아직 키를 보내지 않습니다."
        later(0.1){self.awaitMonitoring(deadline:deadline,completion:completion)}
    }
    func send(_ keys:[LongKey],gap:Double,warmupGuards:Bool=false,_ completion:@escaping([String:Any])->Void) {
        guard !done else{return}
        guard NSApp.isActive,window.firstResponder === field else{finish("focus_lost_before_send");return}
        try? FileManager.default.removeItem(at:root.appendingPathComponent("done.json"))
        var request:[String:Any]=["pid":getpid(),"gap":gap,"keys":keys.map(\.json)]
        if warmupGuards{request["warmupGuards"]=true}
        if controlled != nil && keys.count==controlled?.keyCount{request["controlledCadence"]=true}
        let deadline=now+max(8,Double(keys.count)*gap+6)
        func poll(){
            guard !done else{return}
            guard NSApp.isActive,window.firstResponder === field else{finish("focus_lost_during_send");return}
            let evidenceURL=root.appendingPathComponent("done.json")
            if controlled != nil,FileManager.default.fileExists(atPath:evidenceURL.path) {
                LongSenderEvidenceLoader.load(evidenceURL){value,timing in
                    guard !self.done else{return}
                    guard NSApp.isActive,self.window.firstResponder === self.field else{self.finish("focus_lost_loading_sender_evidence");return}
                    guard self.now<deadline else{self.finish("sender_evidence_timeout");return}
                    guard let value,value["passed"] as? Bool==true else{self.finish("sender_evidence_unavailable_or_failed");return}
                    self.senderEvidenceLoad=timing;completion(value)
                }
                return
            }
            if let data=try? Data(contentsOf:evidenceURL),let value=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
                guard value["passed"] as? Bool==true else{finish("sender_guard_aborted");return};completion(value);return
            }
            guard now<deadline else{finish("sender_timeout");return};later(0.01,poll)
        }
        if controlled != nil && keys.count==controlled?.keyCount {
            let root=self.root,payload=request
            DispatchQueue.global(qos:.userInitiated).async {
                let began=ProcessInfo.processInfo.systemUptime,offMain = !Thread.isMainThread
                longWrite(root,"request.json",payload)
                longWrite(root,"request-publication.json",["beganUptime":began,
                    "endedUptime":ProcessInfo.processInfo.systemUptime,"publishedOffMainThread":offMain])
                DispatchQueue.main.async{poll()}
            }
        }else{longWrite(root,"request.json",request);poll()}
    }
    func sendTrial(_ t:LongTrial,prefix:String,suffix:String,sentAt:Double){
        if controlled != nil,ProcessInfo.processInfo.environment["HANQ_LONG_EARLY_FINAL_PROOF"]=="1" {
            finalProof=LongFinalProof()
            let expected=prefix+t.inserted+suffix,caret=prefix.utf16.count+t.inserted.utf16.count
            field.afterOriginalHandled={ [weak self] in
                guard let self,self.field.observedOriginalDowns==t.keys.count else{return}
                let matches=NSApp.isActive && self.window.firstResponder === self.field &&
                    self.field.observedRepairDowns==0 && self.field.string.utf16.elementsEqual(expected.utf16) &&
                    self.field.selectedRange()==NSRange(location:caret,length:0) && longSource()==(t.expectedSource ?? t.source)
                self.finalProof?.observe(at:self.now,handled:self.field.lastOriginalHandled,complete:true,matches:matches)
            }
        }
        func verifyResult(_ sender:[String:Any]){self.verify(t,prefix:prefix,suffix:suffix,sender:sender,sentAt:sentAt,deadline:self.now+5,stable:nil)}
        guard t.name=="manual conversion immediate switch" else{send(t.keys,gap:t.gap,verifyResult);return}
        // Establish the selected-word precondition before testing conversion
        // followed immediately by the source switch. Posting arrows is no proof
        // that the editor has applied their selection yet.
        send(Array(t.keys.prefix(20)),gap:t.gap){first in
            let deadline=self.now+3
            func awaitSelection(_ stable:Double?){
                guard !self.done else{return}
                let good=self.field.string.utf16.elementsEqual((prefix+"Tkdldnjfem"+suffix).utf16) && self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:10) && longSource()==longABC
                let began=good ? (stable ?? self.now):nil
                if let began,self.now-began>=0.12 {
                    longWrite(self.root,"manual-precondition.json",["wholeUTF16Exact":true,"selectionMatched":true,"sourceMatched":true,"uptime":self.now,"stableMilliseconds":120,"wallTime":Date().timeIntervalSince1970])
                    self.send(Array(t.keys.dropFirst(20)),gap:t.gap){second in
                        let combined:[String:Any]=["passed":true,"plannedKeys":t.keys.count,"postedDowns":(first["postedDowns"] as? Int ?? 0)+(second["postedDowns"] as? Int ?? 0),"postedUps":(first["postedUps"] as? Int ?? 0)+(second["postedUps"] as? Int ?? 0),"finishedUptime":second["finishedUptime"] as? Double ?? self.now,"nominalGapMs":t.gap*1000,"groups":[first,second],"selectionPreparedSeparately":true]
                        verifyResult(combined)
                    };return
                }
                guard self.now<deadline else{self.finish("manual_selection_precondition_unmet");return}
                self.later(0.02){awaitSelection(began)}
            };awaitSelection(nil)
        }
    }
    func next(){
        guard !done else{return}
        guard ownedInputSourceLocalFocus() else{finish("focus_lost_before_preparation");return}
        guard index<trials.count else{finish("completed");return}
        probePreparation=[]
        finalProof=nil
        let t=trials[index];status.stringValue="\(index+1)/\(trials.count) · \(t.name) · 합성 입력 중"
        field.forceRoman=false;field.staleRole=false;field.inputContext?.discardMarkedText();field.removeFromSuperview();retired.append(field)
        field=longField(NSRect(x:0,y:0,width:770,height:440));let scroll=NSScrollView(frame:NSRect(x:20,y:30,width:780,height:450));scroll.hasVerticalScroller=true;scroll.documentView=field;field.isVerticallyResizable=true;field.autoresizingMask=[.width]
        for child in window.contentView!.subviews where child is NSScrollView{child.removeFromSuperview()}
        window.contentView!.addSubview(scroll);window.makeFirstResponder(field);_=field.inputContext
        guard sourceState.select(longTwoSet) else{finish("source_unavailable");return}
        later(0.25){
            guard !self.done else{return}
            guard self.sourceState.select(t.source) else{self.finish("trial_source_unavailable");return}
            if self.probeEnabled && t.source==KoreanKeyboardLayout.threeSet390ID {self.probePreparation.append(probe390Context(self.field).merging(["phase":"source_selected"]){_,new in new})}
            self.later(0.25){self.send([LongKey(code:49),LongKey(code:51)],gap:0.04){_ in
                self.later(0.1){
                    if self.probeEnabled && t.source==KoreanKeyboardLayout.threeSet390ID {self.probePreparation.append(probe390Context(self.field).merging(["phase":"after_warmup"]){_,new in new})}
                    self.field.inputContext?.discardMarkedText();let (prefix,suffix)=longContext(t.bodyCount,singleParagraph:self.singleParagraph)
                    self.field.string=prefix+suffix;self.field.setSelectedRange(NSRange(location:prefix.utf16.count,length:0));self.field.scrollRangeToVisible(self.field.selectedRange())
                    self.field.observedOriginalDowns=0;self.field.observedRepairDowns=0;self.field.forcedRoman=0;self.field.pasteCalls=0;self.field.resetReceiptTiming()
                    if t.name.contains("delete"){self.field.deletionCaret=prefix.utf16.count;self.field.deletionSuffixCount=suffix.utf16.count}
                    self.field.staleRole=t.stale
                    if self.probeEnabled && t.source==KoreanKeyboardLayout.threeSet390ID {self.field.probe390=Long390Observation(prefix:prefix,suffix:suffix,keys:t.keys);self.field.probe390?.record(self.field,"baseline_reset")}
                    self.later(0.4){
                        guard self.field.string.utf16.elementsEqual((prefix+suffix).utf16),self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:0),longSource()==t.source else{self.finish("invalid_trial_baseline");return}
                        func beginSend(){
                            guard self.field.string.utf16.elementsEqual((prefix+suffix).utf16),self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:0),longSource()==t.source else{self.finish("changed_baseline_during_hold");return}
                            longWrite(self.root,"idle-end.json",["case":t.name,"uptime":self.now,"baselineVerified":true])
                            self.awaitMonitoring(deadline:self.now+10){
                                guard self.field.string.utf16.elementsEqual((prefix+suffix).utf16),self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:0),longSource()==t.source else{self.finish("changed_baseline_during_monitoring_warmup");return}
                                self.field.forceRoman=t.forced;self.field.staleRole=t.stale
                                let sentAt=self.now
                                if ProcessInfo.processInfo.environment["HANQ_LONG_CONTROLLED_CADENCE"] != "1" {longWrite(self.root,"trial-start.json",["case":t.name,"index":self.index,"uptime":sentAt,"bodyCount":t.bodyCount,"nominalGapMs":t.gap*1000,"productMonitoring":self.monitoringBefore,"wallTime":Date().timeIntervalSince1970])}
                                self.field.probe390?.record(self.field,"before_send")
                                func dispatchTrial(){
                                    longWrite(self.root,"trial-start.json",["case":t.name,"index":self.index,"uptime":self.now,"bodyCount":t.bodyCount,"nominalGapMs":t.gap*1000,"productMonitoring":self.monitoringBefore,"wallTime":Date().timeIntervalSince1970])
                                    guard self.field.string.utf16.elementsEqual((prefix+suffix).utf16),self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:0),longSource()==t.source else{self.finish("changed_baseline_before_controlled_send");return}
                                    self.field.stageTiming.start();self.field.workTiming.start()
                                    self.sendTrial(t,prefix:prefix,suffix:suffix,sentAt:self.now)
                                }
                                if ProcessInfo.processInfo.environment["HANQ_LONG_CONTROLLED_CADENCE"]=="1" {
                                    guard self.trials.count==1,["continuous sentence 20ms","continuous sentence 40ms"].contains(t.name),(t.keys.count==368 || (self.longCorpusEnabled && t.keys.count==1472 && t.gap==0.04)),[0.02,0.04].contains(t.gap) else{self.finish("invalid_controlled_trial");return}
                                    self.send([],gap:0.02,warmupGuards:true){warmup in
                                    longWrite(self.root,"sender-warmup.json",warmup)
                                    guard self.field.string.utf16.elementsEqual((prefix+suffix).utf16),self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:0),longSource()==t.source else{self.finish("changed_baseline_after_guard_warmup");return}
                                    func buildPlan(_ base:Double){
                                    guard NSApp.isActive,self.window.firstResponder === self.field,self.field.observedOriginalDowns==0,self.field.observedRepairDowns==0,self.field.string.utf16.elementsEqual((prefix+suffix).utf16),self.field.selectedRange()==NSRange(location:prefix.utf16.count,length:0),longSource()==t.source else{self.finish("changed_baseline_after_settling");return}
                                    self.monitoringBefore=self.monitoringState()
                                    guard self.monitoringBefore["allExpectedTapsActive"] as? Bool==true else{self.finish("monitoring_changed_during_settling");return}
                                    let plan=LongCadencePlan.make(now:base,gap:t.gap,keyCount:t.keys.count);self.controlled=plan
                                    longWrite(self.root,"cpu-plan.json",["schema":plan.schema,"keyCount":plan.keyCount,"gap":plan.gap,"idleStart":plan.idleStart,"inputStart":plan.inputStart,"firstDown":plan.firstDown,"end":plan.end])
                                    self.later(0.8){
                                        guard let data=try? Data(contentsOf:self.root.appendingPathComponent("cpu-sampler-ready.json")),let ready=try? JSONSerialization.jsonObject(with:data) as? [String:Any],ready["ready"] as? Bool==true,self.now<plan.idleStart else{self.finish("cpu_sampler_not_ready");return}
                                        self.later(max(0,plan.inputStart-self.now),dispatchTrial)
                                    }
                                    }
                                    func startPlan(){
                                        let endAligned=ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_END"]=="1"
                                        guard !endAligned || ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_GRID"]=="1" else{self.finish("invalid_frame_end_options");return}
                                        let rawPhase=ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_PHASE"]
                                        guard let fraction=LongFramePhaseSelection.fraction(raw:rawPhase,frameGrid:ProcessInfo.processInfo.environment["HANQ_LONG_FRAME_GRID"]=="1") else{self.finish("invalid_frame_phase_option");return}
                                        guard ProcessInfo.processInfo.environment["HANQ_LONG_DISPLAY_PHASE"]=="1" else{buildPlan(self.now);return}
                                        guard t.gap==0.04,let display=self.window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else{self.finish("display_phase_unavailable");return}
                                        LongDisplayCalibration().collect(display:CGDirectDisplayID(display.uint32Value)){phase,evidence in
                                            guard !self.done else{return}
                                            let selectedAt=self.now
                                            let offset=endAligned ? LongFrameSchedule.span(keyCount:t.keys.count):0
                                            guard let phase,let base=phase.base(now:selectedAt,fraction:fraction,alignedOffset:offset),self.window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == display else{
                                                longWrite(self.root,"display-phase.json",evidence);self.finish("display_phase_invalid");return
                                            }
                                            let plan=LongCadencePlan.make(now:base,gap:t.gap,keyCount:t.keys.count)
                                            var proof=evidence;proof["base"]=base;proof["firstDown"]=plan.firstDown;proof["selectionUptime"]=selectedAt;proof["finishedUptime"]=self.now;proof["targetPhaseFraction"]=fraction;proof["alignedOffsetSeconds"]=offset
                                            proof["phaseSelectionSchema"]=1;proof["phaseOverrideRequested"]=rawPhase != nil
                                            longWrite(self.root,"display-phase.json",proof)
                                            buildPlan(base)
                                        }
                                    }
                                    let settling=Double(ProcessInfo.processInfo.environment["HANQ_LONG_SETTLING_SECONDS"] ?? "0") ?? -1
                                    guard [0.0,12.0].contains(settling) else{self.finish("invalid_settling_duration");return}
                                    if settling==0{startPlan()}else{
                                        let began=self.now
                                        longWrite(self.root,"settling-warmup.json",["beganUptime":began,"expectedEndUptime":began+settling,"seconds":settling,"completed":false,"keysPosted":0,"scope":"baseline/source transition settling before CPU plan; no extra AX query"])
                                        self.later(settling){
                                            guard !self.done else{return}
                                            longWrite(self.root,"settling-warmup.json",["beganUptime":began,"endedUptime":self.now,"seconds":settling,"completed":true,"keysPosted":0,"observedOriginalDowns":self.field.observedOriginalDowns,"observedRepairDowns":self.field.observedRepairDowns,"scope":"baseline/source transition settling before CPU plan; no extra AX query"])
                                            startPlan()
                                        }
                                    }
                                    }
                                }else{self.field.stageTiming.start();self.field.workTiming.start();self.sendTrial(t,prefix:prefix,suffix:suffix,sentAt:sentAt)}
                            }
                        }
                        let hold=Double(ProcessInfo.processInfo.environment["HANQ_LONG_IDLE_SECONDS"] ?? "0") ?? 0
                        if hold>0,hold<=30 {
                            longWrite(self.root,"idle-start.json",["case":t.name,"uptime":self.now,"bodyCount":t.bodyCount,"seconds":hold,"baselineVerified":true])
                            self.later(hold,beginSend)
                        }else{beginSend()}
                    }
                }
            }}
        }
    }
    func verify(_ t:LongTrial,prefix:String,suffix:String,sender:[String:Any],sentAt:Double,deadline:Double,stable:Double?){
        guard !done else{return}
        guard NSApp.isActive,window.firstResponder === field else{finish("focus_lost_during_verify");return}
        let expected=t.replaceAll ? t.inserted:prefix+t.inserted+suffix
        let caret=t.replaceAll ? t.inserted.utf16.count:prefix.utf16.count+t.inserted.utf16.count
        let exact=field.string.utf16.elementsEqual(expected.utf16),selection=field.selectedRange()==NSRange(location:caret,length:0),source=longSource()==(t.expectedSource ?? t.source)
        let repairObserved=field.observedRepairDowns>0
        let repair = !t.forced || (field.forcedRoman>0 && repairObserved)
        let normalKeyDelivery = (!t.name.hasPrefix("continuous sentence") && !(t.stale && !repairObserved)) || (field.observedOriginalDowns==(sender["postedDowns"] as? Int ?? -1) && field.observedRepairDowns==0)
        let deletionScenario = !t.name.contains("committed") || (field.deletionEvidence["markedBeforeDelete"] as? Bool==false && field.deletionEvidence["beforeDeleteState"] as? String=="gan" && field.deletionEvidence["afterDeleteState"] as? String=="empty" && field.deletionEvidence["afterRetypeState"] as? String=="mieum")
        let first=(exact && selection && source && repair && normalKeyDelivery && deletionScenario) ? (stable ?? now):nil
        finalProof?.observe(at:now,handled:field.lastOriginalHandled,complete:field.observedOriginalDowns==t.keys.count,
            matches:exact && selection && source && repair && normalKeyDelivery && deletionScenario)
        if now<deadline && (first==nil || now-first!<0.12){later(0.02){self.verify(t,prefix:prefix,suffix:suffix,sender:sender,sentAt:sentAt,deadline:deadline,stable:first)};return}
        let sentEnd=sender["finishedUptime"] as? Double ?? sentAt
        var row:[String:Any]=["case":t.name,"passed":exact && selection && source && repair && normalKeyDelivery && deletionScenario,"deletionScenarioMatched":deletionScenario,"normalKeyDeliveryMatched":normalKeyDelivery,"source":t.source,"sourceMatched":source,"bodyCount":t.bodyCount,"expectedInserted":t.inserted,"wholeUTF16Exact":exact,"selectionMatched":selection,"difference":longDifference(field.string,expected),"deletionEvidence":field.deletionEvidence,"selectionLocation":field.selectedRange().location,"selectionLength":field.selectedRange().length,"forcedOriginalLetters":field.forcedRoman,"repairKeyDowns":field.observedRepairDowns,"originalKeyDowns":field.observedOriginalDowns,"repairObserved":repairObserved,"repairRequirementMatched":repair,"repairExerciseRequired":t.forced,"staleAXRoleOnlyNoCompositionFault":t.stale,"staleAXRoleInjected":t.stale,"confirmAfterLastPostMs":((first ?? now)-sentEnd)*1000,"sendToStableMs":((first ?? now)-sentAt)*1000,"sender":sender]
        if let probe=field.probe390 {probe.record(field,"verification");row["probe390"]=probe.json;row["probePreparation"]=probePreparation}
        row["pasteCalls"]=field.pasteCalls
        row["lastPasteReceivedUptime"]=field.lastPasteReceived
        row["lastPasteHandledUptime"]=field.lastPasteHandled
        if t.name=="manual conversion immediate switch",let groups=sender["groups"] as? [[String:Any]],groups.count==2,
           let times=groups[1]["downSequenceUptime"] as? [Double],times.count>=2 {
            row["manualSwitchDownUptime"]=times[1]
            row["switchPostedBeforePasteHandled"]=field.pasteCalls>0 && times[1]<field.lastPasteHandled
            row["switchDownToVerifiedMs"]=((first ?? now)-times[1])*1000
            row["conversionDownToSwitchDownMs"]=(times[1]-times[0])*1000
        }
        row["receiverFirstOriginalUptime"]=field.firstOriginalReceived
        row["receiverLastOriginalUptime"]=field.lastOriginalReceived
        row["receiverLastHandledUptime"]=field.lastOriginalHandled
        row["receiverHandlingSeconds"]=field.originalHandlingSeconds
        row["receiverCheckpoints"]=field.receiptCheckpoints
        // Times/counts only, bounded to the sender's existing1500-key maximum.
        // Pair by index only for normal continuous cases whose complete original
        // key count matches the sender; modifier/manual groups differ in shape.
        row["receiverOriginalReceiptTimes"]=field.originalReceiptTimes
        row["receiverOriginalEventTimestamps"]=field.originalEventTimestamps
        row["receiverOriginalEventTags"]=field.originalEventTags
        row["receiverOriginalHandledTimes"]=field.originalHandledTimes
        row["receiverTimingClipped"]=field.observedOriginalDowns>1500
        field.stageTiming.stop();field.workTiming.stop()
        row["receiverStages"]=field.stageTiming.json
        row["receiverWork"]=field.workTiming.json
        row["receiverFinalProof"]=finalProof?.json ?? ["enabled":false]
        row["lastReceiptAfterLastPostMs"]=(field.lastOriginalReceived-sentEnd)*1000
        row["lastHandledAfterLastPostMs"]=(field.lastOriginalHandled-sentEnd)*1000
        let monitoringAfter=monitoringState()
        row["inputResultMatched"]=row["passed"]
        row["productMonitoringBefore"]=monitoringBefore;row["productMonitoringAfter"]=monitoringAfter
        row["passed"]=(row["passed"] as? Bool==true) && (monitoringAfter["allExpectedTapsActive"] as? Bool==true)
        longWrite(root,"trial-end.json",["index":index,"case":t.name,"uptime":now,"wallTime":Date().timeIntervalSince1970,"passed":row["passed"] as? Bool==true,"scope":"input verification complete; source restoration follows outside this interval"])
        row["senderEvidenceLoad"]=senderEvidenceLoad
        rows.append(row);index+=1
        let progress:[String:Any] = ["completed":rows.count,"cases":rows]
        if row["passed"] as? Bool != true{longWrite(root,"progress.json",progress);finish("case_failure");return}
        let hold=Double(ProcessInfo.processInfo.environment["HANQ_LONG_RESULT_HOLD_SECONDS"] ?? "0") ?? 0
        let ordinaryHold=hold>=0 && hold<=2 ? max(0.1,hold):0.1
        let verifiedAt=now
        let controlledHold=controlled.map{max(0,$0.end+0.15-now)} ?? 0
        later(max(ordinaryHold,controlledHold)){
            guard let plan=self.controlled else{longWrite(self.root,"progress.json",progress);self.next();return}
            let root=self.root
            let observer=ProcessInfo.processInfo.environment["HANQ_LONG_EVIDENCE_OBSERVER"]=="1"
            func publish(){
                let publicationBegan=self.now
                // Keep AppKit responsive during complete evidence publication.
                DispatchQueue.global(qos:.userInitiated).async {
                    let offMain = !Thread.isMainThread
                    longWrite(root,"progress.json",progress)
                    let ended=ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async {
                        guard !self.done else{return}
                        longWrite(root,"evidence-finalization.json",["verifiedAt":verifiedAt,
                            "publicationBegan":publicationBegan,"publicationEnded":ended,
                            "cpuPlanEnd":plan.end,"publishedOffMainThread":offMain,
                            "observerEnabled":observer])
                        self.next()
                    }
                }
            }
            guard observer else{publish();return}
            let observerDeadline=self.now+4
            longWrite(root,"measurement-ended.json",["cpuPlanEnd":plan.end,"endedUptime":self.now,"keysPosted":0,"scope":"CPU window ended; UI remains available; no large publication or source cleanup yet"])
            func awaitObserver(){
                guard !self.done else{return}
                if FileManager.default.fileExists(atPath:root.appendingPathComponent("evidence-observer-done").path){
                    guard NSApp.isActive,self.window.firstResponder === self.field,self.field.string.utf16.elementsEqual(expected.utf16),self.field.selectedRange()==NSRange(location:caret,length:0),longSource()==(t.expectedSource ?? t.source) else{self.finish("changed_baseline_during_evidence_observation");return}
                    publish();return
                }
                guard self.now<observerDeadline else{self.finish("evidence_observer_timeout");return}
                self.later(0.01,awaitObserver)
            }
            awaitObserver()
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if !done{finish("user_cancelled")}
        return sourceState.needsCleanup ? .terminateCancel:.terminateNow
    }
}
@main enum LongAutoMain {
    static func main(){
        if CommandLine.arguments.count==3,CommandLine.arguments[1]=="--guard-probe" {
            longWrite(URL(fileURLWithPath:CommandLine.arguments[2]),"source-guard-permission.json",["ax":AXIsProcessTrusted(),"post":CGPreflightPostEventAccess(),"pid":getpid(),"changesSource":false,"postsKeys":false]);return
        }
        guard CommandLine.arguments.count==2 else{exit(2)}
        let app=NSApplication.shared;app.setActivationPolicy(.regular)
        let delegate=LongAuto(URL(fileURLWithPath:CommandLine.arguments[1]));app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
}
