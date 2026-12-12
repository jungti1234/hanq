import Foundation
import CryptoKit

// A real trace/writer and persistent temporary store, with scalar observations
// only. No singleton, user defaults, input hooks, AX/TIS queries or OS keys.
var checks = 0
func check(_ value: @autoclosure () throws -> Bool, _ title: String) {
    checks += 1
    if (try? value()) != true { fputs("FAIL integration: \(title)\n", stderr); exit(1) }
}
final class TestClock {
    private let lock = NSLock()
    private var value = 100.0
    func now() -> Double { lock.lock(); defer { lock.unlock() }; return value }
    func advance() { lock.lock(); value += 11; lock.unlock() }
}
let fm = FileManager.default
let isWriter = CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--write-before-restart"
let root = isWriter ? URL(fileURLWithPath: CommandLine.arguments[2]) : fm.temporaryDirectory.appendingPathComponent("hanq-review-integration-" + UUID().uuidString)
if !isWriter { try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
defer { if !isWriter { try? fm.removeItem(at: root) } }
let directory = root.appendingPathComponent("source")
let clock = TestClock()
let policy = DiagnosticLogRetentionPolicy(maximumAutomaticFiles: 4, maximumAutomaticBytes: 1_000_000, maximumManualBytes: 1_000_000)
func manifest(_ directory: URL) throws -> [String: Data] {
    var result:[String:Data]=[:]
    for case let file as URL in fm.enumerator(at:directory,includingPropertiesForKeys:[.isRegularFileKey])! {
        if try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true {
            result[String(file.path.dropFirst(directory.path.count+1))]=Data(SHA256.hash(data:try Data(contentsOf:file)))
        }
    }
    return result
}
func originalPayload(_ name:String)->Bool {name.hasSuffix(".hqdiag") || name.hasPrefix("incident-") || name=="storage-status.json"}

func snapshot(_ trace: InputIncidentTrace, to directory: URL, review: Bool = true) throws {
    let done = DispatchSemaphore(value: 0)
    var result: Result<Void, Error>?
    trace.prepareExport(to: directory, reviewMetadata: review) { result = $0; done.signal() }
    check(done.wait(timeout: .now() + 20) == .success, "snapshot completes asynchronously")
    try result!.get()
}
func complete(_ trace: InputIncidentTrace, automatic: Bool = false) {
    clock.advance()
    if automatic { trace.captureForTest(.callbackDelay) } else { trace.mark() }
    trace.flush(); trace.finishCaptureWindowsForTest(); trace.flush()
}
if !isWriter {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--write-before-restart",root.path]
    try child.run()
    child.waitUntilExit()
    check(child.terminationReason == .exit && child.terminationStatus == 0, "first writer finished and released its exclusive store")
    let restarted = InputIncidentTrace(destination: directory, persistentOwnership: true, clock: clock.now, retention: policy)
    restarted.flush(); complete(restarted)
    let afterRestart = root.appendingPathComponent("restarted")
    try snapshot(restarted, to: afterRestart)
    let restored = try DiagnosticReviewSnapshot(directory: afterRestart)
    check(restored.incidents.filter(\.manual).count == 3, "persistent collection resumes and preserves manual pairs after review/restart")
    restarted.stopAndFlush()
    print("PASS: process restart and exact review checks",checks)
    try fm.removeItem(at: root)
    exit(0)
}
let trace = InputIncidentTrace(destination: directory, persistentOwnership: true, clock: clock.now, retention: policy)
trace.context()
let read = trace.beginRead(.mismatchAX)
trace.endRead(.mismatchAX, read)
trace.mark(); trace.flush()
let pending = try manifest(directory)
let pendingFiles = pending.keys.filter { $0.hasSuffix(".hqdiag") && (try? DiagnosticSharedStore.readHeader(directory.appendingPathComponent($0)).0.role) != 1 }.count
check(pendingFiles==1 || pendingFiles==2, "normal capture persists pre before post closure (observed \(pendingFiles), total \(pending.count))")
print("INFO: review integration starts with \(pendingFiles) capture files (one means the post is pending)")
DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { trace.finishCaptureWindowsForTest() }
let firstURL = root.appendingPathComponent("first")
try snapshot(trace, to: firstURL)
let first = try DiagnosticReviewSnapshot(directory: firstURL)
check(first.incidents.count == 1 && first.incidents[0].complete, "review waits for the pending real pre/post pair")
check(trace.enabled, "review does not disable collection")
let original = try manifest(directory)
do {
    // Stop after the first shared-file progress callback. A finished
    // snapshot and the writer's originals must survive the next cancellation.
    let cancelledURL = root.appendingPathComponent("cancelled-copy")
    let done = DispatchSemaphore(value: 0)
    var stopped = false
    var boundarySeen = false
    var active: DiagnosticSnapshotRequest!
    active = DiagnosticSnapshotRequest { phase, copied, total in
        if phase == .copying && total > 0 && copied == 0 {
            boundarySeen = true
            active.cancel()
        }
    }
    trace.prepareExport(to: cancelledURL, reviewMetadata: true, request: active) { result in
        if case .failure(DiagnosticLogExport.Failure.cancelled) = result { stopped = true }
        done.signal()
    }
    check(done.wait(timeout: .now()+10) == .success && boundarySeen && stopped, "shared copy reports progress and honors cancellation")
    active = nil
    check(!fm.fileExists(atPath: cancelledURL.path), "only a failed temporary copy is removed")
    check(try manifest(directory) == original && fm.fileExists(atPath: firstURL.path), "cancel leaves original data and other snapshots intact")
    let listing = root.appendingPathComponent("cancelled-list")
    try snapshot(trace, to: listing)
    var listOperation: DiagnosticSnapshotRequest!
    listOperation = DiagnosticSnapshotRequest { phase, _, _ in
        if phase == .listing { listOperation.cancel() }
    }
    do {
        _ = try DiagnosticReviewSnapshot(directory: listing, request: listOperation)
        check(false, "a cancelled listing should not produce a snapshot")
    } catch DiagnosticLogExport.Failure.cancelled {
        check(fm.fileExists(atPath: listing.path), "failed listing leaves cleanup to its caller")
    }
    listOperation = nil
    let timedOut = DiagnosticSnapshotRequest(timeout: 0)
    do {
        _ = try DiagnosticReviewSnapshot(directory: listing, request: timedOut)
        check(false, "an expired request must not produce a snapshot")
    } catch DiagnosticLogExport.Failure.timedOut {
        check(try manifest(directory) == original, "timeout leaves original data intact")
    }
    try fm.removeItem(at: listing)
}

let copyURL = root.appendingPathComponent("copy")
try snapshot(trace, to: copyURL)
check(try manifest(directory) == original, "review snapshot does not change captures, ownership index or storage status")
for name in original.keys where name.hasPrefix("Shared-v1/") && name.hasSuffix(".hqdiag") {
    check(try Data(contentsOf: directory.appendingPathComponent(name)) == Data(contentsOf: copyURL.appendingPathComponent(URL(fileURLWithPath:name).lastPathComponent)), "real review copy preserves each source payload")
}
let frozen = try manifest(firstURL)
let env = DiagnosticReviewEnvironment(
    appVersion: "0.3.1-beta.1", build: "306", macOSVersion: "15.7.9", modelIdentifier: "Mac14,7", keyboardLayout: .twoSet,
    koreanKeyEnabled: true, hanjaKeyEnabled: true, hudEnabled: true, capsLockSwitchEnabled: true, loginItemState: .enabled,
    diagnosticsEnabled: true, inputMonitoringEnabled: true, cachedAccessibilityPermission: true, updateRestricted: false)
let selected = Set(first.incidents.map(\.id))
let archive = try DiagnosticReviewArchive(files: first.files(selected: selected, environment: env))
for file in archive.files where originalPayload(file.path) {
    check(try file.data == Data(contentsOf: firstURL.appendingPathComponent(file.path)), "real writer payload is exported byte-for-byte with original name")
}
for _ in 0..<3 { complete(trace, automatic: true) }
let active = root.appendingPathComponent("active")
try snapshot(trace, to: active)
let stored = try DiagnosticReviewSnapshot(directory: active)
check(stored.incidents.filter { !$0.manual }.count == 3, "current shared writer retains all recent automatic pairs despite the retired file quota")
check(stored.incidents.filter(\.manual).count == 1, "new automatic captures preserve the existing manual incident")
check(try manifest(firstURL) == frozen, "live collection do not mutate the reviewed snapshot")
let exported = root.appendingPathComponent("saved.zip")
try archive.save(to: exported)
check(try Data(contentsOf: exported) == Data(contentsOf: archive.url), "selected ZIP remains exact after ongoing live captures")
let extracted = root.appendingPathComponent("extracted")
let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
unzip.arguments = ["-x", "-k", exported.path, extracted.path]
try unzip.run(); unzip.waitUntilExit()
check(unzip.terminationStatus == 0, "real writer ZIP extracts")
for file in archive.files where originalPayload(file.path) {
    check(try Data(contentsOf: extracted.appendingPathComponent("HanQ-Diagnostics").appendingPathComponent(file.path)) == Data(contentsOf: firstURL.appendingPathComponent(file.path)), "extracted original remains exact after collection")
}
let decoder = Process(); decoder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
decoder.arguments = ["summarize-input-incident.py"] + archive.files.filter { originalPayload($0.path) }.map {
    extracted.appendingPathComponent("HanQ-Diagnostics").appendingPathComponent($0.path).path
}
decoder.standardOutput = FileHandle.nullDevice
try decoder.run(); decoder.waitUntilExit()
check(decoder.terminationStatus == 0, "existing strict incident/storage analysis accepts the extracted original files")
let beforeFailure = try manifest(directory)
do { try snapshot(trace, to: copyURL); check(false, "existing destination rejects snapshot") }
catch { check(true, "snapshot destination failure is reported") }
check(try trace.enabled && manifest(directory) == beforeFailure, "failed review leaves collection, source files and status untouched")
complete(trace)
let continued = root.appendingPathComponent("continued")
try snapshot(trace, to: continued)
let continuedReview = try DiagnosticReviewSnapshot(directory: continued)
check(continuedReview.incidents.filter(\.manual).count == 2, "manual capture continues after successful and failed reviews")
trace.stopAndFlush()
let beforeOffReview = try manifest(directory)
let off = root.appendingPathComponent("off")
try snapshot(trace, to: off)
let afterOffReview = try manifest(directory)
check(!trace.enabled && afterOffReview == beforeOffReview, "collection-OFF review is read-only and does not turn collection on")
let legacy = root.appendingPathComponent("legacy-export")
try snapshot(trace, to: legacy, review: false)
check(!fm.fileExists(atPath: legacy.appendingPathComponent("review-dates.json").path), "legacy full export keeps its original file set")
// A memory rescue has its own file names. Compare the standalone ZIP bytes,
// then compare decoded content to the eventual on-disk shared captures.
func checkPendingRecoveryArchive() throws {
    let store = root.appendingPathComponent("pending-recovery")
    let writer = InputIncidentTrace(destination: store, persistentOwnership: true, clock: clock.now)
    complete(writer)
    let shared = store.appendingPathComponent(DiagnosticSharedStore.directoryName, isDirectory: true)
    func savedHashes() throws -> [String: Data] {
        var hashes: [String: Data] = [:]
        for name in try fm.contentsOfDirectory(atPath: shared.path) where DiagnosticSharedStore.validName(name) {
            hashes[name] = Data(SHA256.hash(data: try Data(contentsOf: shared.appendingPathComponent(name))))
        }
        return hashes
    }
    let historical = try savedHashes()
    let phaseCount = try historical.keys.filter { try DiagnosticSharedStore.readHeader(shared.appendingPathComponent($0)).0.role != 1 }.count
    check(phaseCount == 2, "historical pair exists before a failed save (observed \(phaseCount))")
    check(chmod(shared.path, 0o500) == 0, "make only the owned shared writer directory read-only")
    defer { _ = chmod(shared.path, 0o700); writer.stopAndFlush() }
    // The shared manual queue reserves four phases. Fill its two complete
    // manual incidents, then use the independent automatic capture quota.
    for _ in 0..<2 { complete(writer) }
    for _ in 0..<7 { complete(writer, automatic: true) }
    func review() throws -> DiagnosticReviewSnapshot {
        let result = root.appendingPathComponent(UUID().uuidString)
        try snapshot(writer, to: result)
        return try DiagnosticReviewSnapshot(directory: result)
    }
    let pending = try review()
    let selected = pending.incidents.filter { pending.pendingIncidentIDs.contains($0.id) }
    check(selected.count == 9 && Set(selected.map(\.number)) == Set(2...10) && selected.allSatisfy(\.complete),
          "all nine pending pairs appear together without the historical pair")
    let archive = try DiagnosticReviewArchive(files: pending.files(selected: pending.pendingIncidentIDs,
        environment: env, allPending: true))
    let phaseNames = Set(selected.flatMap { $0.originals.values.map(\.filename) })
    check(phaseNames.count == 18, "all eighteen pending phases are represented")
    let saved = root.appendingPathComponent("all-pending.zip")
    try archive.save(to: saved)
    let expanded = root.appendingPathComponent("pending-expanded")
    let unzip = Process()
    unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    unzip.arguments = ["-x", "-k", saved.path, expanded.path]
    try unzip.run()
    unzip.waitUntilExit()
    check(unzip.terminationStatus == 0, "recover the saved pending archive")
    let contents = expanded.appendingPathComponent("HanQ-Diagnostics")
    for file in archive.files {
        check(try Data(contentsOf: contents.appendingPathComponent(file.path)) == file.data,
              "pending ZIP restores each original byte")
    }
    check(try review().pendingIncidentIDs == pending.pendingIncidentIDs, "exporting keeps the original queue")
    check(chmod(shared.path, 0o700) == 0, "restore access to the designated shared writer")
    let drained = DispatchSemaphore(value: 0)
    var finalState: DiagnosticQuitState?
    writer.prepareForQuit { finalState = $0; drained.signal() }
    check(drained.wait(timeout: .now() + 10) == .success && finalState?.hasPending == false, "final save drains the queue")
    let all = try review()
    check(!all.hasPendingCopies && all.pendingIncidentIDs.isEmpty, "empty pending review excludes stored history")
    do {
        _ = try all.files(selected: [], environment: env, allPending: true)
        check(false, "reject empty pending archive")
    } catch DiagnosticReviewError.emptySelection { }
    check(all.incidents.count == 10 && all.incidents.allSatisfy(\.complete), "ordinary review retains history and recovered pairs")
    let published = try savedHashes()
    check(historical.allSatisfy { published[$0.key] == $0.value }, "published historical data stays byte-identical")
    for incident in selected {
        let restored = all.incidents.first { $0.id == incident.id }!
        for (phase, original) in incident.originals {
            let fromZIP = try DiagnosticArchiveReader.expand(original.filename, in: contents)
            let fromDisk = try DiagnosticArchiveReader.expand(restored.originals[phase]!.filename, in: all.directory)
            let options = JSONSerialization.WritingOptions.sortedKeys
            check(try fromZIP.metadata == fromDisk.metadata &&
                  JSONSerialization.data(withJSONObject: fromZIP.frames, options: options) ==
                  JSONSerialization.data(withJSONObject: fromDisk.frames, options: options),
                  "the recovered incident, phase and every observation match the pending ZIP")
        }
    }
}
try checkPendingRecoveryArchive()

print("PASS: original collection, shared pending archive and ZIP checks", checks)
