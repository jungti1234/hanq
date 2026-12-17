import Foundation
import ApplicationServices
var checks=0
func check(_ value:@autoclosure ()->Bool,_ message:String){checks+=1;if !value(){fputs("FAIL: \(message)\n",stderr);exit(1)}}
func code(_ op:Int,_ lane:Int,_ detail:Int)->Int{((op-1)*8+lane-1)*32+detail}
func encoded(_ value:InputIncidentTrace.Capture)->Data{do{return try JSONEncoder().encode(value)}catch{fputs("encoding failed\n",stderr);exit(1)}}
func strict(_ value:InputIncidentTrace.Capture)->Bool{(try? RecorderTrace.decode(encoded(value))) != nil}
var time=100.0
var captures:[InputIncidentTrace.Capture]=[]
let trace=InputIncidentTrace(destination:nil,clock:{time},writer:{captures.append($0)})
trace.captureForTest(.axDelay);trace.flush();trace.finishCaptureWindowsForTest();trace.flush()
check(captures.count==2,"initial automatic pre and post published")
time=102
trace.sourceBoundary(.manualEditUnverified,queued:17,awaitingOnset:4);trace.flush()
check(captures.count==2,"interval protects new window without immediate write")
let event=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true)!
event.timestamp=123456789
event.keyboardSetUnicodeString(stringLength:7,unicodeString:Array("PRIVATE".utf16))
trace.event(.main,.keyDown,event,duration:0.070);trace.flush()
trace.state(.mismatch,.retained,pending:13)
var control=InputIncidentControl();control.role=1;control.route=18;control.eventType=1
trace.control(.hid,.flagsChanged,event,control)
trace.shape(.mismatchAX,identity:99999,count:10,selected:false,editing:false)
trace.sourceEvidence(.observed,.init(selected:1,confirmed:1,target:1,observedAtMilliseconds:1,targetEventMilliseconds:nil,ageClipped:false,confirmedAtMilliseconds:1,targetAtMilliseconds:nil,confirmedAgeMicros:0,targetAgeMicros:nil,committed:true,deferred:false,candidatePreserved:false,historyPreserved:false))
trace.flush();trace.finishCaptureWindowsForTest();trace.flush()
check(captures.count==2,"closed protected post also waits for write interval")
for _ in 0..<43{for _ in 0..<100{trace.context()};trace.flush()}
time=110.1;trace.drainCapturesForTest();trace.flush()
check(captures.count==4,"trailing drain publishes frozen pre and post")
let pre=captures[2],post=captures[3]
check(pre.phase==0 && post.phase==1 && pre.incident==post.incident,"deferred pre/post identity remains paired")
check(pre.frames.contains{$0.kind == .sourceBoundary && $0.category==31 && $0.count==17},"important branch survives main ring overwrite")
check(post.frames.contains{$0.kind == .state && $0.count==13},"surrounding post state survives main ring overwrite")
check(post.frames.contains{$0.kind == .controlDecision && $0.controlEvidence?.route==18},"copied control payload is finalized")
check(post.frames.contains{$0.kind == .sourceEvidence && $0.sourceEvidence?.selected==1},"copied source payload is finalized")
check(post.frames.contains{$0.kind == .shape && $0.shapeEvidence?.phase==1},"copied shape payload is finalized")
check(post.capturePreservation?.requests.count==2,"new trigger joins protected window with separate request metadata")
check(post.capturePreservation?.requests.first?.detail==31 && post.capturePreservation?.requests.first?.lane==8,"branch detail and lane correlate without text")
check(post.capturePreservation?.requests.last?.event==post.frames.first{$0.kind == .event}?.event,"callback trigger retains anonymous event correlation")
check(post.capturePreservation?.deferred==true && post.capturePreservation?.closed==true && post.capturePreservation?.postOmittedFrames==0,"deferred coverage explicitly closed without post overflow")
check(post.observationDelivery.overflow.isEmpty && post.decisionDelivery.overflow.isEmpty,"frozen evidence survives with zero delivery overflow")
check(captures.allSatisfy{strict($0)},"all phases accepted by strict collector")
check(!String(decoding:encoded(post),as:UTF8.self).contains("PRIVATE"),"original text never reaches capture metadata")
if CommandLine.arguments.count>1{do{try encoded(post).write(to:URL(fileURLWithPath:CommandLine.arguments[1]))}catch{fputs("output failed\n",stderr);exit(1)}}

// All ready windows drain in one batch, rather than one every ten seconds.
var batchTime=200.0,batchCaptures:[InputIncidentTrace.Capture]=[]
let batch=InputIncidentTrace(destination:nil,clock:{batchTime},writer:{batchCaptures.append($0)})
batch.captureForTest(.axDelay);batch.flush();batch.finishCaptureWindowsForTest();batch.flush()
batchTime=202
for _ in 0..<16{batch.captureForTest(.boundaryInterrupted);batch.flush();batch.finishCaptureWindowsForTest();batch.flush()}
check(batchCaptures.count==2,"sixteen closed automatic windows remain bounded during interval")
batch.captureForTest(.boundaryInterrupted);batch.flush()
batch.mark();batch.flush()
let manual=batchCaptures.last!
check(manual.trigger == .manual && manual.captureBacklog?.pendingAutomatic==16,"manual capture has independent slots when automatic windows are full")
check(manual.captureBacklog?.windowOverflow[5]==1,"automatic window overflow counted by trigger")
batch.finishCaptureWindowsForTest();batch.flush();batchTime=210.1;batch.drainCapturesForTest();batch.flush()
check(batchCaptures.count==36,"all sixteen windows and manual pair eventually published")
check(batchCaptures.filter{$0.capturePreservation?.deferred==true && $0.phase==1}.count==16,"every deferred group receives its protected post")
check(batchCaptures.allSatisfy{strict($0)},"bounded batch payloads pass strict collector")

