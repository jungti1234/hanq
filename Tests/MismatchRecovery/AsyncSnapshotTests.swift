import AppKit

func runAsyncSnapshotTests(){
    func pump(_ seconds:Double){RunLoop.current.run(until:Date().addingTimeInterval(seconds))}
    var heartbeat=false,finished=false
    let worker=MismatchSnapshotWorker(read:{_ in
        probeTestCheck(!Thread.isMainThread)
        Thread.sleep(forTimeInterval:0.2)
        return MismatchSnapshotResult(snapshot:nil,reason:"test_outage")
    })
    worker.request(pid:0){_ in probeTestCheck(Thread.isMainThread);finished=true}
    DispatchQueue.main.asyncAfter(deadline:.now()+0.02){heartbeat=true}
    pump(0.07);probeTestCheck(heartbeat && !finished,"worker blocked main run loop")
    pump(0.2);probeTestCheck(finished)

    let field=AXUIElementCreateApplication(12345),other=AXUIElementCreateApplication(12346)
    for refusal in ["unchanged", "moved", "selection", "body", "refused"] {
        let p = MismatchRecoveryEngine()
        let original = "앞 내가 w 뒤"
        var view = MismatchSnapshot(element: field, text: original, selection: NSRange(location: 6, length: 0))
        var candidate = MismatchRecoveryPlan(before: "앞  뒤", caret: 2)
        for code: UInt16 in [1, 31, 15, 40, 49, 13] {
            probeTestCheck(candidate.append(code: code, shift: false))
        }
        guard let plan = candidate.partialFailurePlan(text: original, selection: view.selection) else {
            fatalError("short repair fixture")
        }
        var edits = [NSRange](), presses = [Int64](), source = mismatchKoreanID
        p.enabled = true
        p.planElement = field
        p.testSource = { source }
        p.testSelectSource = { source = $0; return noErr }
        p.testSnapshot = { view }
        p.testFastContext = { true }
        p.testSelectionWritable = { _ in true }
        p.testSetRange = { target, range in
            probeTestCheck(CFEqual(field, target))
            edits.append(range)
            if refusal == "refused" && edits.count == 2 { return .cannotComplete }
            view = .init(element: field, text: original, selection: range, selectedText: range.length == 1 ? "w" : nil)
            return .success
        }
        p.testPostAtTap = { event, _ in
            if event.type == .keyDown { presses.append(event.getIntegerValueField(.keyboardEventKeycode)) }
            if refusal == "moved" { view = .init(element: other, text: original, selection: view.selection, selectedText: "w") }
            if refusal == "selection" { view = .init(element: field, text: original, selection: NSRange(location: 0, length: 0)) }
            if refusal == "body" { view = .init(element: field, text: original + "!", selection: view.selection, selectedText: "w") }
        }
        p.beginRecovery(plan, view)
        let until = Date().addingTimeInterval(1.5)
        while p.recovering && Date() < until { pump(0.004) }
        let selected = NSRange(location: 5, length: 1), caret = NSRange(location: 6, length: 0)
        probeTestCheck(!p.recovering && presses == [13], refusal)
        probeTestCheck(edits == (["unchanged","refused"].contains(refusal) ? [selected,caret] : [selected]), refusal)
        if refusal == "unchanged" { probeTestCheck(view.selection == caret && view.text == original) }
        if refusal == "refused" { probeTestCheck(view.selection == selected) }
    }
    for mode in ["accepted","late","none","prefix","selection","other","close","following","backward","gap","ambiguous","pastLimit"] {
        let p=MismatchRecoveryEngine()
        p.testSource={mismatchKoreanID}
        p.recoveryDeadline=ProcessInfo.processInfo.systemUptime+2
        p.testFastContext={true};p.recovering=true;p.enabled=true;p.planElement=field
        p.replayStarted=true
        var baseline=MismatchReplayLedger(before:"앞뒤",caret:1)
        baseline.append(source:mismatchKoreanID,keys:[(13,false)])
        p.ledger=baseline
        func add(_ code:UInt16) {
            for down in [true,false] {
                let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!
                e.flags=[];p.nextBufferedID+=1
                e.setIntegerValueField(.eventSourceUserData,value:p.nextBufferedID)
                p.pendingSources[p.nextBufferedID]=mismatchKoreanID
                p.pending.append(e)
            }
        }
        add(37);add(mode=="ambiguous" ? 37 : 15)
        if mode=="gap" { add(46);add(0) }
        let snap=MismatchSnapshot(element:field,text:"앞ㅈ뒤",selection:NSRange(location:2,length:0))
        var seen=snap,sendCount=0
        p.testSnapshot={seen}
        p.testPost={_ in sendCount+=1}
        p.drain(verifiedSnapshot:snap)
        let attempts=mode=="gap" ? 8 : 4
        probeTestCheck(sendCount==attempts && p.pending.isEmpty,"group was not sent once")
        var expected=baseline
        expected.append(source:mismatchKoreanID,keys:[(37,false),(15,false)])
        let complete=MismatchSnapshot(element:field,text:expected.text,selection:expected.selection)
        switch mode {
        case "gap":
            var observed=baseline
            observed.append(source:mismatchKoreanID,keys:[(37,false),(46,false),(0,false)])
            seen = .init(element:field,text:observed.text,selection:observed.selection)
        case "ambiguous": seen = .init(element:field,text:"앞지뒤",selection:NSRange(location:2,length:0))
        case "pastLimit":
            func poll() {
                if !p.recovering { return }
                if p.snapshotStage=="buffer_final_observation" {seen=complete}
            }
            p.testSnapshot={ poll(); return seen }
        case "accepted": seen=complete
        case "late": DispatchQueue.main.asyncAfter(deadline:.now()+0.075){seen=complete}
        case "none": break
        case "prefix": seen = .init(element:field,text:"앞지뒤",selection:NSRange(location:2,length:0))
        case "other": seen = .init(element:other,text:complete.text,selection:complete.selection)
        case "selection": seen = .init(element:field,text:complete.text,selection:NSRange(location:1,length:1))
        case "close": p.closeSession()
        case "following": add(46)
        case "backward": seen = .init(element:field,text:"앞ㅈㄱ뒤",selection:NSRange(location:3,length:0))
        default: probeTestCheck(false)
        }
        let limit=Date().addingTimeInterval(1.1)
        while p.recovering && Date()<limit {pump(0.006)}
        let verified=mode=="accepted" || mode=="late" || mode=="pastLimit"
        let kept:[Int64]
        if verified { kept=[] }
        else if mode=="prefix" || mode=="gap" { kept=[15,15] }
        else if mode=="ambiguous" { kept=[37,37,37,37] }
        else if mode=="following" { kept=[37,37,15,15,46,46] }
        else { kept=[37,37,15,15] }
        probeTestCheck(p.retainedUnconfirmed.count == kept.count - (mode=="following" ? 2 : 0),mode)
        probeTestCheck(!p.recovering && sendCount==attempts && p.pending.isEmpty,mode)
        probeTestCheck(p.retained.map{$0.getIntegerValueField(.keyboardEventKeycode)}==kept,"unconfirmed "+mode)
        p.closeSession();p.closeSession()
        probeTestCheck(p.retained.count==kept.count && sendCount==attempts,"duplicate "+mode)
        let original = p.retained.map(ObjectIdentifier.init)
        let posted = original.filter { p.retainedUnconfirmed.contains($0) }
        var copied = [String]()
        p.copyUnsent { copied.append($0); return false }
        probeTestCheck(p.retained.map(ObjectIdentifier.init) == original, "copy failed " + mode)
        p.copyUnsent { copied.append($0); return true }
        p.copyUnsent { copied.append($0); return true }
        probeTestCheck(copied == (mode == "following" ? ["m", "m"] : []), "copy scope " + mode)
        probeTestCheck(p.retained.map(ObjectIdentifier.init) == posted &&
            Set(posted) == p.retainedUnconfirmed && sendCount == attempts, "posted preserved " + mode)
    }
    print("PASS: unconfirmed input retained without reposting")
    for mode in ["resume","changed","cancelled","unsafe","stale"] {
        let probe=MismatchRecoveryEngine();probe.asyncRecoveryReads=true
        var text="앞d뒤",selection=NSRange(location:1,length:1),posts:[Int64]=[]
        var safe=true,requests=0
        var waiting:((MismatchSnapshotResult)->Void)?
        var candidate=MismatchRecoveryPlan(before:"앞뒤",caret:1);_ = candidate.append(code:2,shift:false)
        probe.enabled=true;probe.recovering=true;probe.planElement=field;probe.currentPlan=candidate
        probe.recoveryDeadline=ProcessInfo.processInfo.systemUptime+2
        probe.testFastContext={safe};probe.testSource={mismatchKoreanID}
        probe.testSnapshot={probeTestCheck(false,"async recovery used synchronous snapshot");return nil}
        probe.testAsyncRead={completion in
            requests+=1
            if requests==1{waiting=completion;return}
            DispatchQueue.main.async{
                completion(MismatchSnapshotResult(snapshot:MismatchSnapshot(element:field,text:text,selection:selection),reason:""))
            }
        }
        probe.testPost={event in
            let code=event.getIntegerValueField(.keyboardEventKeycode);posts.append(code)
            if event.type == .keyDown {
                probeTestCheck(code==2 || code==40)
                text=code==2 ? "앞ㅇ뒤":"앞아뒤";selection=NSRange(location:2,length:0)
            }
        }
        let before=MismatchSnapshot(element:field,text:text,selection:selection)
        probe.awaitSelection(candidate,before,selection,remaining:15)
        probeTestCheck(requests==1 && posts.isEmpty)
        for down in [true,false] {
            let key=CGEvent(keyboardEventSource:nil,virtualKey:40,keyDown:down)!;key.flags=[]
            probeTestCheck(probe.event(key.type,key)==nil)
        }
        probeTestCheck(probe.pending.count==2 && posts.isEmpty)
        if mode=="cancelled"{probe.park("test_cancelled")}
        if mode=="unsafe"{safe=false}
        var result=MismatchSnapshotResult(snapshot:MismatchSnapshot(element:mode=="changed" ? other:field,text:text,selection:selection),reason:"")
        if mode=="stale"{result.completedAt-=1}
        waiting?(result)
        if mode=="stale"{probeTestCheck(posts.isEmpty,"stale result edited text")}
        pump(0.15)
        if mode=="resume" || mode=="stale" {
            probeTestCheck(!probe.recovering && text=="앞아뒤" && posts==[2,2,40,40] && probe.retained.isEmpty,"queued vowel not delivered exactly once")
        }else{
            probeTestCheck(!probe.recovering && posts.isEmpty && probe.retained.count==2,"unsafe/late read replayed keys")
        }
    }
    print("PASS: blocked worker leaves main responsive; queued keys preserved; changed focus, cancelled epoch, unsafe context and stale result cannot replay")
}

