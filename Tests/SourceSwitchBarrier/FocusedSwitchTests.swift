import AppKit
import Carbon

private final class MenuStub: FocusedSourceSwitching {
    var pending = false
    var available = true
    var changed = false
    var moved = false
    var status: OSStatus = noErr
    var refusal = 0
    var calls = 0
    var finishes = 0

    func bind(_ target: String) -> AXUIElement? { available ? field : nil }
    func invoke(_ target: String, field: AXUIElement) -> OSStatus {
        calls += 1
        return status
    }
    func sameTarget(_ original: AXUIElement) -> Bool { !moved && CFEqual(original, field) }
    func focusedSince(_ offer: UInt64) -> Bool { changed && offer != 0 }
    func finish() { finishes += 1; pending = false }
}

/// The last traced stage, with the phase and check when the barrier gave them.
private func failureReports(_ barrier: SourceSwitchBarrier) -> () -> String {
    var last = ""
    barrier.trace = { [weak barrier] stage in
        last = stage
        if let failure = barrier?.switchFailure { last += " \(failure.phase.rawValue) \(failure.check)" }
    }
    return { last }
}

func runFocusedSwitchTests() {
    for destination in [en, ko] {
        let b = SourceSwitchBarrier()
        let menu = MenuStub()
        b.focusedSwitch = menu
        var source = destination == ko ? en : ko
        b.source = { source }
        var sent: [CGEvent] = []
        var confirmations = 0
        b.send = { sent.append($0) }
        b.didConfirmSource = { id, time in
            check(id == destination && time == 123, "original boundary confirmed")
            confirmations += 1
        }
        b.read = { check(false, "no predicted body check for menu activation"); return nil }
        b.select = { _ in check(false, "no second activation"); return -50 }
        check(b.request(destination, at: 123, rightCommand: true), "menu accepted")
        menu.pending = true
        let down = key(15)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: false)!
        check(b.receive(.keyDown, down) && b.receive(.keyUp, up), "pair queued")
        b.step()
        source = destination
        b.step()
        check(sent.isEmpty && confirmations == 0, "source ID alone cannot release keys")
        menu.pending = false
        b.step()
        check(sent.count == 1 && sent[0].type == .keyDown, "release immediately after confirmation")
        b.step()
        check(sent.count == 1, "wait for replay receipt")
        check(!b.receive(.keyDown, sent[0]), "press receipt")
        b.step()
        check(sent.count == 2 && sent[1].type == .keyUp, "release once")
        check(!b.receive(.keyUp, sent[1]), "release receipt")
        b.step()
        check(!b.busy && !b.focusedSwitchActive && confirmations == 1 && menu.finishes == 1, "finish once")
    }

    // Each failure reports its phase and check with the reason, then clears it.
    let reports = ["activation": "switch_failed 1 705", "commit": "switch_failed 2 1700", "notice": "focus_changed",
                   "field": "focus_changed 3 1500", "source": "switch_failed 3 3000", "deadline": "deadline",
                   "stop": "input_stopped"]
    for failure in ["activation", "commit", "notice", "field", "source", "deadline", "stop"] {
        let b = SourceSwitchBarrier()
        let menu = MenuStub()
        b.focusedSwitch = menu
        var time = 1.0
        b.now = { time }
        b.source = { failure == "source" ? en : ko }
        var retained = 0
        b.retained = { retained += $0.count }
        b.send = { _ in check(false, "no send after change") }
        b.select = { _ in check(false, "no fallback after starting"); return -50 }
        let reported = failureReports(b)
        check(b.request(ko, rightCommand: true) && b.receive(.keyDown, key(15)), "protected key")
        switch failure {
        case "activation": menu.status = -50; menu.refusal = 705
        case "commit": menu.pending = true; b.step(); menu.status = -50; menu.refusal = 1700
        case "notice": menu.changed = true
        case "field": menu.moved = true; menu.refusal = 1500
        case "deadline": menu.pending = true; b.step(); time += 2
        case "stop": b.fail("input_stopped")
        default: break
        }
        b.step()
        check(retained == 1 && !b.busy && menu.finishes == 1, "retain on " + failure)
        check(reported() == reports[failure], "report \(reported()) on " + failure)
        check(b.switchFailure == nil, "failure cleared on " + failure)
    }

    // Recipient checks made between a confirmed switch and each queued key.
    for (moved, report) in [(true, "recipient_changed 3 1600"), (false, "recipient_changed 3 3000")] {
        let b = SourceSwitchBarrier()
        let menu = MenuStub()
        b.focusedSwitch = menu
        var source = en
        b.source = { source }
        var sent = 0
        b.send = { _ in sent += 1 }
        let reported = failureReports(b)
        check(b.request(en, rightCommand: true) && b.receive(.keyDown, key(15)), "key waits for English")
        b.trace = { [trace = b.trace] stage in
            trace(stage)
            guard stage == "menu_switch_confirmed" else { return }
            if moved { menu.moved = true; menu.refusal = 1600 } else { source = ko }
        }
        b.step()
        check(sent == 0 && !b.busy && reported() == report, "report \(reported()) before sending")
    }

    // The code must reach the saved incident, on the failed stage only.
    do {
        var captures: [InputIncidentTrace.Capture] = []
        let incidents = InputIncidentTrace(destination: nil, writer: { captures.append($0) })
        let b = SourceSwitchBarrier()
        let menu = MenuStub()
        menu.status = -50
        menu.refusal = 1904
        b.focusedSwitch = menu
        b.source = { en }
        b.trace = { [weak b] in b?.record($0, in: incidents) }
        check(b.request(ko, rightCommand: true), "recorded switch starts")
        b.step()
        incidents.flush()
        let frames = captures.last?.frames.filter { $0.kind == .sourceBoundary } ?? []
        check(captures.last?.trigger == .boundaryInterrupted, "failure requests a capture")
        check(frames.map { [$0.category, $0.edge, $0.field] } == [[32, 0, 0], [10, 1, 1904]], "failed check saved")
    }

    for (status, report) in [(OSStatus(-50), "switch_failed 4 3200"), (noErr, "switch_failed 4 3000")] {
        let b = SourceSwitchBarrier()
        b.read = { .init(field: field, text: "", selection: NSRange(location: 0, length: 0)) }
        b.source = { en }
        b.select = { _ in status }
        let reported = failureReports(b)
        check(b.request(ko), "direct selection accepted")
        b.step()
        check(!b.busy && reported() == report, "report \(reported()) for direct selection")
    }

    for rightCommand in [false, true] {
        let b = SourceSwitchBarrier()
        let menu = MenuStub()
        menu.available = !rightCommand
        b.focusedSwitch = menu
        b.read = { .init(field: field, text: "", selection: NSRange(location: 0, length: 0)) }
        var source = en
        b.source = { source }
        b.select = { source = $0; return noErr }
        check(b.request(ko, rightCommand: rightCommand), "existing route accepted")
        b.step()
        check(!b.focusedSwitchActive && menu.calls == 0 && source == ko, "existing route preserved")
    }
}
