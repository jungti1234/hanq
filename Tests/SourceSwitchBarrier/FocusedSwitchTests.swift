import AppKit
import Carbon

private final class MenuStub: FocusedSourceSwitching {
    var pending = false
    var available = true
    var changed = false
    var moved = false
    var status: OSStatus = noErr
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

    for failure in ["activation", "notice", "field", "source", "deadline", "stop"] {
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
        check(b.request(ko, rightCommand: true) && b.receive(.keyDown, key(15)), "protected key")
        switch failure {
        case "activation": menu.status = -50
        case "notice": menu.changed = true
        case "field": menu.moved = true
        case "deadline": menu.pending = true; b.step(); time += 2
        case "stop": b.fail("input_stopped")
        default: break
        }
        b.step()
        check(retained == 1 && !b.busy && menu.finishes == 1, "retain on " + failure)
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
