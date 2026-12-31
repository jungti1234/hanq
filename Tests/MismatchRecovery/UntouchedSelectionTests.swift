import AppKit

// The editor may reject an overwrite and keep the range selected for it. Run the
// real repair and its queued keys, then prove that only fresh input is observed.
private func newKey(_ code: CGKeyCode, _ down: Bool) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    event.flags = []
    event.timestamp = DispatchTime.now().uptimeNanoseconds
    return event
}

private func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

private func makeController() -> MismatchRecoveryController {
    let c = MismatchRecoveryController()
    c.active = true
    c.canRun = { true }
    c.permissionReady = { true }
    c.canResumeObservation = { true }
    c.testMonitorHealthy = { true }
    c.observationLayout = { "com.apple.keylayout.2SetHangul" }
    c.engine.testFastContext = { true }
    return c
}

func runUntouchedSelectionTests() {
    let old = AXUIElementCreateApplication(12345), other = AXUIElementCreateApplication(12346)
    let modes = ["exact", "surroundings", "field", "sameLetterElsewhere", "wider", "collapsedStart", "notStarted",
                 "selectionBetween", "textBetween", "fieldBetween", "held", "userStop", "disabled"]
    for mode in modes {
        let e = makeController().engine
        var reads = 0
        let elsewhere = mode == "sameLetterElsewhere"
        let caret = elsewhere ? 5 : 3
        var range = NSRange(location: caret, length: 1)
        if elsewhere { range.location = 0 }
        if mode == "wider" { range = NSRange(location: 2, length: 2) }
        if mode == "collapsedStart" { range.length = 0 }
        e.testSource = { mismatchKoreanID }
        e.testSetRange = { _, _ in probeTestCheck(false, "stop moved the selection"); return .failure }
        e.testPost = { _ in probeTestCheck(false, "stop posted a key") }
        e.testSnapshot = {
            reads += 1
            let later = reads > 1
            return .init(element: mode == "field" || (later && mode == "fieldBetween") ? other : old,
                         text: later && mode == "textBetween" ? "내가 ww" : elsewhere ? "w 내가 w" : mode == "surroundings" ? "내가 w!" : "내가 w",
                         selection: later && mode == "selectionBetween" ? NSRange(location: 4, length: 0) : range)
        }
        var plan = MismatchRecoveryPlan(before: elsewhere ? "w 내가 " : "내가 ", caret: caret)
        probeTestCheck(plan.append(code: 13, shift: false))
        e.enabled = mode != "disabled"
        e.recovering = true
        e.planElement = old
        e.currentPlan = plan
        e.replayStarted = mode != "notStarted"
        e.stopAfterRollback = mode == "userStop"
        if mode == "held" { e.heldKeys.insert(2) }
        e.awaitKorean(plan, remaining: 0)
        probeTestCheck(e.suspended && !e.recovering && (e.observationPause != nil) == ["exact", "held"].contains(mode), mode)
        // A key that is still down only delays observation until its release.
        probeTestCheck(e.observationPause?.pressed ?? [] == (mode == "held" ? [2] : []), mode)
        e.enabled = false
    }

    runRefusedSuffixTests()
    var completed = 0
    for typed in [false, true] {
        for editor in ["none", "first", "lateW"] {
            for moved in [false, true] {
                let c = makeController(), e = c.engine
                var source = mismatchKoreanID, target = old
                var body = typed ? "" : "내가 ", range = NSRange(location: typed ? 0 : 3, length: 0)
                var keys = [(UInt16, Bool)](), marked: NSRange?, posts = [UInt16](), dropped = [UInt16]()
                var limit = editor == "first" ? 1 : 0
                func commit() { keys = []; marked = nil }
                func compose(_ code: UInt16) {
                    keys.append((code, false))
                    let value = MismatchKeyboardLayout.render(keys: keys, sourceID: mismatchKoreanID)!, r = marked ?? range
                    body = (body as NSString).replacingCharacters(in: r, with: value)
                    marked = NSRange(location: r.location, length: value.utf16.count)
                    range = NSRange(location: r.location + value.utf16.count, length: 0)
                }
                func snap() -> MismatchSnapshot {
                    .init(element: target, text: body, selection: range,
                          selectedText: range.length > 0 ? (body as NSString).substring(with: range) : nil)
                }
                func typeWrong(_ code: CGKeyCode, _ letter: String) {
                    commit()
                    let down = newKey(code, true)
                    probeTestCheck(e.event(.keyDown, down)?.takeUnretainedValue() === down, "new key was held")
                    body = (body as NSString).replacingCharacters(in: range, with: letter)
                    range = NSRange(location: range.location + 1, length: 0)
                    _ = e.event(.keyUp, newKey(code, false))
                    e.sample(synchronous: true)
                }
                func settle() {
                    let end = Date().addingTimeInterval(4)
                    while e.recovering && Date() < end { spin(0.005) }
                }
                e.testSource = { source }
                e.testSelectSource = { source = $0; commit(); return noErr }
                e.testSnapshot = { snap() }
                e.testIdleRead = { send in send(.init(snapshot: snap(), reason: "")) }
                e.testSelectionWritable = { CFEqual($0, target) }
                e.testSetRange = { element, selection in
                    probeTestCheck(CFEqual(element, target), "edited another field")
                    range = selection; commit()
                    return .success
                }
                e.testPost = { event in
                    guard event.type == .keyDown else { return }
                    let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                    posts.append(code)
                    if limit > 0 { limit -= 1; compose(code) } else { dropped.append(code) }
                }
                e.enabled = true
                for code: CGKeyCode in typed ? [1, 31, 15, 40, 49] : [] {
                    probeTestCheck(e.event(.keyDown, newKey(code, true)) != nil)
                    compose(UInt16(code))
                    _ = e.event(.keyUp, newKey(code, false))
                    e.sample(synchronous: true)
                    probeTestCheck(!e.recovering, "healthy Korean was repaired")
                }
                typeWrong(13, "w")
                for code: CGKeyCode in [37, 15, 46, 0] {
                    for down in [true, false] {
                        probeTestCheck(e.event(down ? .keyDown : .keyUp, newKey(code, down)) == nil, "queued key passed")
                    }
                }
                settle()
                probeTestCheck(e.suspended && e.retained.count == 8, "\(editor) saved=\(e.retained.count)")
                probeTestCheck(e.retainedUnconfirmed.count == (editor == "first" ? 8 : 0), editor)
                // Correct text typed before the wrong key must survive the rejection.
                probeTestCheck(body == (editor == "first" ? "내가 ㅈ" : "내가 w"), body)
                probeTestCheck(range.location >= 3, "earlier text stayed selected")
                let archive = e.retained.map(ObjectIdentifier.init), sent = posts.count
                commit()
                if editor == "lateW" { dropped.forEach(compose); commit() }
                if moved { target = other; body = "새 칸 "; range = NSRange(location: 4, length: 0) }
                limit = 99
                e.detectionRevision += 1
                func resume() { for _ in 0..<3 where e.suspended { c.tick(); spin(1.1) } }
                resume()
                // Without a collapsed caret nothing resumes until the user acts.
                probeTestCheck(e.suspended == (range.length > 0) && posts.count == sent, editor)
                if e.suspended { typeWrong(15, "r"); e.detectionRevision += 1; resume() }
                let before = body
                probeTestCheck(!e.suspended && posts.count == sent, editor)
                typeWrong(15, "r")
                settle()
                probeTestCheck(body == before + "ㄱ" && Array(posts.dropFirst(sent)) == [15] && source == mismatchKoreanID, editor)
                probeTestCheck(!e.suspended && e.retained.map(ObjectIdentifier.init) == archive, "archive changed")
                // Only never-posted keys may be copied; unconfirmed ones stay apart.
                var copied = ""
                e.copyUnsent { copied = $0; return true }
                probeTestCheck(copied == (editor == "first" ? "" : "lrma") && e.retained.count == (editor == "first" ? 8 : 0), copied)
                probeTestCheck(!e.suspended, "copy stopped a healthy monitor")
                completed += 1
                e.enabled = false
                c.active = false
            }
        }
    }
    probeTestCheck(completed == 12)
    print("PASS: \(modes.count) untouched-selection stops and \(completed) rejected repairs; earlier text kept, only fresh input corrected")
}

