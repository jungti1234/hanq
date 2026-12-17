import Foundation
import Darwin

var checks = 0
func check(_ condition: @autoclosure () throws -> Bool, _ title: String) {
    checks += 1
    if (try? condition()) != true { fputs("FAIL: \(title)\n", stderr); exit(1) }
}
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("hanq-review-tests-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? fm.removeItem(at: root) }
let live = root.appendingPathComponent("live")
let store = DiagnosticSharedStore(directory: live, preserve: true)
let run = UUID().uuidString
func capture(_ id: Int, _ phase: Int, runID: String? = nil, trigger: Int? = nil) throws -> Data {
    let cause = trigger ?? (id == 6 ? 2 : 1)
    let frames: [[String: Any]] = [
        ["kind": 1, "category": 0, "durationMicros": 700, "event": 998877, "eventEvidence": ["keyClass": 2, "timestampMicros": 123456789], "text": "SECRET_INPUT", "workEvidence": ["cpuState": 1, "cpuMicros": 90]],
        ["kind": 11, "category": 0, "controlEvidence": ["runtime": 3, "incomingFlags": 7]],
        ["kind": 6, "category": 1], ["kind": 6, "category": 5],
        ["kind": 7, "category": 8], ["kind": 10, "edge": 2, "sourceEvidence": ["selected": 1, "confirmed": 1, "target": 6]], ["kind": 8, "category": 10], ["kind": 8, "category": 999],
        ["kind": 1, "workEvidence": ["cpuState": 3]],
        ["kind": 2, "category": 2, "durationMicros": 95000], ["kind": 999, "text": "SECRET_UNKNOWN"]]
    let object: [String: Any] = ["schema": 1, "build": "296", "runID": runID ?? run,
        "incident": id, "phase": phase, "trigger": cause,
        "frames": frames, "discardedOldFrames": 4,
        "clipboard": "SECRET_CLIPBOARD", "password": "SECRET_PASSWORD", "path": "/SECRET/PATH",
        "capturePreservation": ["postOmittedFrames": 2, "postMetadataLimited": phase == 1, "endedOnShutdown": phase == 1, "requests": [["trigger": cause, "detail": cause == 6 ? 1 : 0]]],
        "observationDelivery": ["overflow": ["1": 3], "coalesced": ["1": 5], "omitted": ["1": 7]]]
    return try JSONSerialization.data(withJSONObject: object)
}

// Exercise presentation independently of the archive decoder with partial
// and invalid fields that must never appear verbatim in a user preview.
func project(_ object: [String: Any]) throws -> DiagnosticReviewDocument {
    let frames = object["frames"] as! [[String: Any]]
    return try DiagnosticReviewSnapshot.capture(object, phase: 0) { visit in
        for frame in frames { try visit(frame) }
    }
}
let synthetic = try JSONSerialization.jsonObject(with: capture(7,0)) as! [String:Any]
let projection = try project(synthetic)
func savePair(_ id: Int, trigger: Int? = nil, runID: String = run, phases: [Int] = [0,1], at: Int64? = nil) throws {
    for phase in phases {
        var value = try JSONSerialization.jsonObject(with: capture(id,phase,runID:runID,trigger:trigger)) as! [String:Any]
        value.removeValue(forKey:"frames")
        let json = try JSONDecoder().decode(DiagnosticJSON.self, from:JSONSerialization.data(withJSONObject:value))
        let frame = InputIncidentTrace.Frame(sequence:id*2+phase, milliseconds:id*100, lane:.main, kind:.sourceBoundary,
            event:0, edge:0, category:8, inputOrigin:0, consumed:false, durationMicros:0, count:0, selected:false, field:0,
            decisionTiming:nil, observationTiming:nil)
        let packet = try DiagnosticPackedFrame(frame)
        check(store.submit(.init(metadata:json,frames:[packet],run:runID,incident:id,phase:phase,
            trigger:value["trigger"] as! Int,milliseconds:at ?? Int64(1_800_000_000_000+id*1_000+phase))),"shared phase saved")
    }
}
func takeSnapshot(_ url:URL) throws -> DiagnosticReviewSnapshot {
    try fm.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    try store.copySnapshot(into:url)
    return try DiagnosticReviewSnapshot(directory:url)
}
for id in 1...7 {try savePair(id)}
let snapshotURL = root.appendingPathComponent("snapshot")
let snapshot = try takeSnapshot(snapshotURL)
check(snapshot.incidents.count == 7, "full list is not limited to five visible rows")
check(snapshot.incidents.first?.number == 7, "latest first")
check(snapshot.incidents.allSatisfy(\.complete), "pre and post group into one incident")
check(snapshot.incidents.filter { !$0.manual }.count == 1, "automatic and manual are labeled by trigger")
let environment = DiagnosticReviewEnvironment(
    appVersion: "0.3.1-beta.1", build: "306", macOSVersion: "15.7.9", modelIdentifier: "Mac14,7", keyboardLayout: .twoSet,
    koreanKeyEnabled: true, hanjaKeyEnabled: true, hudEnabled: true, capsLockSwitchEnabled: true, loginItemState: .enabled,
    diagnosticsEnabled: true, inputMonitoringEnabled: true, cachedAccessibilityPermission: true, updateRestricted: false)
let selection = Set([snapshot.incidents[0].id])
let files = try snapshot.files(selected: selection, environment: environment)
check(files.contains{$0.path == "selection-manifest.json"}, "shared selection carries its dependency manifest")
check(files.contains { $0.path == "environment.json" }, "environment is unconditional")
func originals(_ files: [DiagnosticReviewFile]) -> [DiagnosticReviewFile] {
    files.filter { DiagnosticSharedStore.validName($0.path) && !$0.sharedDependency }
}
let rawFiles = originals(files)
check(rawFiles.count == 2, "whole original pre and post pair included")
let text = projection.readableText + files.map(\.readableText).joined()
check(text.contains("부가 정보 제한") && text.contains("일부 관측 세부 정보, 상태 기준값, 앱 정보 또는 누적 통계"), "post metadata warning survives review")
for secret in ["SECRET_INPUT", "SECRET_CLIPBOARD", "SECRET_PASSWORD", "SECRET_UNKNOWN", "SECRET/PATH", "keyClass", "timestampMicros", "incomingFlags", "998877", "123456789"] {
    check(!text.contains(secret), "preview does not display arbitrary strings or raw event metadata: \(secret)")
}
let before = rawFiles.first { $0.path == snapshot.incidents[0].originals[0]!.filename }!
for file in rawFiles {
    check(try file.data == Data(contentsOf: store.directory.appendingPathComponent(file.path)), "selected logs match their originals")
}
let storage = files.first { $0.path == "shared-storage-status.json" }!
check(try storage.data == Data(contentsOf: snapshotURL.appendingPathComponent(storage.path)), "current status bytes")
let expanded = try DiagnosticArchiveReader.expand(before.path, in:snapshotURL)
check(expanded.header.runID == run && expanded.frames.count == 1, "raw run identity and frames survive")
let metadata = try JSONSerialization.jsonObject(with: JSONEncoder().encode(expanded.metadata)) as! [String:Any]
check(metadata["clipboard"] as? String == "SECRET_CLIPBOARD", "sentinel stays in the unmodified test payload only")
check(before.readableText == before.previewDocument?.readableText, "screen interpretation stays separate from original bytes")
for phrase in ["전환 대기 기한 초과", "보정 시작", "허용 상태 관측", "95000µs", "자리 부족", "반복 관측 묶음", "후보와 본문 불일치", "해석하지 못한 판단 사유", "두벌식", "시스템 키보드 배열", "스레드 변경 관측 수　1"] {
    check(projection.readableText.contains(phrase), "readable fixed-label interpretation: \(phrase)")
}
let exportedSummary = String(data: try files.first!.data, encoding: .utf8)!
check(exportedSummary == files.first!.readableText, "summary preview and exported text match exactly")
check(files.first!.readableText.contains("기록 수　1건")
      && files.first!.readableText.contains("발생 전·후 모두 있음"), "summary preview provides selection and complete-pair information")
check(!exportedSummary.contains("incident-") && !exportedSummary.contains("합산하지"), "summary keeps only selected-record facts")
let environmentObject = try JSONSerialization.jsonObject(with: files[1].data) as! [String: Any]
check(environmentObject["sections"] == nil && environmentObject["formatVersion"] == nil && environmentObject["title"] == nil,
      "environment exports data values rather than a serialized preview document")
check(environmentObject["koreanKeyEnabled"] as? Bool == true && environmentObject["build"] as? String == "306"
      && environmentObject["keyboardLayout"] as? String == "twoSet", "environment preserves typed booleans, identifiers and layout classification")
check(environmentObject["collectedAt"] is String && files[1].readableText.contains("수집 시각"), "environment collection time is a real value rather than a repeated disclaimer")
for phrase in ["검토창을 연 시점", "항상 포함", "관측 결과만으로", "시각 중첩과 CPU", "선택한 기록의 결과 아님", "검토 시점"] {
    check(!files.map(\.readableText).joined().contains(phrase), "fixed boilerplate removed from previews: \(phrase)")
}
let unknownEnvironment = DiagnosticReviewEnvironment(
    appVersion: "test", build: "306", macOSVersion: "15.7.9", modelIdentifier: nil, keyboardLayout: .unknownOrOther,
    koreanKeyEnabled: false, hanjaKeyEnabled: true, hudEnabled: false, capsLockSwitchEnabled: nil, loginItemState: .requiresApproval,
    diagnosticsEnabled: false, inputMonitoringEnabled: false, cachedAccessibilityPermission: false, updateRestricted: true)
let unknownEnvironmentFile = try DiagnosticReviewFile(environment: unknownEnvironment)
check(unknownEnvironmentFile.readableText.contains("한영키 설정　꺼짐") && unknownEnvironmentFile.readableText.contains("Caps Lock 전환　미확인")
      && unknownEnvironmentFile.readableText.contains("로그인 자동 실행　승인 필요"), "environment preview changes with observed values and preserves unknown/approval states")
check(storage.readableText.contains("저장과 중복 제거") && storage.readableText.contains("완료 · 대기 바이트"), "actual shared writer state shown")
let two = try snapshot.files(selected: Set(snapshot.incidents.prefix(2).map(\.id)), environment: environment)
check(originals(two).count == 4, "multi-select preserves both complete pairs")
let five = try snapshot.files(selected: Set(snapshot.incidents.prefix(5).map(\.id)), environment: environment)
check(originals(five).count == 10, "five incidents include ten pre/post files and all mandatory documents")
check(five.first!.readableText.contains("기록 수　5건"), "pre/post pairs count as five incidents")
check(try originals(five).allSatisfy { file in
    try Data(contentsOf: snapshotURL.appendingPathComponent(file.path)) == file.data
}, "all five selected pairs retain original bytes")
check(try originals(snapshot.files(selected: Set(snapshot.incidents.suffix(5).map(\.id)), environment: environment)).count == 10, "older incidents beyond the first five remain selectable")
do {
    _ = try snapshot.files(selected: Set(snapshot.incidents.prefix(6).map(\.id)), environment: environment)
    check(false, "six incidents rejected")
} catch DiagnosticReviewError.tooManySelections { check(true, "six incidents rejected by count") }
do { _ = try snapshot.files(selected: [], environment: environment); check(false, "empty selection rejected") } catch { check(true, "empty selection rejected") }
do { _ = try snapshot.files(selected: ["absent"], environment: environment); check(false, "unknown selection rejected") } catch { check(true, "unknown selection rejected") }

try savePair(8, phases:[0])
let archive = try DiagnosticReviewArchive(files: files)
let original = try Data(contentsOf: archive.url)
check(original.count == archive.bytes && archive.sourceBytes == files.reduce(0) { $0 + $1.bytes }, "actual compressed and source sizes")
let output = root.appendingPathComponent("selected.zip")
try archive.save(to: output)
check(try Data(contentsOf: output) == original, "saved ZIP exactly matches reviewed ZIP")
let extracted = root.appendingPathComponent("extracted")
let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); unzip.arguments = ["-x", "-k", output.path, extracted.path]
try unzip.run(); unzip.waitUntilExit(); check(unzip.terminationStatus == 0, "actual ZIP extracts")
for file in files {
    check(try Data(contentsOf: extracted.appendingPathComponent("HanQ-Diagnostics").appendingPathComponent(file.path)) == file.data, "all reviewed file bytes match extraction")
}
let extractedNames = try fm.subpathsOfDirectory(atPath: extracted.path)
check(!extractedNames.contains { $0.contains("review-dates") || $0.contains("ownership") || $0.contains("사건-02") }, "only selected shareable files are archived")
let sentinel = root.appendingPathComponent("sentinel"); try Data("preserved".utf8).write(to: sentinel)
let symlinkURL = root.appendingPathComponent("link.zip"); try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: sentinel)
try archive.save(to: symlinkURL)
check(try String(contentsOf: sentinel, encoding: .utf8) == "preserved", "publication does not follow destination symlink")
check(try Data(contentsOf: symlinkURL) == original, "publication replaces link with reviewed ZIP")
do { try archive.save(to: root.appendingPathComponent("missing/fail.zip")); check(false, "invalid destination fails") } catch { check(true, "invalid destination fails") }
check(try Data(contentsOf: output) == original, "failed save preserves existing export")
var damaged = original; damaged[0] ^= 1; try damaged.write(to: archive.url)
do { try archive.save(to: output); check(false, "same-size tamper rejected") } catch { check(true, "same-size tamper rejected") }
check(try Data(contentsOf: output) == original, "tamper failure preserves destination")
check(!((try fm.contentsOfDirectory(atPath: root.path)).contains { $0.hasPrefix(".HanQ-Review-") }), "failed publication cleans temporary copies")

