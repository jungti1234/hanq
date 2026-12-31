import AppKit

// No real app lifecycle, event tap, key posting, pasteboard, TCC change or AX reads.
// Production controller/engine and probe gate. The fake launcher supplies missing and fresh replies.
private func checkPermissionLifecycle() {
    let old = AXUIElementCreateApplication(12345)
    let fresh = AXUIElementCreateApplication(12346)
    func key(_ d: Bool) -> CGEvent {
        let x = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: d)!
        x.flags = []
        return x
    }
    func pump(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    var rejected = 0
    var passed = 0
    for via in ["stop", "tick-stop", "tick"] {
        for phase in ["idle", "idle+archive", "waiting", "waiting+archive", "repairing", "repairing+queued"] {
            let gate = FreshPermissionGate()
            let c = MismatchRecoveryController()
            let e = c.engine
            var starts = 0
            var reads = 0
            var posts = 0
            var changes = 0
            var clock = 20.0
            c.active = true
            c.canRun = { gate.allowsInput }
            c.permissionReady = { true }
            c.canResumeObservation = { true }
            c.testMonitorHealthy = { true }
            c.keyState = { _, _ in false }
            c.flagsState = { _ in [] }
            c.now = { clock }
            c.observationLayout = { "com.apple.keylayout.2SetHangul" }
            c.observationOverride = { "com.apple.keylayout.2SetHangul" }
            c.testStartMonitor = { [unowned e] in
                starts += 1
                if !e.enabled && !e.suspended && (e.retained.isEmpty || e.canRearmArchive) { e.enabled = true }
            }
            e.inputAllowed = { gate.allowsInput }
            e.testFastContext = { true }
            e.testSource = { mismatchKoreanID }
            e.testPost = { _ in posts += 1 }
            e.testSelectSource = { _ in
                changes += 1
                return noErr
            }
            e.testSetRange = { _, _ in
                changes += 1
                return .success
            }
            let snap = MismatchSnapshot(element: fresh, text: "ab", selection: NSRange(location: 1, length: 0))
            e.testIdleRead = { send in
                reads += 1
                send(MismatchSnapshotResult(snapshot: snap, reason: ""))
            }
            e.enabled = true
            if phase != "idle" {
                e.recovering = true
                e.planElement = old
                e.postedBuffered = 4
            }
            if phase.contains("archive") || phase.contains("queued") { e.pending = [key(true), key(false)] }
            let ids = e.pending.map(ObjectIdentifier.init)
            if phase == "idle+archive" || phase.hasPrefix("waiting") { e.park("buffer_result_not_verified") }
            if phase == "idle+archive" {
                e.detectionRevision += 1
                c.tick()
                pump(0.30)
                probeTestCheck(!e.suspended && e.retained.count == 2, "setup")
            }
            reads = 0
            let denied = DispatchSemaphore(value: 0)
            let restored = DispatchSemaphore(value: 0)
            var attempt = 0
            var generation: Int32 = 0
            let watcher = FreshPermissionMonitor(
                interval: 10, timeout: 0.16, retryBase: 0.09,
                launchProbe: { dir, done in
                    attempt += 1
                    if attempt == 1 {
                        done(nil)
                        return
                    }
                    let result = PermissionProbeResult(
                        token: dir.lastPathComponent, pid: getpid() + 1, ax: true, post: true)
                    try! JSONEncoder().encode(result).write(
                        to: dir.appendingPathComponent("result.json"), options: .atomic)
                    done(nil)
                },
                changed: { update in
                    switch update {
                    case .unavailable(let f):
                        probeTestCheck(f.stage == .probeTimeout)
                        generation = gate.block()
                        denied.signal()
                    case .granted: restored.signal()
                    }
                }, terminate: { _ in probeTestCheck(false, "unexpected denial") })
            watcher.start()
            probeTestCheck(denied.wait(timeout: .now() + 3) == .success && !gate.allowsInput)
            // Deliver only in-memory CGEvent objects to the blocked callback.
            let down = key(true)
            let up = key(false)
            probeTestCheck(e.event(.keyDown, down) != nil && e.event(.keyUp, up) != nil)
            probeTestCheck(!e.post(down))
            if via != "stop" { c.tick() }
            let tickFlag = e.monitorRestartAllowed
            if via != "tick" { c.stop(forPermissionCheck: true) }
            let shutFlag = e.monitorRestartAllowed
            let suspended = e.suspended
            let can = e.canRearmArchive
            probeTestCheck(restored.wait(timeout: .now() + 3) == .success && gate.restore(generation))
            watcher.stop()
            probeTestCheck(gate.allowsInput && !gate.restore(generation))
            c.start()
            e.detectionRevision += 1
            c.tick()
            pump(0.32)
            // Advance only retry clock to rule out cooldown. No real key entry.
            for _ in 0..<4 {
                clock += 61
                c.tick()
            }
            let live = e.enabled && !e.suspended
            probeTestCheck(live && starts == 1 && reads == 2 && suspended && can && shutFlag, "\(phase) \(via)")
            probeTestCheck(e.retained.map(ObjectIdentifier.init) == ids && e.pending.isEmpty)
            probeTestCheck(posts == 0 && changes == 0 && attempt == 2)
            if live { passed += 1 } else { rejected += 1 }
            print(
                "\(via),\(phase),\(tickFlag),\(shutFlag),\(suspended),\(can),\(starts),\(reads),\(live),\(ids.count),\(posts)"
            )
            c.stop()
        }
    }
    probeTestCheck(rejected == 0 && passed == 18)
    print("PASS gate+recovery 18 cases 0 stuck 18 resumed; 36 blocked-callback passes; no replay")
}