// A full post does not silently overwrite early post context.
var smallCaptures:[InputIncidentTrace.Capture]=[]
let small=InputIncidentTrace(destination:nil,capacity:8,writer:{smallCaptures.append($0)})
small.captureForTest(.axDelay);small.flush()
for _ in 0..<20{small.context();small.flush()}
small.finishCaptureWindowsForTest();small.flush()
check(smallCaptures.last?.frames.count==8,"post has independent fixed capacity")
check(smallCaptures.last?.capturePreservation?.postOmittedFrames==12,"post tail overflow is explicit")
check(smallCaptures.last?.captureBacklog?.postOverflow[3]==12,"post overflow is counted by window trigger")

// Closing one window may revisit the same last frame for all open windows.
// Every post is short by one frame, regardless of close order.
var overlaps:[InputIncidentTrace.Capture]=[]
let concurrentTrace = InputIncidentTrace(destination:nil,capacity:8,clock:{100},writer:{overlaps.append($0)})
for _ in 0..<3 { concurrentTrace.captureForTest(.manual); concurrentTrace.flush() }
for _ in 0..<9 { concurrentTrace.context(); concurrentTrace.flush() }
concurrentTrace.finishCaptureWindowsForTest()
concurrentTrace.flush()
let closedPosts = overlaps.filter { $0.phase == 1 }
check(closedPosts.count == 3 && closedPosts.allSatisfy { $0.frames.count == 8 }, "all overlapping posts retain their first eight frames")
check(closedPosts.allSatisfy { $0.frames.map(\.sequence) == Array(1...8) }, "preserve the same sequences for each open post")
check(closedPosts.allSatisfy { $0.capturePreservation?.postOmittedFrames == 1 }, "count a missed sequence once per window")
check(closedPosts.last?.captureBacklog?.postOverflow[InputIncidentTrace.Trigger.manual.rawValue] == 3, "count only finalized omissions in trigger totals")

// A request list is bounded independently of frame and window capacity.
var listTime=300.0,listCaptures:[InputIncidentTrace.Capture]=[]
let list=InputIncidentTrace(destination:nil,clock:{listTime},writer:{listCaptures.append($0)})
for _ in 0..<33{list.captureForTest(.axDelay);list.flush()}
list.finishCaptureWindowsForTest();list.flush();listTime=310.1;list.drainCapturesForTest();list.flush()
check(listCaptures.filter{$0.phase==1}.count==2,"request thirty-three opens another protected window")
check(listCaptures.filter{$0.phase==1}.reduce(0){$0+($1.capturePreservation?.requests.count ?? 0)}==33,"bounded request lists preserve every admitted request")
check(listCaptures.filter{$0.phase==1}.allSatisfy{($0.capturePreservation?.requests.count ?? 99)<=32},"no request list grows beyond thirty-two")

// Admission under a held metadata lock never blocks the requesting path.
let held=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0),done=DispatchSemaphore(value:0)
var heldCaptures:[InputIncidentTrace.Capture]=[]
let heldTrace=InputIncidentTrace(destination:nil,writer:{heldCaptures.append($0)})
Thread{heldTrace.withLockedMetadataForTest{held.signal();release.wait()};done.signal()}.start()
check(held.wait(timeout:.now()+2) == .success,"controlled lock held")
let began=ProcessInfo.processInfo.systemUptime
for _ in 0..<17{heldTrace.captureForTest(.axDelay)}
check(ProcessInfo.processInfo.systemUptime-began<0.1,"all seventeen callers return before lock release")
release.signal();check(done.wait(timeout:.now()+2) == .success,"controlled lock released")
heldTrace.flush();heldTrace.finishCaptureWindowsForTest();heldTrace.flush()
check(heldCaptures.last?.captureBacklog?.requestOverflow[3]==1,"ingress overflow distinguished from window overflow")
check(heldCaptures.last?.capturePreservation?.requests.count==16,"all admitted contended requests retain scalar context")

// Real timer closes one second after the last merged request.
var timedCaptures:[InputIncidentTrace.Capture]=[],timedClock=100.0
let timedPost=DispatchSemaphore(value:0)
let timed=InputIncidentTrace(destination:nil,clock:{timedClock},writer:{timedCaptures.append($0);if $0.phase==1{timedPost.signal()}})
timed.captureForTest(.axDelay);timed.flush();timedClock+=0.1
let lastTimedRequest=ProcessInfo.processInfo.systemUptime
timed.captureForTest(.boundaryInterrupted);timed.flush()
check(timedCaptures.count==1,"merged request retains one pre")
check(timedPost.wait(timeout:.now()+8) == .success,"real three-second post timer fires")
timed.flush()
check(ProcessInfo.processInfo.systemUptime-lastTimedRequest>=2.9,"post timer retains the full three-second interval")
check(timedCaptures.count==2 && timedCaptures.last?.capturePreservation?.requests.count==2,"real delayed post includes both trigger requests")

