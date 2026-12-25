import AppKit

func runDeliveredKeyReleaseTests() {
    let field=AXUIElementCreateApplication(12345)
    func make()->MismatchRecoveryEngine {
        let p=MismatchRecoveryEngine();p.enabled=true;p.recovering=true;p.planElement=field
        p.testSnapshot={nil};p.testFastContext={true}
        p.recoveryDeadline=ProcessInfo.processInfo.systemUptime+2.5
        p.deliveredHeldKeys=[2];p.heldKeys=[2]
        return p
    }
    func event(_ code:CGKeyCode,_ down:Bool)->CGEvent {
        let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!
        e.flags=[];return e
    }
    // Verify a complete pair, refusal, and a stale snapshot at the posting boundary.
    for variant in ["ok","reject","left","other","repeat","shortcut","unrelated","missing","different","selection","wrongSource","otherBody","movedAfterRelease","caretAfterRelease","staleRelease"] {
        let p=make()
        p.intendedSource=mismatchKoreanID
        p.testSource={mismatchKoreanID}
        var l=MismatchReplayLedger(before:"mac ",caret:4)
        l.append(source:mismatchKoreanID,keys:[(0,false)])
        p.ledger=l
        let first=MismatchSnapshot(element:field,text:"mac ㅁ",selection:NSRange(location:5,length:0))
        var current=first
        if variant=="left"{current = .init(element:field,text:first.text,selection:NSRange(location:4,length:0))}
        if variant=="other"{current = .init(element:AXUIElementCreateApplication(12346),text:first.text,selection:first.selection)}
        if variant=="selection"{current = .init(element:field,text:first.text,selection:NSRange(location:4,length:1))}
        if variant=="otherBody"{current = .init(element:field,text:"mac ㄱ",selection:first.selection)}
        var checkedRelease = false
        p.testSnapshot={
            let value = current
            if !checkedRelease {
                checkedRelease = true
                if variant=="movedAfterRelease" {
                    current = .init(element:AXUIElementCreateApplication(12346),text:first.text,selection:first.selection)
                }
                if variant=="caretAfterRelease" {
                    current = .init(element:field,text:first.text,selection:NSRange(location:4,length:0))
                }
            } else if variant=="staleRelease" {
                Thread.sleep(forTimeInterval:0.06)
            }
            return value
        }
        let down=event(51,true), up=event(variant=="unrelated" ? 40:51,false)
        down.timestamp=100; up.timestamp=200
        if variant=="different"{up.setIntegerValueField(.keyboardEventKeyboardType,value:99)}
        if variant=="repeat"{down.setIntegerValueField(.keyboardEventAutorepeat,value:1)}
        if variant=="shortcut"{down.flags=[.maskCommand]}
        p.pending=variant=="missing" ? [down]:[down,up]
        for (i,ev) in p.pending.enumerated() {
            p.bufferedIdentities[ObjectIdentifier(ev)]=Int64(i+1)
            p.pendingSources[Int64(i+1)]=variant=="wrongSource" ? "com.apple.keylayout.ABC":mismatchKoreanID
        }
        var sent=[CGEventType]()
        p.testPost={e in
            sent.append(e.type)
            if e.type == .keyDown && variant=="ok" {current = .init(element:field,text:"mac ",selection:NSRange(location:4,length:0))}
        }
        p.rollingBack=false
        p.drain(rollback:p.rollingBack,verifiedSnapshot:first)
        let deadline=Date().addingTimeInterval(0.9)
        while p.recovering && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.005))}
        probeTestCheck(!p.recovering && p.pending.isEmpty,variant)
        probeTestCheck(sent==((variant=="ok" || variant=="reject") ? [.keyDown,.keyUp] : []),variant)
        probeTestCheck(p.retained.count==(variant=="ok" ? 0 : (variant=="missing" ? 1:2)),variant)
        probeTestCheck(p.retainedUnconfirmed.count == (variant == "reject" ? 2 : 0), variant)
        var copyCount = 0
        p.copyUnsent { _ in copyCount += 1; return true }
        let unchanged = variant == "reject" || variant == "ok"
        probeTestCheck(copyCount == (unchanged ? 0 : 1), "delete copy " + variant)
        probeTestCheck(p.retained.count == (variant == "reject" ? 2 : 0), "delete receipt " + variant)
        probeTestCheck(current.text==(variant=="ok" ? "mac ":(variant=="otherBody" ? "mac ㄱ":"mac ㅁ")),variant)
    }
    // A refused repair did not create a jamo to delete. Keep the
    // original release and the earlier verified rollback path independent.
    for releaseOnly in [false,true] {
        let p=make()
        var plan=MismatchRecoveryPlan(before:"mac ",caret:4)
        probeTestCheck(plan.append(code:0,shift:false))
        p.currentPlan=plan
        p.recoverySourceID=mismatchKoreanID
        p.intendedSource=mismatchKoreanID
        p.testSource={mismatchKoreanID}
        p.testSnapshot={MismatchSnapshot(element:field,text:"mac a",selection:NSRange(location:5,length:0))}
        p.pending=releaseOnly ? [event(51,false)] : [event(51,true),event(51,false)]
        var sent=[CGEventType]()
        p.testPost={e in sent.append(e.type)}
        p.abort("fixture_rejection")
        let limit=Date().addingTimeInterval(0.5)
        while p.recovering && Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.005))}
        probeTestCheck(!p.recovering && p.pending.isEmpty && p.retained.isEmpty)
        probeTestCheck(sent==(releaseOnly ? [.keyUp] : [.keyDown,.keyUp]))
    }
    print("PASS: release checks before deleting a repaired jamo")
    let original=make(),up=event(2,false)
    probeTestCheck(original.event(.keyUp,up) != nil,"release already-delivered d immediately")
    probeTestCheck(original.pending.isEmpty && original.deliveredHeldKeys.isEmpty && original.heldKeys.isEmpty,"no delayed duplicate release")
    let queued=make()
    probeTestCheck(queued.event(.keyDown,event(40,true))==nil,"new vowel remains ordered in queue")
    probeTestCheck(queued.event(.keyUp,event(40,false))==nil,"queued vowel release stays with its down")
    probeTestCheck(queued.event(.keyUp,event(2,false)) != nil,"original d release passes even behind queued vowel")
    probeTestCheck(queued.pending.count==2,"original release is not appended to typing queue")
    let repeated=make(),repeatDown=event(2,true)
    repeatDown.setIntegerValueField(.keyboardEventAutorepeat,value:1)
    probeTestCheck(repeated.event(.keyDown,repeatDown)==nil,"repeat stays in input order")
    probeTestCheck(repeated.event(.keyUp,event(2,false)) != nil,"original held key is released now")
    probeTestCheck(repeated.pending.count==2 && repeated.pending.last?.type == .keyUp,"queued repeat has its own paired later release")
    repeated.closeSession()
    probeTestCheck(repeated.deliveredHeldKeys.isEmpty,"teardown clears original hold tracking")
    print("PASS: 10 delivered-key release checks; original release passes during AX wait, queued down/up pairs preserved")
}