private func checkCorrectionsAfterPermission() {
    let old = AXUIElementCreateApplication(12345)
    let new = AXUIElementCreateApplication(12346)
    func key(_ code: CGKeyCode, _ down: Bool) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        event.flags = []
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        return event
    }
    func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    var completed = 0
    var all = 0
    for via in ["stop", "tick-stop", "tick"] {
        for failure in ["idle", "waiting", "repairing"] {
            for field in [old, new] {
                for count in [0, 1, 5] {
                    let c = MismatchRecoveryController()
                    let e = c.engine
                    c.active = true

                    var allowed = true
                    var starts = 0
                    c.canRun = { allowed }
                    c.permissionReady = { true }
                    c.canResumeObservation = { true }
                    c.testMonitorHealthy = { true }
                    // Exercise the production predicate with the persistent
                    // idle bit present throughout both fresh corrections.
                    c.keyState = { _, code in code == 127 }
                    c.flagsState = { _ in [] }
                    c.observationLayout = { "com.apple.keylayout.2SetHangul" }
                    c.observationOverride = { "com.apple.keylayout.2SetHangul" }
                    c.testStartMonitor = { [unowned e] in
                        starts += 1
                        if !e.enabled && !e.suspended && (e.retained.isEmpty || e.canRearmArchive) { e.enabled = true }
                    }
                    e.inputAllowed = { allowed }
                    var source = mismatchKoreanID
                    var target = old
                    var body = "내가 "
                    var range = NSRange(location: 3, length: 0)
                    var posted = [Int]()
                    var switches = [String]()
                    var writes = 0
                    var reads = 0
                    func snap() -> MismatchSnapshot {
                        .init(
                            element: target, text: body, selection: range,
                            selectedText: range.length > 0 ? (body as NSString).substring(with: range) : nil)
                    }
                    e.testSource = { source }
                    e.testSelectSource = {
                        source = $0
                        switches.append(source)
                        return noErr
                    }
                    e.testFastContext = { true }
                    e.testSnapshot = { snap() }
                    e.testSelectionWritable = { CFEqual($0, field) }
                    e.testSetRange = { element, selection in
                        probeTestCheck(
                            CFEqual(element, field) && selection.length == 1,
                            "target or range changed: \(failure) writes=\(writes) length=\(selection.length)")
                        writes += 1
                        range = selection
                        return .success
                    }
                    e.testPost = { event in
                        probeTestCheck(event.getIntegerValueField(.keyboardEventKeycode) == 15)
                        posted.append(event.type == .keyDown ? 1 : 0)
                        if event.type == .keyDown {
                            probeTestCheck(
                                source == mismatchKoreanID && (body as NSString).substring(with: range) == "r")
                            body = (body as NSString).replacingCharacters(in: range, with: "ㄱ")
                            range = NSRange(location: range.location + 1, length: 0)
                        }
                    }
                    let saved = (0..<count).map { key(CGKeyCode(2 + $0), true) }

                    e.enabled = true
                    e.testIdleRead = { send in
                        reads += 1
                        send(.init(snapshot: snap(), reason: ""))
                    }
                    if failure != "idle" || count > 0 {
                        e.recovering = true
                        e.planElement = old
                        e.replayStarted = true
                        e.pending = saved
                        if failure != "repairing" {
                            let before = MismatchSnapshot(
                                element: old, text: "내가 ㅈ", selection: NSRange(location: 4, length: 0))
                            var ledger = MismatchReplayLedger(before: body, caret: 3)
                            ledger.append(
                                source: source, keys: [(13, false), (37, false), (15, false), (46, false), (0, false)])
                            body = before.text
                            range = before.selection
                            e.postedBuffered = 8
                            e.verifyBuffered(ledger, before: before, remaining: 0, roman: "lrma")

                            probeTestCheck(e.suspended && e.pending.isEmpty)
                            if failure == "idle" {
                                e.detectionRevision += 1
                                c.tick()
                                spin(0.29)
                                probeTestCheck(!e.suspended)
                            }
                        }
                    }
                    allowed = false
                    if via != "stop" { c.tick() }
                    if via != "tick" { c.stop(forPermissionCheck: true) }
                    target = field
                    if !CFEqual(field, old) {
                        body = "ab"
                        range = NSRange(location: 2, length: 0)
                    }
                    allowed = true
                    c.start()
                    e.detectionRevision += 1
                    c.tick()
                    spin(0.29)
                    probeTestCheck(writes == 0 && switches.isEmpty && posted.isEmpty)
                    let live = e.enabled && !e.suspended
                    let prefix = body
                    for round in 1...2 {
                        if round == 2 {
                            // A second correction is independent only across a user source boundary.
                            source = e.englishID
                            e.sample(synchronous: true)
                            probeTestCheck(e.plan == nil)
                            source = mismatchKoreanID
                            e.sample(synchronous: true)
                        }
                        let down = key(15, true)
                        let up = key(15, false)
                        probeTestCheck(e.event(.keyDown, down)?.takeUnretainedValue() === down)

                        if e.plan == nil {
                            probeTestCheck(e.event(.keyUp, up)?.takeUnretainedValue() === up)
                            break
                        }
                        body += "r"
                        range.location += 1
                        probeTestCheck(e.event(.keyUp, up)?.takeUnretainedValue() === up)
                        e.sample(synchronous: true)
                        let end = Date().addingTimeInterval(2)
                        while e.recovering && Date() < end { spin(0.005) }
                        probeTestCheck(
                            body == prefix + String(repeating: "ㄱ", count: round)
                                && range == NSRange(location: body.utf16.count, length: 0), failure)
                        probeTestCheck(!e.recovering && !e.suspended && source == mismatchKoreanID)
                    }
                    let passed =
                        e.detectionCount == 2 && writes == 2 && posted == [1, 0, 1, 0]
                        && switches == [e.englishID, mismatchKoreanID, e.englishID, mismatchKoreanID]
                    probeTestCheck(e.retained.map(ObjectIdentifier.init) == saved.map(ObjectIdentifier.init))

                    print(
                        "CASE \(via) \(failure) moved=\(!CFEqual(field,old)) retained=\(count) starts=\(starts) live=\(live) corrections=\(writes) posts=\(posted.count) passed=\(passed)"
                    )
                    probeTestCheck(live && passed && starts == 1, "status vs actual mock correction")
                    if passed { completed += 1 }
                    all += 1
                    c.stop()
                }
            }
        }
    }
    probeTestCheck(completed == 54 && all == 54)
    print("PASS fresh edits \(completed)/\(all) completed")
}

