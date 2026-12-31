import Foundation
import Darwin

// Each invocation owns a new directory and a new process. Never use the
// installed app's preferences, application support directory, or event taps.
final class Preferences: UserDefaults {
    var values = [String: Bool]()
    override func bool(forKey key: String) -> Bool { values[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}
let prefs = Preferences()
let fm = FileManager.default
let mode = CommandLine.arguments[1]
let base = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
    .appendingPathComponent("first-" + mode, isDirectory: true)
let support = base.appendingPathComponent("Application Support", isDirectory: true)
let parent = support.appendingPathComponent("HanQ Diagnostics", isDirectory: true)
func create(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
}
func check(_ ok: @autoclosure () throws -> Bool, _ message: String) {
    if (try? ok()) != true { fputs("FAIL \(mode) \(message)\n", stderr); exit(1) }
}
func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
func permissions(_ url: URL) -> mode_t {
    var info = stat()
    check(lstat(url.path, &info) == 0 && info.st_uid == getuid(), "owner")
    return info.st_mode & 0o777
}
func waitFor(_ condition: () -> Bool) {
    let end = ProcessInfo.processInfo.systemUptime + 5
    while !condition() && ProcessInfo.processInfo.systemUptime < end { usleep(10000) }
    check(condition(), "timed out")
}
func readEvents(_ lane: URL) throws -> [DiagnosticCriticalJournal.Event] {
    try fm.contentsOfDirectory(at: lane, includingPropertiesForKeys: nil)
        .filter { DiagnosticCriticalLane.validName($0.lastPathComponent) }
        .flatMap { file -> [DiagnosticCriticalJournal.Event] in
            let data = try Data(contentsOf: file)
            let decoded = DiagnosticCriticalJournal.decode(data)
            check(decoded?.incomplete == 0 && permissions(file) == 0o600, "complete private file")
            return decoded!.events
        }.sorted { $0.sequence < $1.sequence }
}
func expectClosed(_ root: DiagnosticDefaultRoot, _ url: URL, create: Bool = true) {
    do {
        let fd = try root.openDirectory(url, create: create)
        close(fd)
        check(false, "unexpected writable directory")
    } catch is OperationalFailure {} catch { check(false, "unexpected failure") }
}

try create(base)
if mode != "missing-support" { try create(support) }
if mode == "enabled" || mode == "low" { prefs.set(true, forKey: InputIncidentPreferences.key) }
if mode == "suspended" { prefs.set(true, forKey: DiagnosticSpaceGuard.accessKey) }
let args = mode == "recovery" ? ["HanQ", "--permission-recovery"] : ["HanQ"]
let option = InputIncidentPreferences.launch(arguments: args, defaults: prefs, applicationSupport: support)
let dir = option.directory
let root = option.defaultRoot!
check(option.valid && dir.path == parent.path + "/InputIncidents-v1" && !exists(parent), "launch is read-only")
let lane = dir.appendingPathComponent(DiagnosticCriticalJournal.laneDirectories[0])
let shared = dir.appendingPathComponent(DiagnosticSharedStore.directoryName)
let other = base.appendingPathComponent("outside", isDirectory: true)
let legacy = parent.appendingPathComponent("InputIncidents", isDirectory: true)
let fixture = legacy.appendingPathComponent("fixture")
let saved = Data([1, 2, 3])
switch mode {
case "off", "enabled", "recovery", "legacy", "idle", "low", "suspended":
    if mode == "legacy" {
        try create(parent)
        try create(legacy)
        try saved.write(to: fixture, options: .withoutOverwriting)
    }
    let space = DiagnosticSpaceGuard(defaults: prefs, defaultRoot: root) {
        mode == "low" ? 1 : 4_000_000_000
    }
    let trace = InputIncidentTrace(secureInput: { false }, destination: dir,
        initiallyEnabled: option.enabled, diskSpace: space, persistentOwnership: option.persistent)
    let journal = DiagnosticCriticalJournal(directory: dir, space: space)
    OperationalDiagnostics.shared.installJournal(journal)
    trace.start()
    trace.observeStorage({})
    if mode == "low" || mode == "suspended" {
        journal.record(.posix(.probeTimeout, ETIMEDOUT))
        usleep(1_300_000)
        trace.flush()
        check(space.blocksWrites && !exists(parent) && !trace.enabled, "suspension forbids automatic writes")
        check(journal.status().writtenBytes == 0, "no writes during suspension")
        break
    }
    if mode == "idle" {
        waitFor { exists(lane) }
        usleep(1_200_000)
        check(journal.status().writeFailures == 0 && journal.status().writtenBytes == 0, "idle timer")
        check(!exists(shared) && OperationalDiagnostics.shared.snapshot().entries.isEmpty, "idle with collection off")
    } else {
        journal.record(.posix(.probeTimeout, ETIMEDOUT))
        journal.record(.policy(.permissionRestored, 1))
        waitFor { journal.status().writtenBytes > 0 && journal.status().pendingErrors == 0 }
        let events = try readEvents(lane)
        check(events.map { $0.failure.stage } == [.probeTimeout, .permissionRestored], "ordered writes")
        check(events.map { $0.sequence } == [1, 2] && events[0].run == events[1].run, "one pair")
        if mode == "legacy" { check(try Data(contentsOf: fixture) == saved, "legacy bytes preserved") }
        if mode == "enabled" {
            trace.flush()
            var health: DiagnosticStorageHealth?
            trace.storageHealth { health = $0 }
            trace.flush()
            check(health?.readiness.ready == true && health?.activeIssues.isEmpty == true, "detail prepared")
            check(permissions(shared) == 0o700, "private shared directory")
        }
        if !option.enabled { check(!exists(shared), "no detail storage") }
        check(journal.status().writeFailures == 0 && journal.status().droppedErrors == 0, "no missed writes")
        print("ordered 21 25, count \(events.count)")
    }
    check(trace.enabled == option.enabled, "collection preference")
    for url in [parent, dir, lane] { check(permissions(url) == 0o700, "private directory") }
    var quit: DiagnosticQuitState?
    trace.prepareForQuit { quit = $0 }
    trace.flush()
    check(quit?.hasPending == false, "no pending writes at quit")
    check(try readEvents(lane).count == (mode == "idle" ? 0 : 2), "no duplicate on quit")
case "pending":
    let space = DiagnosticSpaceGuard(defaults: prefs, defaultRoot: root) { 4_000_000_000 }
    let journal = DiagnosticCriticalJournal(directory: dir, space: space)
    journal.record(.posix(.probeTimeout, ETIMEDOUT))
    waitFor { journal.status().writtenBytes > 0 && journal.status().pendingErrors == 0 }
    try fm.moveItem(at: parent, to: other)
    try create(parent)
    journal.record(.policy(.permissionRestored, 1))
    waitFor { journal.status().writeFailures > 0 }
    check(!journal.flush(timeout: 1, retryNow: true), "unsafe retry rejected")
    let events = try readEvents(other.appendingPathComponent("InputIncidents-v1/" + lane.lastPathComponent))
    check(events.map { $0.failure.stage } == [.probeTimeout] && !exists(dir), "no redirected write")
    check(journal.status().pendingErrors == 1 && journal.status().droppedErrors == 0, "pending event preserved")
case "explicit":
    for flag in ["--preserve-input-incidents", "--diagnose-input-incidents"] {
        let custom = InputIncidentPreferences.launch(arguments: ["HanQ", flag, dir.path],
                                                     defaults: prefs, applicationSupport: support)
        check(custom.valid && custom.defaultRoot == nil, "no default creation for custom destinations")
        let space = DiagnosticSpaceGuard(defaults: prefs, defaultRoot: custom.defaultRoot) { 4_000_000_000 }
        let journal = DiagnosticCriticalJournal(directory: custom.directory, space: space)
        journal.record(.posix(.probeTimeout, ETIMEDOUT))
        _ = journal.flush(timeout: 2)
        check(!exists(parent) && journal.status().pendingErrors == 1, "custom parent not created")
    }
case "race":
    DispatchQueue.concurrentPerform(iterations: 12) { i in
        let independent = DiagnosticDefaultRoot(applicationSupport: support)
        let fd = try! (i.isMultiple(of: 2) ? root : independent)
            .openDirectory(i.isMultiple(of: 3) ? shared : lane, create: true)
        close(fd)
    }
    for url in [parent, dir, lane, shared] { check(permissions(url) == 0o700, "racing creators") }
case "symlink", "ancestor", "lane-link":
    try create(other)
    let replaced: URL
    if mode == "ancestor" {
        try fm.moveItem(at: support, to: base.appendingPathComponent("original"))
        replaced = support
    } else if mode == "lane-link" {
        try create(parent)
        try create(dir)
        replaced = lane
    } else { replaced = parent }
    try fm.createSymbolicLink(at: replaced, withDestinationURL: other)
    expectClosed(root, lane)
    check(try fm.contentsOfDirectory(atPath: other.path).isEmpty, "no link traversal")
case "replaced":
    close(try root.openDirectory(lane, create: true))
    try fm.moveItem(at: parent, to: other)
    expectClosed(root, shared)
    check(!exists(parent), "no recreation after removal")
    try create(parent)
    expectClosed(root, shared)
    check(!exists(dir), "no writing to a replacement")
case "public":
    try create(parent)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
    expectClosed(root, lane)
    check(permissions(parent) == 0o755 && !exists(dir), "no permission changes")
case "file":
    try saved.write(to: parent, options: .withoutOverwriting)
    expectClosed(root, lane)
    check(try Data(contentsOf: parent) == saved, "no replacement of files")
case "missing-support", "readonly":
    expectClosed(root, lane, create: mode != "readonly")
    expectClosed(root, other)
    check(!exists(parent) && !exists(other) && exists(support) == (mode != "missing-support"), "bounded creation")
default:
    check(false, "unknown mode")
}
print("PASS \(mode)")
