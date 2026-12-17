import Foundation
import Darwin

setbuf(stdout,nil)
var checks=0
func check(_ value:@autoclosure ()throws->Bool,_ message:String){checks+=1;if (try? value()) != true{fputs("FAIL pending recovery: \(message)\n",stderr);exit(1)};print("PASS \(message)")}
let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath),fm=FileManager.default
func directory(_ name:String)->URL{let u=root.appendingPathComponent(name);try! fm.createDirectory(at:u,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return u}
func frame(_ n:Int)->InputIncidentTrace.Frame{.init(sequence:n,milliseconds:n,lane:.main,kind:.context,event:0,edge:0,category:0,inputOrigin:0,consumed:false,durationMicros:0,count:0,selected:false,field:0,decisionTiming:nil,observationTiming:nil)}
let packets=try (1...100).map{try DiagnosticPackedFrame(frame($0))},run=UUID().uuidString
let environment=DiagnosticReviewEnvironment(appVersion:"0",build:"433",macOSVersion:"test",modelIdentifier:nil,keyboardLayout:.unknownOrOther,koreanKeyEnabled:false,hanjaKeyEnabled:false,hudEnabled:false,capsLockSwitchEnabled:nil,loginItemState:.unknown,diagnosticsEnabled:true,inputMonitoringEnabled:false,cachedAccessibilityPermission:false,updateRestricted:false)
func exported(_ store:DiagnosticSharedStore,_ name:String)throws->DiagnosticReviewSnapshot {
 let dest=directory(name),pending=try store.copyReviewSnapshot(into:dest,request:DiagnosticSnapshotRequest())
 try DiagnosticSharedStore.writeExport(try JSONEncoder().encode(pending),to:dest.appendingPathComponent("pending-export.json"))
 return try DiagnosticReviewSnapshot(directory:dest)
}
func input(_ incident:Int,_ phase:Int=0)->DiagnosticSharedStore.Input{.init(metadata:.object(["schema":.integer(1),"build":.string("433")]),frames:packets,run:run,incident:incident,phase:phase,trigger:1,milliseconds:1000000)}
func names(_ u:URL)->[String]{(try! fm.contentsOfDirectory(atPath:u.path)).filter{DiagnosticSharedStore.validName($0) && (try? DiagnosticSharedStore.readHeader(u.appendingPathComponent($0)).0.role) != 1}}
for code in [EACCES,EPERM,EROFS] {
 var fail=false,clock=100.0,calls=0
 let store=DiagnosticSharedStore(directory:directory("retry-\(code)"),preserve:true,retryClock:{clock},writer:{fd,p,n in calls+=1;if fail{errno=code;return -1};return Darwin.write(fd,p,n)})
 check(store.submit(input(1)),"baseline before recoverable error \(code)")
 let originals=try names(store.directory).map{try Data(contentsOf:store.directory.appendingPathComponent($0))}
 fail=true;check(!store.submit(input(2)),"capture queues at error \(code)")
 check(store.canRetry && store.storageIssue(retryScheduled:true)?.retry == .automatic,"actual retry remains scheduled \(code)")
 let before=calls;for _ in 0..<100{_ = store.drain()};check(calls==before,"backoff avoids repeated writes \(code)")
 fail=false;clock+=61
 check(store.drain() && store.stats.pendingBytes==0 && store.stats.saved==2,"same writer drains after recovery \(code)")
 check(store.stats.lastFailure==nil && store.stats.failures==1,"current error clears and failure history remains \(code)")
 for name in names(store.directory){check(try DiagnosticSharedStore.expand(name,in:store.directory).frames.map(\.sequence)==Array(1...100),"recovered frames retain full order")}
 check(try names(store.directory).map{try Data(contentsOf:store.directory.appendingPathComponent($0))}.contains(originals[0]),"published baseline remains byte-identical")
 let healthyCalls=calls;for _ in 0..<100{_ = store.drain()};check(calls==healthyCalls,"no healthy-state probe writes \(code)")
}
// Real filesystem permission denial, not just an injected write errno.
var deniedClock=100.0
let denied=DiagnosticSharedStore(directory:directory("actual-denied"),preserve:true,retryClock:{deniedClock})
check(denied.submit(input(1)),"real permission fixture stores pre")
check(chmod(denied.directory.path,0)==0,"only owned test directory is denied")
check(!denied.submit(input(1,1)) && denied.stats.lastFailure?.underlyingPOSIX==Int(EACCES),"real EACCES leaves the post pending")
let deniedSnapshot=try exported(denied,"denied-memory-copy")
check(deniedSnapshot.incidents.count==1 && deniedSnapshot.incidents[0].originals[1] != nil && deniedSnapshot.incidents[0].originals[0]==nil,"unreadable disk does not prevent exporting the pending post")
check(deniedSnapshot.pendingExport?.unavailableSources == ["shared"],"unreadable original is explicitly marked, never claimed included")
let rescuedName=deniedSnapshot.incidents[0].originals[1]!.filename
check(try DiagnosticSharedStore.expand(rescuedName,in:deniedSnapshot.directory).frames.map(\.sequence)==Array(1...100),"memory rescue restores exact packed frame order")
check(denied.stats.pendingBytes>0 && denied.stats.saved==1 && denied.stats.lastFailure != nil,"successful export neither clears original failure nor drains pending input")
check(chmod(denied.directory.path,0o700)==0,"owned test directory permission restored")
deniedClock+=61
check(denied.drain() && denied.stats.saved==2 && denied.stats.pendingBytes==0,"same process saves both phases after chmod recovery")
let healthy=try exported(denied,"healthy-copy")
let healthyFiles=try healthy.files(selected:Set(healthy.incidents.map(\.id)),environment:environment)
check(healthyFiles.contains { $0.path == "pending-export.json" && $0.archiveOnly },
      "empty recovery metadata is kept in the ZIP without a warning row")
let dependencies = healthyFiles.filter(\.sharedDependency)
check(!dependencies.isEmpty, "selected shared originals include their dependencies")
let rescuedFiles=try deniedSnapshot.files(selected:Set(deniedSnapshot.incidents.map(\.id)),environment:environment)
let rescuedNotice=rescuedFiles.first{$0.path=="pending-export.json"}!
check(!rescuedNotice.archiveOnly && rescuedNotice.readableText.contains("이번 ZIP에 포함했습니다") && rescuedNotice.readableText.contains("확인할 수 없습니다"),"real memory rescue explains inclusion without inventing retry state")
check(rescuedFiles[0].readableText.contains("읽을 수 없어") && rescuedNotice.readableText.contains("빠진 자료"),"unavailable source warning survives grouping and conditional notices")
// A filesystem problem must never erase the ownership/tampering guard.
for replaceDirectory in [false,true] {
 var fail=false,clock=100.0
 let path=directory(replaceDirectory ? "replacement":"tamper")
 let store=DiagnosticSharedStore(directory:path,preserve:true,retryClock:{clock},writer:{fd,p,n in if fail{errno=EACCES;return -1};return Darwin.write(fd,p,n)})
 check(store.submit(input(1)),"unsafe recovery fixture stores baseline")
 fail=true;check(!store.submit(input(2)),"unsafe recovery fixture queues a capture")
 if replaceDirectory {
  try fm.moveItem(at:store.directory,to:path.appendingPathComponent("original-preserved"))
  try fm.createDirectory(at:store.directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
 }else{
  let file=store.directory.appendingPathComponent(names(store.directory)[0]);let h=try FileHandle(forWritingTo:file);try h.seekToEnd();try h.write(contentsOf:Data([0]));try h.close()
 }
 fail=false;clock+=61
 check(!store.drain() && !store.canRetry,"replacement or mutation remains blocked \(replaceDirectory)")
 check(store.stats.lastFailure?.domain == .policy && store.stats.pendingBytes>0 && store.stats.saved==1,"unsafe recovery retains queued evidence and reports policy failure")
 let rescue=try exported(store,replaceDirectory ? "replacement-export":"tamper-export")
 check(rescue.incidents.count==1 && rescue.incidents[0].number==2,"unsafe original is excluded while owned memory remains exportable")
 check(!store.canRetry && store.stats.pendingBytes>0,"export cannot bypass stopped ownership guard")
}
// More than five pending incidents must have an explicit all-pending route;
// ordinary user selection retains its existing five-incident limit.
var floodFail=false
let flood=DiagnosticSharedStore(directory:directory("pending-many"),preserve:true,writer:{fd,p,n in if floodFail{errno=ENOSPC;return -1};return Darwin.write(fd,p,n)})
check(flood.prepare(),"many-pending store prepared")
floodFail=true
for i in 1...8{let value=DiagnosticSharedStore.Input(metadata:.object(["schema":.integer(1)]),frames:packets,run:run,incident:i,phase:0,trigger:2,milliseconds:1000000);_ = flood.submit(value)}
let many=try exported(flood,"many-copy"),ids=Set(many.incidents.map(\.id))
check(many.incidents.count==8 && many.pendingIncidentIDs==ids,"all eight pending incidents are listed")
do{_ = try many.files(selected:ids,environment:environment);check(false,"ordinary selection rejects eight")}
catch DiagnosticReviewError.tooManySelections{check(true,"ordinary selection retains five-record limit")}
let files=try many.files(selected:ids,environment:environment,allPending:true),archive=try DiagnosticReviewArchive(files:files)
let exportedZip=root.appendingPathComponent("pending-all.zip");try archive.save(to:exportedZip)
let unzip=Process();unzip.executableURL=URL(fileURLWithPath:"/usr/bin/ditto");unzip.arguments=["-x","-k",exportedZip.path,root.appendingPathComponent("pending-restored").path];try unzip.run();unzip.waitUntilExit()
check(unzip.terminationStatus==0,"all-pending ZIP restores")
for file in files{check(try Data(contentsOf:root.appendingPathComponent("pending-restored/HanQ-Diagnostics/"+file.path))==file.data,"all-pending ZIP byte match \(file.path)")}
for incident in many.incidents {check(try DiagnosticSharedStore.expand(incident.originals[0]!.filename,in:root.appendingPathComponent("pending-restored/HanQ-Diagnostics")).frames.map(\.sequence)==Array(1...100),"ZIP decodes every pending capture")}
check(flood.stats.saved==0 && flood.stats.pendingBytes>0,"ZIP export leaves automatic retry queue intact")
for retry in [DiagnosticStorageIssue.Retry.automatic,.stopped,.notScheduled,.unknown] {
 let retryDirectory=root.appendingPathComponent("retry-copy-\(retry.rawValue)")
 try fm.copyItem(at:many.directory,to:retryDirectory)
 let issue=DiagnosticStorageIssue(component:.detail,failure:.posix(.storageWrite,ENOSPC),retry:retry)
 try JSONEncoder().encode(DiagnosticStorageIssueSnapshot(issues:[issue])).write(to:retryDirectory.appendingPathComponent("storage-issues.json"))
 try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:retryDirectory.appendingPathComponent("storage-issues.json").path)
 let reviewed=try DiagnosticReviewSnapshot(directory:retryDirectory)
 let selectedFiles=try reviewed.files(selected:ids,environment:environment,allPending:true)
 let notice=selectedFiles.first{$0.path=="pending-export.json"}!
 check(!notice.archiveOnly && notice.readableText.contains(retry.message),"pending-copy notice uses actual retry state \(retry)")
 if retry != .automatic {check(!notice.readableText.contains(DiagnosticStorageIssue.Retry.automatic.message),"stopped or unknown retry never promises automatic saving")}
}
for code in [Int(EACCES),Int(EPERM),Int(EROFS)]{check(!DiagnosticStorageRecovery.transient(.policy(.storageOwnership,code)),"policy numbers cannot become retryable errno \(code)")}
// Another record waiting in memory must not label a saved selection as rescued.
var selectionFails=false
let selectionStore=DiagnosticSharedStore(directory:directory("selection-pending"),preserve:true,writer:{fd,p,n in if selectionFails{errno=ENOSPC;return -1};return Darwin.write(fd,p,n)})
check(selectionStore.submit(input(1)),"selection fixture stores first record")
selectionFails=true;check(!selectionStore.submit(input(2)),"selection fixture queues different record")
let selectionSnapshot=try exported(selectionStore,"selection-copy")
let savedID=selectionSnapshot.incidents.first{$0.number==1}!.id
let savedSelection=try selectionSnapshot.files(selected:[savedID],environment:environment)
check(savedSelection.first{$0.path=="pending-export.json"}!.archiveOnly,"unselected memory capture does not create a rescue notice")
check(!savedSelection[0].readableText.contains("이번 ZIP에 포함했습니다"),"saved selection never claims an unrelated memory copy")
// A journal-only rescue reports that journal's retry state, not a different
// detail writer which happens to be stopped at the same time.
let journal=DiagnosticCriticalJournal(directory:directory("journal-pending"),writer:{_,_,_ in errno=ENOSPC;return -1})
func journalContext(_ app: String, pid: Int32) -> DiagnosticCriticalJournal.Context {
    var context = DiagnosticCriticalJournal.Context(trace: UUID().uuidString, incident: 1, sequence: 1, lane: 7, kind: 2, category: 2, count: 1, episode: 0)
    context.applicationReferences = .init(target: 1, owner: 1)
    context.applicationInfo = .init(records: [.init(id: 1, pid: pid, name: app, bundleID: "test." + app)], unavailableReferences: [])
    return context
}
journal.record(.posix(.probeLaunch,EIO), context: journalContext("PendingEditor", pid: 101));_ = journal.flush(timeout:2)
let journalCopy=directory("journal-copy")
var journalPending=DiagnosticPendingExport()
for (name,data,count) in try journal.pendingExport(){try DiagnosticSharedStore.writeExport(data,to:journalCopy.appendingPathComponent(name));journalPending.journalFiles[name]=count}
check(journalPending.journalFiles.values.reduce(0,+)==1,"one important error enters memory rescue")
try DiagnosticSharedStore.writeExport(try JSONEncoder().encode(journalPending),to:journalCopy.appendingPathComponent("pending-export.json"))
let journalIssues=DiagnosticStorageIssueSnapshot(issues:[.init(component:.criticalErrors,failure:.posix(.storageWrite,ENOSPC),retry:.automatic),.init(component:.detail,failure:.policy(.storageOwnership,1),retry:.stopped)])
try DiagnosticSharedStore.writeExport(try JSONEncoder().encode(journalIssues),to:journalCopy.appendingPathComponent("storage-issues.json"))
// An independent, already-persisted journal is visible in a normal review.
let savedDirectory = directory("saved-journal")
let savedJournal = DiagnosticCriticalJournal(directory: savedDirectory)
savedJournal.record(.posix(.storageRead, EIO), context: journalContext("SavedEditor", pid: 102))
check(savedJournal.flush(timeout: 2), "unrelated journal was persisted before preparing the pending export")
let savedDirectoryFD = open(savedDirectory.path, O_RDONLY | O_DIRECTORY)
check(savedDirectoryFD >= 0, "saved journal test directory opens")
let savedFiles = try DiagnosticCriticalJournal.readFiles(savedDirectoryFD)
close(savedDirectoryFD)
check(savedFiles.count == 1, "one unrelated saved journal is in the fixture")
let previouslySaved = savedFiles[0]
try DiagnosticSharedStore.writeExport(previouslySaved.1, to: journalCopy.appendingPathComponent(previouslySaved.0))
let journalSnapshot=try DiagnosticReviewSnapshot(directory:journalCopy)
let journalFiles=try journalSnapshot.files(selected:[],environment:environment)
let journalOnly = try journalSnapshot.files(selected: [], environment: environment, allPending: true)
let savedOriginal = journalFiles.first { $0.path == previouslySaved.0 }
check(try savedOriginal?.data == previouslySaved.1,
      "normal export retains exact bytes of an already saved journal")
check(!journalOnly.contains { $0.path == previouslySaved.0 },
      "pending-only export excludes the independent saved journal")
check(journalOnly.filter { journalPending.journalFiles[$0.path] != nil }.count == 1,
      "pending-only export includes exactly the rescued journal")
func includedJournalApps(_ files: [DiagnosticReviewFile]) throws -> Set<String> {
    guard let inventory = files.first(where: { $0.path == "applications.json" }) else { return [] }
    let entries = try JSONDecoder().decode([DiagnosticReviewApplications.Entry].self, from: inventory.data)
    let names = Set(entries.compactMap { $0.application.name })
    check(names.allSatisfy { inventory.readableText.contains($0) }, "preview includes each identity from its own ZIP")
    return names
}
check(try includedJournalApps(journalFiles) == ["PendingEditor", "SavedEditor"], "normal ZIP identities match both included journals")
check(try includedJournalApps(journalOnly) == ["PendingEditor"], "pending-only ZIP identity comes only from the rescued journal")
check(!journalOnly.contains { $0.path == "applications.json" && $0.readableText.contains("SavedEditor") }, "pending-only preview excludes unrelated saved identities")
let journalNotice=journalFiles.first{$0.path=="pending-export.json"}!
check(journalNotice.readableText.contains(DiagnosticStorageIssue.Retry.automatic.message) && !journalNotice.readableText.contains(DiagnosticStorageIssue.Retry.stopped.message),"journal-only rescue shows only its actual retry state")
let rescuedJournal=journalFiles.first{journalPending.journalFiles[$0.path] != nil}!
check(try DiagnosticCriticalJournal.decode(rescuedJournal.data)?.events.count==1,"important error original remains included with the notice")
func wait(_ predicate:()->Bool){let deadline=Date().addingTimeInterval(5);while !predicate() && Date()<deadline{RunLoop.current.run(until:Date().addingTimeInterval(0.01))};check(predicate(),"asynchronous completion")}
let emptyQuit=DiagnosticQuitState(detailPhases:0,errors:0,observations:0),pendingQuit=DiagnosticQuitState(detailPhases:2,errors:1,observations:1)
for choice in [DiagnosticQuitCoordinator.Choice.cancel,.export,.discard] {
 var replies:[Bool]=[],resumed=0,exports=0,prompts=0
 let coordinator=DiagnosticQuitCoordinator(prepare:{$0(pendingQuit)},readState:{$0(pendingQuit)},resume:{resumed+=1},decide:{state,reply in prompts+=1;check(state==pendingQuit,"quit dialog receives actual counts");reply(choice)},exportPending:{exports+=1})
 check(coordinator.request{replies.append($0)},"first termination request starts")
 check(!coordinator.request{_ in check(false,"duplicate reply")},"duplicate termination cannot start a second save or dialog")
 wait{!replies.isEmpty}
 check(prompts==1 && replies==[choice == .discard],"only explicit discard permits termination")
 check(resumed==(choice == .discard ? 0:1) && exports==(choice == .export ? 1:0),"cancel/export restores collection and export does not imply exit")
}
var late:((DiagnosticQuitState)->Void)?,timeoutReplies:[Bool]=[],unknownPrompt=false
let timeoutQuit=DiagnosticQuitCoordinator(prepare:{late=$0},readState:{$0(emptyQuit)},resume:{},decide:{state,reply in unknownPrompt=state==nil;reply(.cancel)},exportPending:{})
_ = timeoutQuit.request(timeout:0.03){timeoutReplies.append($0)};wait{!timeoutReplies.isEmpty}
late?(emptyQuit);RunLoop.current.run(until:Date().addingTimeInterval(0.05))
check(unknownPrompt && timeoutReplies == [false],"stalled writer is unknown and late completion cannot undo cancel")
var cleanReplies:[Bool]=[]
let cleanQuit=DiagnosticQuitCoordinator(prepare:{$0(emptyQuit)},readState:{$0(emptyQuit)},resume:{check(false,"unexpected resume")},decide:{_,_ in check(false,"healthy quit must not warn")},exportPending:{})
_ = cleanQuit.request{cleanReplies.append($0)};wait{!cleanReplies.isEmpty};check(cleanReplies == [true],"healthy final save permits normal quit without a prompt")
// Drive the serial writer replies independently of main-queue UI choices.
do {
    var prepared: ((DiagnosticQuitState) -> Void)?
    var reads: [(DiagnosticQuitState) -> Void] = []
    var choices: [(DiagnosticQuitCoordinator.Choice) -> Void] = []
    var states: [DiagnosticQuitState?] = []
    var replies: [Bool] = []
    var resumes = 0
    let gate = DiagnosticQuitCoordinator(prepare: { prepared = $0 }, readState: { reads.append($0) },
        resume: { resumes += 1 }, decide: { state, reply in states.append(state); choices.append(reply) },
        exportPending: { check(false, "stale export choice must not open a review") }, refreshInterval: 0.01)
    _ = gate.request(timeout: 0.15) { replies.append($0) }
    wait { states == [nil] }
    check(reads.isEmpty, "a timeout does not read an empty queue before capture windows finish")
    prepared?(emptyQuit)
    wait { states.count == 2 }
    check(states.last! == emptyQuit && replies.isEmpty, "late first save updates the open prompt and requires consent")
    choices.last?(.export)
    wait { !reads.isEmpty }
    check(replies.isEmpty, "zero pending ignores pending export even if invoked programmatically")
    func confirmAfterPollBegins() -> (DiagnosticQuitState) -> Void {
        // Hold one observation so the next reader is unambiguously the fresh
        // confirmation, even if the test run loop advances by a whole interval.
        wait { !reads.isEmpty }
        let stalePoll = reads.removeFirst()
        choices.last?(.quit)
        wait { !reads.isEmpty }
        let confirmation = reads.removeFirst()
        stalePoll(emptyQuit)
        return confirmation
    }
    confirmAfterPollBegins()(pendingQuit)
    wait { states.last! == pendingQuit }
    check(replies.isEmpty, "records added just before quit restore the warning and prevent termination")
    wait { !reads.isEmpty }
    reads.removeFirst()(emptyQuit)
    wait { states.last! == emptyQuit }
    let delayedConfirmation = confirmAfterPollBegins()
    wait { states.last! == nil }
    delayedConfirmation(emptyQuit)
    wait { states.last! == emptyQuit }
    check(replies.isEmpty, "a stalled final confirmation cannot silently quit on its late clean answer")
    let afterCancel = confirmAfterPollBegins()
    choices.last?(.cancel)
    wait { replies == [false] }
    afterCancel(emptyQuit)
    RunLoop.current.run(until: Date().addingTimeInterval(0.04))
    check(!gate.active && resumes == 1 && reads.isEmpty && replies == [false], "cancel invalidates final reads and stops observing")
}
let quitRoot=directory("quit-trace")
final class QuitWriter {
 let lock=NSLock();var fail=false
 func set(_ value:Bool){lock.lock();fail=value;lock.unlock()}
 func write(_ fd:Int32,_ p:UnsafeRawPointer?,_ n:Int)->Int{lock.lock();defer{lock.unlock()};if fail{errno=ENOSPC;return -1};return Darwin.write(fd,p,n)}
}
let quitWriter=QuitWriter(),quitJournal=DiagnosticCriticalJournal(directory:quitRoot)
OperationalDiagnostics.shared.installJournal(quitJournal)
let quitTrace=InputIncidentTrace(destination:quitRoot,sharedWriter:quitWriter.write)
quitTrace.flush();quitTrace.mark();quitTrace.flush();quitWriter.set(true)
var quitState:DiagnosticQuitState?
quitTrace.prepareForQuit{quitState=$0};wait{quitState != nil}
check(quitState!.detailPhases==1 && quitTrace.sharedStatsForTest()?.saved==1,"quit preparation closes and attempts the pending post")
let submittedAtQuit=quitTrace.sharedStatsForTest()!.submitted
quitTrace.mark();quitTrace.flush()
check(quitTrace.sharedStatsForTest()!.submitted==submittedAtQuit,"quit decision freezes new capture admission, without clearing existing queue")
quitTrace.cancelQuitPreparation();quitWriter.set(false)
quitTrace.mark();quitTrace.flush();check(quitTrace.sharedStatsForTest()!.submitted>submittedAtQuit,"cancel resumes new capture admission")
quitState=nil;quitTrace.prepareForQuit{quitState=$0};wait{quitState != nil}
check(quitState!.detailPhases==0 && quitTrace.sharedStatsForTest()!.saved==4,"final retry bypasses backoff once and saves both complete records")
quitTrace.stopAfterQuitPreparation()
do {
    // The earlier phase of the same incident was already saved and is readable.
    // A pending snapshot materializes the failed phase as a standalone archive.
    var denyPost = false
    let mixedPhases = DiagnosticSharedStore(directory: directory("one-pending-phase"), preserve: true, writer: { fd, pointer, count in
        if denyPost { errno = EACCES; return -1 }
        return Darwin.write(fd, pointer, count)
    })
    check(mixedPhases.submit(input(91, 0)), "store the pre phase before the write fault")
    denyPost = true
    check(!mixedPhases.submit(input(91, 1)), "only the matching post phase is pending")
    let mixedSnapshot = try exported(mixedPhases, "mixed-phase-review")
    let mixedID = mixedSnapshot.incidents[0].id
    let diskPre = mixedSnapshot.incidents[0].originals[0]!.filename
    let memoryPost = mixedSnapshot.incidents[0].originals[1]!.filename
    check(mixedSnapshot.pendingExport?.captures.map(\.file) == [memoryPost], "pending metadata identifies the post, not the published pre")
    let generalFiles = try mixedSnapshot.files(selected: [mixedID], environment: environment)
    let pendingFiles = try mixedSnapshot.files(selected: [mixedID], environment: environment, allPending: true)
    func captureNames(_ files: [DiagnosticReviewFile]) throws -> Set<String> {
        let file = files.first { $0.path == "selection-manifest.json" }!
        let values = try JSONSerialization.jsonObject(with: file.data) as! [String: Any]
        return Set(values["captures"] as! [String])
    }
    check(try captureNames(generalFiles) == [diskPre, memoryPost], "general ZIP includes the saved pre and pending post")
    let phaseZIP = root.appendingPathComponent("matching-incident-pending.zip")
    try DiagnosticReviewArchive(files: pendingFiles).save(to: phaseZIP)
    let recoveredZIP = root.appendingPathComponent("matching-incident-expanded")
    let extractor = Process()
    extractor.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    extractor.arguments = ["-x", "-k", phaseZIP.path, recoveredZIP.path]
    try extractor.run()
    extractor.waitUntilExit()
    let restoredFolder = recoveredZIP.appendingPathComponent("HanQ-Diagnostics")
    let members = try fm.contentsOfDirectory(atPath: restoredFolder.path)
    check(extractor.terminationStatus == 0 && members.contains(memoryPost), "real ZIP restores the pending post")
    check(try Data(contentsOf: restoredFolder.appendingPathComponent(memoryPost)) == Data(contentsOf: mixedSnapshot.directory.appendingPathComponent(memoryPost)),
          "restored post matches the complete pending snapshot bytes")
    let phaseComparison: [String: Any] = ["pendingPreInZIP": members.contains(diskPre), "pendingPostInZIP": members.contains(memoryPost),
        "generalCaptureCount": try captureNames(generalFiles).count, "pendingCaptureCount": try captureNames(pendingFiles).count]
    try JSONSerialization.data(withJSONObject: phaseComparison, options: [.sortedKeys]).write(to: root.appendingPathComponent("mixed-phase-members.json"))
    check(try captureNames(pendingFiles) == [memoryPost] && !members.contains(diskPre),
          "pending ZIP contains only the unsaved post when its pre is already on disk")
}
// A stalled publish owns a phase outside the two waiting queues. Fill both
// queues with real reservations so the manifest is produced by the writer.
do {
    var stalled = false
    let store = DiagnosticSharedStore(directory: directory("maximum-pending"), preserve: true,
        retryClock: { 0 }, writer: { fd, bytes, count in
            if stalled { errno = EIO; return -1 }
            return Darwin.write(fd, bytes, count)
        })
    check(store.prepare() && store.submit(input(1, 0)), "first manual pre is already on disk")
    stalled = true
    _ = store.submit(input(1, 1))
    for n in 2...3 {
        _ = store.submit(input(n, 0))
        _ = store.submit(input(n, 1))
    }
    let pool = DiagnosticCaptureMemory()
    let minimum = DiagnosticCaptureMemory.minimumMetadata
    for n in 4...131 {
        var empty = DiagnosticFrameSelection([])
        let pre = pool.lease(minimum, manual: false)!
        let post = pool.automaticPost(metadata: minimum, historyCount: 0)!
        guard pre.preservePre(&empty, reusing: nil) != nil else { fatalError("reserve automatic pre") }
        post.finishPost()
        for phase in 0...1 {
            let frames = phase == 0 ? empty.packets : post.automaticFrames!
            let request = DiagnosticSharedStore.Input(metadata: .object(["schema": .integer(1)]), frames: frames,
                run: run, incident: n, phase: phase, trigger: 2, milliseconds: 1000000, lease: phase == 0 ? pre : post)
            _ = store.submit(request)
        }
    }
    let initial = store.stats
    check(initial.rejected == 0 && initial.saved == 1 && initial.pendingBytes > 0, "both waiting queues full")
    let snapshot = try exported(store, "maximum-review")
    let manifest = snapshot.pendingExport!
    let pending = Set(manifest.captures.map(\.file))
    let savedPre = snapshot.incidents.first { $0.number == 1 }!.originals[0]!.filename
    check(pending.count == 261 && snapshot.pendingIncidentIDs.count == 131 && !pending.contains(savedPre),
          "include all 256 automatic, four manual and one in-flight phases")
    let complete = try snapshot.files(selected: snapshot.pendingIncidentIDs, environment: environment, allPending: true)
    let zip = root.appendingPathComponent("maximum-pending.zip")
    try DiagnosticReviewArchive(files: complete).save(to: zip)
    let restored = root.appendingPathComponent("maximum-expanded")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", zip.path, restored.path]
    try process.run()
    process.waitUntilExit()
    let folder = restored.appendingPathComponent("HanQ-Diagnostics")
    check(process.terminationStatus == 0 && Set(names(folder)) == pending, "restore every pending phase, exclude published pre")
    check(try pending.allSatisfy { file in
        try Data(contentsOf: folder.appendingPathComponent(file)) == Data(contentsOf: snapshot.directory.appendingPathComponent(file))
    }, "all 261 phase files match the pending originals")
    check(store.stats.pendingBytes == initial.pendingBytes && store.stats.saved == 1, "export leaves original queue intact")

    func reject(_ message: String, _ modify: (inout DiagnosticPendingExport) -> Void) throws {
        var invalid = manifest
        modify(&invalid)
        let file = snapshot.directory.appendingPathComponent("pending-export.json")
        try JSONEncoder().encode(invalid).write(to: file, options: .atomic)
        do {
            _ = try DiagnosticReviewSnapshot(directory: snapshot.directory)
            check(false, message)
        } catch DiagnosticReviewError.invalidCapture { check(true, message) }
    }
    try reject("reject 262 otherwise matching phases") {
        $0.captures.append(.init(file: savedPre, run: run, incident: 1, phase: 0))
    }
    try reject("reject six manual phases even below the combined cap") {
        $0.captures.removeAll { $0.incident >= 4 }
        $0.captures.append(.init(file: savedPre, run: run, incident: 1, phase: 0))
    }
    try reject("reject duplicate pending files") { $0.captures[1] = $0.captures[0] }
    try reject("reject mismatched phase") {
        let first = $0.captures[0]
        $0.captures[0] = .init(file: first.file, run: first.run, incident: first.incident, phase: 1 - first.phase)
    }
    try reject("reject unknown pending schema") { $0.schema = 2 }
    check(DiagnosticSharedStore.validPendingCounts(manual: 4, automatic: 257), "allow an in-flight automatic phase")
    check(!DiagnosticSharedStore.validPendingCounts(manual: 5, automatic: 257), "do not count the in-flight slot twice")
    check(!DiagnosticSharedStore.validPendingCounts(manual: 0, automatic: 258), "reject excessive automatic count")
    stalled = false
    check(store.retryForQuit() && store.stats.saved == 262 && store.stats.pendingBytes == 0,
          "writer can still publish every pending phase after export")
}

print("Pending recovery checks: \(checks)")