// Different runs can reuse incident numbers; an absent phase is explicitly visible.
let otherRun = UUID().uuidString
try savePair(42,runID:run,phases:[0],at:1_800_000_120_000)
try savePair(42,runID:otherRun,phases:[0],at:1_800_000_121_000)
let secondRun = root.appendingPathComponent("other-run")
let other = try takeSnapshot(secondRun)
let partial = other.incidents.filter { $0.number == 42 }
check(partial.count == 2 && partial.allSatisfy { !$0.complete }, "run identity separates incomplete captures")
check(partial[0].savedAt! > partial[1].savedAt!, "capture header timestamps order the records")
let incompleteFiles = try other.files(selected:Set(partial.map(\.id)), environment:environment)
check(incompleteFiles.first!.readableText.contains("발생 후 기록 없음"), "missing phase identified")
let invalid = partial.first!.originals[0]!.url
try Data("{}".utf8).write(to:invalid)
do { _ = try DiagnosticReviewSnapshot(directory: secondRun); check(false, "invalid capture fails visibly") } catch { check(true, "invalid capture fails visibly") }
check(fm.fileExists(atPath: live.path), "review never deletes live store")
try savePair(9,trigger:6,at:1_800_000_125_000)
let recovery = try takeSnapshot(root.appendingPathComponent("recovery-review"))
let recoveryFiles = try recovery.files(selected: [recovery.incidents.first!.id], environment: environment)
check(recoveryFiles.contains { $0.readableText.contains("최초 보정 감지 사유　영문 결과 불일치") }, "first detector reason survives readable projection")
do {
    _ = try DiagnosticReviewArchive(files: [DiagnosticReviewFile("../outside.json", "bad", original: Data(), preview: environment.preview)])
    check(false, "unsafe export path rejected")
} catch { check(true, "unsafe export path rejected") }

