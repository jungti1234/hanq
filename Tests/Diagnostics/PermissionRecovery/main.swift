import Foundation
import Darwin

// The CLI only supplies answers to observePermission. Never launch a helper,
// request permission, or read an installed app's settings or diagnostic files.
final class Preferences: UserDefaults {
    var values = [String: Bool]()
    override func bool(forKey key: String) -> Bool { values[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

let mode = CommandLine.arguments[1]
func check(_ ok: @autoclosure () throws -> Bool, _ message: String) {
    if (try? ok()) != true { fputs("FAIL \(mode) \(message)\n", stderr); exit(1) }
}
let fm = FileManager.default
let base = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
    .appendingPathComponent("permission-" + mode, isDirectory: true)
let support = base.appendingPathComponent("Application Support", isDirectory: true)
let prefs = Preferences()
prefs.set(mode == "suspended", forKey: DiagnosticSpaceGuard.accessKey)
prefs.set(mode == "enabled", forKey: InputIncidentPreferences.key)
try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
try fm.createDirectory(at: support, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
let options = InputIncidentPreferences.launch(arguments: CommandLine.arguments, defaults: prefs, applicationSupport: support)
check(options.valid && options.enabled == (mode == "enabled"), "isolated settings")
let space = DiagnosticSpaceGuard(defaults: prefs, defaultRoot: options.defaultRoot) { 4_000_000_000 }
_ = space.launch(options.enabled)
let journal = DiagnosticCriticalJournal(directory: options.directory, space: space)
let diagnostics = OperationalDiagnostics(sink: { _ in check(false, "observation logged as error") })
diagnostics.installJournal(journal)
let launch = OperationalFailure.policy(.permissionUnavailable, 2)
let grant = OperationalFailure.policy(.permissionRestored, 2)
let retry = OperationalFailure.policy(.permissionRestored, 1)

func saved(_ expected: [OperationalFailure]) throws -> [(String, Data)] {
    // Wait only in this reader. Production must not need a flush to save either event.
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while journal.status().pendingObservations > 0 && ProcessInfo.processInfo.systemUptime < deadline {
        usleep(10_000)
    }
    let status = journal.status()
    check(status.pendingObservations == 0 && status.writeFailures == 0 && status.droppedObservations == 0, "writer")
    let fd = open(options.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    check(fd >= 0, "diagnostic folder")
    defer { close(fd) }
    let files = try DiagnosticCriticalJournal.readFiles(fd)
    let events = files.flatMap { file -> [DiagnosticCriticalJournal.Event] in
        let decoded = DiagnosticCriticalJournal.decode(file.1)
        check(decoded?.incomplete == 0, "complete records")
        return decoded!.events
    }.sorted { $0.sequence < $1.sequence }
    check(events.map(\.failure) == expected, "saved order")
    check(events.allSatisfy { $0.run == events.first?.run && $0.context == nil && $0.valid }, "minimal record")
    check(events.map(\.sequence) == Array(1...expected.count), "sequence")
    check(events.allSatisfy { $0.milliseconds > 0 }, "timestamps")
    return files
}

func preview(_ files: [(String, Data)], expected: [OperationalFailure]) throws {
    // Snapshot owns only these copies.
    let directory = base.appendingPathComponent("preview")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    for (name, data) in files {
        try data.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
    }
    let review = try DiagnosticReviewSnapshot(directory: directory)
    let env = DiagnosticReviewEnvironment(appVersion: "test", build: "test", macOSVersion: "test",
        modelIdentifier: nil, keyboardLayout: .unknownOrOther, koreanKeyEnabled: false, hanjaKeyEnabled: false,
        hudEnabled: false, capsLockSwitchEnabled: nil, loginItemState: .unknown, diagnosticsEnabled: options.enabled,
        inputMonitoringEnabled: false, cachedAccessibilityPermission: false, updateRestricted: false)
    let output = try review.files(selected: [], environment: env)
    var text = ""
    for (name, bytes) in files {
        guard let file = output.first(where: { $0.path.hasSuffix(name) }) else { check(false, "missing export"); return }
        check(try file.data == bytes, "export preserves original bytes")
        text += file.readableText
    }
    for (event, label) in [(launch, "권한 문제로 한Q 재실행"), (grant, "재실행 후 손쉬운 사용 권한 회복")] {
        check(text.components(separatedBy: label).count - 1 == expected.filter { $0 == event }.count, label)
    }
}

let recovery = PermissionRecovery(diagnostics: diagnostics)
var expected = [OperationalFailure]()
switch mode {
case "ordinary", "similar-flag":
    [false, true, false, true].forEach(recovery.observePermission)
case "retry":
    // The existing probe retry must not be shown as reauthorization.
    journal.record(retry)
    check(journal.flush(timeout: 5), "comparison fixture")
    try preview(saved([retry]), expected: [retry])
case "already-allowed":
    [true, true].forEach(recovery.observePermission)
    expected = [launch]
case "waiting":
    [false, false].forEach(recovery.observePermission)
    expected = [launch]
case "restored", "enabled", "concurrent", "suspended":
    [false, false].forEach(recovery.observePermission)
    if mode != "suspended" { _ = try saved([launch]) }
    if mode == "concurrent" {
        DispatchQueue.concurrentPerform(iterations: 64) { _ in recovery.observePermission(true) }
    } else {
        [true, true].forEach(recovery.observePermission)
    }
    [false, true].forEach(recovery.observePermission)
    expected = [launch, grant]
default: fatalError("unknown test")
}
let entries = diagnostics.snapshot().entries
check(entries.map(\.failure) == expected && entries.allSatisfy { $0.count == 1 }, "once per recovery process")
if mode == "suspended" {
    check(space.blocksAdmission && !fm.fileExists(atPath: options.directory.path), "storage remains paused")
    check(journal.status().pendingObservations == 0 && journal.status().writtenBytes == 0, "no suspended writes")
} else if !expected.isEmpty {
    try preview(saved(expected), expected: expected)
} else if mode != "retry" {
    check(journal.status().writtenBytes == 0, "no recovery events")
}
print("PASS permission diagnostics \(mode) observations=\(expected.count)")
