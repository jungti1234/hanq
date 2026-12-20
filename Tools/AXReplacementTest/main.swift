import AppKit
import WebKit
import Carbon

let cases: [(String, String, String)] = [
    ("roman", "dkssud", "안녕"), ("jamo", "ㅇㅏㄴㄴㅕㅇ", "안녕"),
    ("hanja", "한국", "韓國"), ("utf16", "ㄱㅏㄴㅏ", "가나"),
    ("supplementary", "길", "𠮷"),
    ("long", String(repeating: "rkskek ", count: 12), String(repeating: "가나다 ", count: 12)),
    ("multiline", "ㄱㅏ\nㄴㅏ", "가\n나")
]
let args = CommandLine.arguments
var output = URL(fileURLWithPath: args.last?.hasSuffix(".json") == true ? args.last! : "/private/tmp/hanq-ax-replacement-\(UUID().uuidString).json")
func save(_ value: [String: Any]) { try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic) }
func onMain<T>(_ body: () -> T) -> T { Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body) }
func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var raw: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success ? raw : nil
}
func select(_ element: AXUIElement, _ range: NSRange) -> Bool {
    var value = CFRange(location: range.location, length: range.length)
    return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &value)!) == .success
}
enum Failure: String, Error { case permission, focusChanged, nonempty, unreadable, seedFailed, selectionFailed, selectedTextMismatch, unsupported, writeRefused, resultFailed, undoFailed, redoFailed, cleanupFailed, cancelled }
final class Driver {
    let pid: pid_t, bundle: String, root: AXUIElement, field: AXUIElement
    var ownedEmptyPlaceholder = false
    let local: Bool, unicode: Bool
    init(bundle: String, local: Bool, unicode: Bool) throws {
        self.bundle = bundle; self.local = local; self.unicode = unicode
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { throw Failure.permission }
        guard let app = onMain({ NSWorkspace.shared.frontmostApplication }), app.bundleIdentifier == bundle else { throw Failure.focusChanged }
        pid = app.processIdentifier; root = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(root, 0.08)
        // Electron can lazily expose its accessibility tree.
        if !local { _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        guard let raw = attribute(root, kAXFocusedUIElementAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { throw Failure.unreadable }
        field = unsafeBitCast(raw, to: AXUIElement.self); AXUIElementSetMessagingTimeout(field, 0.08)
        guard attribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let role = attribute(field, kAXRoleAttribute) as? String, [kAXTextAreaRole, kAXTextFieldRole, "AXComboBox"].contains(role) else { throw Failure.unreadable }
    }
    func check() throws {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { throw Failure.permission }
        guard !CGEventSource.keyState(.combinedSessionState, key: 53) else { throw Failure.cancelled }
        guard onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == pid,
              let focused = attribute(root, kAXFocusedUIElementAttribute), CFEqual(focused, field) else { throw Failure.focusChanged }
    }
    func ax<T>(_ body: () -> T) -> T { local ? onMain(body) : body() }
    func read() throws -> SelectedTextReplacement.Snapshot {
        try check()
        guard let snap = ax({ SelectedTextReplacement.read(field) }), snap.text.utf16.count <= 1024 else { throw Failure.unreadable }
        return snap
    }
    func wait(_ expected: String, caret: Int? = nil, timeout: Double = 1) throws -> SelectedTextReplacement.Snapshot {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            let snap = try read()
            if snap.text.utf8.elementsEqual(expected.utf8), caret == nil || snap.selection == NSRange(location: caret!, length: 0) { return snap }
            Thread.sleep(forTimeInterval: 0.02)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw Failure.resultFailed
    }
    func key(_ code: CGKeyCode, command: Bool = false, shift: Bool = false, text: String? = nil) throws {
        try check()
        for down in [true, false] {
            // Release is always sent to the original PID even if focus changed.
            if down { try check() }
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { throw Failure.permission }
            event.flags = command ? (shift ? [.maskCommand, .maskShift] : [.maskCommand]) : []
            if let text { let units = Array(text.utf16); event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            event.setIntegerValueField(.eventSourceUserData, value: 0x41585245504C)
            event.postToPid(pid); Thread.sleep(forTimeInterval: 0.012)
        }
    }
    func seed(_ value: String) throws {
        let empty = try read()
        guard empty.text.isEmpty || (ownedEmptyPlaceholder && empty.text == "\n" && empty.selection.length == 0) else { throw Failure.nonempty }
        if !empty.text.isEmpty {
            let placeholder = NSRange(location:0,length:empty.text.utf16.count)
            guard ax({ select(field,placeholder) }) else { throw Failure.selectionFailed }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.3
            while try read().selection != placeholder && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval:0.01) }
            guard try read().selection == placeholder else { throw Failure.selectionFailed }
        }
        // Fixture setup only: one fixed Unicode payload. A lone newline in a keyCode-0
        // event is ignored by Chromium; do not confuse that with replacement failure.
        try key(0, text: value)
        _ = try wait(value, caret: value.utf16.count)
        Thread.sleep(forTimeInterval: 0.15)
    }
    func run() -> [[String: Any]] {
        var results = [[String: Any]]()
        for (id, original, replacement) in cases where !args.contains("--preseeded-multiline") || id == "multiline" {
            var result: [String: Any] = ["case": id, "pass": false, "replacement": false, "undo": NSNull(), "redo": NSNull(), "phase": "seed", "method": unicode ? "unicode_event" : "ax_selected_text"]
            do {
                try check()
                let prefix = "앞🙂 ", suffix = " 뒤!", before = prefix + original + suffix
                let range = NSRange(location: prefix.utf16.count, length: original.utf16.count)
                if args.contains("--preseeded-multiline") {
                    guard try read().text.utf8.elementsEqual(before.utf8) else { throw Failure.seedFailed }
                    result["setup"] = "preseeded_synthetic_fixture"
                } else {
                    do { try seed(before) } catch { throw (error as? Failure) == .resultFailed ? Failure.seedFailed : error }
                    result["setup"] = "single_unicode_fixture"
                }
                result["phase"] = "selection"
                let writable = ax { SelectedTextReplacement.canWrite(field) }; result["writable"] = writable
                guard unicode || writable else { throw Failure.unsupported }
                guard ax({ select(field, range) }) else { throw Failure.selectionFailed }
                var selected = try read()
                let selectionDeadline = ProcessInfo.processInfo.systemUptime + 0.3
                while selected.text == before && selected.selection != range && ProcessInfo.processInfo.systemUptime < selectionDeadline { Thread.sleep(forTimeInterval:0.01); selected = try read() }
                guard selected.text == before, selected.selection == range else { throw Failure.selectionFailed }
                let actualSelected = ax { attribute(field, kAXSelectedTextAttribute) as? String }
                result["selectedTextMatches"] = actualSelected?.utf8.elementsEqual(original.utf8) == true
                guard actualSelected?.utf8.elementsEqual(original.utf8) == true else { throw Failure.selectedTextMismatch }
                result["phase"] = "replace"
                var transaction = SelectedTextReplacement(original: selected, replacement: replacement)
                guard let expected = transaction.expected else { throw Failure.writeRefused }
                if unicode {
                    // Experimental alternative: one Unicode event pair, no pasteboard or source change.
                    guard let live = try? read(), live.matches(selected) else { throw Failure.selectionFailed }
                    try key(0, text: replacement); result["unicodeRequested"] = true
                } else {
                    let status = ax { transaction.request(.init(isCurrent: { (try? self.check()) != nil }, isWritable: { SelectedTextReplacement.canWrite(self.field) }, read: { SelectedTextReplacement.read(self.field) }, write: { SelectedTextReplacement.write(self.field, $0) })) }
                    result["axResult"] = status.map { Int($0.rawValue) } ?? -999
                    guard transaction.attempted else { throw Failure.writeRefused }
                }
                do { _ = try wait(expected.text, caret: expected.selection.location) } catch {
                    if let observed = try? read() { result["afterMatchesOriginal"] = observed.text.utf8.elementsEqual(before.utf8); result["afterMatchesExpected"] = observed.text.utf8.elementsEqual(expected.text.utf8); result["afterRange"] = [observed.selection.location,observed.selection.length] }; throw error
                }; result["replacement"] = true
                // One actual Cmd-Z must undo only the replacement, preserving seed.
                result["phase"] = "undo"; result["undo"] = false
                try key(6, command: true)
                do { let snap = try wait(before); result["undoRange"] = [snap.selection.location, snap.selection.length] } catch { throw Failure.undoFailed }; result["undo"] = true
                result["phase"] = "redo"; result["redo"] = false
                try key(6, command: true, shift: true)
                do { let snap = try wait(expected.text, caret: expected.selection.location); result["redoRange"] = [snap.selection.location, snap.selection.length] } catch { throw Failure.redoFailed }; result["redo"] = true
                // A second undo restores original synthetic text; cleanup only exact owned contents.
                result["phase"] = "cleanup"
                try key(6, command: true); _ = try wait(before)
                let all = NSRange(location:0,length:before.utf16.count)
                guard ax({ select(field, all) }) else { throw Failure.cleanupFailed }
                let cleanupSelectionDeadline = ProcessInfo.processInfo.systemUptime + 0.3
                while try read().selection != all && ProcessInfo.processInfo.systemUptime < cleanupSelectionDeadline { Thread.sleep(forTimeInterval:0.01) }
                guard let cleanupSelected = try? read(), cleanupSelected.text == before, cleanupSelected.selection == all else { throw Failure.cleanupFailed }
                try key(51)
                let clearDeadline = ProcessInfo.processInfo.systemUptime + 1
                var cleared = try read()
                while !(cleared.text.isEmpty || cleared.text == "\n") && ProcessInfo.processInfo.systemUptime < clearDeadline { Thread.sleep(forTimeInterval:0.01); cleared = try read() }
                guard (cleared.text.isEmpty || cleared.text == "\n"), cleared.selection == NSRange(location:0,length:0) else { throw Failure.cleanupFailed }
                ownedEmptyPlaceholder = cleared.text == "\n"; result["ownedEmptyPlaceholder"] = ownedEmptyPlaceholder
                result["pass"] = true; result["phase"] = "complete"
            } catch {
                result["error"] = (error as? Failure)?.rawValue ?? "unknown"
                results.append(result); break
            }
            results.append(result)
        }
        return results
    }
}

final class TestApp: NSObject, NSApplicationDelegate {
    var window: NSWindow!, native: NSTextView!, web: WKWebView!
    let method = NSPopUpButton(frame:.zero,pullsDown:false)
    let status = NSTextField(wrappingLabelWithString: "기존 한Q와 별개인 AX 교체 실험입니다. 고정 시험 문자열만 사용합니다.")
    var running = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        method.addItems(withTitles:["AX 직접 교체", "유니코드 키 입력"]); if args.contains("--unicode") { method.selectItem(at:1) }
        if let i = args.firstIndex(of: "--external"), args.count > i+1 {
            NSApp.setActivationPolicy(.prohibited)
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { self.run(bundle:args[i+1],local:false) }; return
        }
        let menu = NSMenu(), app = NSMenuItem(), appMenu = NSMenu(); menu.addItem(app); app.submenu = appMenu
        appMenu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenuItem(), editMenu = NSMenu(title: "편집"); menu.addItem(edit); edit.submenu = editMenu
        editMenu.addItem(withTitle: "실행 취소", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "다시 실행", action: Selector(("redo:")), keyEquivalent: "Z"); redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(withTitle: "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"); NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 180,y: 160,width: 720,height: 620),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title = "한Q AX 직접 교체 시험"; window.isReleasedWhenClosed = false
        let intro = NSTextField(wrappingLabelWithString: "선택 영역 직접 교체 → ⌘Z → ⇧⌘Z → 원문 복원까지 검사합니다.\n외부 앱 시험은 시작 후 6초 안에 새 빈 문서의 입력칸을 클릭하세요.\n기존 내용이 있거나 포커스가 바뀌면 중단합니다. Escape로 중단할 수 있습니다.")
        let row = NSStackView(views:[button("자체 AppKit 시험",#selector(nativeStart)), button("자체 웹 시험",#selector(webStart)), button("외부 앱 시험",#selector(externalStart)), button("권한 설정",#selector(permissions))]); row.spacing = 12
        let stack = NSStackView(views:[intro,method,row,status]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16; stack.frame = NSRect(x:20,y:390,width:680,height:210)
        window.contentView!.addSubview(stack)
        intro.widthAnchor.constraint(equalToConstant:680).isActive=true; status.widthAnchor.constraint(equalToConstant:680).isActive=true
        native = NSTextView(frame: NSRect(x:20,y:30,width:680,height:330)); native.isRichText = false; native.allowsUndo = true
        native.isAutomaticTextReplacementEnabled = false; native.isAutomaticSpellingCorrectionEnabled = false; native.isAutomaticQuoteSubstitutionEnabled = false
        window.contentView!.addSubview(native)
        if !args.contains("--external") { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true) }
        if args.contains("--probe") { finish([], outcome: "probe"); return }
        if args.contains("--native") { DispatchQueue.main.asyncAfter(deadline:.now()+1) { self.nativeStart() } }
        if args.contains("--web") { DispatchQueue.main.asyncAfter(deadline:.now()+1) { self.webStart() } }
        if let i = args.firstIndex(of:"--external"), args.count > i+1 {
            window.orderOut(nil); DispatchQueue.main.asyncAfter(deadline:.now()+1) { self.run(bundle:args[i+1],local:false) }
        }
    }
    func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title:title,target:self,action:action) }
    @objc func permissions() {
        guard !running else { return }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        status.stringValue="이 독립 시험 앱의 손쉬운 사용을 승인한 뒤 다시 시작하세요. 한Q 권한은 변경하지 않습니다."
    }
    @objc func nativeStart() {
        guard !running else { return }; web?.removeFromSuperview(); native.isHidden=false
        guard native.string.isEmpty else { status.stringValue="입력칸을 비운 뒤 다시 시작하세요."; return }
        window.makeFirstResponder(native); run(bundle: Bundle.main.bundleIdentifier ?? "", local:true)
    }
    @objc func webStart() {
        guard !running else { return }; native.isHidden=true
        web = WKWebView(frame:native.frame); window.contentView!.addSubview(web)
        web.loadHTMLString("<meta charset='utf-8'><textarea autofocus style='width:95%;height:90%' aria-label='AX test blank'></textarea>",baseURL:nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+2) { self.web.evaluateJavaScript("document.querySelector('textarea').focus()") { _,_ in self.run(bundle:Bundle.main.bundleIdentifier ?? "",local:true) } }
    }
    @objc func externalStart() {
        guard !running else { return }; status.stringValue="6초 안에 새 빈 입력칸을 클릭하세요."; running=true
        DispatchQueue.main.asyncAfter(deadline:.now()+6) {
            self.running=false
            guard let bundle=NSWorkspace.shared.frontmostApplication?.bundleIdentifier else{return}
            self.run(bundle:bundle,local:false)
        }
    }
    func run(bundle: String, local: Bool) {
        guard !running else { return }
        let allowed=["com.apple.TextEdit","com.apple.Notes","com.apple.Safari","com.microsoft.edgemac","com.microsoft.VSCode","com.microsoft.Word"]
        guard local || allowed.contains(bundle) else { status.stringValue="이 앱은 시험 대상 목록에 없습니다."; finish([],outcome:"target_not_allowed"); return }
        if !args.last!.hasSuffix(".json") { output = URL(fileURLWithPath:"/private/tmp/hanq-ax-replacement-\(UUID().uuidString).json") }
        running=true; status.stringValue="시험 중 · 원문/커서·실행 취소·다시 실행 확인"
        if !local && args.contains("--activate-target") { NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first?.activate(options:.activateIgnoringOtherApps) }
        DispatchQueue.global(qos:.userInitiated).async {
            do { if !local && args.contains("--activate-target") { Thread.sleep(forTimeInterval:0.5) }; let driver=try Driver(bundle:bundle,local:local,unicode:onMain { self.method.indexOfSelectedItem == 1 }); let results=driver.run(); onMain { self.finish(results,outcome:results.count == (args.contains("--preseeded-multiline") ? 1 : cases.count) && results.allSatisfy{$0["pass"] as? Bool == true} ? "passed":"failed") } }
            catch { onMain { self.finish([],outcome:(error as? Failure)?.rawValue ?? "unknown") } }
        }
    }
    func finish(_ results:[[String:Any]],outcome:String) {
        running=false
        save(["schema":1,"method":method.indexOfSelectedItem == 1 ? "unicode_event":"ax_selected_text", "frontBundle":NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", "outcome":outcome,"results":results,"ax":AXIsProcessTrusted(),"post":CGPreflightPostEventAccess(),"bundle":Bundle.main.bundleIdentifier ?? "", "build":Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") ?? "", "target":args.firstIndex(of:"--external").map{args[$0+1]} ?? "owned_fixture", "clipboardRead":false,"clipboardWritten":false,"physicalKeysTested":false])
        status.stringValue="결과: \(outcome) · \(results.filter{$0["pass"] as? Bool == true}.count)/\(cases.count)\n\(output.path)"
        if args.contains("--native") || args.contains("--web") || args.contains("--external") || args.contains("--probe") { NSApp.terminate(nil) }
    }
}
let application=NSApplication.shared; application.setActivationPolicy(args.contains("--external") ? .accessory : .regular)
let delegate=TestApp(); application.delegate=delegate; application.run()
