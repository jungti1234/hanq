import AppKit
import Carbon

@_silgen_name("HanQMenuPrepare") private func prepareInputMenu() -> Int32
@_silgen_name("HanQMenuActivate") private func activateInputMenu(
    _ pid: Int32, _ index: Int32, _ started: UnsafeMutablePointer<UInt64>
) -> Int32

/// A source notification acknowledges activation, not text insertion.
/// Bind the window and element independently of the input manager's document.
final class FocusedSourceSwitch: NSObject, FocusedSourceSwitching {
    static let ids = ["com.apple.keylayout.ABC", "com.apple.inputmethod.Korean.2SetKorean"]
    private static let supportedApps = ["com.microsoft.edgemac", "com.apple.Notes", "com.apple.Safari", "com.openai.codex"]
    private var pid: pid_t = 0
    private var expected = ""
    private var source = ""
    private var started: UInt64 = 0
    private var notice: UInt64 = 0
    private var deadline: Double?
    var pending: Bool { deadline != nil }

    override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(changed(_:)),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately)
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    @objc private func changed(_ note:Notification) {
        let tick=DispatchTime.now().uptimeNanoseconds
        if Thread.isMainThread { observe(tick) }
        else { DispatchQueue.main.async { [weak self] in self?.observe(tick) } }
    }
    private func observe(_ tick:UInt64) {
        guard pending,tick>=started,InputSourceAccess.currentID()==expected else{return}
        if notice==0 {notice=tick}
    }

    private func checkApp() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        return app.processIdentifier == pid && !app.isTerminated && !IsSecureEventInputEnabled()
            && AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }
    private var observer: AXObserver?
    private var observingPID: pid_t = 0
    private var window: AXUIElement?
    private var element: AXUIElement?
    private var lastFocus: UInt64 = 0

    private func watch() -> Bool {
        if observer != nil && observingPID == pid { return true }
        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .commonModes)
        }
        observer = nil
        var next: AXObserver?
        let status = AXObserverCreate(pid, { watcher, field, name, ref in
            guard let ref else { return }
            let owner = Unmanaged<FocusedSourceSwitch>.fromOpaque(ref).takeUnretainedValue()
            guard watcher === owner.observer, owner.element != nil,
                  InputFocusAccess.owner(of: field) == owner.pid else { return }
            let at = DispatchTime.now().uptimeNanoseconds
            if name as String == kAXFocusedUIElementChangedNotification {
                owner.lastFocus = at
            }
        }, &next)
        guard status == .success, let next else { return false }
        let app = AXUIElementCreateApplication(pid)
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        // Selection changes also occur during ordinary composition.
        guard AXObserverAddNotification(next, app, kAXFocusedUIElementChangedNotification as CFString,
                                        pointer) == .success else { return false }
        observer = next
        observingPID = pid
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(next), .commonModes)
        return true
    }
    private func focusedPair() -> (AXUIElement, AXUIElement)? {
        guard checkApp() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var w: CFTypeRef?, role: CFTypeRef?, sub: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app,kAXFocusedWindowAttribute as CFString,&w) == .success,
              let w, CFGetTypeID(w) == AXUIElementGetTypeID(),
              let field = InputFocusAccess.readFocused(app), InputFocusAccess.owner(of:field)==pid else { return nil }
        let focusedWindow = w as! AXUIElement
        guard InputFocusAccess.owner(of:focusedWindow)==pid,
              AXUIElementCopyAttributeValue(field,kAXRoleAttribute as CFString,&role) == .success,
              let role = role as? String, ["AXTextArea","AXTextField","AXComboBox"].contains(role)
              else { return nil }
        let subStatus = AXUIElementCopyAttributeValue(field,kAXSubroleAttribute as CFString,&sub)
        guard subStatus == .attributeUnsupported || subStatus == .noValue ||
              (subStatus == .success && sub is String && (sub as? String) != "AXSecureTextField"),
              checkApp() else { return nil }
        return (focusedWindow,field)
    }
    func bind(_ target: String) -> AXUIElement? {
        guard !pending, let to = Self.ids.firstIndex(of: target),
              let app = NSWorkspace.shared.frontmostApplication,
              Self.supportedApps.contains(app.bundleIdentifier ?? ""),
              app.processIdentifier > 1 else { return nil }
        pid = app.processIdentifier
        source = Self.ids[1 - to]
        guard checkApp(), InputSourceAccess.currentID() == source, prepareInputMenu() == 0,
              watch(), let (w, f) = focusedPair() else { return nil }
        expected = target
        window = w
        element = f
        lastFocus = 0
        return f
    }
    func sameTarget(_ field:AXUIElement) -> Bool {
        guard let window, let element, CFEqual(element,field),
              let (w,f) = focusedPair() else {return false}
        return CFEqual(window,w) && CFEqual(field,f)
    }
    func focusedSince(_ offer:UInt64) -> Bool {
        offer > 0 && lastFocus >= offer
    }
    func finish() {
        deadline = nil
        notice = 0
        window = nil
        element = nil
        lastFocus = 0
    }

    func invoke(_ target: String, field: AXUIElement) -> OSStatus {
        guard expected == target, checkApp(), let element, CFEqual(element, field) else { return -50 }
        if let deadline {
            let current = InputSourceAccess.currentID()
            guard ProcessInfo.processInfo.systemUptime <= deadline,
                  current == source || current == target else { return -50 }
            guard notice > 0, notice >= started, current == target else { return noErr }
            guard sameTarget(field), InputSourceAccess.currentID() == target,
                  ProcessInfo.processInfo.systemUptime <= deadline else { return -50 }
            self.deadline = nil
            return noErr
        }
        guard let index = Self.ids.firstIndex(of: target), sameTarget(field) else { return -50 }
        notice = 0
        started = DispatchTime.now().uptimeNanoseconds
        deadline = ProcessInfo.processInfo.systemUptime + 0.35
        // The notification may arrive synchronously during activation. Keep
        // the out parameter separate from state accessed by that callback.
        var actual: UInt64 = 0
        let status = activateInputMenu(pid, Int32(index), &actual)
        guard status == 0, actual > 0 else { return -50 }
        started = actual
        if notice < actual { notice = 0 }
        return noErr
    }
}