func runPermissionRecoveryTests() {
    checkPermissionKeyState()
    checkPermissionKeyTransitions()
    checkPermissionLifecycle()
    checkCorrectionsAfterPermission()
    runRefusedDeliveryTests()
    checkPermissionGuards()
    checkBlockedCallbacks()
}

private func checkPermissionKeyState() {
    let c = MismatchRecoveryController()
    let sources: [CGEventSourceStateID] = [.combinedSessionState, .hidSystemState]
    let modifiers: [CGEventFlags] = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]
    c.flagsState = { _ in [] }
    for source in sources {
        c.keyState = { state, code in state == source && code == 127 }
        probeTestCheck(c.keysReleased())
        for held: CGKeyCode in 0...126 {
            c.keyState = { state, code in code == 127 || (state == source && code == held) }
            probeTestCheck(!c.keysReleased(), "held key \(held) in \(source)")
        }
        c.keyState = { _, code in code == 127 }
        for flag in modifiers {
            c.flagsState = { $0 == source ? flag : [] }
            probeTestCheck(!c.keysReleased(), "held modifier in \(source)")
        }
        c.flagsState = { _ in [] }
    }
    c.flagsState = { _ in .maskAlphaShift }
    probeTestCheck(c.keysReleased(), "latched Caps Lock")
    print("PASS permission key state: 127 codes x 2 sources, 5 modifiers x 2, idle bit and latch")
}

