import AppKit
import Carbon

private enum OwnedInputFocusRoot {
    static let element:AXUIElement={
        // These helpers are command-line processes. Initialize AppKit without
        // activation before the system-wide AX request; otherwise macOS can
        // return cannotComplete even though per-application AX access works.
        NSApplication.shared.setActivationPolicy(.prohibited)
        let value=AXUIElementCreateSystemWide();AXUIElementSetMessagingTimeout(value,0.05);return value
    }()
}
// Complete command-line AppKit/AX-root setup before accepting a key request.
// This creates no focus proof; each later edge still resolves it freshly.
func initializeOwnedInputFocus() { _ = OwnedInputFocusRoot.element }
// Reuse the AX root object only. Resolve keyboard focus freshly before each
// source mutation/key edge, including non-activating panels such as Spotlight.
func ownedInputFocusCopy(keyboardOwnerOnly:Bool,application:()->AXError,element:()->AXError)->AXError {
    guard keyboardOwnerOnly else{return element()}
    let status=application()
    return [AXError.attributeUnsupported,.notImplemented,.illegalArgument].contains(status) ? element():status
}
func ownedInputFocusMatches(_ pid:pid_t,keyboardOwnerOnly:Bool=false,onTiming:((Int,Double,Double)->Void)?=nil,onFailure:((Int,Int32)->Void)?=nil)->Bool {
    func failed(_ reason:Int,_ status:Int32=0)->Bool {onFailure?(reason,status);return false}
    func timed<T>(_ stage:Int,_ work:()->T)->T {
        guard let onTiming else{return work()}
        let began=ProcessInfo.processInfo.systemUptime
        defer{onTiming(stage,began,ProcessInfo.processInfo.systemUptime)}
        return work()
    }
    guard pid>1 else{return failed(1)}
    guard timed(1,{AXIsProcessTrusted()}) else{return failed(2)}
    guard timed(2,{!IsSecureEventInputEnabled()}) else{return failed(3)}
    guard timed(3,{NSWorkspace.shared.frontmostApplication?.processIdentifier==pid}) else{return failed(4)}
    var value:CFTypeRef?,owner:pid_t=0
    // The key sender checks only the owner PID. The system-wide application
    // attribute explicitly identifies the application accepting keyboard input,
    // including nonactivating panels; it is not NSWorkspace's front app.
    // Source changes retain the original full focused-UI-element query.
    // https://developer.apple.com/documentation/applicationservices/kaxfocusedapplicationattribute
    // Compatibility only. Never retry a timeout, unavailable value or
    // mismatching owner as if the first safety result had succeeded.
    let copied=ownedInputFocusCopy(keyboardOwnerOnly:keyboardOwnerOnly,application:{
        timed(4){AXUIElementCopyAttributeValue(OwnedInputFocusRoot.element,kAXFocusedApplicationAttribute as CFString,&value)}
    },element:{
        timed(4){AXUIElementCopyAttributeValue(OwnedInputFocusRoot.element,kAXFocusedUIElementAttribute as CFString,&value)}
    })
    guard copied == .success else{return failed(5,copied.rawValue)}
    guard let value,CFGetTypeID(value)==AXUIElementGetTypeID() else{return failed(6)}
    let resolved=timed(5){AXUIElementGetPid(value as! AXUIElement,&owner)}
    guard resolved == .success else{return failed(7,resolved.rawValue)}
    guard owner==pid else{return failed(8)}
    return true
}
