import AppKit

// A completed send with an unverified editor result is never retried here.
// Stable observations start a new history. Archived input never rejoins it.
final class MismatchObservationPause {
    let began = ProcessInfo.processInfo.systemUptime
    let revision: Int
    let process: pid_t
    var retryAfter = 0.0
    var reading = false
    var pressed = Set<Int64>()
    var activity = 0
    // The Korean source the stopped repair selected itself. Any change made
    // outside HanQ ends this ownership, and it is never regained.
    var ownedSource: String?
    var layoutAttempts = 0
    private(set) var temporarySource: String?
    var settling: Bool { temporarySource != nil }

    func beginSettling(_ temporary: String) { temporarySource = temporary }
    func endSettling() { temporarySource = nil }
    func sourceDidChange(_ source: String) {
        if source != ownedSource && source != temporarySource { ownedSource = nil }
    }

    func observe(_ type: CGEventType, _ event: CGEvent) {
        activity &+= 1
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyDown { pressed.insert(code) }
        if type == .keyUp { pressed.remove(code) }
    }

    init(revision: Int, process: pid_t) {
        self.revision = revision
        self.process = process
    }
}

extension MismatchRecoveryEngine {
    func observationPause(after reason: String) -> MismatchObservationPause? {
        let eligible = (reason == "buffer_result_not_verified" && postedBuffered > 0)
            || reason == "refused_suffix_field_changed"
            || reason == "replay_insertion_missing" || reason == "replay_left_original" || reason == "unsupported_buffered_edit"
        guard eligible, enabled, !suspended, recovering, !rollingBack, !stopAfterRollback,
              !queuedSelectAll, selectAllReleases == 0, !sourceWorkPaused,
              !systemSwitch.unsettled, switchGate?.filter.consuming != true,
              planElement != nil else { return nil }
        let pause = MismatchObservationPause(revision: detectionRevision,
                                             process: target?.processIdentifier ?? 0)
        // Typing rarely stops at the refused key. Observe the release of every
        // key that is still down, then start the usual stability check.
        pause.pressed = heldKeys.union(deliveredHeldKeys).union(keyDownSources.keys)
        if recoverySourceBoundaries.isEmpty, MismatchKeyboardLayout.supports(recoverySourceID),
           currentSource() == recoverySourceID { pause.ownedSource = recoverySourceID }
        return pause
    }

    var settlingLayout: Bool { observationPause?.settling == true }

    // The system can report the Korean source while it keeps the Latin layout.
    // Repeat only the source round trip of the stopped repair. This never moves
    // a selection, edits text or posts a key, and new keys keep passing through.
    func settleLayout(_ pause: MismatchObservationPause) {
        guard inputAllowed(), let owned = pause.ownedSource, !pause.settling, currentSource() == owned else { pause.reading = false; return }
        pause.layoutAttempts += 1
        pause.beginSettling(englishID)
        let result = systemSwitch.request(englishID, valid: { [weak self] in self?.fastRecoveryContext() == true },
                                          current: currentSource, select: testSelectSource ?? InputSourceAccess.select)
        guard result == noErr else {
            // A refused request may still have taken effect. Never leave it behind.
            finishSettling(pause)
            return
        }
        NSLog("입력 불일치 배열 재선택: attempt=%d", pause.layoutAttempts)
        InputDiagnostics.shared.record("mismatch.layout_settle attempt=\(pause.layoutAttempts)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [self] in finishSettling(pause) }
    }

    // Undo our own temporary source even if focus or the monitor changed meanwhile.
    // A source chosen by the user, or active secure input, is left alone.
    func finishSettling(_ pause: MismatchObservationPause, remaining: Int = 30) {
        guard pause.settling else { return }
        if inputAllowed(), let owned = pause.ownedSource, let temporary = pause.temporarySource, currentSource() == temporary {
            let result = secureInputActive() ? OSStatus(-50) : systemSwitch.request(owned, valid: { [weak self] in self?.inputAllowed() == true },
                current: currentSource, select: testSelectSource ?? InputSourceAccess.select)
            if result != noErr, remaining > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [self] in finishSettling(pause, remaining: remaining - 1) }
                return
            }
            if result != noErr { NSLog("입력 불일치 배열 재선택 실패: result=%d", result) }
        }
        pause.endSettling()
        pause.reading = false
        pause.retryAfter = ProcessInfo.processInfo.systemUptime + 0.25
        didRetainInput()
    }

    // The toggle was read against our temporary English source. The user asked
    // to leave Korean, which is where the source already is.
    func takeToggleWhileSettling(at timestamp: CGEventTimestamp) -> Bool {
        guard let pause = observationPause, pause.settling, currentSource() == pause.temporarySource else { return false }
        pause.ownedSource = nil
        pause.endSettling()
        pause.reading = false
        noteUserSourceSwitch(at: timestamp > 0 ? timestamp : Self.sourceEventTime())
        return true
    }

    var observationNotice: String? {
        guard suspended else { return nil }
        if monitorRestartAllowed {
            guard archiveUnchanged else { return nil }
            return "감시가 중단됐습니다. 입력 환경과 입력칸을 다시 확인한 뒤 감시를 재개합니다."
        }
        if observationPause != nil {
            return "입력칸을 확인한 뒤 새 입력부터 감시합니다. 이전 입력은 다시 보내지 않습니다."
        }
        if !retained.isEmpty {
            return "복구 중 보관된 입력이 있습니다. 종료하면 보관된 입력이 사라집니다."
        }
        return "입력 상태를 확인할 수 없어 자동 보정을 멈췄어요. 입력한 내용을 확인한 뒤 한Q를 다시 실행해 주세요."
    }

    func resumeObservation(at boundary: CGEventTimestamp) {
        // Expire callbacks, snapshot reads and handoff histories from both
        // before the failure and the interval when keys simply passed through.
        recoveryEpoch += 1
        idleSnapshotRequest = nil
        asyncRequest = nil
        asyncReady = nil
        cancelDetection()
        planElement = nil
        ledger = nil
        ledgerAfterRepair = nil
        clearObservationOrigins()
        pendingSources.removeAll()
        pendingTimestamps.removeAll()
        bufferedIdentities.removeAll()
        locked = nil
        lastText = nil
        observationWindow = .entire
        lastSource = currentSource()
        lastUserSourceSwitchTimestamp = max(lastUserSourceSwitchTimestamp, boundary)
        observationPause = nil
        permissionObservationRequired = false
        suspended = false
        NSLog("입력 불일치 감시 재개")
        InputDiagnostics.shared.record("mismatch.fresh_observation")
        didRetainInput()
    }
}