// An event received during the pause has priority over state polling. Also
// recheck the polling result when each asynchronous snapshot is delivered.
private func checkPermissionKeyTransitions() {
    let element = AXUIElementCreateApplication(12345)
    let result = MismatchSnapshotResult(
        snapshot: .init(element: element, text: "a", selection: NSRange(location: 1, length: 0)), reason: "")
    for mode in ["observed127", "firstRead", "betweenReads", "lastRead"] {
        let c = MismatchRecoveryController()
        let e = c.engine
        var held = false
        var reads = 0
        var deliver: ((MismatchSnapshotResult) -> Void)?
        c.canRun = { true }
        c.permissionReady = { true }
        c.canResumeObservation = { true }
        c.testMonitorHealthy = { true }
        c.testStartMonitor = { [unowned e] in e.enabled = true }
        c.keyState = { source, code in code == 127 || (held && source == .hidSystemState && code == 126) }
        c.flagsState = { _ in [] }
        c.observationLayout = { "com.apple.keylayout.2SetHangul" }
        c.observationOverride = { nil }
        e.testSource = { mismatchKoreanID }
        e.testFastContext = { true }
        e.testPost = { _ in probeTestCheck(false, mode) }
        e.testSetRange = { _, _ in probeTestCheck(false, mode); return .failure }
        e.testSelectSource = { _ in probeTestCheck(false, mode); return noErr }
        e.testIdleRead = { reads += 1; deliver = $0 }
        e.enabled = true
        c.stop(forPermissionCheck: true)
        c.active = true
        c.tick()
        probeTestCheck(e.enabled && e.suspended && e.permissionObservationRequired && e.observationPause != nil)
        let pause = e.observationPause!
        e.detectionRevision += 1
        func edge(_ down: Bool) {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 127, keyDown: down)!
            key.flags = []
            probeTestCheck(e.event(down ? .keyDown : .keyUp, key)?.takeUnretainedValue() === key)
        }
        func reply() {
            let send = deliver
            deliver = nil
            var fresh = result
            fresh.completedAt = ProcessInfo.processInfo.systemUptime
            probeTestCheck(send != nil, mode)
            send?(fresh)
        }
        func waitForSecondRead() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.28))
        }
        if mode == "observed127" {
            edge(true)
            c.tick()
            probeTestCheck(reads == 0 && pause.pressed.contains(127) && e.suspended)
            edge(false)
        } else {
            c.tick()
            if mode == "firstRead" { held = true }
            reply()
            if mode == "betweenReads" { held = true }
            if mode != "firstRead" { waitForSecondRead() }
            if mode == "lastRead" {
                held = true
                reply()
            }
            probeTestCheck(reads == (mode == "lastRead" ? 2 : 1) && e.suspended && !pause.reading, mode)
            held = false
            pause.retryAfter = 0
        }
        let before = reads
        c.tick()
        reply()
        waitForSecondRead()
        reply()
        probeTestCheck(reads == before + 2 && !e.suspended && !e.permissionObservationRequired, mode)
        c.stop()
    }
    print("PASS permission key transitions: observed 127 down/up and 3 snapshot boundaries")
}

