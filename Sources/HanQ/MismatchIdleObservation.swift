import AppKit

extension MismatchRecoveryEngine {
    // Timer observation must not monopolize the event-tap run loop while an
    // editor is slow. Key callbacks still take their own pre-insertion snapshot.
    func requestIdleSnapshot() {
        BasicMonitorMetrics.shared.count(.idleRequestAttempt)
        guard idleSnapshotRequest==nil,enabled,!suspended,!recovering else{BasicMonitorMetrics.shared.count(.idleRequestBlocked);return}
        BasicMonitorMetrics.shared.count(.idleRequestIssued)
        let pid=(BasicMonitorMetrics.shared.measured(.applicationPID){target?.processIdentifier}) ?? 0,epoch=recoveryEpoch
        let revision=detectionRevision,source=currentSource()
        idleSnapshotSequence+=1;let request=idleSnapshotSequence
        idleSnapshotRequest=request
        let completion:(MismatchSnapshotResult)->Void = {[weak self] result in
            let monitorSpan=BasicMonitorMetrics.shared.begin(.mismatchIdleCompletion)
            var monitorConsumed=false
            defer{BasicMonitorMetrics.shared.count(monitorConsumed ? .idleReplyConsumed:.idleReplyRejected);BasicMonitorMetrics.shared.end(monitorSpan)}
            guard let self,self.idleSnapshotRequest==request else{return}
            self.idleSnapshotRequest=nil
            guard self.enabled,!self.suspended,!self.recovering,
                  self.recoveryEpoch==epoch,self.detectionRevision==revision,
                  ((BasicMonitorMetrics.shared.measured(.applicationPID){self.target?.processIdentifier}) ?? 0)==pid,self.currentSource()==source,
                  self.fastRecoveryContext(),self.canObserve(),
                  ProcessInfo.processInfo.systemUptime-result.completedAt<0.05 else{return}
            self.unavailableReason=result.reason
            monitorConsumed=true
            self.consumeIdleSnapshot(result.snapshot)
        }
        if let testIdleRead{testIdleRead(completion)}
        else{snapshotWorker.request(pid:pid,semantics:true,completion:completion)}
    }
}
