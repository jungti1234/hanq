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