private func runRefusedSuffixTests() {
    let modes = ["ordered", "receipt", "drop", "newField", "freshField", "movedCaret", "lateW", "source",
                 "layout", "recipient", "focus", "edit", "afterFirst", "priorArchive", "delete", "repeat", "stale",
                 "blockBeforeSuffix", "blockOnDown", "blockOnUp", "blockOverlap"]
    for mode in modes { checkRefusedSuffix(mode) }
    print("PASS: \(modes.count) refused overwrite cases with ordered typing, late receipts and changed targets")
}

// The first w stays in the editor. Every subsequent down and up is audited.
private func checkRefusedSuffix(_ mode: String) {
    let pid = ProcessInfo.processInfo.processIdentifier
    let old = AXUIElementCreateApplication(pid), other = AXUIElementCreateApplication(pid + 1)
    let c = makeController(), e = c.engine
    var target = old, released = false, stableReads = 0
    var allowed = true
    e.inputAllowed = { allowed }
    e.target = NSRunningApplication.current
    e.activationPID = pid
    e.testEventRecipient = { _ in mode == "recipient" ? pid + 1 : pid }
    e.suffixLayout = { mode == "layout" ? "com.apple.keylayout.ABC" : "com.apple.keylayout.2SetHangul" }
    var source = mismatchKoreanID, body = "", range = NSRange(location: 0, length: 0)
    var keys = [(UInt16, Bool)](), marked: NSRange?
    var posts: [Int] = []
    func commit() { keys = []; marked = nil }
    func compose(_ code: UInt16) {
        keys.append((code, false))
        let r = marked ?? range
        let value = MismatchKeyboardLayout.render(keys: keys, sourceID: mismatchKoreanID)!
        body = (body as NSString).replacingCharacters(in: r, with: value)
        marked = NSRange(location: r.location, length: value.utf16.count)
        range = NSRange(location: r.location + value.utf16.count, length: 0)
    }
    e.testSource = { source }
    e.testSelectSource = { source = $0; commit(); return noErr }
    e.testSelectionWritable = { _ in true }
    e.testSnapshot = {
        if released {
            stableReads += 1
            if mode == "freshField" && stableReads == 2 { target = other }
            if mode == "blockBeforeSuffix" && stableReads == 2 { allowed = false }
        }
        return .init(element: target, text: body, selection: range,
                     selectedText: range.length > 0 ? (body as NSString).substring(with: range) : nil)
    }
    e.testSetRange = { field, r in
        probeTestCheck(CFEqual(field, target) && CFEqual(field, old), "wrong selection")
        range = r; commit()
        if r.length == 0 {
            released = true
            switch mode {
            case "newField": target = other
            case "source": source = "com.apple.keylayout.ABC"
            case "focus": e.testFastContext = { false }
            case "movedCaret": range.location = 0
            case "lateW": body = "내가 ㅈ"
            case "stale": e.sourceInteractionRevision += 1
            case "edit": body = "다른 w"
            default: break
            }
        }
        return .success
    }
    e.testPost = { event in
        probeTestCheck(CFEqual(target, old), "posted to another field")
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        posts.append((code + 1) * (event.type == .keyDown ? 1 : -1))
        if posts.count <= 2 { return }
        if (mode == "blockOnDown" || mode == "blockOverlap") && posts.count == 3 { allowed = false }
        if mode == "blockOnUp" && posts.count == 4 { allowed = false }
        if event.type == .keyUp {
            if mode == "afterFirst" && posts.count == 4 { target = other }
            return
        }
        if mode == "drop" { return }
        if code == 51 {
            probeTestCheck(body == "내가 w" && range.location == 4)
            body = "내가 "; range.location = 3
        } else if mode == "receipt" && posts.count == 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { compose(UInt16(code)) }
        } else { compose(UInt16(code)) }
    }
    e.enabled = true
    let prior = newKey(17, true)
    if mode == "priorArchive" { e.retained.append(prior) }
    for code: CGKeyCode in [1,31,15,40,49,13] {
        probeTestCheck(e.event(.keyDown, newKey(code, true)) != nil)
        if code == 13 { commit(); body += "w"; range = NSRange(location: 4, length: 0) }
        else { compose(code) }
        _ = e.event(.keyUp, newKey(code, false))
        e.sample(synchronous: true)
    }
    var suffix = [38,-38,16,-16,47,-47,1,-1,50,-50]
    if mode == "ordered" || mode == "blockOverlap" { suffix.swapAt(1,2) }
    if mode == "delete" { suffix = [52,-52] }
    if mode == "repeat" { suffix = [50,50,-50] }
    for (i,v) in suffix.enumerated() {
        let event = newKey(CGKeyCode(abs(v)-1), v>0)
        if mode == "repeat" && i == 1 { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        probeTestCheck(e.event(event.type, event) == nil)
    }
    let deadline = Date().addingTimeInterval(4)
    while e.recovering && allowed && Date() < deadline { spin(0.005) }
    if mode.hasPrefix("block") {
        probeTestCheck(!allowed, mode)
        c.stop(forPermissionCheck: true)
        let before = mode == "blockBeforeSuffix"
        let sent = before ? 0 : (mode == "blockOverlap" ? 1 : 2)
        probeTestCheck(posts == (before ? [14,-14] : [14,-14,38,-38]), mode)
        probeTestCheck(e.retained.count == suffix.count && e.retainedUnconfirmed.count == sent, mode)
        probeTestCheck(e.retained.map { (Int($0.getIntegerValueField(.keyboardEventKeycode)) + 1) * ($0.type == .keyDown ? 1 : -1) } == suffix, mode)
        probeTestCheck(e.archiveUnchanged && e.monitorRestartAllowed && e.pending.isEmpty, mode)
        let priorPosts = posts
        allowed = true
        e.releasePostedKeys()
        spin(0.03)
        probeTestCheck(priorPosts == posts, mode)
        return
    }
    probeTestCheck(!e.recovering && e.suspended && e.pending.isEmpty, mode)
    if mode == "newField" || mode == "afterFirst" { probeTestCheck(e.observationPause != nil, mode) }
    let success = ["ordered","receipt","priorArchive","delete","repeat"].contains(mode)
    if success {
        probeTestCheck(posts == [14,-14] + suffix, "refused overwrite lost or duplicated suffix: \(mode) \(posts)")
        let expected = mode == "delete" ? "내가 " : mode == "repeat" ? "내가 w  " : "내가 wㅣ금 "
        probeTestCheck(body == expected && range == NSRange(location: expected.utf16.count, length: 0), body)
        probeTestCheck(mode == "priorArchive" ? e.retained.count == 1 && e.retained.first === prior : e.retained.isEmpty)
    } else {
        let first = mode == "afterFirst" || mode == "drop"
        probeTestCheck(posts == (first ? [14,-14,38,-38] : [14,-14]), mode)
        probeTestCheck(e.retained.count == suffix.count, mode)
        probeTestCheck(e.retainedUnconfirmed.count == (first ? 2 : 0), mode)
    }
    e.enabled = false; c.active = false
}
