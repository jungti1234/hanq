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
            || reason == "replay_insertion_missing" || reason == "unsupported_buffered_edit"
        guard eligible, enabled, !suspended, recovering, !rollingBack, !stopAfterRollback,
              deliveredHeldKeys.isEmpty, heldKeys.isEmpty, keyDownSources.isEmpty,
              !queuedSelectAll, selectAllReleases == 0, !sourceWorkPaused,
              !systemSwitch.unsettled, switchGate?.filter.consuming != true,
              planElement != nil else { return nil }
        return MismatchObservationPause(revision: detectionRevision,
                                        process: target?.processIdentifier ?? 0)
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
        suspended = false
        NSLog("입력 불일치 감시 재개")
        InputDiagnostics.shared.record("mismatch.fresh_observation")
        didRetainInput()
    }
}

extension MismatchRecoveryController {
    // Bound retries when AX is temporarily unavailable, including in the original field.
    // Never re-register a tap, move the caret,
    // choose a source or deliver a pending key as part of this check.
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
        guard layout != "unknown", !layout.isEmpty,
              !(MismatchKeyboardLayout.supports(source) && ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(layout)) else { return }
        func eligible(_ controller: MismatchRecoveryController) -> Bool {
            let e = controller.engine
            return e.observationPause === pause && pause.pressed.isEmpty && e.suspended && e.enabled && !e.monitorRestartAllowed
                && !e.recovering && !e.rollingBack && e.pending.isEmpty && e.archiveUnchanged
                && pause.activity == activity && controller.observationLayout() == layout
                && !e.sourceWorkPaused && !e.systemSwitch.unsettled && !e.stopAfterRollback
                && e.heldKeys.isEmpty && e.keyDownSources.isEmpty && e.switchGate?.filter.consuming != true
                && e.recoveryEpoch == epoch && e.detectionRevision == revision
                && (e.target?.processIdentifier ?? 0) == pid && e.currentSource() == source
                && controller.active && controller.canRun() && controller.permissionReady()
                && controller.canResumeObservation() && e.fastRecoveryContext() && e.canObserve()
                && (controller.testMonitorHealthy?() ?? e.monitorTapsHealthy)
        }
        guard eligible(self) else { return }
        pause.retryAfter = instant + 1
        pause.reading = true
        func read(_ engine: MismatchRecoveryEngine, _ completion: @escaping (MismatchSnapshotResult) -> Void) {
            if let test = engine.testIdleRead { test(completion) }
            else { engine.snapshotWorker.request(pid: pid, local: true, completion: completion) }
        }
        func valid(_ result: MismatchSnapshotResult) -> MismatchSnapshot? {
            guard ProcessInfo.processInfo.systemUptime - result.completedAt < 0.05,
                  let snap = result.snapshot,
                  snap.selection.length == 0, (0...snap.text.utf16.count).contains(snap.selection.location) else { return nil }
            return snap
        }
        read(engine) { [weak self] first in
            guard let self, eligible(self), let before = valid(first) else { pause.reading = false; return }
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