// Shutdown flushes a deferred window and identifies shortened post coverage.
var exitTime=400.0,exitCaptures:[InputIncidentTrace.Capture]=[]
let exiting=InputIncidentTrace(destination:nil,clock:{exitTime},writer:{exitCaptures.append($0)})
exiting.captureForTest(.axDelay);exiting.flush();exiting.finishCaptureWindowsForTest();exiting.flush();exitTime=402
exiting.sourceBoundary(.manualEditUnverified,queued:8,awaitingOnset:1);exiting.flush();exiting.stopAndFlush()
check(exitCaptures.count==4,"normal shutdown drains deferred pre and post before pausing collection")
check(exitCaptures.last?.capturePreservation?.endedOnShutdown==true,"shortened shutdown coverage is explicit")

// OFF cancels pending writes and reports discarded protected requests on next ON.
var offTime=500.0,offCaptures:[InputIncidentTrace.Capture]=[]
let off=InputIncidentTrace(destination:nil,clock:{offTime},writer:{offCaptures.append($0)})
func toggle(_ value:Bool){var done=false;off.setCollectionEnabled(value){done=true};let end=Date().addingTimeInterval(2);while !done && Date()<end{RunLoop.current.run(until:Date().addingTimeInterval(0.01))};check(done,"toggle completed")}
off.captureForTest(.axDelay);off.flush();off.finishCaptureWindowsForTest();off.flush();offTime=502
off.sourceBoundary(.manualEditUnverified,queued:8,awaitingOnset:1);off.flush();toggle(false)
let count=offCaptures.count;offTime=512;off.drainCapturesForTest();off.flush()
check(offCaptures.count==count,"OFF prevents pending protected writes")
toggle(true);off.mark();off.flush()
check(offCaptures.last?.captureBacklog?.discardedOnDisable[5]==1,"discarded request reason survives next ON")
check(offCaptures.last?.frames.contains{$0.kind == .sourceBoundary && $0.count==8}==false,"old collection frames cannot leak into new ON generation")

// The actual deferred timer drains without another input or capture request.
var trailingTime=600.0,trailingCaptures:[InputIncidentTrace.Capture]=[]
let trailing=InputIncidentTrace(destination:nil,clock:{trailingTime},writer:{trailingCaptures.append($0)})
trailing.captureForTest(.axDelay);trailing.flush();trailing.finishCaptureWindowsForTest();trailing.flush()
trailingTime=609.8;trailing.sourceBoundary(.manualEditUnverified,queued:7,awaitingOnset:0);trailing.flush();trailing.finishCaptureWindowsForTest();trailing.flush()
check(trailingCaptures.count==2,"completed deferred window awaits real trailing timer")
trailingTime=610.1;Thread.sleep(forTimeInterval:0.35);trailing.flush()
check(trailingCaptures.count==4,"real trailing timer saves deferred evidence without a new trigger")

// A stalled writer cannot postpone the protected snapshot until after overwrite.
let writerHeld=DispatchSemaphore(value:0),writerRelease=DispatchSemaphore(value:0)
var stalledTime=700.0,stalledCaptures:[InputIncidentTrace.Capture]=[],writeCalls=0
let stalled=InputIncidentTrace(destination:nil,clock:{stalledTime},writer:{value in
    writeCalls+=1;if writeCalls==1{writerHeld.signal();writerRelease.wait()};stalledCaptures.append(value)
})
stalled.captureForTest(.axDelay)
check(writerHeld.wait(timeout:.now()+2) == .success,"writer intentionally stalled")
stalled.finishCaptureWindowsForTest();stalledTime=702
stalled.sourceBoundary(.manualEditUnverified,queued:29,awaitingOnset:3);stalled.flushCaptureWorkerForTest();stalled.finishCaptureWindowsForTest()
for _ in 0..<43{for _ in 0..<100{stalled.context()};stalled.flushCaptureWorkerForTest()}
stalledTime=710.1;stalled.drainCapturesForTest()
writerRelease.signal();stalled.flush()
check(stalledCaptures.count==4,"writer resumes and receives both complete groups")
check(stalledCaptures.contains{$0.phase==0 && $0.frames.contains{$0.kind == .sourceBoundary && $0.category==31 && $0.count==29}},"deferred pre was frozen before writer and ring overwrite")
check(stalledCaptures.allSatisfy{strict($0)},"stalled writer snapshots remain strict and bounded")