func runWebSpaceTests(){
    // Edge changes the trailing NBSP to a regular space when d is inserted.
    var first=MismatchRecoveryPlan(before:"앞🙂\u{00a0}",caret:4)
    _ = first.append(code:2,shift:false)
    probeTestCheck(first.matches(text:"앞🙂 d",selection:NSRange(location:5,length:0)),"first d lost after NBSP change")
    let second=MismatchRecoveryPlan.next(previous:first,text:"앞🙂 d",selection:NSRange(location:5,length:0),code:37,shift:false)!
    probeTestCheck(second.replayRoman=="dl" && second.caret==4,"candidate discarded first key")
    var captured=second;captured.captureObserved(text:"앞🙂 dl")
    probeTestCheck(captured.before=="앞🙂 ","observed surroundings must be preserved")
    probeTestCheck(!first.matches(text:"뒤🙂 d",selection:NSRange(location:5,length:0)))
    probeTestCheck(!first.matches(text:"앞🙂  d",selection:NSRange(location:6,length:0)))
    probeTestCheck(!first.matches(text:"앞🙂\td",selection:NSRange(location:5,length:0)))

    let field=AXUIElementCreateApplication(12345)
    let p=MismatchRecoveryEngine();p.recovering=true;p.enabled=true;p.planElement=field
    p.recoveryDeadline=ProcessInfo.processInfo.systemUptime+2
    p.intendedSource=mismatchKoreanID;p.testSource={mismatchKoreanID}
    var ledger=MismatchReplayLedger(before:"앞🙂",caret:3)
    ledger.append(source:mismatchKoreanID,keys:[(49,false)])
    p.ledger=ledger
    var actual="앞🙂\u{00a0}",selection=NSRange(location:4,length:0),posts:[Int64]=[]
    p.testSnapshot={MismatchSnapshot(element:field,text:actual,selection:selection)}
    p.testPost={event in
        posts.append(event.getIntegerValueField(.keyboardEventKeycode))
        if event.type == .keyDown{actual="앞🙂 ㄱ";selection=NSRange(location:5,length:0)}
    }
    for (i,down) in [true,false].enumerated(){
        let e=CGEvent(keyboardEventSource:nil,virtualKey:15,keyDown:down)!;e.flags=[]
        p.bufferedIdentities[ObjectIdentifier(e)]=Int64(i+1);p.pendingSources[Int64(i+1)]=mismatchKoreanID;p.pending.append(e)
    }
    p.nextBufferedID=2
    p.verifyBuffered(ledger,before:MismatchSnapshot(element:field,text:"앞🙂",selection:NSRange(location:3,length:0)),remaining:0,roman:" ")
    let end=Date().addingTimeInterval(0.2)
    while p.recovering && Date()<end{RunLoop.current.run(until:Date().addingTimeInterval(0.005))}
    probeTestCheck(posts==[15,15] && p.pending.isEmpty && p.retained.isEmpty && !p.recovering,"space verification stranded queued key")
    probeTestCheck(actual=="앞🙂 ㄱ" && p.postedBuffered==2)
    print("PASS: NBSP boundary preserves first key; queued key delivered once; changed text/length/tab rejected")
}