// No OS key state or focused-app reads. Blocked checks must never resume
// an old transaction, even with a fresh grant on the same process.
private func checkPermissionGuards() {
    let old = AXUIElementCreateApplication(12345)
    let other = AXUIElementCreateApplication(12346)
    var marked = CFRange(location: 0, length: 1)
    probeTestCheck(MismatchSnapshotWorker.blocksResume(.success, AXValueCreate(.cfRange, &marked)))
    marked.length = 0
    probeTestCheck(!MismatchSnapshotWorker.blocksResume(.success, AXValueCreate(.cfRange, &marked)))
    probeTestCheck(MismatchSnapshotWorker.blocksResume(.cannotComplete, nil))
    probeTestCheck(!MismatchSnapshotWorker.blocksResume(.attributeUnsupported, nil))
    let modes = [
        "markedFirst", "markedSecond", "changed", "removed", "userStop", "unknown", "rollback", "blockedAgain",
        "held", "secure", "selection", "moving", "unsupported", "staleLayout",
        "manualCopy", "barrier", "doubleStop", "postRace", "retryStart", "tapFailed",
    ]
    for mode in modes {
        let c = MismatchRecoveryController()
        let e = c.engine
        var allowed = false
        var released = mode != "held"
        var clock = 100.0
        var starts = 0
        var reads = 0
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: true)!
        down.flags = []
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: false)!
        up.flags = []
        e.enabled = true
        e.inputAllowed = { allowed }
        e.testFastContext = { true }
        e.testSource = { mismatchKoreanID }
        e.testPost = { _ in probeTestCheck(false, mode) }
        e.testSelectSource = { _ in
            probeTestCheck(false, mode)
            return noErr
        }
        e.testSetRange = { _, _ in
            probeTestCheck(false, mode)
            return .failure
        }
        c.canRun = { allowed }
        c.permissionReady = { mode != "secure" }
        c.canResumeObservation = { mode != "unsupported" }
        c.testMonitorHealthy = { true }
        c.now = { clock }
        c.keyState = { source, code in code == 127 || (!released && source == .combinedSessionState && code == 15) }
        c.flagsState = { _ in [] }
        c.observationLayout = { mode == "staleLayout" ? "com.apple.keylayout.ABC" : "com.apple.keylayout.2SetHangul" }
        c.observationOverride = { nil }
        c.testStartMonitor = { [unowned e] in
            starts += 1
            if mode != "retryStart" || starts > 1 { e.enabled = true }
        }
        e.testIdleRead = { send in
            reads += 1
            let field = mode == "moving" && reads > 1 ? other : old
            let selection = NSRange(location: 0, length: mode == "selection" ? 1 : 0)
            var answer = MismatchSnapshotResult(
                snapshot: .init(element: field, text: "A", selection: selection), reason: "")
            answer.compositionBlocksResume =
                (mode == "markedFirst" && reads == 1) || (mode == "markedSecond" && reads == 2)
            send(answer)
        }
        if mode == "barrier" {
            e.retainSwitchInput([down, up])
        } else if mode == "unknown" {
            e.retained = [down, up]
            e.suspended = true
        } else {
            e.pending = [down, up]
            e.recovering = true
            e.planElement = old
            e.rollingBack = mode == "rollback"
            if mode == "postRace" { e.park("input_unavailable") }
        }
        c.stop(forPermissionCheck: true)
        if mode == "doubleStop" { c.stop(forPermissionCheck: true) }
        if mode == "userStop" { c.stop() }
        if mode == "changed" { e.retained.reverse() }
        if mode == "removed" { e.retained.removeAll() }
        if mode == "manualCopy" {
            e.copyUnsent { $0 == "r" }
            probeTestCheck(e.retained.isEmpty && e.suspended, mode)
        }
        allowed = true
        c.start()
        if mode == "retryStart" {
            clock += 3
            c.tick()
        }
        if mode == "tapFailed" {
            e.monitorTapFailed(3)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            clock += 3
            c.tick()
        }
        e.detectionRevision += 1
        c.tick()
        if mode == "blockedAgain" { allowed = false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.28))
        if mode == "held" {
            probeTestCheck(e.suspended && reads == 0, mode)
            released = true
            c.tick()
            RunLoop.current.run(until: Date().addingTimeInterval(0.28))
        }
        let safe = ["held", "manualCopy", "barrier", "doubleStop", "postRace", "retryStart", "tapFailed"].contains(mode)
        probeTestCheck((e.enabled && !e.suspended) == safe && e.pending.isEmpty, mode)
        if safe { probeTestCheck(reads == 2 && !e.permissionObservationRequired, mode) }
        if mode != "removed" && mode != "manualCopy" {
            probeTestCheck(e.retained.count == 2 && e.retained.first === (mode == "changed" ? up : down), mode)
        }
        c.stop()
    }
    print("PASS \(modes.count) permission guard cases")
}

