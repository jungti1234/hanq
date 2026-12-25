import AppKit

// The system may report Korean while it keeps the Latin layout. If the repair is
// rejected in that state, prove that observation returns without an edit or a key.
private let latin = "com.apple.keylayout.ABC", hangul = "com.apple.keylayout.2SetHangul"

private func press(_ code: CGKeyCode, _ down: Bool) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    event.flags = []
    event.timestamp = DispatchTime.now().uptimeNanoseconds
    return event
}

private func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

private final class StaleEditor {
    let c = MismatchRecoveryController()
    let field = AXUIElementCreateApplication(12345), other = AXUIElementCreateApplication(12346)
    var target: AXUIElement
    var source = mismatchKoreanID, layout = hangul, override: String?
    var stuck = 0, refuse = true, secure = false, context = true, editing = false
    var body = "", range = NSRange(location: 0, length: 0)
    var keys = [(UInt16, Bool)](), marked: NSRange?
    var selected = [String](), posts = 0, edits = 0
    var e: MismatchRecoveryEngine { c.engine }

    init() {
        target = field
        c.active = true
        c.canRun = { true }
        c.permissionReady = { true }
        c.canResumeObservation = { true }
        c.testMonitorHealthy = { true }
        c.observationLayout = { [unowned self] in layout }
        c.observationOverride = { [unowned self] in override }
        e.testFastContext = { [unowned self] in context }
        e.secureInputActive = { [unowned self] in secure }
        e.testSource = { [unowned self] in source }
        e.testSnapshot = { [unowned self] in snap() }
        e.testIdleRead = { [unowned self] send in send(.init(snapshot: snap(), reason: "")) }
        e.testSelectionWritable = { _ in true }
        e.testSelectSource = { [unowned self] id in
            selected.append(id)
            commit()
            source = id
            if id == latin { layout = latin }
            else if stuck > 0 { stuck -= 1 }
            else { layout = hangul }
            return noErr
        }
        e.testSetRange = { [unowned self] _, selection in edits += 1; range = selection; commit(); return .success }
        e.testPost = { [unowned self] event in
            guard event.type == .keyDown else { return }
            posts += 1
            if !refuse { insert(UInt16(event.getIntegerValueField(.keyboardEventKeycode))) }
        }
        e.enabled = true
    }
    func commit() { keys = []; marked = nil }
    func snap() -> MismatchSnapshot {
        .init(element: target, text: body, selection: range,
              selectedText: range.length > 0 ? (body as NSString).substring(with: range) : nil)
    }
    func insert(_ code: UInt16) {
        let korean = source == mismatchKoreanID && layout == hangul && code != 49
        if korean { keys.append((code, false)) } else { commit() }
        let value = korean ? MismatchKeyboardLayout.render(keys: keys, sourceID: mismatchKoreanID)!
            : MismatchRecoveryPlan.character(code, false)!
        let place = marked ?? range
        body = (body as NSString).replacingCharacters(in: place, with: value)
        range = NSRange(location: place.location + value.utf16.count, length: 0)
        if korean { marked = NSRange(location: place.location, length: value.utf16.count) }
    }
    // The user's key reaches the editor through the product tap.
    func type(_ code: CGKeyCode, wrong: String? = nil) {
        let down = press(code, true)
        probeTestCheck(e.event(.keyDown, down)?.takeUnretainedValue() === down, "new key was held")
        if let wrong {
            commit()
            body = (body as NSString).replacingCharacters(in: range, with: wrong)
            range = NSRange(location: range.location + 1, length: 0)
        } else { insert(UInt16(code)) }
        _ = e.event(.keyUp, press(code, false))
        if !e.suspended { e.sample(synchronous: true) }
    }
    func settle() {
        let end = Date().addingTimeInterval(4)
        while e.recovering && Date() < end { wait(0.005) }
    }
    func reject(staying: Int = 1) {
        // Typed history lets the rejected repair release its own selection.
        for code: CGKeyCode in [1, 31, 15, 40, 49] { type(code) }
        probeTestCheck(body == "내가 " && !e.recovering, body)
        stuck = staying
        type(13, wrong: "w")
        settle()
        probeTestCheck(e.suspended && e.observationPause != nil && body == "내가 w" && range == NSRange(location: 4, length: 0), body)
        probeTestCheck(source == mismatchKoreanID && (staying == 0 || layout == latin))
        selected = []; posts = 0; edits = 0
    }
    // Keep typing while the first replacement is refused. The last keys stay down.
    func reject(typing codes: [CGKeyCode], holding held: [CGKeyCode], staying: Int = 0, holdingFirst: Bool = false) {
        for code: CGKeyCode in [1, 31, 15, 40, 49] { type(code) }
        stuck = staying
        if holdingFirst {
            _ = e.event(.keyDown, press(13, true))
            commit(); body += "w"; range = NSRange(location: 4, length: 0)
            e.sample(synchronous: true)
        } else { type(13, wrong: "w") }
        probeTestCheck(e.recovering, "repair did not start")
        for code in codes {
            probeTestCheck(e.event(.keyDown, press(code, true)) == nil && e.event(.keyUp, press(code, false)) == nil, "key was not queued")
        }
        for code in held { probeTestCheck(e.event(.keyDown, press(code, true)) == nil, "key was not queued") }
        settle()
        probeTestCheck(e.suspended && body == "내가 w" && range == NSRange(location: 4, length: 0), body)
        selected = []; posts = 0; edits = 0
    }
    func release(_ code: CGKeyCode) {
        let up = press(code, false)
        probeTestCheck(e.event(.keyUp, up)?.takeUnretainedValue() === up, "release was held")
    }
    func ticks(_ count: Int, until done: () -> Bool = { false }) {
        for _ in 0..<count where !done() { wait(0.26); c.tick() }
    }
    func resumed() -> Bool { !e.suspended }
    func close() { e.enabled = false; c.active = false }
}