func runEditorCoordinateTests(){
    probeTestCheck(MismatchTextReader.resolveValue(nil,error:.noValue,characterCount:{0}) == "")
    probeTestCheck(MismatchTextReader.resolveValue(nil,error:.noValue,characterCount:{1}) == nil)
    probeTestCheck(MismatchTextReader.resolveValue(nil,error:.noValue,characterCount:{nil}) == nil)
    probeTestCheck(MismatchTextReader.resolveValue(nil,error:.cannotComplete,characterCount:{0}) == nil)
    probeTestCheck(MismatchTextReader.resolveValue(nil,error:.attributeUnsupported,characterCount:{0}) == nil)
    probeTestCheck(MismatchTextReader.resolveValue("text",error:.success,characterCount:{nil}) == "text")
    // Replay the two live v42 failures: terminal paragraph representation and
    // a transient sample between first key receipt and text confirmation.
    var first=MismatchRecoveryPlan(before:"앞🙂\u{00a0}\n",caret:4)
    _ = first.append(code:2,shift:false)
    probeTestCheck(first.matches(text:"앞🙂 d",selection:NSRange(location:5,length:0)))
    var continued=MismatchRecoveryPlan.next(previous:first,text:"앞🙂 d",selection:NSRange(location:5,length:0),code:4,shift:false)!
    probeTestCheck(continued.replayRoman=="dh" && continued.caret==4)
    probeTestCheck(continued.matches(text:"앞🙂 dh",selection:NSRange(location:6,length:0)))
    continued.captureObserved(text:"앞🙂 dh")
    probeTestCheck(continued.before=="앞🙂 " && continued.roman=="dh")
    probeTestCheck(!first.matches(text:"뒤🙂 d",selection:NSRange(location:5,length:0)))
    probeTestCheck(!first.matches(text:"앞🙂 d뒤",selection:NSRange(location:5,length:0)))
    var interior=MismatchRecoveryPlan(before:"앞\n뒤",caret:1);_ = interior.append(code:2,shift:false)
    probeTestCheck(!interior.matches(text:"앞d뒤",selection:NSRange(location:2,length:0)))
    var twoLines=MismatchRecoveryPlan(before:"앞\n\n",caret:1);_ = twoLines.append(code:2,shift:false)
    probeTestCheck(!twoLines.matches(text:"앞d",selection:NSRange(location:2,length:0)))
    let field=AXUIElementCreateApplication(12345),other=AXUIElementCreateApplication(12346)
    let p=MismatchRecoveryEngine();p.testSource={mismatchKoreanID};p.locked=field;p.planElement=field
    p.plan=first;p.planStart=ProcessInfo.processInfo.systemUptime
    p.unavailableReason="editor_coordinates_unverified";p.observeAvailability(nil)
    probeTestCheck(p.plan?.roman=="d","temporary read discarded first key")
    p.observeAvailability(MismatchSnapshot(element:field,text:"앞🙂 d",selection:NSRange(location:5,length:0)))
    probeTestCheck(p.plan?.matches(text:"앞🙂 d",selection:NSRange(location:5,length:0))==true)
    p.observeAvailability(MismatchSnapshot(element:other,text:"앞🙂 d",selection:NSRange(location:5,length:0)))
    probeTestCheck(p.plan==nil,"candidate crossed field boundary")
    p.plan=first;p.planStart=ProcessInfo.processInfo.systemUptime-0.3;p.observeAvailability(nil)
    probeTestCheck(p.plan==nil,"expired candidate retained")
    p.plan=first;p.planStart=ProcessInfo.processInfo.systemUptime;p.testSource={"com.apple.keylayout.ABC"};p.observeAvailability(nil)
    probeTestCheck(p.plan==nil,"candidate retained across source change")

    probeTestCheck(MismatchTextReader.isBoundaryResponse(.noValue))
    probeTestCheck(MismatchTextReader.isBoundaryResponse(.illegalArgument))
    probeTestCheck(!MismatchTextReader.isBoundaryResponse(.cannotComplete))
    probeTestCheck(!MismatchTextReader.isBoundaryResponse(.parameterizedAttributeUnsupported))
    let native="앞🙂\n가나다\n끝",web="앞🙂\n가나다끝"
    for (value,canonical) in [(native,native),(native,web)] {
        for caret in [0,1,4,canonical.utf16.count] {
            let read:(NSRange)->String?={r in guard NSMaxRange(r)<=canonical.utf16.count else{return nil};return (canonical as NSString).substring(with:r)}
            probeTestCheck(MismatchTextReader.resolve(value:value,selection:NSRange(location:caret,length:0),read:read)==canonical)
        }
    }
    probeTestCheck(MismatchTextReader.resolve(value:native,selection:NSRange(location:2,length:0),read:{_ in nil})==nil)
    var calls=0
    probeTestCheck(MismatchTextReader.resolve(value:"abc",selection:NSRange(location:1,length:0),read:{r in calls+=1;return calls==1 ? "abc":"xyz"})==nil)
    probeTestCheck(MismatchTextReader.resolve(value:"abc",selection:NSRange(location:1,length:0),read:{_ in "a"})==nil)
    var unavailable=false,rangeReads=0
    let stopped=MismatchTextReader.resolve(value:String(repeating:"x",count:4096),selection:NSRange(location:1,length:0),unavailable:{unavailable}){range in
        rangeReads+=1
        if rangeReads==1{return nil} // Valid domain boundary, so prefix probing is allowed.
        if rangeReads==2{return "x"}
        unavailable=true;return nil // Transport failure: no more AX messages.
    }
    probeTestCheck(stopped==nil && rangeReads==3,"range search continued AX requests after a transport failure")
    // A native selection and a browser selection retain their own offsets.
    let read:(NSRange)->String?={r in guard NSMaxRange(r)<=web.utf16.count else{return nil};return (web as NSString).substring(with:r)}
    probeTestCheck(MismatchTextReader.resolve(value:native,selection:NSRange(location:4,length:2),read:read)==web)
    var plan=MismatchRecoveryPlan(before:web,caret:web.utf16.count)
    _ = plan.append(code:2,shift:false)
    probeTestCheck(plan.matches(text:web+"d",selection:NSRange(location:web.utf16.count+1,length:0)))
    print("PASS: native/browser coordinate domains, multiline and emoji, beginning/middle/end/selection; unsupported/inconsistent/short reads rejected")
}

