import AppKit

// Drive the two verification paths through the engine. Nothing reaches a system tap.
func runFreshInputTests(configure: (MismatchRecoveryController) -> Void) {
    let old = AXUIElementCreateApplication(12345), new = AXUIElementCreateApplication(12346)
    func key(_ code: CGKeyCode, _ down: Bool) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = []
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        return event
    }
    func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    var completed = 0
    for failure in ["W", "lrma", "partial", "late"] {
        for field in [old, new] {
            for count in [0, 1, 5] {
                let c = MismatchRecoveryController(), e = c.engine
                c.active = true
                c.canRun = { true }
                c.permissionReady = { true }
                configure(c)
                var source = mismatchKoreanID, target = old, body = "내가 "
                var range = NSRange(location: 3, length: 0)
                var posted = [Int](), switches = [String](), writes = 0, reads = 0
                func snap() -> MismatchSnapshot {
                    .init(element: target, text: body, selection: range,
                          selectedText: range.length > 0 ? (body as NSString).substring(with: range) : nil)
                }
                e.testSource = { source }
                e.testSelectSource = { source = $0; switches.append(source); return noErr }
                e.testFastContext = { true }
                e.testSnapshot = { snap() }
                e.testSelectionWritable = { CFEqual($0, field) }
                e.testSetRange = { element, selection in
                    probeTestCheck(CFEqual(element, field) && selection.length == 1, "target or range changed: \(failure) writes=\(writes) length=\(selection.length)")
                    writes += 1; range = selection; return .success
                }
                e.testPost = { event in
                    probeTestCheck(event.getIntegerValueField(.keyboardEventKeycode) == 15)
                    posted.append(event.type == .keyDown ? 1 : 0)
                    if event.type == .keyDown {
                        probeTestCheck(source == mismatchKoreanID && (body as NSString).substring(with: range) == "r")
                        body = (body as NSString).replacingCharacters(in: range, with: "ㄱ")
                        range = NSRange(location: range.location + 1, length: 0)
                    }
                }
                e.enabled = true; e.recovering = true; e.planElement = old; e.replayStarted = true
                let saved = (0..<count).map { key(CGKeyCode(2 + $0), true) }
                e.pending = saved
                if failure == "W" {
                    var plan = MismatchRecoveryPlan(before: body, caret: 3)
                    probeTestCheck(plan.append(code: 13, shift: false))
                    e.currentPlan = plan
                    e.awaitKorean(plan, remaining: 0)
                } else {
                    let before = MismatchSnapshot(element: old, text: "내가 ㅈ", selection: NSRange(location: 4, length: 0))
                    var ledger = MismatchReplayLedger(before: body, caret: 3)
                    ledger.append(source: source, keys: [(13,false),(37,false),(15,false),(46,false),(0,false)])
                    body = failure == "partial" ? "내가 지" : before.text
                    range = before.selection
                    e.postedBuffered = 8
                    e.verifyBuffered(ledger, before: before, remaining: 0, roman: "lrma")
                }
                probeTestCheck(e.enabled && e.suspended && !e.recovering && e.pending.isEmpty, failure)
                let failedBody = body
                target = field
                if !CFEqual(field, old) { body = "새 칸 "; range = NSRange(location: 4, length: 0) }
                e.testIdleRead = { send in reads += 1; send(.init(snapshot: snap(), reason: "")) }
                e.detectionRevision += 1
                c.tick()
                if failure == "late" && CFEqual(field, old) {
                    body = "내가 지금"; range = NSRange(location: 5, length: 0)
                    spin(0.26)
                    probeTestCheck(e.suspended, "late result crossed the two reads")
                    spin(0.80); c.tick()
                }
                spin(0.26)
                probeTestCheck(writes == 0 && posted.isEmpty && switches.isEmpty)
                if CFEqual(field, old) && failure != "late" { probeTestCheck(body == failedBody) }
                let prefix = body
                for round in 1...2 {
                    if round == 2 {
                        // A second correction is independent only across a user source boundary.
                        source = e.englishID; e.sample(synchronous: true)
                        probeTestCheck(e.plan == nil)
                        source = mismatchKoreanID; e.sample(synchronous: true)
                    }
                    let down = key(15, true), up = key(15, false)
                    probeTestCheck(e.event(.keyDown, down)?.takeUnretainedValue() === down)
                    guard e.plan != nil else { break }
                    body += "r"; range.location += 1
                    probeTestCheck(e.event(.keyUp, up)?.takeUnretainedValue() === up)
                    e.sample(synchronous: true)
                    let end = Date().addingTimeInterval(2)
                    while e.recovering && Date() < end { spin(0.005) }
                    probeTestCheck(body == prefix + String(repeating: "ㄱ", count: round) && range == NSRange(location: body.utf16.count, length: 0), failure)
                    probeTestCheck(!e.recovering && !e.suspended && source == mismatchKoreanID)
                }
                let passed = e.detectionCount == 2 && writes == 2 && posted == [1,0,1,0] && switches == [e.englishID, mismatchKoreanID, e.englishID, mismatchKoreanID]
                probeTestCheck(e.retained.map(ObjectIdentifier.init) == saved.map(ObjectIdentifier.init))
                print("fresh \(failure) moved=\(!CFEqual(old, field)) saved=\(count) reads=\(reads) paused=\(e.suspended) writes=\(writes) posts=\(posted) passed=\(passed)")
                if passed { completed += 1 }
                e.enabled = false; c.active = false
            }
        }
    }
    probeTestCheck(completed == 24, "fresh corrections \(completed)/24")
}