// An older deferred pre cannot be retired by a newer immediate automatic pre.
let folder=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("hanq-capture-order-"+UUID().uuidString)
defer{try? FileManager.default.removeItem(at:folder)}
var orderTime=800.0
let ordered=InputIncidentTrace(destination:folder,clock:{orderTime})
ordered.captureForTest(.axDelay);ordered.flush();ordered.finishCaptureWindowsForTest();ordered.flush()
orderTime=802;ordered.sourceBoundary(.manualEditUnverified,queued:31,awaitingOnset:1);ordered.flush()
orderTime=811;ordered.captureForTest(.callbackDelay);ordered.flush()
let sharedDirectory = folder.appendingPathComponent(DiagnosticSharedStore.directoryName)
func stored() -> [URL] {
    let files = (try? FileManager.default.contentsOfDirectory(at:sharedDirectory, includingPropertiesForKeys:nil)) ?? []
    return files.filter { $0.pathExtension == "hqdiag" && (try? DiagnosticSharedStore.readHeader($0).0.role) != 1 }
}
let beforeFinish = try! stored().map { try DiagnosticSharedStore.readHeader($0).0 }
check(beforeFinish.allSatisfy { $0.phase == 0 || $0.incident == 1 }, "only closed windows publish post captures")
ordered.finishCaptureWindowsForTest();ordered.flush();orderTime=822;ordered.drainCapturesForTest();ordered.flush()
check(stored().count == 6, "shared store receives all three pre/post groups")
let orderedDocs = try! stored().map { try RecorderTrace.decode(DiagnosticArchiveReader.normalized($0.lastPathComponent, in: sharedDirectory)) }
check(Set(orderedDocs.map { $0.incident }) == Set([1,2,3]), "strict decoder accepts all saved groups")
check(ordered.sharedStatsForTest()?.retiredFiles == 0, "unexpired automatic captures remain present")