func runDeliveryProgressTests(){
    // Reproduce Notes: text for an earlier batch is confirmed just before the
    // old total deadline, while a space down/up still waits in the queue.
    let p=MismatchRecoveryEngine(),field=AXUIElementCreateApplication(12345)
    p.enabled=true;p.recovering=true;p.planElement=field;p.testSource={mismatchKoreanID};p.intendedSource=mismatchKoreanID
    p.recoveryDeadline=ProcessInfo.processInfo.systemUptime+0.03
    p.postedBuffered=2;p.verifiedProgressEvents=0
    var ledger=MismatchReplayLedger(before:"아",caret:1)
    ledger.append(source:mismatchKoreanID,keys:[(49,false)])
    p.ledger=ledger
    var text="아 ",posts:[Int64]=[]
    p.testSnapshot={MismatchSnapshot(element:field,text:text,selection:NSRange(location:text.utf16.count,length:0))}
    p.testPost={event in
        posts.append(event.getIntegerValueField(.keyboardEventKeycode))
        if event.type == .keyDown{text+=" "}
    }
    for (i,down) in [true,false].enumerated(){
        let e=CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:down)!;e.flags=[]
        let id=Int64(i+3);p.bufferedIdentities[ObjectIdentifier(e)]=id;p.pendingSources[id]=mismatchKoreanID;p.pending.append(e)
    }
    p.nextBufferedID=4
    p.verifyBuffered(ledger,before:MismatchSnapshot(element:field,text:"아",selection:NSRange(location:1,length:0)),remaining:1,roman:" ")
    RunLoop.current.run(until:Date().addingTimeInterval(0.12))
    probeTestCheck(text=="아  " && posts==[49,49],"pending space lost or earlier batch resent")
    probeTestCheck(p.pending.isEmpty && p.retained.isEmpty && !p.recovering && p.postedBuffered==4)

    let clock=MismatchRecoveryEngine();clock.recovering=true;clock.recoveryDeadline=2.5
    clock.confirmDeliveryProgress(0,now:0.2)
    clock.confirmDeliveryProgress(2,now:2.4)
    probeTestCheck(clock.recoveryDeadline==4.9)
    clock.confirmDeliveryProgress(4,now:4.8)
    probeTestCheck(clock.recoveryDeadline==7.3,"continuous verified delivery expired at old total deadline")
    let deadline=clock.recoveryDeadline
    clock.confirmDeliveryProgress(4,now:6.0)
    clock.confirmDeliveryProgress(2,now:6.1)
    probeTestCheck(clock.recoveryDeadline==deadline,"duplicate/stale acknowledgment extended stalled delivery")
    clock.rollingBack=true;clock.confirmDeliveryProgress(6,now:6.2)
    probeTestCheck(clock.recoveryDeadline==deadline)
    print("PASS: pending space delivered exactly once after verified progress; continuous typing exceeds old total deadline; repeated/stale/rollback results do not renew")
}