func projected(_ frames: [[String:Any]]) throws -> DiagnosticReviewDocument {
    try project(["frames":frames])
}
let startedRead = try projected([["kind": 2, "category": 1, "durationMicros": 0]])
check(startedRead.readableText.contains("최대 접근성 조회 시간　미측정"), "unfinished AX read is not reported as a completed zero-duration lookup")
let invalidClock = try projected([
    ["kind": 1, "durationMicros": 0, "workEvidence": ["clockValid": false, "cpuState": 5]],
    ["kind": 2, "category": 2, "durationMicros": 0, "workEvidence": ["clockValid": false, "cpuState": 5]]])
check(invalidClock.readableText.contains("최대 입력 처리 시간　미측정") && invalidClock.readableText.contains("최대 접근성 조회 시간　미측정"), "invalid wall clock is not displayed as zero duration")
let zeroRead = try projected([["kind": 2, "category": 2, "durationMicros": 0]])
check(zeroRead.readableText.contains("최대 접근성 조회 시간　0µs"), "completed zero-duration legacy lookup remains a valid measurement")
let queued = try projected([["kind": 6, "category": 8], ["kind": 7, "category": 2], ["kind": 10, "edge": 7]])
for label in ["후속 입력 임시 보관", "후속 입력 대기열 보관", "영문 소스에서 관측 생략"] {
    check(queued.readableText.contains(label), "existing fixed state is not silently omitted: \(label)")
}
print("PASS: diagnostic review \(checks) checks (selection, original bytes, parsed preview, ZIP integrity, failure preservation)")
