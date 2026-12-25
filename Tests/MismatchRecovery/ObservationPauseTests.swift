import AppKit

func runObservationPauseTests() {
    let old = AXUIElementCreateApplication(12345)
    let fresh = AXUIElementCreateApplication(12346)
    let key = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: true)!
    key.flags = []
    let modes = ["fresh", "pressed", "old", "held", "queued", "retained", "permission", "rollback", "notSent",
                 "source", "focus", "busy", "inactive", "secure", "tap", "toggle", "edit", "stale",
                 "key", "caret", "selection", "content", "missing", "different", "late", "stop",
                 "switch", "epoch", "otherFailure", "delayedRetained", "latePermission", "lostTap",
                 "substitution", "inputPair", "layout", "romanLayout", "retryMismatch"]
    for mode in modes {
        let c = MismatchRecoveryController(), e = c.engine
        var granted = true, source = mismatchKoreanID, reads = 0, posts = 0, changes = 0
        var healthy = true
        var layout = mode == "romanLayout" ? "com.apple.keylayout.ABC" : "com.apple.keylayout.2SetHangul"
        c.observationLayout = { layout }
        // Never read the host's real layout state from this test.
        c.observationOverride = { "com.apple.keylayout.2SetHangul" }
        c.active = true
        c.canRun = { mode != "inactive" }
        c.permissionReady = { granted }
        c.canResumeObservation = { mode != "busy" && mode != "toggle" }
        c.testMonitorHealthy = { healthy }
        e.testFastContext = { mode != "secure" }
        e.canObserve = { mode != "edit" }
        e.testSource = { source }
        e.testPost = { _ in posts += 1 }
        e.testSelectSource = { _ in changes += 1; return noErr }
        e.testSetRange = { _, _ in changes += 1; return .success }
        e.enabled = true
        e.recovering = true
        e.planElement = old
        e.postedBuffered = 4
        switch mode {
        case "queued": e.pending = [key]
        case "held": e.deliveredHeldKeys.insert(15)
        case "rollback": e.rollingBack = true
        case "notSent": e.postedBuffered = 0
        case "retained", "substitution": e.retained = [key]
        case "switch": e.queuedSelectAll = true
        default: break
        }
        e.park(mode == "otherFailure" ? "buffer_post_rejected" :
               mode == "retryMismatch" ? "retry_context_not_exact_roman" : "buffer_result_not_verified")
        probeTestCheck(e.observationNotice != nil && e.suspended && !e.monitorRestartAllowed, mode)
        if e.retained.isEmpty && e.pending.isEmpty { e.copyPending() }
        probeTestCheck(e.suspended, "empty copy cannot bypass pause")
        var deliver: ((MismatchSnapshotResult) -> Void)?
        e.testIdleRead = { reads += 1; deliver = $0 }
        c.tick()
        probeTestCheck(reads == 0, "no polling until fresh interaction")
        e.detectionRevision += 1
        if mode == "permission" { granted = false }
        if mode == "tap" { healthy = false }
        if mode == "pressed" { _ = e.event(.keyDown, key) }
        c.tick()
        c.tick()
        probeTestCheck(reads <= 1, mode)
        func snapshot(_ field: AXUIElement, _ text: String = "ab", _ offset: Int = 1, _ length: Int = 0) -> MismatchSnapshotResult {
            MismatchSnapshotResult(snapshot: MismatchSnapshot(element: field, text: text, selection: NSRange(location: offset, length: length)), reason: "")
        }
        if let first = deliver {
            deliver = nil
            var response = snapshot(mode == "old" ? old : fresh)
            if mode == "stale" { response.completedAt -= 1 }
            if mode == "selection" { response = snapshot(fresh, "ab", 0, 1) }
            first(response)
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            var second = snapshot(fresh)
            switch mode {
            case "source": source = "com.apple.keylayout.ABC"
            case "focus": second = snapshot(old)
            case "content": second = snapshot(fresh, "ac")
            case "caret": second = snapshot(fresh, "ab", 2)
            case "different": second = snapshot(AXUIElementCreateApplication(12347))
            case "missing": second = MismatchSnapshotResult(snapshot: nil, reason: "missing")
            case "late": second.completedAt -= 1
            case "key": _ = e.event(.keyDown, key)
            case "inputPair":
                _ = e.event(.keyDown, key)
                _ = e.event(.keyUp, CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: false)!)
            case "layout": layout = "other"
            case "substitution": e.retained = [key.copy()!]
            case "epoch": e.recoveryEpoch += 1
            case "latePermission": granted = false
            case "lostTap": healthy = false
            case "delayedRetained": e.retained = [key]
            case "stop": c.stop()
            default: break
            }
            deliver?(second)
        }
        let resumed = ["fresh", "queued", "retained"].contains(mode)
        probeTestCheck(e.suspended != resumed && (e.observationNotice == nil) == resumed, mode)
        probeTestCheck(posts == 0 && changes == 0 && e.plan == nil, mode)
        if ["queued", "retained", "delayedRetained"].contains(mode) { probeTestCheck(e.retained.count == 1, mode) }
        if resumed {
            probeTestCheck(e.lastUserSourceSwitchTimestamp > 0 && e.observationPause == nil)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: false)!
            up.flags = []
            probeTestCheck(e.event(.keyUp, up)?.takeUnretainedValue() === up)
        }
    }
    for count in [0, 1, 5] {
        for field in [old, fresh] {
            let c = MismatchRecoveryController(), e = c.engine
            c.active = true
            c.canRun = { true }
            c.permissionReady = { true }
            c.canResumeObservation = { true }
            c.testMonitorHealthy = { true }
            c.observationLayout = { "com.apple.keylayout.2SetHangul" }
            e.testFastContext = { true }
            e.testSource = { mismatchKoreanID }
            e.testPost = { _ in probeTestCheck(false, "archived event posted") }
            e.testSetRange = { _, _ in probeTestCheck(false); return .failure }
            e.enabled = true
            e.planElement = old
            e.recovering = true
            let saved = (0..<count).map { _ in key.copy()! }
            e.pending = saved
            e.park("unsupported_buffered_edit")
            let epoch = e.recoveryEpoch
            var reads = 0
            e.testIdleRead = { send in
                reads += 1
                send(MismatchSnapshotResult(snapshot: MismatchSnapshot(element: field,
                     text: "abc", selection: NSRange(location: 3, length: 0)), reason: ""))
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.27))
            c.tick()
            RunLoop.current.run(until: Date().addingTimeInterval(0.26))
            probeTestCheck(!e.suspended && e.enabled && e.recoveryEpoch > epoch && reads == 2)
            probeTestCheck(e.retained.map(ObjectIdentifier.init) == saved.map(ObjectIdentifier.init))
            probeTestCheck(e.pending.isEmpty && e.plan == nil && e.ledger == nil)
            var starts = 0
            c.testStartMonitor = { starts += 1; e.enabled = true }
            e.monitorTapFailed(1)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            probeTestCheck(!e.enabled && e.suspended && e.monitorRestartAllowed)
            c.tick()
            probeTestCheck(starts == 1 && e.enabled && e.suspended)
            RunLoop.current.run(until: Date().addingTimeInterval(0.27))
            c.tick()
            RunLoop.current.run(until: Date().addingTimeInterval(0.26))
            probeTestCheck(!e.suspended && e.enabled && reads == 4)
            probeTestCheck(e.retained.map(ObjectIdentifier.init) == saved.map(ObjectIdentifier.init))
        }
    }
    print("PASS: stable field before and after tap rebuild with 0/1/5 retained events and no replay")
    print("PASS: \(modes.count) fresh observation and fail-closed cases without replay")
}