// Exercise the gap before main-thread teardown with in-memory events only.
private func checkBlockedCallbacks() {
    let gate = FreshPermissionGate()
    let blocked = gate.block()
    let allowed = { gate.allowsInput }
    let onset = OnsetInputGate(marker: 1)
    onset.inputAllowed = allowed
    probeTestCheck(onset.begin())
    let switching = MismatchSwitchGate(accepts: { true }, switched: { _ in probeTestCheck(false) })
    switching.inputAllowed = allowed
    switching.forwarded = { _, _, _ in probeTestCheck(false) }
    let routing = InputDeliveryOrigin()
    routing.inputAllowed = allowed
    routing.beginTesting()
    routing.canSend = {
        probeTestCheck(false)
        return false
    }
    routing.send = { _, _ in probeTestCheck(false) }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: down)!
        event.flags = []
        let tag = event.getIntegerValueField(.eventSourceUserData)
        probeTestCheck(onset.receive(event.type, event)?.takeUnretainedValue() === event)
        probeTestCheck(switching.receive(event.type, event)?.takeUnretainedValue() === event)
        probeTestCheck(routing.receive(event.type, event)?.takeUnretainedValue() === event)
        probeTestCheck(event.getIntegerValueField(.eventSourceUserData) == tag && onset.take().isEmpty)
    }
    onset.stop()
    routing.stop()
    probeTestCheck(gate.restore(blocked))
    let engine = MismatchRecoveryEngine()
    var edges = [CGEventType]()
    engine.inputAllowed = allowed
    engine.testPost = { edges.append($0.type) }
    let down = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: true)!
    probeTestCheck(engine.post(down))
    gate.block()
    probeTestCheck(!engine.post(down))
    engine.releasePostedKeys()
    engine.releasePostedKeys()
    probeTestCheck(edges == [.keyDown, .keyUp])
    engine.enabled = true
    engine.recovering = true
    engine.pending = [down]
    engine.suspend("hanq_input_stopped")
    probeTestCheck(!engine.monitorRestartAllowed && engine.retained.first === down)
    print("PASS 3 blocked callbacks, owned release once and explicit stop")
}