// OFF also accounts for a protected post already queued behind a stalled writer.
let cancelHeld=DispatchSemaphore(value:0),cancelRelease=DispatchSemaphore(value:0)
var cancelTime=900.0,cancelCaptures:[InputIncidentTrace.Capture]=[],cancelWrites=0
let cancel=InputIncidentTrace(destination:nil,clock:{cancelTime},writer:{value in
 cancelWrites+=1;if cancelWrites==1{cancelHeld.signal();cancelRelease.wait()};cancelCaptures.append(value)
})
cancel.captureForTest(.axDelay)
check(cancelHeld.wait(timeout:.now()+2) == .success,"OFF test writer held")
cancel.finishCaptureWindowsForTest();cancelTime=902
cancel.sourceBoundary(.manualEditUnverified,queued:5,awaitingOnset:0);cancel.flushCaptureWorkerForTest()
var cancelled=false;cancel.setCollectionEnabled(false){cancelled=true};cancelRelease.signal()
let cancelDeadline=Date().addingTimeInterval(2)
while !cancelled && Date()<cancelDeadline{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
check(cancelled,"OFF crosses writer barrier and completes")
var resumed=false;cancel.setCollectionEnabled(true){resumed=true}
let resumeDeadline=Date().addingTimeInterval(2)
while !resumed && Date()<resumeDeadline{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
check(resumed,"ON after cancelled publication completes")
cancel.mark();cancel.flush()
check(cancelCaptures.last?.captureBacklog?.discardedOnDisable[3]==1,"queued original post cancellation counted by trigger")
check(cancelCaptures.last?.captureBacklog?.discardedOnDisable[5]==1,"deferred window cancellation counted independently")

// Shared data must survive until every owner is done. Each window still
// reserves its own metadata and pays for its unshared reference slots.
do {
    let budget = DiagnosticCaptureMemory()
    let other = DiagnosticCaptureMemory()
    let header = DiagnosticCaptureMemory.minimumMetadata
    let packet = post.frames.packets[0]
    var changed = packet
    changed.applicationReferences ^= 1
    var first: DiagnosticCaptureLease? = budget.lease(header, manual: false)
    var second: DiagnosticCaptureLease? = budget.lease(header, manual: false)
    var third: DiagnosticCaptureLease? = budget.lease(header, manual: false)
    var original = DiagnosticFrameSelection([packet])
    var different = DiagnosticFrameSelection([changed])
    weak var cached: DiagnosticPrePayload?
    cached = first!.preservePre(&original, reusing: nil)
    check(cached != nil && second!.preservePre(&original, reusing: cached) === cached, "identical automatic pre selections share one reservation")
    check(budget.status.automatic == header * 3 + packet.accountedBytes, "each pre phase has a separate header")
    check(third!.preservePre(&different, reusing: cached) !== cached && budget.status.automatic == header * 3 + 2 * packet.accountedBytes, "metadata changes cannot alias a cached frame")
    check(first!.coversAutomaticPhase(.packed([packet]), phase: 0) && !first!.coversAutomaticPhase(.packed([packet]), phase: 1)
          && !first!.coversAutomaticPhase(.packed([changed]), phase: 0), "phase and full packet identity matter")
    let outside = other.lease(header, manual: false)!
    check(outside.preservePre(&original, reusing: cached) !== cached, "other traces reserve independently")
    first = nil
    third = nil
    check(cached != nil && budget.status.automatic == header + packet.accountedBytes, "last pre consumer keeps its selection alive")
    second = nil
    check(cached == nil && budget.status.automatic == 0, "discarding a selection leaves no cache charge")

    var shared: DiagnosticPostPayload?
    first = budget.lease(header, manual: false)
    second = budget.lease(header, manual: false)
    check(first!.preserve(packet, replacing: nil, shared: &shared), "initial automatic post")
    let afterFirst = budget.status.automatic
    check(second!.preserve(packet, replacing: nil, shared: &shared), "same observation inside overlapping captures")
    let slot = budget.status.automatic - afterFirst
    check(slot > 0 && slot < packet.accountedBytes, "automatic reference has a nonzero independent cost")
    check(!second!.preserve(changed, replacing: packet, shared: &shared), "mismatched identity fails closed")
    let foreign = other.lease(header, manual: false)!
    check(!foreign.preserve(packet, replacing: nil, shared: &shared), "foreign reservation rejected")
    let manual = budget.lease(header, manual: true)!
    check(manual.preserve(packet, replacing: nil, shared: &shared) && budget.status.manual == header + packet.accountedBytes
          && !manual.coversAutomaticPhase(.packed([packet]), phase: 1), "manual bytes never depend on the automatic pool")
    shared = nil
    check(first!.preserve(changed, replacing: packet, shared: &shared)
          && first!.coversAutomaticPhase(first!.automaticFrames!, phase: 1)
          && second!.coversAutomaticPhase(second!.automaticFrames!, phase: 1)
          && first!.automaticFrames![0].matches(changed) && second!.automaticFrames![0].matches(packet), "metadata update leaves previous immutable payload intact")
    check(!first!.coversAutomaticPhase(second!.automaticFrames!, phase: 1) && !second!.coversAutomaticPhase(.shared(DiagnosticPostFrames()), phase: 1), "same-size replacement or truncation cannot reuse an allowance")
    shared = nil
    first = nil
    check(budget.status.automatic == afterFirst - header, "last post consumer pays for the retained bytes")
    second = nil
    check(budget.status.automatic == 0, "all automatic charges released")
    let full = budget.lease(DiagnosticCaptureMemory.automaticBudget, manual: false)!
    check(!full.preserve(packet, replacing: nil, shared: &shared) && shared == nil, "full pool never promises unfunded data")
}

// The last three seconds of a dense burst must survive the original
// simultaneous admission load. Do not reduce the number of accepted requests.
do {
    let pool = DiagnosticCaptureMemory()
    let metadata = DiagnosticCaptureMemory.minimumMetadata
    func packet(_ i: Int) -> DiagnosticPackedFrame {
        try! DiagnosticPackedFrame(.init(sequence:i, milliseconds:i * 6, lane:.main, kind:.context,
            event:0, edge:0, category:0, inputOrigin:0, consumed:false, durationMicros:0, count:0,
            selected:false, field:0, decisionTiming:nil, observationTiming:nil))
    }
    var prior = DiagnosticFrameSelection((1...1384).map(packet))
    var front = [DiagnosticCaptureLease]()
    var back = [DiagnosticCaptureLease]()
    weak var sharedPre: DiagnosticPrePayload?
    for _ in 0..<117 {
        guard let pre = pool.lease(metadata, manual: false),
              let frozen = pre.preservePre(&prior, reusing: sharedPre),
              let tail = pool.automaticPost(metadata: metadata, historyCount: prior.count)
        else { break }
        sharedPre = frozen
        front.append(pre)
        back.append(tail)
    }
    check(back.count == 117, "all overlapping bursts admitted without a higher memory cap")
    let admitted = pool.status.automatic
    let suffix = (1385...1595).map(packet)
    var omitted = 0
    for item in suffix {
        var shared: DiagnosticPostPayload?
        for tail in back where !tail.preserve(item, replacing: nil, shared: &shared) { omitted += 1 }
    }
    let after = pool.status.automatic
    check(omitted == 0 && after > admitted && after - admitted < metadata,
          "post references prepaid, identical observations stored once")
    for tail in back { tail.finishPost() }
    let settled = pool.status.automatic
    check(settled < after && pool.status.peakAutomatic <= 16 * 1024 * 1024, "return unused slots before saving")
    check(back.allSatisfy { lease in
        guard let view = lease.automaticFrames else { return false }
        return lease.coversAutomaticPhase(view, phase: 1) &&
            view.elementsEqual(suffix) { $0.matches($1) }
    }, "117 complete, independently verifiable ordered tails")
    check(!back[0].coversAutomaticPhase(.packed(suffix), phase: 1), "a second array is not funded by the compact reservation")
    back[0].finishPost()
    check(pool.status.automatic == settled, "finishing twice cannot refund the same slots")
    front.removeAll()
    back.removeAll()
    check(pool.status.automatic == 0, "no residual reservation after last capture")
    // Dense tails must retain all 128,700 observations on the same budget.
    // The source prefix is independent of a mutable last packet and of
    // another window closing while the first continues to collect.
    do {
        let dense = DiagnosticCaptureMemory()
        let pre = (0..<117).map { _ in dense.lease(metadata, manual: false)! }
        var history = DiagnosticFrameSelection((1...1384).map(packet))
        weak var frozen: DiagnosticPrePayload?
        for lease in pre {
            frozen = lease.preservePre(&history, reusing: frozen)
            check(frozen != nil, "dense prefix admission")
        }
        var leases = (0..<117).map { _ in dense.automaticPost(metadata: metadata, historyCount: history.count)! }
        let expected = (1385...2484).map(packet)
        for item in expected {
            var shared: DiagnosticPostPayload?
            for lease in leases {
                check(lease.preserve(item, replacing: nil, shared: &shared), "dense suffix admitted")
            }
        }
        for lease in leases.reversed() {
            lease.finishPost()
            let view = lease.automaticFrames!
            check(lease.coversAutomaticPhase(view, phase: 1) && view.elementsEqual(expected) { $0.matches($1) },
                  "every dense tail survives, including both partial ends")
        }
        check(dense.status.peakAutomatic <= DiagnosticCaptureMemory.automaticBudget, "same automatic limit")
        let survivor = leases.removeLast()
        leases.removeAll()
        check(survivor.automaticFrames!.elementsEqual(expected) { $0.matches($1) }, "the last consumer keeps each block")
        withExtendedLifetime(pre) {}
    }

    do {
        let exact = DiagnosticCaptureMemory()
        let items = (64...129).map(packet)
        let lease = exact.automaticPost(metadata: metadata, historyCount: 2048)!
        let payloadCost = items.reduce(0) { $0 + $1.data.count + 128 }
        let pressure = exact.lease(DiagnosticCaptureMemory.automaticBudget - exact.status.automatic - payloadCost,
                                   manual: false)!
        for item in items {
            var shared: DiagnosticPostPayload?
            check(lease.preserve(item, replacing: nil, shared: &shared), "no extra charge for a single lease")
        }
        check(exact.status.automatic == DiagnosticCaptureMemory.automaticBudget, "exact budget filled")
        lease.finishPost()
        check(lease.coversAutomaticPhase(lease.automaticFrames!, phase: 1), "block funding stays valid")
        withExtendedLifetime(pressure) {}
    }

    func checkBoundaries(_ pool: DiagnosticCaptureMemory) {
        let leases = (0..<4).map { _ in pool.automaticPost(metadata: metadata, historyCount: 0)! }
        var expected = [[DiagnosticPackedFrame]](repeating: [], count: leases.count)
        for n in 60...334 {
            var shared: DiagnosticPostPayload?
            let value = packet(n)
            for (i, lease) in leases.enumerated() {
                if (i == 1 && n < 64) || (i == 2 && n == 82) || (i == 3 && n > 192) { continue }
                check(lease.preserve(value, replacing: nil, shared: &shared), "overlapping, shifted and gapped tails")
                expected[i].append(value)
            }
            if n == 127 || n == 192 {
                var modified = value
                modified.applicationReferences ^= 1
                var update: DiagnosticPostPayload?
                check(leases[1].preserve(modified, replacing: value, shared: &update), "edit before sealing")
                expected[1][expected[1].count - 1] = modified
            }
            if n == 192 { leases[3].finishPost() }
        }
        for (i, lease) in leases.enumerated() {
            lease.finishPost()
            let view = lease.automaticFrames!
            check(lease.coversAutomaticPhase(view, phase: 1) && view.elementsEqual(expected[i]) { $0.matches($1) },
                  "no cross-window edits or backfilled gaps")
        }
        check(!leases[0].coversAutomaticPhase(leases[1].automaticFrames!, phase: 1), "reject a different tail")
    }
    checkBoundaries(pool)
    check(pool.status.automatic == 0, "all block and lease charges returned")

    let pressure = pool.lease(DiagnosticCaptureMemory.automaticBudget - metadata * 2, manual: false)!
    check(pool.automaticPost(metadata: metadata, historyCount: 1) == nil,
          "a nonempty request cannot consume the final shared margin")
    do {
        let available = DiagnosticCaptureMemory.automaticBudget - pool.status.automatic
        let empty = pool.automaticPost(metadata: metadata, historyCount: 0)!
        check(pool.status.automatic == DiagnosticCaptureMemory.automaticBudget - available + metadata,
              "an empty window needs only metadata before its first observation")
        var first: DiagnosticPostPayload?
        let observed = packet(1)
        let cost = pool.status.automatic
        check(empty.preserve(observed, replacing: nil, shared: &first) && pool.status.automatic > cost,
              "the first observation after an empty history pays for its slot and payload")
        empty.finishPost()
        check(empty.coversAutomaticPhase(empty.automaticFrames!, phase: 1),
              "an on-demand tail still covers all its observations")
    }
    check(pool.status.automatic == DiagnosticCaptureMemory.automaticBudget - metadata * 2,
          "on-demand space returns to the same pool")
    withExtendedLifetime(pressure) {
        check(pool.lease(metadata, manual: true) != nil, "manual capture still admissible")
    }
}

// No second reservation for an already funded post. A growing aggregate
// must not cost an accepted window its observed packets or identity.
do {
    let memory = DiagnosticCaptureMemory()
    let reservation = post.metadataMemoryCharge
    let held = memory.lease(DiagnosticCaptureMemory.automaticBudget, manual: false)!
    let unchanged = post.fittingPostMetadata(reserved: reservation, lease: held)
    check(unchanged.capturePreservation?.postMetadataLimited == nil, "reserved envelope is sufficient")
    var expanded = post
    let manyCounters = Dictionary(uniqueKeysWithValues: (0..<1024).map { ($0, 1) })
    expanded.observationDelivery = .init(capacity: 4096, readCapacity: 128, processed: manyCounters,
                                         overflow: [:], omitted: [:], coalesced: [:], waits: [:])
    check(expanded.metadataMemoryCharge > reservation, "fixture needs additional metadata")
    let partial = expanded.fittingPostMetadata(reserved: reservation, lease: held)
    check(partial.capturePreservation?.postMetadataLimited == true && partial.metadataMemoryCharge <= reservation,
          "bounded fallback identifies incomplete statistics")
    check(partial.frames.map(\.sequence) == post.frames.map(\.sequence) &&
          partial.capturePreservation?.requests.first?.requestID == post.capturePreservation?.requests.first?.requestID &&
          partial.coverage?.frames == post.coverage?.frames && strict(partial), "post identity and observations survive pressure")
    var denied = partial
    denied.capturePreservation?.endedForStorageAccess = true
    check(strict(denied), "permission and metadata limits are independent")
    denied.capturePreservation?.endedForLowSpace = true
    check(!strict(denied), "the two cutoff reasons are exclusive")
    var cutoff = partial
    cutoff.capturePreservation?.endedForLowSpace = true
    check(strict(cutoff), "an early low space stop and the metadata limit can coexist")
    cutoff.capturePreservation?.endedForLowSpace = false
    check(!strict(cutoff), "reject spurious low space flags")
    let manual = memory.lease(reservation, manual: true)!
    let full = expanded.fittingPostMetadata(reserved: reservation, lease: manual)
    check(memory.status.manual == expanded.metadataMemoryCharge && full.observationDelivery.processed == manyCounters,
          "only the growth is charged when capacity remains")
}

// Without a confirmed composition state, a slow AX occurrence keeps full detail.
do {
    let target=folder.appendingPathComponent("slow-read-audit")
    try! FileManager.default.createDirectory(at:target,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    let journal=DiagnosticCriticalJournal(directory:target)
    OperationalDiagnostics.shared.installJournal(journal)
    var now=5000.0,idle=true,secure=false
    let audit=InputIncidentTrace(secureInput:{secure},destination:target,clock:{now})
    audit.readIdle={idle}
    let normal=InputIncidentTrace.ReadEvaluation(success:true,failed:false,fallback:false,code:nil,unsupported:2)
    var expected:[Int]=[]
    func run(_ flags:Int, _ purpose:InputIncidentTrace.ReadPurpose = .periodic,
             outcome:InputIncidentTrace.ReadEvaluation?=nil, accepted:Bool?=true, activity:Bool=false){
        let start=audit.readStart(purpose)
        if activity{audit.context()}
        let span=audit.beginRead(.onsetAX,start:start)
        now+=0.06
        audit.endRead(.onsetAX,span,evaluation:outcome ?? normal)
        audit.confirmRead(span,stable:accepted)
        audit.confirmRead(span,stable:true)
        audit.flush()
        expected.append(flags)
    }
    run(0)
    run(4|8,outcome:.init(success:true,failed:true,fallback:true,code:-25204,unsupported:0))
    run(2|128,outcome:.init(success:false,failed:false,fallback:false,code:nil,unsupported:0),accepted:nil)
    run(128,accepted:nil)
    run(256,accepted:false)
    idle=false;run(16);idle=true
    run(32,activity:true)
    run(1|16|128,.immediate)
    run(1|16|128,.beforeInput)
    let first=audit.beginRead(.onsetAX,start:audit.readStart(.periodic))
    let second=audit.beginRead(.mismatchAX,start:audit.readStart(.periodic))
    audit.flush();now+=0.11
    audit.checkOverdueReadsForTest();now+=0.10;audit.checkOverdueReadsForTest()
    for (lane,span) in [(InputIncidentTrace.Lane.onsetAX,first),(.mismatchAX,second)] {
        audit.endRead(lane,span,evaluation:normal);audit.confirmRead(span,stable:true);expected.append(64|512)
    }
    audit.flush()
    let privateSpan=audit.beginRead(.onsetAX,start:audit.readStart(.periodic))
    now+=0.06
    audit.endRead(.onsetAX,privateSpan,secureField:true,evaluation:normal)
    audit.confirmRead(privateSpan,stable:true)
    audit.flush()
    audit.stopAndFlush()
    check(journal.flush(timeout:5),"read audit flushes")
    let fd=open(target.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);defer{close(fd)}
    let rows=try! DiagnosticCriticalJournal.readFiles(fd).flatMap{DiagnosticCriticalJournal.decode($0.1)?.events ?? []}
    let decisions=rows.filter{$0.failure.stage == .slowRead}.compactMap{$0.context}.sorted{($0.operationID ?? 0)<($1.operationID ?? 0)}
    let requests=rows.filter{$0.failure.stage == .incidentTrigger && $0.failure.code==3}.compactMap{$0.context}.filter{$0.trace==decisions.first?.trace}
    let linked=requests.filter{$0.readToken != nil}
    let timers=requests.compactMap{$0.watchdogReads}
    check(decisions.compactMap{$0.readFlags}==expected,"only one accepted, unchanged, clean periodic read qualifies")
    check(decisions.allSatisfy{$0.detailPolicy==1} && decisions[1].readError == -25204,"fallback errors survive and actual policy remains detailed")
    check(linked.count==expected.count && Set(linked.compactMap{$0.readToken}).count==expected.count &&
          Set(linked.compactMap{$0.readToken})==Set(decisions.compactMap{$0.readToken}),"unique token per slow completion")
    check(timers.count==2 && timers.allSatisfy{$0==decisions.suffix(2).compactMap{$0.operationID}},"one request per watchdog tick with both overdue reads")
    check(requests.count==expected.count+3 && requests.filter{$0.readGeneration==nil}.count==1,"secure field adds no audit details")
    let receiptIDs=Set(rows.filter{$0.failure.stage == .captureDisposition && $0.failure.code==1}.compactMap{$0.context?.requestID})
    check(Set(requests.compactMap{$0.requestID}).isSubset(of:receiptIDs),"all triggers including candidates retain detailed capture receipts")
    let disabled=InputIncidentTrace(destination:nil,initiallyEnabled:false,writer:{_ in})
    check(disabled.readStart(.periodic)==nil && disabled.beginRead(.onsetAX)==nil,"disabled audit has no span")
}

// This uses the production journal and shared store. A healthy ending alone
// is insufficient: a fast intervening error also invalidates the earlier detail.
do {
    let target=folder.appendingPathComponent("repeated-onset")
    try! FileManager.default.createDirectory(at:target,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    let journal=DiagnosticCriticalJournal(directory:target)
    OperationalDiagnostics.shared.installJournal(journal)
    var now=8000.0,idle=true
    let trace=InputIncidentTrace(destination:target,clock:{now})
    trace.readIdle={idle}
    let ok=InputIncidentTrace.ReadEvaluation(success:true,failed:false,fallback:false,code:nil,unsupported:1)
    var expected:[Int]=[]
    func read(_ policy:Int,stable:Bool=true,unmarked:Bool=true,source:Bool=true,
              outcome:InputIncidentTrace.ReadEvaluation?=nil,elapsed:Double=0.060){
        let span=trace.beginRead(.onsetAX,start:trace.readStart(.periodic))
        now+=elapsed
        trace.endRead(.onsetAX,span,evaluation:outcome ?? ok,onsetStable:stable,unmarked:unmarked,sourceMatches:source)
        if elapsed>=0.05{expected.append(policy)}
        trace.flush()
    }
    read(1);read(0,elapsed:0.005);read(2)
    read(0,outcome:.init(success:true,failed:true,fallback:true,code:-25204,unsupported:0),elapsed:0.005)
    read(1);read(2)
    read(0,stable:false,elapsed:0.005);read(1)
    read(1,unmarked:false);read(1);read(2)
    trace.context();read(1);read(2)
    idle=false;read(1);idle=true;read(1)
    read(1,source:false);read(1);read(2)
    read(1,elapsed:0.102);read(1)
    now+=1.2;read(1)
    for _ in 0..<20{now+=0.49;read(0,elapsed:0.01)}
    read(1);read(2)
    trace.stopAndFlush()
    check(journal.flush(timeout:5),"summary journal drains")
    let fd=open(target.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);defer{close(fd)}
    let rows=try! DiagnosticCriticalJournal.readFiles(fd).flatMap{DiagnosticCriticalJournal.decode($0.1)?.events ?? []}
    let decisions=rows.filter{$0.failure.stage == .slowRead}.compactMap{$0.context}.sorted{($0.operationID ?? 0)<($1.operationID ?? 0)}
    let triggers=rows.filter{$0.failure.stage == .incidentTrigger && $0.failure.code==3}.compactMap{$0.context}
    let compact=decisions.filter{$0.detailPolicy==2}
    check(decisions.compactMap{$0.detailPolicy}==expected,"only confirmed normal repeats after admission compact")
    check(compact.allSatisfy{$0.activityUnchanged==true && $0.readFlags==0 && $0.durationMicros != nil &&
          $0.observedMilliseconds != nil && $0.readPurpose==1 && $0.outcome==1},"each summary has independent timing and outcome")
    check(Set((triggers+compact).compactMap{$0.requestID}).count==expected.count,"unique request ID per occurrence")
    check(Set(triggers.compactMap{$0.readToken})==Set(decisions.filter{$0.detailPolicy==1}.compactMap{$0.readToken}),
          "summary has no orphaned detail trigger")
    let receipts=Set(rows.filter{$0.failure.stage == .captureDisposition && $0.failure.code==1}.compactMap{$0.context?.requestID})
    check(Set(triggers.compactMap{$0.requestID}).isSubset(of:receipts),"every full trigger has admission evidence")
}

// Strict metadata rejects arbitrary strings and unknown nested fields.
var object=(try! JSONSerialization.jsonObject(with:encoded(post))) as! [String:Any]
var preserved=object["capturePreservation"] as! [String:Any];preserved["text"]="PRIVATE";object["capturePreservation"]=preserved
check((try? RecorderTrace.decode(JSONSerialization.data(withJSONObject:object)))==nil,"unknown preservation payload rejected")
object=(try! JSONSerialization.jsonObject(with:encoded(post))) as! [String:Any]
var backlog=object["captureBacklog"] as! [String:Any];backlog["windowOverflow"]=["7":1];object["captureBacklog"]=backlog
check((try? RecorderTrace.decode(JSONSerialization.data(withJSONObject:object)))==nil,"invalid trigger counter rejected")
print("PASS \(checks) protected capture pre/post, deferred batch, anonymous linkage, bounds, nonblocking admission, timers, OFF, shutdown and strict privacy checks; no AX/global keys")