extension MismatchRecoveryController {
    // Bound retries when AX is temporarily unavailable, including in the original field.
    // Never re-register a tap, move the caret or deliver a pending key as part
    // of this check. A source is reselected only by settleLayout.
    func checkObservationPause() {
        guard let pause = engine.observationPause, !pause.reading, pause.pressed.isEmpty else { return }
        let epoch = engine.recoveryEpoch, revision = engine.detectionRevision
        let pid = engine.target?.processIdentifier ?? 0
        let instant = ProcessInfo.processInfo.systemUptime
        let activity = pause.activity
        guard instant >= pause.retryAfter,
              revision != pause.revision || pid != pause.process || instant - pause.began >= 0.25 else { return }
        let source = engine.currentSource()
        guard engine.supportsRecoverySource(source) else { return }
        let layout = observationLayout()
        guard layout != "unknown", !layout.isEmpty else { return }
        let stale = MismatchKeyboardLayout.supports(source) && ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(layout)
        func eligible(_ controller: MismatchRecoveryController) -> Bool {
            let e = controller.engine
            return e.inputAllowed() && e.observationPause === pause && pause.pressed.isEmpty && e.suspended && e.enabled && !e.monitorRestartAllowed
                && !e.recovering && !e.rollingBack && e.pending.isEmpty && e.archiveUnchanged
                && pause.activity == activity && controller.observationLayout() == layout
                && !e.sourceWorkPaused && !e.systemSwitch.unsettled && !e.stopAfterRollback
                && e.heldKeys.isEmpty && e.keyDownSources.isEmpty && e.switchGate?.filter.consuming != true
                && e.recoveryEpoch == epoch && e.detectionRevision == revision
                && (e.target?.processIdentifier ?? 0) == pid && e.currentSource() == source
                && controller.active && controller.canRun() && controller.permissionReady()
                && controller.canResumeObservation() && e.fastRecoveryContext() && e.canObserve()
                && (controller.testMonitorHealthy?() ?? e.monitorTapsHealthy)
                && (!e.permissionObservationRequired || controller.keysReleased())
        }
        guard eligible(self) else { return }
        if stale {
            guard pause.ownedSource == source, pause.layoutAttempts < 2, pid == pause.process,
                  observationOverride() == nil else { return }
        }
        pause.retryAfter = instant + (stale ? 0.25 : 1)
        pause.reading = true
        func read(_ engine: MismatchRecoveryEngine, _ completion: @escaping (MismatchSnapshotResult) -> Void) {
            if let test = engine.testIdleRead { test(completion) }
            else { engine.snapshotWorker.request(pid: pid, local: true, checkComposition: engine.permissionObservationRequired, completion: completion) }
        }
        func valid(_ result: MismatchSnapshotResult) -> MismatchSnapshot? {
            guard !result.compositionBlocksResume, ProcessInfo.processInfo.systemUptime - result.completedAt < 0.05,
                  let snap = result.snapshot,
                  snap.selection.length == 0, (0...snap.text.utf16.count).contains(snap.selection.location) else { return nil }
            return snap
        }
        read(engine) { [weak self] first in
            guard let self, eligible(self), let before = valid(first) else { pause.reading = false; return }
            if stale {
                // Korean right before the caret may still be composing, and a
                // source change would commit it. Wait for other text instead.
                let head = (before.text as NSString).substring(to: before.selection.location)
                guard head.last.map(MismatchKeyboardLayout.isHangul) != true, pause.ownedSource == source,
                      self.observationOverride() == nil else { pause.reading = false; return }
                self.engine.settleLayout(pause)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
                guard let self, eligible(self) else { pause.reading = false; return }
                read(self.engine) { [weak self] second in
                    pause.reading = false
                    guard let self, eligible(self), let after = valid(second),
                          CFEqual(before.element, after.element), before.selection == after.selection,
                          before.observation == after.observation,
                          before.text.utf16.elementsEqual(after.text.utf16) else { return }
                    self.engine.resumeObservation(at: MismatchRecoveryEngine.sourceEventTime())
                }
            }
        }
    }
}
