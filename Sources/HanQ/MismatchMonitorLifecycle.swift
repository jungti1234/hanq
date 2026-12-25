import AppKit

extension MismatchRecoveryEngine {
    var canRearmArchive: Bool {
        archiveUnchanged && pending.isEmpty && !recovering && !rollingBack &&
        !stopAfterRollback && heldKeys.isEmpty && deliveredHeldKeys.isEmpty &&
        keyDownSources.isEmpty && observationPause?.pressed.isEmpty != false &&
        switchGate?.filter.consuming != true && !systemSwitch.unsettled && !sourceWorkPaused
    }

    /// Never re-arm an interrupted edit, an unknown archive, or a pressed key.
    func monitorTapFailed(_ kind:Int) {
        guard enabled else{return}
        if canRearmArchive {
            monitorRestartAllowed = true
        } else if !suspended {
            monitorRestartAllowed = !recovering && !rollingBack &&
                pending.isEmpty && retained.isEmpty && switchGate?.filter.consuming != true
        }
        suspended=true
        NSLog("입력 불일치 감시 중단: kind=%d recovering=%d retained=%d restart=%d",
              kind,recovering ? 1:0,retained.count+pending.count,monitorRestartAllowed ? 1:0)
        InputDiagnostics.shared.record("mismatch.monitor_tap_failed kind=\(kind) restart=\(monitorRestartAllowed)")
        let epoch=recoveryEpoch
        DispatchQueue.main.async{[weak self] in
            guard let self,self.enabled,self.recoveryEpoch==epoch else{return}
            self.suspend("tap_disabled")
        }
    }

    func prepareIdleMonitorRestart()->Bool {
        guard monitorRestartAllowed,!enabled,tap==nil,!recovering,!rollingBack,
              pending.isEmpty,(retained.isEmpty || canRearmArchive) else{return false}
        monitorRestartAllowed=false;suspended=false
        cancelDetection()
        InputDiagnostics.shared.record("mismatch.idle_monitor_restart")
        return true
    }

    var monitorTapsHealthy:Bool {
        guard let tap,let switchTap=switchGate?.tap else{return false}
        return CGEvent.tapIsEnabled(tap:tap) && CGEvent.tapIsEnabled(tap:switchTap)
    }
}
