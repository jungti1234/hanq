import AppKit

// The permission gate can close while buffered keys are being delivered. Keys
// already posted stay unconfirmed; the refused rest stays unsent, exactly once.
func runRefusedDeliveryTests() {
    let field = AXUIElementCreateApplication(12345)
    struct Case { let name: String, codes: [UInt16], pairs: Int, unsent: [Int64], unconfirmed: [Int64], copied: [String] }
    let cases = [
        Case(name: "delete refused", codes: [51], pairs: 0, unsent: [51, 51], unconfirmed: [], copied: ["[keyCode:51]"]),
        Case(name: "delete posted", codes: [51], pairs: 1, unsent: [], unconfirmed: [51, 51], copied: []),
        Case(name: "first letter refused", codes: [37, 15], pairs: 0, unsent: [37, 37, 15, 15], unconfirmed: [], copied: ["lr"]),
        Case(name: "second letter refused", codes: [37, 15], pairs: 1, unsent: [15, 15], unconfirmed: [37, 37], copied: ["r"]),
        Case(name: "letters posted", codes: [37, 15], pairs: 2, unsent: [], unconfirmed: [37, 37, 15, 15], copied: [])
    ]
    for item in cases {
        let p = MismatchRecoveryEngine()
        var allowed = item.pairs > 0, posts = [CGEventType]()
        p.testSource = { mismatchKoreanID }
        p.recoverySourceID = mismatchKoreanID; p.intendedSource = mismatchKoreanID
        p.recoveryDeadline = ProcessInfo.processInfo.systemUptime + 2
        p.recovering = true; p.enabled = true; p.planElement = field; p.replayStarted = true
        var ledger = MismatchReplayLedger(before: "앞", caret: 1)
        ledger.append(source: mismatchKoreanID, keys: [(13, false)])
        p.ledger = ledger
        for code in item.codes {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
                event.flags = []; p.nextBufferedID += 1
                event.setIntegerValueField(.eventSourceUserData, value: p.nextBufferedID)
                p.pendingSources[p.nextBufferedID] = mismatchKoreanID
                p.pending.append(event)
            }
        }
        let typed = p.pending.map(ObjectIdentifier.init)
        let snap = MismatchSnapshot(element: field, text: "앞ㅈ", selection: NSRange(location: 2, length: 0))
        p.testSnapshot = { snap }
        p.inputAllowed = { allowed }
        p.testFastContext = { true }
        p.testPost = { event in
            posts.append(event.type)
            if posts.count == item.pairs * 2 { allowed = false }
        }
        p.drain(verifiedSnapshot: snap)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        p.suspend("hanq_input_stopped")
        let expected = Array(repeating: [CGEventType.keyDown, .keyUp], count: item.pairs).flatMap { $0 }
        probeTestCheck(posts == expected, "posted " + item.name)
        let codes = { (sent: Bool) in
            p.retained.filter { p.retainedUnconfirmed.contains(ObjectIdentifier($0)) == sent }
                .map { $0.getIntegerValueField(.keyboardEventKeycode) }
        }
        probeTestCheck(!p.recovering && p.pending.isEmpty && !p.enabled, "stopped " + item.name)
        probeTestCheck(codes(false) == item.unsent && codes(true) == item.unconfirmed, "kept " + item.name)
        probeTestCheck(p.retained.map(ObjectIdentifier.init) == typed, "kept once in order " + item.name)
        // A returning permission never sends the old keys.
        allowed = true
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        probeTestCheck(posts == expected, "reposted " + item.name)
        var copied = [String]()
        p.copyUnsent { copied.append($0); return true }
        probeTestCheck(copied == item.copied && codes(true) == item.unconfirmed, "copy scope " + item.name)
    }
    print("PASS: keys refused by the permission gate stay unsent once; posted keys stay unconfirmed, 5 cases without replay")
}
