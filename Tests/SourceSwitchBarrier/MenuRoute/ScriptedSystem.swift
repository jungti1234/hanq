import AppKit
import Carbon

// Declarations here shadow the system's, so the real menu route runs without
// reading or changing the user's apps, permissions, or input source.
protocol FocusedSourceSwitching: AnyObject {}

let english = "com.apple.keylayout.ABC", korean = "com.apple.inputmethod.Korean.2SetKorean"
let ownWindow = AXUIElementCreateApplication(9001), ownField = AXUIElementCreateApplication(9002)
let stranger = AXUIElementCreateApplication(9003)
let ownPID: pid_t = 4242

final class ScriptedSystem {
    var calls: [String] = []
    /// One-based call to answer badly, and which bad answer to give.
    var failing = 0, variant = 0
    var source = english
    var menuStatus: Int32 = 0, menuStarts = true

    func bad(_ name: String) -> Int? {
        calls.append(name)
        return calls.count == failing ? variant : nil
    }
}
var system = ScriptedSystem()

struct ScriptedApp {
    var processIdentifier = ownPID, isTerminated = false
    var bundleIdentifier: String? = "com.apple.Notes"
}
final class NSWorkspace {
    static let shared = NSWorkspace()
    var frontmostApplication: ScriptedApp? {
        switch system.bad("front") {
        case nil: return ScriptedApp()
        case 0: return nil
        case 1: return ScriptedApp(processIdentifier: 77)
        default: return ScriptedApp(isTerminated: true)
        }
    }
}
final class ProcessInfo {
    static let processInfo = ProcessInfo()
    var systemUptime: Double { system.bad("uptime") == nil ? 100 : 200 }
}
final class DistributedNotificationCenter {
    enum SuspensionBehavior { case deliverImmediately }
    static func `default`() -> DistributedNotificationCenter { .init() }
    func addObserver(_ observer: Any, selector: Selector, name: Notification.Name?, object: String?,
                     suspensionBehavior: SuspensionBehavior) {}
    func removeObserver(_ observer: Any) {}
}
enum InputSourceAccess {
    static func currentID() -> String { system.bad("source") == nil ? system.source : "other" }
}
enum InputFocusAccess {
    static func readFocused(_ app: AXUIElement) -> AXUIElement? {
        switch system.bad("field") {
        case nil: return ownField
        case 0: return nil
        default: return stranger
        }
    }
    static func owner(of element: AXUIElement) -> pid_t? {
        switch system.bad(CFEqual(element, ownWindow) ? "windowOwner" : "fieldOwner") {
        case nil: return ownPID
        case 0: return nil
        default: return 77
        }
    }
}
func IsSecureEventInputEnabled() -> Bool { system.bad("secure") != nil }
func AXIsProcessTrusted() -> Bool { system.bad("trusted") == nil }
func CGPreflightPostEventAccess() -> Bool { system.bad("post") == nil }
@discardableResult
func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError { .success }
func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ name: CFString,
                                   _ value: UnsafeMutablePointer<CFTypeRef?>) -> AXError {
    let name = name as String
    let bad = system.bad(name)
    if bad == 0 { return .cannotComplete }
    switch name {
    case kAXFocusedWindowAttribute: value.pointee = bad == nil ? ownWindow : stranger
    case kAXRoleAttribute: value.pointee = (bad == nil ? "AXTextArea" : "AXButton") as CFString
    default:
        if bad == nil { return .noValue }
        value.pointee = "AXSecureTextField" as CFString
    }
    return .success
}
final class AXObserver {}
func AXObserverCreate(_ pid: pid_t,
                      _ callback: @escaping (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> Void,
                      _ observer: inout AXObserver?) -> AXError {
    observer = AXObserver()
    return .success
}
func AXObserverAddNotification(_ observer: AXObserver, _ element: AXUIElement, _ name: CFString,
                               _ context: UnsafeMutableRawPointer?) -> AXError { .success }
func AXObserverGetRunLoopSource(_ observer: AXObserver) -> CFRunLoopSource {
    var context = CFRunLoopSourceContext()
    return CFRunLoopSourceCreate(nil, 0, &context)
}

@_cdecl("TestMenuActivate")
func testMenuActivate(_ started: UnsafeMutablePointer<UInt64>) -> Int32 {
    system.calls.append("menu")
    if system.menuStarts { started.pointee = DispatchTime.now().uptimeNanoseconds }
    return system.menuStatus
}

struct Outcome {
    /// Every answer the route gave, up to and including the first failure.
    var answers: [String] = []
    var calls: [String] = []
    var refusal = 0
    var failed = false
}

/// Bind normally, then switch, wait, confirm, and check the recipient while
/// the chosen system call gives a bad answer.
func attempt(failing: Int = 0, variant: Int = 0, menuStatus: Int32 = 0, menuStarts: Bool = true,
             target: String = korean, field: AXUIElement = ownField) -> Outcome {
    system = ScriptedSystem()
    let route = FocusedSourceSwitch()
    guard route.bind(korean) != nil else { fatalError("bind") }
    system.calls = []
    system.failing = failing
    system.variant = variant
    system.menuStatus = menuStatus
    system.menuStarts = menuStarts
    var result = Outcome()
    func finish(_ failed: Bool) -> Outcome {
        result.calls = system.calls
        result.refusal = route.refusal
        result.failed = failed
        return result
    }
    for step in ["start", "wait", "confirm"] {
        if step == "confirm" {
            system.source = korean
            _ = route.perform(Selector(("changed:")),
                              with: NSNotification(name: .init("changed"), object: nil))
        }
        let status = route.invoke(target, field: field)
        result.answers.append("\(step):\(status):\(route.pending)")
        if status != noErr { return finish(true) }
    }
    let same = route.sameTarget(field)
    result.answers.append("recipient:\(same)")
    return finish(!same)
}
