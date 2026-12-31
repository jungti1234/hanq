import AppKit

extension MismatchRecoveryEngine {
    // A failed check invalidates a transaction, never the keys the user can
    // still copy. Only an active session or a known archive can be isolated.
    var mayIsolateForPermission: Bool {
        guard !rollingBack, !stopAfterRollback, !queuedSelectAll, selectAllReleases == 0,
              isolatedArchive == nil ? retained.isEmpty : archiveUnchanged else { return false }
        return enabled && (!suspended || observationPause != nil) ||
            (monitorRestartAllowed && archiveUnchanged)
    }

    func isolateForPermission() {
        isolatedArchive = retained.map(ObjectIdentifier.init)
        // The old tap may have missed releases. Check live key state before
        // accepting new history instead of carrying down edges across taps.
        keyDownSources.removeAll()
        permissionObservationRequired = true
        suspended = true
        monitorRestartAllowed = true
    }

    func suspendForPermissionCheck() {
        let restart = mayIsolateForPermission
        releasePostedKeys()
        suspend("permission_check")
        if restart { isolateForPermission() }
    }

    // The switch barrier may hand off its unsent events before we close the
    // monitor. Never bless an archive that changed outside this handoff.
    func retainSwitchInput(_ events: [CGEvent]) {
        let isolate = !inputAllowed() && mayIsolateForPermission
        retained.append(contentsOf: events)
        if isolate { isolatedArchive = retained.map(ObjectIdentifier.init) }
    }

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
              pending.isEmpty, ((!permissionObservationRequired && retained.isEmpty) || canRearmArchive) else{return false}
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
