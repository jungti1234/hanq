import AppKit
import Carbon

/// Owns the product lifecycle; the recovery algorithm has no app allowlist.
final class MismatchRecoveryController: NSObject {
    let engine=MismatchRecoveryEngine()
    var canRun:()->Bool = { false }
    var canResumeObservation: () -> Bool = { false }
    var testMonitorHealthy: (() -> Bool)?
    var observationLayout: () -> String = InputSourceAccess.currentLayoutID
    var observationOverride: () -> String? = InputSourceAccess.currentOverrideID
    var active=false
    var timer:Timer?
    var retryAt=0.0
    var now:()->Double = {ProcessInfo.processInfo.systemUptime}
    var restartTimes:[Double]=[]
    var testStartMonitor:(()->Void)?
    var permissionReady:()->Bool = {AXIsProcessTrusted() && !IsSecureEventInputEnabled()}
    var keyState: (CGEventSourceStateID, CGKeyCode) -> Bool = CGEventSource.keyState
    var flagsState: (CGEventSourceStateID) -> CGEventFlags = CGEventSource.flagsState

    func keysReleased() -> Bool {
        // A modifier can still be active in one source after its key cleared
        // in the other. The Caps Lock latch alone is not a held modifier.
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        guard flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
              flagsState(.hidSystemState).intersection(modifiers).isEmpty else { return false }

        // Poll through Up Arrow (126). The state bit for 127 can remain set
        // at idle. MismatchObservationPause.pressed still tracks *every*
        // down we actually receive, including 127, until its matching up.
        return !(0...CGKeyCode(kVK_UpArrow)).contains { code in
            keyState(.combinedSessionState, code) || keyState(.hidSystemState, code)
        }
    }
    var busy:Bool { engine.recovering || engine.settlingLayout }
    func start(){
        active=true
        guard timer==nil else{return}
        timer=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){[weak self] _ in self?.tick()}
        tick()
    }
    func tick(){
        guard active else{return}
        guard engine.inputAllowed() else {
            if engine.enabled { engine.suspendForPermissionCheck() }
            return
        }
        let probe = !NSRunningApplication.runningApplications(withBundleIdentifier:"taek.in.hanq.auto-recovery-probe").isEmpty
        guard canRun(),!probe,permissionReady(),
              !ProcessInfo.processInfo.arguments.contains("--disable-mismatch-recovery") else {
            if engine.enabled{engine.suspend("input_unavailable")}
            return
        }
        if engine.enabled, (!engine.suspended || (engine.tap != nil && engine.canRearmArchive)),
           !(testMonitorHealthy?() ?? engine.monitorTapsHealthy) {
            engine.monitorTapFailed(3)
            return
        }
        if engine.enabled, engine.suspended {
            checkObservationPause()
            return
        }
        let instant=now()
        if !engine.enabled,instant>=retryAt {
            if engine.suspended {
                restartTimes.removeAll{instant-$0>=60}
                guard restartTimes.count<3,engine.prepareIdleMonitorRestart() else{return}
                restartTimes.append(instant)
            }
            retryAt=instant+2
            let needsObservation = engine.canRearmArchive
            if let testStartMonitor{testStartMonitor()}else{engine.start()}
            if needsObservation {
                engine.suspended = true
                engine.monitorRestartAllowed = !engine.enabled
                if engine.enabled {
                    engine.observationPause = MismatchObservationPause(revision: engine.detectionRevision,
                        process: engine.target?.processIdentifier ?? 0)
                }
            }
        }
    }
    func stop(forPermissionCheck: Bool = false) {
        active = false
        timer?.invalidate()
        timer = nil
        if forPermissionCheck { engine.suspendForPermissionCheck() }
        else { engine.suspend("hanq_input_stopped") }
    }
    func prepareManualEdit()->Bool {
        guard !busy else{return false}
        engine.cancelDetection();return true
    }
    func copyRetained(){
        guard !engine.recovering else{return}
        engine.copyPending();tick()
    }
}