func runStaleLayoutTests() {
    // The whole path: rejection, one round trip, then the next error is repaired.
    for typing in [false, true] {
        let t = StaleEditor()
        t.reject()
        if typing { for code: CGKeyCode in [13, 37, 15] { t.type(code) } }
        probeTestCheck(t.body == (typing ? "내가 wwlr" : "내가 w"))
        t.ticks(12, until: t.resumed)
        probeTestCheck(t.resumed() && t.selected == [latin, mismatchKoreanID] && t.layout == hangul, "\(t.selected)")
        probeTestCheck(t.posts == 0 && t.edits == 0, "resumption edited text")
        t.type(49)
        let before = t.body
        t.refuse = false
        t.type(15, wrong: "r")
        t.settle()
        probeTestCheck(t.body == before + "ㄱ" && t.posts == 1 && !t.e.suspended, t.body)
        t.type(40)
        probeTestCheck(t.body == before + "가" && !t.e.recovering, t.body)
        t.close()
    }

    let still = ["userSwitch", "userRoundTrip", "composing", "override", "otherApp", "secure", "pressed",
                 "rebuiltTap", "busy", "boundary"]
    for mode in still {
        let t = StaleEditor()
        t.reject()
        let pause = t.e.observationPause!
        switch mode {
        case "userSwitch": t.source = latin; t.e.observeRecoverySource(latin)
        case "userRoundTrip": t.e.observeRecoverySource(latin); t.e.observeRecoverySource(mismatchKoreanID)
        case "composing": t.body = "내가 지"; t.range = NSRange(location: 4, length: 0)
        case "override": t.override = hangul
        case "otherApp": t.e.target = NSRunningApplication.current
        case "secure": t.context = false
        case "pressed": _ = t.e.event(.keyDown, press(15, true))
        case "rebuiltTap": t.e.observationPause = MismatchObservationPause(revision: t.e.detectionRevision, process: 0)
        case "busy": t.c.canResumeObservation = { false }
        case "boundary": t.e.noteUserSourceSwitch(at: DispatchTime.now().uptimeNanoseconds)
        default: break
        }
        t.ticks(4)
        probeTestCheck(t.selected.isEmpty && t.posts == 0 && t.edits == 0, "\(mode) \(t.selected)")
        probeTestCheck(mode == "userSwitch" || t.e.suspended, mode)
        if mode == "composing" {
            // A space ends the composition, so the round trip is safe again.
            t.type(49)
            t.ticks(12, until: t.resumed)
            probeTestCheck(t.resumed() && t.selected == [latin, mismatchKoreanID] && t.body == "내가 지 ", t.body)
        }
        withExtendedLifetime(pause) {}
        t.close()
    }

    // Changes that arrive while our temporary English source is active.
    for mode in ["key", "focus", "stop", "toggle", "external", "secureLater", "copied"] {
        let t = StaleEditor()
        t.reject()
        t.ticks(8, until: { t.e.settlingLayout })
        probeTestCheck(t.e.settlingLayout && t.source == latin && t.c.busy && !t.c.prepareManualEdit(), mode)
        switch mode {
        case "key": t.type(15)
        case "focus": t.context = false
        case "stop": t.c.stop()
        case "toggle": probeTestCheck(t.e.takeToggleWhileSettling(at: 0))
        case "external": t.source = "com.apple.keylayout.US"; t.e.observeRecoverySource(t.source)
        case "secureLater": t.secure = true
        case "copied": t.e.copyUnsent { _ in true }
        default: break
        }
        if mode == "stop" { probeTestCheck(t.source == mismatchKoreanID, "stop left the temporary source") }
        wait(0.25)
        if mode == "secureLater" {
            probeTestCheck(t.source == latin && t.selected == [latin])
            t.secure = false
            wait(0.15)
        }
        let kept = ["toggle": latin, "external": "com.apple.keylayout.US"][mode] ?? mismatchKoreanID
        probeTestCheck(t.source == kept && !t.e.settlingLayout && !t.c.busy, "\(mode) \(t.source)")
        probeTestCheck(t.selected == (["toggle", "external"].contains(mode) ? [latin] : [latin, mismatchKoreanID]), mode)
        probeTestCheck(t.posts == 0 && t.edits == 0 && t.body == (mode == "key" ? "내가 wr" : "내가 w"), t.body)
        if mode == "key" {
            t.ticks(12, until: t.resumed)
            probeTestCheck(t.resumed() && t.selected.count == 2, mode)
        }
        t.close()
    }

    // A second round trip is allowed, a third never is.
    for staying in [2, 9] {
        let t = StaleEditor()
        t.reject(staying: staying)
        t.ticks(16, until: t.resumed)
        probeTestCheck(t.resumed() == (staying == 2) && t.selected == [latin, mismatchKoreanID, latin, mismatchKoreanID], "\(t.selected)")
        probeTestCheck(t.source == mismatchKoreanID && t.posts == 0 && t.edits == 0)
        t.close()
    }
    let healthy = StaleEditor()
    healthy.reject(staying: 0)
    healthy.ticks(12, until: healthy.resumed)
    probeTestCheck(healthy.resumed() && healthy.selected.isEmpty, "healthy layout was reselected")
    healthy.close()
    print("PASS: stale layout after a rejected repair; \(still.count) untouched states, 7 interruptions, 2 attempts at most, no edit or key")
}

// Real typing nearly always has a key down when the replacement is refused.
// Wait for its release instead of leaving observation off until a restart.
func runHeldKeyResumeTests() {
    let cases: [(name: String, typed: [CGKeyCode], held: [CGKeyCode], staying: Int, first: Bool)] = [
        ("next", [], [37], 0, false), ("later", [37, 15, 46], [0], 0, false), ("two", [37], [15, 46], 0, false),
        ("first", [], [], 0, true), ("firstAndNext", [], [37], 0, true), ("layout", [37, 15], [46], 1, false),
    ]
    for item in cases {
        let t = StaleEditor()
        t.reject(typing: item.typed, holding: item.held, staying: item.staying, holdingFirst: item.first)
        let kept = t.e.retained.map(ObjectIdentifier.init)
        let downs = t.e.retained.filter { $0.type == .keyDown }.map { CGKeyCode($0.getIntegerValueField(.keyboardEventKeycode)) }
        probeTestCheck(downs == item.typed + item.held, "\(item.name) archive \(downs)")
        let pressed = (item.first ? [13] : []) + item.held
        for code in pressed {
            t.ticks(3)
            probeTestCheck(t.e.suspended && t.selected.isEmpty, "\(item.name) resumed under a held key")
            t.release(code)
        }
        t.ticks(12, until: t.resumed)
        probeTestCheck(t.resumed(), "\(item.name) never resumed")
        probeTestCheck(t.posts == 0 && t.edits == 0 && t.body == "내가 w", "\(item.name) changed text")
        probeTestCheck(t.selected == (item.staying == 0 ? [] : [latin, mismatchKoreanID]), item.name)
        probeTestCheck(t.e.retained.map(ObjectIdentifier.init) == kept, "\(item.name) archive changed")
        t.type(49)
        t.refuse = false
        t.type(15, wrong: "r")
        t.settle()
        t.type(40)
        probeTestCheck(t.body == "내가 w 가" && !t.e.suspended && !t.e.recovering, "\(item.name) \(t.body)")
        probeTestCheck(t.e.retained.map(ObjectIdentifier.init) == kept, "\(item.name) archive changed")
        t.close()
    }
    // A repeating or never released key keeps the pause closed.
    for repeating in [false, true] {
        let t = StaleEditor()
        t.reject(typing: [], holding: [37])
        for _ in 0..<6 {
            if repeating { _ = t.e.event(.keyDown, press(37, true)) }
            t.ticks(1)
        }
        probeTestCheck(t.e.suspended && t.posts == 0 && t.edits == 0 && t.selected.isEmpty, "held key was ignored")
        t.close()
    }
    print("PASS: observation returns after keys held at a refused repair are released; \(cases.count) orders, 2 still held, archive unchanged")
}
