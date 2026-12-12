import Foundation
import CoreFoundation
import CryptoKit
import Darwin

/// Screen-only models cannot be serialized into replacement diagnostic files.
struct DiagnosticReviewField: Equatable {
    let label: String
    let value: String
}

struct DiagnosticReviewSection {
    let title: String
    let fields: [DiagnosticReviewField]
}

struct DiagnosticReviewDocument {
    let title: String
    let sections: [DiagnosticReviewSection]
    var exportWarnings:[String]
    init(_ title: String, _ sections: [DiagnosticReviewSection],exportWarnings:[String]=[]) {
        self.title = title; self.sections = sections;self.exportWarnings=exportWarnings
    }
    var readableText: String {
        ([title] + sections.map { section in
            section.title + "\n" + section.fields.map { "\($0.label)　\($0.value)" }.joined(separator: "\n")
        }).joined(separator: "\n\n")
    }
}

/// Supplemental current environment values, separate from the original logs
/// and from the Korean labels used to display them.
struct DiagnosticReviewEnvironment: Codable {
    enum KeyboardLayout: String, Codable, CaseIterable {
        case twoSet, threeSet, threeSet390, gongjinRoman, hancomRoman, unknownOrOther
        var title: String {
            switch self {
            case .twoSet: return "두벌식"
            case .threeSet: return "세벌식"
            case .threeSet390: return "세벌식 390"
            case .gongjinRoman: return "공진청 로마자"
            case .hancomRoman: return "한컴 로마자"
            case .unknownOrOther: return "지원 한국어 자판 이외 또는 미확인"
            }
        }
    }
    enum LoginItemState: String, Codable {
        case enabled, requiresApproval, notRegistered, unknown
        var title: String {
            switch self {
            case .enabled: return "켜짐"
            case .requiresApproval: return "승인 필요"
            case .notRegistered: return "꺼짐"
            case .unknown: return "미확인"
            }
        }
    }
    var schema = 1
    var collectedAt = Date()
    let appVersion: String
    let build: String
    let macOSVersion: String
    let modelIdentifier: String?
    let keyboardLayout: KeyboardLayout
    let koreanKeyEnabled: Bool
    let hanjaKeyEnabled: Bool
    let hudEnabled: Bool
    let capsLockSwitchEnabled: Bool?
    let loginItemState: LoginItemState
    let diagnosticsEnabled: Bool
    let inputMonitoringEnabled: Bool
    let cachedAccessibilityPermission: Bool
    let updateRestricted: Bool

    var preview: DiagnosticReviewDocument {
        func onOff(_ value: Bool) -> String { value ? "켜짐" : "꺼짐" }
        let date = DateFormatter(); date.locale = Locale(identifier: "ko_KR"); date.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return DiagnosticReviewDocument("환경 정보", [
            .init(title: "앱 및 시스템", fields: [
                .init(label: "수집 시각", value: date.string(from: collectedAt)),
                .init(label: "한Q 버전", value: appVersion), .init(label: "빌드 번호", value: build),
                .init(label: "macOS 버전", value: macOSVersion), .init(label: "Mac 모델", value: modelIdentifier ?? "미확인"),
                .init(label: "현재 한국어 자판", value: keyboardLayout.title)]),
            .init(title: "기능 설정", fields: [
                .init(label: "한영키 설정", value: onOff(koreanKeyEnabled)), .init(label: "한자키 설정", value: onOff(hanjaKeyEnabled)),
                .init(label: "HUD 설정", value: onOff(hudEnabled)), .init(label: "Caps Lock 전환", value: capsLockSwitchEnabled.map(onOff) ?? "미확인"),
                .init(label: "로그인 자동 실행", value: loginItemState.title)]),
            .init(title: "실행 상태", fields: [
                .init(label: "진단 수집", value: onOff(diagnosticsEnabled)), .init(label: "입력 감시", value: onOff(inputMonitoringEnabled)),
                .init(label: "캐시된 손쉬운 사용 권한", value: cachedAccessibilityPermission ? "허용 상태" : "비허용 상태"),
                .init(label: "업데이트 정책 제한", value: onOff(updateRestricted))])])
    }
}

struct DiagnosticReviewFile {
    // ZIP membership is independent from the presentation of its dependencies.
    var sharedDependency = false
    var archiveOnly = false
    let path: String
    let title: String
    private let inlineData: Data?
    private let source: DiagnosticReviewSource?
    var bytes:Int {source?.bytes ?? inlineData!.count}
    // Explicit readers may materialize one file; ZIP uses bounded copying.
    var data:Data {get throws{if let source{return try source.read()};return inlineData!}}
    let previewDocument: DiagnosticReviewDocument?
    var readableText: String {
        if let previewDocument { return previewDocument.readableText }
        if path.hasSuffix(".txt"),let inlineData { return String(data: inlineData, encoding: .utf8) ?? "내용을 읽을 수 없습니다." }
        return "이 형식의 내용을 표시할 수 없습니다."
    }
    init(environment: DiagnosticReviewEnvironment) throws {
        path = "environment.json"; title = "환경 정보"
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(environment);inlineData=data;source=nil
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        previewDocument = try decoder.decode(DiagnosticReviewEnvironment.self, from: data).preview
    }
    /// Interpretation is for the screen only. Never re-encode original logs.
    init(_ path: String, _ title: String, original: Data, preview: DiagnosticReviewDocument) {
        self.path = path; self.title = title; inlineData = original;source=nil;previewDocument = preview
    }
    fileprivate init(_ path:String,_ title:String,source:DiagnosticReviewSource,preview:DiagnosticReviewDocument,sharedDependency:Bool=false) {
        self.path=path;self.title=title;self.source=source;inlineData=nil;previewDocument=preview
        self.sharedDependency=sharedDependency
    }
    func copy(to url:URL,request:DiagnosticSnapshotRequest)throws {
        if let source{try source.copy(to:url,request:request)}
        else{try inlineData!.write(to:url,options:.withoutOverwriting);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)}
    }
    init(summary: DiagnosticReviewDocument) {
        path = "summary.txt"; title = "요약"; inlineData = Data(summary.readableText.utf8);source=nil;previewDocument = summary
    }
}

fileprivate final class DiagnosticReviewDirectory {
    let url:URL
    var owned=false
    init(_ url:URL){self.url=url}
    deinit{if owned{try? FileManager.default.removeItem(at:url)}}
}

// Inventory exactly the original files included in this ZIP, including app
// metadata in shared dependencies and standalone compact journal records.
final class DiagnosticReviewApplications {
    struct Entry:Codable {let run:String,application:DiagnosticApplicationRecord}
    private var entries:[String:Entry]=[:]
    private(set) var incomplete=false
    func markIncomplete(){incomplete=true}
    var sorted:[Entry]{entries.keys.sorted().compactMap{entries[$0]}}
    var isEmpty:Bool{entries.isEmpty && !incomplete}
    func include(_ run:String,_ snapshot:DiagnosticApplicationSnapshot) {
        guard snapshot.valid else{incomplete=true;return}
        for record in snapshot.records {
            let key=run+":"+String(record.id)
            if let prior=entries[key],prior.application != record{incomplete=true;continue}
            guard entries[key] != nil || entries.count<4096 else{incomplete=true;continue}
            entries[key]=Entry(run:run,application:record)
        }
    }
    func merge(_ other:DiagnosticReviewApplications){
        for entry in other.sorted{include(entry.run,.init(records:[entry.application],unavailableReferences:[]))}
        incomplete = incomplete || other.incomplete
    }
    func root(_ run:String,_ value:Any?) {
        guard let value else{return}
        guard let snapshot=DiagnosticApplicationSnapshot.parse(value) else{incomplete=true;return}
        include(run,snapshot)
    }
    func payload(_ header:DiagnosticArchiveReader.Header,_ payload:DiagnosticArchiveReader.Payload) {
        for change in payload.changes {
            guard change.path.isEmpty || change.path.first=="applicationInfo" else{continue}
            guard let value=change.value else{continue}
            let object=try? JSONSerialization.jsonObject(with:JSONEncoder().encode(value),options:[.fragmentsAllowed])
            if change.path.isEmpty{root(header.runID,(object as? [String:Any])?["applicationInfo"])}
            else if change.path==["applicationInfo"]{root(header.runID,object)}
            else if change.path==["applicationInfo","records"] {
                guard let data=try? JSONEncoder().encode(value),let records=try? JSONDecoder().decode([DiagnosticApplicationRecord].self,from:data) else{incomplete=true;continue}
                include(header.runID,.init(records:records,unavailableReferences:[]))
            }
        }
    }
    var document:DiagnosticReviewDocument {
        var sections=[DiagnosticReviewSection(title:"포함 범위",fields:[.init(label:"내용",value:"선택한 기록, 함께 첨부되는 공유 자료와 사건 기록에 아래 앱 정보가 포함됩니다. 입력 원문·창 제목·문서 경로·URL은 수집하지 않습니다.")])]
        if incomplete{sections.append(.init(title:"확인하지 못한 정보",fields:[.init(label:"안내",value:"일부 원본의 앱 정보를 모두 해석하지 못했습니다. 해당 원본도 ZIP에 포함됩니다.")]))}
        for entry in sorted {
            let app=entry.application
            let launched=app.launchMilliseconds.map{DateFormatter.localizedString(from:Date(timeIntervalSince1970:Double($0)/1000),dateStyle:.short,timeStyle:.medium)} ?? "미확인"
            sections.append(.init(title:app.name ?? "앱 이름 미확인",fields:[
                .init(label:"앱 ID",value:app.bundleID ?? "미확인"),.init(label:"버전",value:app.version ?? "미확인"),
                .init(label:"빌드",value:app.build ?? "미확인"),.init(label:"PID",value:String(app.pid)),
                .init(label:"앱 실행 시각",value:launched),
                .init(label:"진단 실행 · 앱 참조",value:entry.run+" · "+String(app.id))]+(app.shortened ? [.init(label:"표시 제한",value:"일부 앱 정보가 길거나 제어 문자를 포함해 짧게 기록됐습니다.")]:[])))
        }
        return DiagnosticReviewDocument("포함되는 앱 정보",sections)
    }
    func file()throws->DiagnosticReviewFile {
        let data=try JSONEncoder().encode(sorted)
        return DiagnosticReviewFile("applications.json","포함되는 앱 정보",original:data,preview:document)
    }
}
fileprivate struct DiagnosticReviewSource {
    // Keep the owned snapshot alive through preview and export.
    let owner:DiagnosticReviewDirectory,url:URL,bytes:Int,digest:String
    func verify(_ request:DiagnosticSnapshotRequest)throws {
        let actual=try DiagnosticArchiveIO.scan(url,maximum:DiagnosticReviewSnapshot.maximumFileBytes,check:request.check)
        guard actual.bytes==bytes,actual.digest==digest else{throw DiagnosticReviewError.invalidCapture}
    }
    func read()throws->Data {
        let data=try DiagnosticReviewSnapshot.read(url)
        guard data.count==bytes,SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==digest else{throw DiagnosticReviewError.invalidCapture}
        return data
    }
    func copy(to destination:URL,request:DiagnosticSnapshotRequest)throws {
        try DiagnosticArchiveIO.copy(url,to:destination,bytes:bytes,digest:digest,check:request.check)
    }
}
struct DiagnosticReviewOriginal {
    fileprivate let owner:DiagnosticReviewDirectory
    let filename: String
    let url: URL
    let bytes: Int
    let digest: String
    let header: DiagnosticReviewCaptureHeader
    var shared:Bool{DiagnosticSharedStore.validName(filename)}
    fileprivate var source:DiagnosticReviewSource{.init(owner:owner,url:url,bytes:bytes,digest:digest)}
    func load() throws -> (Data, DiagnosticReviewDocument) {
        let result=try review();return (try source.read(),result.document)
    }
    func review(request:DiagnosticSnapshotRequest=DiagnosticSnapshotRequest(),applications:DiagnosticReviewApplications?=nil)throws->(document:DiagnosticReviewDocument,dependencies:[String:DiagnosticArchiveReader.FileEvidence]) {
        try source.verify(request)
        if shared {
            let selection=try DiagnosticArchiveReader.selection(filename,in:owner.url,observePayload:{applications?.payload($0,$1)})
            guard selection.header.runID==header.runID,selection.header.incident==header.incident,selection.header.phase==header.phase,selection.header.trigger==header.trigger else{throw DiagnosticReviewError.invalidCapture}
            let value=try DiagnosticReviewSnapshot.object(JSONEncoder().encode(selection.metadata))
            var dependencies:[String:DiagnosticArchiveReader.FileEvidence]=[:]
            var document=try DiagnosticReviewSnapshot.capture(value,phase:header.phase){visit in
                _ = try selection.visit(check:request.check,observe:{name,evidence in
                    guard dependencies[name].map({$0==evidence}) ?? true else{throw DiagnosticReviewError.invalidCapture}
                    dependencies[name]=evidence
                },observePayload:{applications?.payload($0,$1)}){frame in
                    // Retain typed-field validation for one frame at a time.
                    _ = try JSONDecoder().decode(InputIncidentTrace.Frame.self,from:JSONSerialization.data(withJSONObject:frame))
                    try visit(frame)
                }
            }
            guard dependencies[filename] == .init(bytes:bytes,digest:digest) else{throw DiagnosticReviewError.invalidCapture}
            document.exportWarnings=DiagnosticReviewSnapshot.coverageWarnings(value,phase:header.phase)
            return (document,dependencies)
        }
        let data=try source.read()
        guard DiagnosticReviewCaptureHeader.read(data)==header else{throw DiagnosticReviewError.invalidCapture}
        let object=try DiagnosticReviewSnapshot.object(data)
        applications?.root(header.runID ?? "legacy",object["applicationInfo"])
        guard object["frames"] is [[String:Any]] else{throw DiagnosticReviewError.invalidCapture}
        var document=try DiagnosticReviewSnapshot.capture(object,phase:header.phase)
        document.exportWarnings=DiagnosticReviewSnapshot.coverageWarnings(object,phase:header.phase)
        return (document,[:])
    }
}

struct DiagnosticReviewIncident {
    let id: String
    let number: Int
    let savedAt: Date?
    let title: String
    let manual: Bool
    let originals: [Int: DiagnosticReviewOriginal]
    var documents: [Int: DiagnosticReviewDocument] { get throws {try originals.mapValues{try $0.review().document}} }
    var complete: Bool { originals[0] != nil && originals[1] != nil }
}

enum DiagnosticReviewError: LocalizedError {
    case invalidCapture, emptySelection, tooManySelections, invalidArchive
    var errorDescription: String? {
        switch self {
        case .invalidCapture: return "진단 기록의 형식을 확인할 수 없습니다. 원본은 유지됩니다."
        case .emptySelection: return "저장할 기록을 하나 이상 선택해 주세요."
        case .tooManySelections: return "최대 5건까지 선택할 수 있습니다. 같은 사건의 전후 기록은 1건으로 계산합니다."
        case .invalidArchive: return "검토한 ZIP의 내용을 확인할 수 없습니다. 다시 준비해 주세요."
        }
    }
}

/// Owns an immutable copy from the existing serial writer. Closing the review
/// only deletes this copy, never the rotating store or investigation archives.
final class DiagnosticReviewSnapshot {
    static let selectionLimit = 5
    let directory: URL
    private let owner: DiagnosticReviewDirectory
    let incidents: [DiagnosticReviewIncident]
    let storage: DiagnosticReviewDocument
    private let storageData: Data
    private let sharedStatus:DiagnosticReviewFile?
    private let journalApplicationsByFile: [String: DiagnosticReviewApplications]
    private let criticalFiles:[DiagnosticReviewFile]
    private let storageIssueSnapshot:DiagnosticStorageIssueSnapshot?
    let pendingExport:DiagnosticPendingExport?
    var pendingIncidentIDs:Set<String>{pendingExport?.incidentIDs ?? []}
    var pendingJournalCount: Int { pendingExport?.journalFiles.values.reduce(0, +) ?? 0 }
    var pendingIncidents: [DiagnosticReviewIncident] {
        guard let pendingExport, !pendingExport.captures.isEmpty else { return [] }
        let files = Set(pendingExport.captures.map(\.file))
        return incidents.compactMap { incident in
            let originals = incident.originals.filter { files.contains($0.value.filename) }
            guard !originals.isEmpty else { return nil }
            return DiagnosticReviewIncident(id: incident.id, number: incident.number, savedAt: incident.savedAt,
                                           title: incident.title, manual: incident.manual, originals: originals)
        }
    }
    var pendingState: DiagnosticQuitState {
        let journal = pendingExport?.journalFiles ?? [:]
        let observations = journal.reduce(0) { count, entry in
            count + (entry.key.hasPrefix("critical-memory-v3-observations-") ? entry.value : 0)
        }
        return DiagnosticQuitState(detailPhases: pendingExport?.captures.count ?? 0,
                                   errors: pendingJournalCount - observations, observations: observations)
    }
    var hasPendingCopies: Bool {
        guard let pendingExport else { return false }
        return !pendingExport.captures.isEmpty || !pendingExport.journalFiles.isEmpty
    }
    private var exportWarnings:[String]=[]
    let critical:DiagnosticReviewDocument?
    var hasRecords:Bool{!incidents.isEmpty || critical != nil}
    fileprivate static let maximumFileBytes = 32 * 1024 * 1024
    init(directory: URL, request: DiagnosticSnapshotRequest=DiagnosticSnapshotRequest()) throws {
        self.directory = directory
        owner=DiagnosticReviewDirectory(directory)
        try request.check()
        let datesURL = directory.appendingPathComponent("review-dates.json")
        let dates = try JSONDecoder().decode([String: Double].self, from: Self.read(datesURL))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { file in
                try request.check()
                if DiagnosticSharedStore.validName(file.lastPathComponent){return try DiagnosticSharedStore.readHeader(file).0.role != 1}
                return file.lastPathComponent.hasPrefix("incident-") && file.pathExtension == "json"
            }
        let catalogURL=directory.appendingPathComponent("review-catalog.json")
        let catalog:DiagnosticReviewCatalog?
        if FileManager.default.fileExists(atPath:catalogURL.path) {
            let value=try JSONDecoder().decode(DiagnosticReviewCatalog.self,from:Self.read(catalogURL))
            guard value.schema==1,Set(value.files.keys)==Set(files.filter{!DiagnosticSharedStore.validName($0.lastPathComponent)}.map(\.lastPathComponent)) else{throw DiagnosticReviewError.invalidCapture}
            catalog=value
        }else{catalog=nil}
        var groups: [String: (Int, Date?, Int, [Int: DiagnosticReviewOriginal])] = [:]
        request.report(.listing,0,files.count)
        for (index,file) in files.enumerated() {
            try request.check()
            let header:DiagnosticReviewCaptureHeader,bytes:Int,digest:String
            if DiagnosticSharedStore.validName(file.lastPathComponent) {
                let (value,_)=try DiagnosticSharedStore.readHeader(file)
                header=DiagnosticReviewCaptureHeader(schema:1,trigger:value.trigger,incident:value.incident,phase:value.phase,runID:value.runID)
                let verified=try DiagnosticArchiveIO.scan(file,maximum:Self.maximumFileBytes,check:request.check)
                bytes=verified.bytes;digest=verified.digest
            }else if let entry=catalog?.files[file.lastPathComponent] {
                guard entry.header.valid,entry.bytes>=0,entry.bytes<=Self.maximumFileBytes,
                      entry.digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else{throw DiagnosticReviewError.invalidCapture}
                var info=stat()
                guard lstat(file.path,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_uid==getuid(),
                      info.st_mode&0o077==0,info.st_size==entry.bytes else{throw DiagnosticReviewError.invalidCapture}
                header=entry.header;bytes=entry.bytes;digest=entry.digest
            }else{
                // Compatibility for older snapshots: inspect one capture at a
                // time, then release its full JSON instead of retaining it.
                let data=try Self.read(file),object=try Self.object(data)
                guard let value=DiagnosticReviewCaptureHeader.read(data),object["frames"] is [[String:Any]] else{throw DiagnosticReviewError.invalidCapture}
                header=value;bytes=data.count;digest=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
            }
            let number=header.incident,phase=header.phase,trigger=header.trigger
            let run=header.runID.flatMap{UUID(uuidString:$0)?.uuidString} ?? "legacy"
            let id = run + ":\(number)"
            let seconds = dates[file.lastPathComponent] ?? (DiagnosticSharedStore.validName(file.lastPathComponent) ? (try? DiagnosticSharedStore.readHeader(file)).map{Double($0.0.milliseconds)/1000}:nil)
            let date = seconds.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            var group = groups[id] ?? (number, date, trigger, [:])
            guard group.2 == trigger, group.3[phase] == nil else { throw DiagnosticReviewError.invalidCapture }
            if phase == 0 { group.1 = date }
            group.3[phase] = DiagnosticReviewOriginal(owner:owner,filename:file.lastPathComponent,url:file,bytes:bytes,digest:digest,header:header)
            groups[id] = group
            if (index+1)%64==0 || index+1==files.count{request.report(.listing,index+1,files.count)}
        }
        incidents = groups.map { key, group in
            DiagnosticReviewIncident(id: key, number: group.0, savedAt: group.1,
                title: Self.triggerTitle(group.2), manual: group.2 == 1, originals: group.3)
        }.sorted {
            if $0.savedAt != $1.savedAt { return ($0.savedAt ?? .distantPast) > ($1.savedAt ?? .distantPast) }
            if $0.number != $1.number { return $0.number > $1.number }
            return $0.id > $1.id
        }
        let pendingURL=directory.appendingPathComponent("pending-export.json")
        let listedIncidents=incidents
        if FileManager.default.fileExists(atPath:pendingURL.path) {
            let pending=try JSONDecoder().decode(DiagnosticPendingExport.self,from:Self.read(pendingURL))
            guard pending.schema==1,pending.captures.count<=128,
                  Set(pending.captures.map(\.file)).count==pending.captures.count,
                  pending.captures.allSatisfy({ capture in
                      DiagnosticSharedStore.validName(capture.file) &&
                      listedIncidents.contains{incident in incident.id==capture.run+":"+String(capture.incident) && incident.originals[capture.phase]?.filename==capture.file}
                  }),pending.journalFiles.allSatisfy({DiagnosticCriticalJournal.exportedName($0.key) && $0.value>0}),
                  pending.unavailableSources.allSatisfy({["shared","legacy-and-journal"].contains($0)}) else{throw DiagnosticReviewError.invalidCapture}
            pendingExport=pending
        }else{pendingExport=nil}
        storageData = try Self.read(directory.appendingPathComponent("storage-status.json"))
        let status = try Self.object(storageData)
        guard Self.integer(status["schema"]) == 1, let values = status["status"] as? [String: Any] else { throw DiagnosticReviewError.invalidCapture }
        storage = Self.storageDocument(values)
        var criticalFiles:[DiagnosticReviewFile]=[],sections:[DiagnosticReviewSection]=[],notices:[String]=[]
        if let pendingExport {
            if !pendingExport.unavailableSources.isEmpty{notices.append("원래 저장소의 일부 파일을 안전하게 읽을 수 없어 포함하지 못했습니다. 메모리 사본과 읽을 수 있는 자료만 포함하며, 기존 원본은 변경하지 않았습니다.")}
        }
        let issuesURL=directory.appendingPathComponent("storage-issues.json")
        var storageIssues:DiagnosticStorageIssueSnapshot?
        if FileManager.default.fileExists(atPath:issuesURL.path) {
            let data=try Self.read(issuesURL),snapshot=try JSONDecoder().decode(DiagnosticStorageIssueSnapshot.self,from:data)
            guard snapshot.isValid else{throw DiagnosticReviewError.invalidCapture}
            storageIssues=snapshot
            let fields=snapshot.issues.isEmpty ? [DiagnosticReviewField(label:"상태",value:"확인된 저장 문제 없음")]:snapshot.issues.map{
                DiagnosticReviewField(label:$0.component.title,value:$0.cause.title+"\n"+$0.retry.message)
            }
            let section=DiagnosticReviewSection(title:"저장 재시도 상태 · 내보내기 준비 시점",fields:fields)
            criticalFiles.append(DiagnosticReviewFile("storage-issues.json","저장 재시도 상태",original:data,preview:DiagnosticReviewDocument("저장 재시도 상태",[section])))
            sections.append(section)
        }
        storageIssueSnapshot=storageIssues
        func retryAdvice(_ components:Set<DiagnosticStorageIssue.Component>)->String {
            storageIssues?.exportAdvice(for:components) ?? "이 자료만으로 자동 재시도 상태를 확인할 수 없습니다."
        }
        let criticalStatusURL=directory.appendingPathComponent("critical-storage-status.json")
        if FileManager.default.fileExists(atPath:criticalStatusURL.path) {
            let data=try Self.read(criticalStatusURL),status=try JSONDecoder().decode(DiagnosticCriticalJournal.Status.self,from:data)
            guard [status.pendingErrors,status.pendingObservations,status.droppedErrors,status.droppedObservations,status.writeFailures,status.lastErrno,status.lastPolicy,status.writtenBytes,status.rotations].allSatisfy({$0>=0}) else{throw DiagnosticReviewError.invalidCapture}
            if status.pendingErrors>0,pendingExport==nil{notices.append("중요 오류 기록이 아직 저장 대기 중입니다. 이 내보내기에 해당 오류의 전체 내용이 포함되지 않을 수 있습니다.\n"+retryAdvice([.criticalErrors,.termination]))}
            if status.pendingObservations>0,pendingExport==nil{notices.append("일반 사건 기록이 아직 저장 대기 중입니다. 이 내보내기에 전체 내용이 포함되지 않을 수 있습니다.\n"+retryAdvice([.observations]))}
            if status.droppedErrors>0{notices.append("오류 기록 대기 용량을 초과해 파일에 남지 못한 오류가 있습니다.")}
            if status.droppedObservations>0{notices.append("일반 관측 기록 대기 용량을 초과해 파일에 남지 못한 관측이 있습니다.")}
            let section=DiagnosticReviewSection(title:"사건 기록 저장 상태",fields:[
                .init(label:"저장 대기 중인 오류 · 일반 사건",value:"\(status.pendingErrors) · \(status.pendingObservations)"),
                .init(label:"대기 초과 오류 · 일반 사건 (누적)",value:"\(status.droppedErrors) · \(status.droppedObservations)"),
                .init(label:"저장 실패 시도 (누적)",value:"\(status.writeFailures)")])
            let document=DiagnosticReviewDocument("사건 기록 저장 상태",[section])
            criticalFiles.append(DiagnosticReviewFile("critical-storage-status.json","사건 기록 저장 상태",original:data,preview:document))
            sections.append(section)
        }
        let sharedURL=directory.appendingPathComponent("shared-storage-status.json")
        if FileManager.default.fileExists(atPath:sharedURL.path) {
            let data=try Self.read(sharedURL),stats=try JSONDecoder().decode(DiagnosticSharedStore.Stats.self,from:data)
            if stats.pendingBytes>0,pendingExport==nil{notices.append("아직 저장 대기 중인 상세 기록은 이 내보내기에 포함되지 않습니다.\n"+retryAdvice([.detail]))}
            if stats.rejected>0{notices.append("저장 대기 용량을 초과해 상세 기록을 받지 못한 이력이 있습니다. 모든 사건의 상세가 보관되어 있다고 보장할 수 없습니다.")}
            if stats.incompleteFiles>0{notices.append("완료되지 않은 저장 파일이 있습니다. 해당 파일은 완성된 상세 기록에 포함되지 않습니다.")}
            let document=DiagnosticReviewDocument("공유 상세 저장 상태",[.init(title:"저장과 중복 제거",fields:[
                .init(label:"완료 · 대기 바이트",value:"\(stats.saved) · \(stats.pendingBytes)"),
                .init(label:"새 관측 · 재사용 관측",value:"\(stats.storedFrames) · \(stats.reusedFrames)"),
                .init(label:"실패 · 대기 초과 · 부분 파일",value:"\(stats.failures) · \(stats.rejected) · \(stats.incompleteFiles)"),
                .init(label:"누적 파일 쓰기 바이트",value:"\(stats.writtenBytes)")])])
            sharedStatus=DiagnosticReviewFile("shared-storage-status.json","공유 상세 저장 상태",original:data,preview:document)
        }else{sharedStatus=nil}
        var journalFiles: [String: DiagnosticReviewApplications] = [:]
        let snapshotOwner=owner
        for name in try FileManager.default.contentsOfDirectory(atPath:directory.path).filter(DiagnosticCriticalJournal.exportedName).sorted() {
            let url=directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath:url.path) else{continue}
            try request.check()
            try autoreleasepool {
            let data=try Self.read(url)
            let source=DiagnosticReviewSource(owner:snapshotOwner,url:url,bytes:data.count,digest:SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined())
            var count=0,omitted=0,dropped=[1:0,2:0]
            var first:DiagnosticCriticalJournal.Event?,last:DiagnosticCriticalJournal.Event?
            var recent:[DiagnosticCriticalJournal.Event]=[]
            let journalApplications = DiagnosticReviewApplications()
            journalFiles[name] = journalApplications
            let scanned=DiagnosticCriticalLane.scan(data){event in
                if let info=event.context?.applicationInfo{journalApplications.include(event.context?.trace ?? event.run,info)}
                count+=1;if first==nil{first=event};last=event
                if event.failure.stage == .captureDisposition && event.failure.code != 1{omitted+=1}
                if event.failure.stage == .journalOverflow,[1,2].contains(event.failure.code){dropped[event.failure.code,default:0]+=event.context?.count ?? 0}
                if recent.count==20{recent.removeFirst()};recent.append(event)
            }
            guard let decoded=scanned else{
                journalApplications.markIncomplete()
                notices.append("해석할 수 없는 사건 기록이 있습니다. 해당 원본은 그대로 포함합니다.")
                let document=DiagnosticReviewDocument("불완전한 최소 사건 기록",[.init(title:"부분 저장",fields:[.init(label:"상태",value:"파일 머리말을 읽을 수 없습니다. 원본 바이트를 보존합니다.")])])
                criticalFiles.append(DiagnosticReviewFile(name,"불완전한 최소 사건 기록",source:source,preview:document));sections+=document.sections;return
            }
            var fields:[DiagnosticReviewField]=[.init(label:"개별 사건 수",value:"\(count)"),
                .init(label:"상세 저장 대기·실패 기록",value:"\(omitted)"),
                .init(label:"해석하지 못한 부분 기록",value:"\(decoded.incomplete)"),
                .init(label:"보관 구간 번호",value:"\(decoded.generation)")]
            if decoded.incomplete>0{journalApplications.markIncomplete();notices.append("일부 사건 기록이 불완전합니다. 해석하지 못한 부분도 원본에 그대로 포함합니다.")}
            if let first,let last {
                fields.append(.init(label:"최초 · 최종 기록 시각 (UTC 밀리초)",value:"\(first.milliseconds) · \(last.milliseconds)"))
            }
            for code in [1,2] {
                let dropped=dropped[code,default:0]
                if dropped>0{notices.append(code==1 ? "오류 기록 대기 용량을 초과해 파일에 남지 못한 오류가 있습니다.":"일반 관측 기록 대기 용량을 초과해 파일에 남지 못한 관측이 있습니다.")}
                if dropped>0{fields.append(.init(label:code==1 ? "대기 용량 초과로 파일에 남지 못한 오류":"대기 용량 초과로 파일에 남지 못한 일반 관측",value:"\(dropped)"))}
            }
            let summary=DiagnosticReviewSection(title:"최소 사건 기록",fields:fields)
            sections.append(summary)
            let recentSections=recent.map{event in
                var apps: [DiagnosticReviewField] = []
                if let context = event.context, let refs = context.applicationReferences, refs.valid, let info = context.applicationInfo, info.valid {
                    apps = Self.applicationFields(info, targets: [refs.target], owners: [refs.owner])
                }
                return DiagnosticReviewSection(title:"사건 \(event.sequence) · 단계 \(event.failure.stage.rawValue)",fields:apps+[
                    .init(label:"실행 · 시각",value:"\(event.run) · \(event.milliseconds)"),
                    .init(label:"영역 · 코드 · errno",value:"\(event.failure.domain.rawValue) · \(event.failure.code) · \(event.failure.underlyingPOSIX)"),
                    .init(label:"상세 사건 · 첫 입력 관측 구간",value:"\(event.context?.incident ?? 0) · \(event.context?.episode ?? 0)")])
            }
            let preview=DiagnosticReviewDocument("최소 사건 기록 · 최근 20건 미리보기",[summary]+recentSections)
            criticalFiles.append(DiagnosticReviewFile(name,"최소 사건 기록",source:source,preview:preview))
            }
        }
        self.criticalFiles=criticalFiles
        self.journalApplicationsByFile = journalFiles
        critical=sections.isEmpty ? nil:DiagnosticReviewDocument("최소 사건 기록",sections)
        self.exportWarnings=notices
        try request.check()
        owner.owned=true
    }

    fileprivate static func read(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DiagnosticReviewError.invalidCapture }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size >= 0, info.st_size <= maximumFileBytes else { throw DiagnosticReviewError.invalidCapture }
        // A failed first journal write may leave a real zero-byte file. Keep
        // that original and show the incomplete-header notice instead of
        // hiding every other record behind a failed snapshot load.
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: maximumFileBytes + 1) ?? Data()
        guard data.count == Int(info.st_size) else { throw DiagnosticReviewError.invalidCapture }
        return data
    }
    fileprivate static func object(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DiagnosticReviewError.invalidCapture
        }
        return value
    }
    static func integer(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue >= 0, value.doubleValue <= 9_000_000_000_000_000,
              value.doubleValue.rounded(.towardZero) == value.doubleValue else { return nil }
        return value.intValue
    }
    private static func field(_ label: String, _ value: Any?) -> DiagnosticReviewField {
        .init(label: label, value: integer(value).map(String.init) ?? "미측정")
    }
    static func triggerTitle(_ trigger: Int) -> String {
        [1: "방금 발생한 문제 기록", 2: "입력 처리 지연 관측", 3: "접근성 조회 지연 관측",
         4: "본문 길이 감소 관측", 5: "전환 대기 중단", 6: "자동 보정 시작", 7: "공백 처리 관측", 8: "첫 입력 상세 관측"][trigger] ?? "알 수 없는 기록"
    }
    private static func applicationFields(_ info:DiagnosticApplicationSnapshot,targets:Set<Int>,owners:Set<Int>)->[DiagnosticReviewField] {
        func describe(_ ids:Set<Int>)->String {
            ids.sorted().map{id in
                guard id>0,let app=info.records.first(where:{$0.id==id}) else{return "미확인"}
                return "\(app.name ?? app.bundleID ?? "앱 이름 미확인") · PID \(app.pid) · 참조 \(app.id)"
            }.joined(separator:"\n")
        }
        var fields:[DiagnosticReviewField]=[]
        if !targets.isEmpty{fields.append(.init(label:"조회 대상 앱",value:describe(targets)))}
        if !owners.isEmpty{fields.append(.init(label:"관측한 요소의 소유 앱",value:describe(owners)))}
        if !info.unavailableReferences.isEmpty{fields.append(.init(label:"식별 정보 부족",value:"일부 앱 정보가 메모리 보관 범위를 벗어나 확인되지 않습니다. 원래 관측은 유지했습니다."))}
        return fields
    }
    fileprivate static func capture(_ object: [String: Any], phase: Int,
        enumerate: ((([String:Any])throws->Void)throws->Void)? = nil) throws -> DiagnosticReviewDocument {
        let enumerate = enumerate ?? {visit in
            guard let frames=object["frames"] as? [[String:Any]],frames.count<=65536 else{throw DiagnosticReviewError.invalidCapture}
            for frame in frames{try visit(frame)}
        }
        let applicationInfo:DiagnosticApplicationSnapshot?
        if let value=object["applicationInfo"] {
            guard let decoded=DiagnosticApplicationSnapshot.parse(value) else{throw DiagnosticReviewError.invalidCapture};applicationInfo=decoded
        }else{applicationInfo=nil}
        var applicationTargets=Set<Int>(),applicationOwners=Set<Int>()
        func references(_ raw:Any?)throws {
            guard let raw else{return}
            guard let fields=raw as? [String:Any],Set(fields.keys)==["target","owner"],
                  let target=integer(fields["target"]),let owner=integer(fields["owner"]),
                  DiagnosticApplicationReferences(target:target,owner:owner).valid else{throw DiagnosticReviewError.invalidCapture}
            applicationTargets.insert(target);applicationOwners.insert(owner)
        }
        for baseline in object["shapeBaselines"] as? [[String:Any]] ?? [] {
            for key in ["current","previous"] {
                try references(((baseline[key] as? [String:Any])?["evidence"] as? [String:Any])?["applications"])
            }
        }
        var counts: [String: Int] = [:]
        var maxCallback: Int?, maxRead: Int?
        var measuredCPU = 0, maxCPU = 0
        var permissions = Set<Bool>(), cpuStates: [Int: Int] = [:]
        var sources: [String: Set<Int>] = [:]
        let states = [1: "보정 시작", 2: "보정할 범위 선택", 3: "복구 입력 전달", 4: "미전달 입력 보관",
                      5: "복구 완료 확인", 6: "감시 구간 종료", 7: "입력 소스 변경", 8: "후속 입력 임시 보관"]
        let boundaries = [1: "편집기 반영 대기", 2: "후속 입력 대기열 보관", 3: "첫 자음 전달 확인 대기", 4: "첫 자음 전달 확인",
                          5: "전달 시각 조정", 6: "미전달 입력 보관", 7: "전환 처리 완료", 8: "전환 대기 기한 초과",
                          9: "입력 대상 변경", 10: "전환 처리 중단", 11: "선택 범위 처리", 12: "입력 소스 선택 확인",
                          13: "본문 조회 대기", 14: "본문 반영 대기", 15: "커서 반영 대기", 16: "자동 보정 대기",
                          17: "보정 결과 확인 대기", 18: "첫 자음 결과 확인 대기", 19: "복구 전달 확인 대기",
                          20: "포커스 확인 대기", 21: "전체 선택 확정 대기", 22: "입력 소스 확정 대기",
                          23: "일반 입력 재개", 24: "편집기 대소문자 표현 일치", 25: "말단 줄바꿈 표현 일치",
                          26: "편집기 표현 일치", 27: "일부 본문 반영 대기", 28: "초기 안내 본문 소멸 확인",
                          29: "수동 변환 시작", 30: "수동 변환 결과 확인", 31: "수동 변환 결과 미확인"]
        let sourceActions = [1: "입력 소스 관측", 2: "입력 소스 전환 요청", 3: "입력 소스 선택 확인",
                             4: "소스 조회 상충으로 확인 보류", 5: "입력 소스 재확인 후 관측 재개", 6: "소스 상태 인계 거부", 7: "영문 소스에서 관측 생략"]
        let decisions = [1: "영문 소스에서 보정 생략", 2: "입력 관측 불허", 3: "전환 전 입력으로 분류", 4: "입력칸 조회 불가",
                         5: "보정 후보에 맞지 않는 키", 6: "탐색 입력으로 후보 취소", 7: "보정 후보 관측", 8: "보정 후보 없음",
                         9: "보정 후보 기한 초과", 10: "후보와 본문 불일치", 11: "안전 조건으로 보정 불허", 12: "지원하지 않는 보정 자판",
                         13: "보정 전 본문 불일치", 14: "선택 범위 변경 불가", 15: "진행 중인 작업으로 인계 보류", 16: "인계 준비 미완료",
                         17: "외부 편집으로 인계 불허", 18: "선택 변경으로 인계 불허", 19: "입력칸 변경으로 인계 불허", 20: "소스 변경으로 인계 불허",
                         21: "경계 변경으로 인계 불허", 22: "인계할 이력 없음", 23: "인계 기한 초과", 24: "본문 불일치로 인계 불허",
                         25: "검증한 상태 인계", 26: "수동 변환 중", 27: "키보드 설정 중", 28: "첫 자음 보정 중", 29: "첫 자음 처리 예약 중",
                         30: "초기 관측 미완료", 31: "입력 관측 허용"]
        var frameCount=0
        try enumerate { frame in
            try references(frame["applications"])
            try references((frame["shapeEvidence"] as? [String:Any])?["applications"])
            frameCount+=1
            guard frameCount<=65536 else{throw DiagnosticReviewError.invalidCapture}
            let kind = integer(frame["kind"]) ?? 0, code = integer(frame["category"]) ?? 0
            let duration = integer(frame["durationMicros"])
            let validWall = (frame["workEvidence"] as? [String: Any])?["clockValid"] as? Bool != false
            if kind == 1 {
                let state = (frame["workEvidence"] as? [String: Any]).flatMap { integer($0["cpuState"]) } ?? 0
                cpuStates[state, default: 0] += 1
                if validWall, let duration { maxCallback = max(maxCallback ?? 0, duration) }
                if let work = frame["workEvidence"] as? [String: Any], integer(work["cpuState"]) == 1,
                   let cpu = integer(work["cpuMicros"]) { measuredCPU += 1; maxCPU = max(maxCPU, cpu) }
            }
            // Read starts carry a placeholder zero; only completed, valid spans
            // can supply a duration. Legacy completed spans have no workEvidence.
            if kind == 2, code == 2, validWall, let duration { maxRead = max(maxRead ?? 0, duration) }
            // Counts simplify the preview. The exported file retains all original
            // frames, times, links, classifications and other diagnostic evidence.
            if kind == 6 { counts[states[code] ?? "해석하지 못한 처리 상태", default: 0] += 1 }
            if kind == 7 { counts[boundaries[code] ?? "해석하지 못한 경계 상태", default: 0] += 1 }
            if kind == 8 { counts[decisions[code] ?? "해석하지 못한 판단 사유", default: 0] += 1 }
            if kind == 10 {
                let action = integer(frame["edge"]) ?? 0
                counts[sourceActions[action] ?? "해석하지 못한 소스 관측", default: 0] += 1
                if let source = frame["sourceEvidence"] as? [String: Any] {
                    for key in ["selected", "confirmed", "target"] {
                        if let code = integer(source[key]) { sources[key, default: []].insert(code) }
                    }
                }
            }
            if let control = frame["controlEvidence"] as? [String: Any], let runtime = integer(control["runtime"]) {
                permissions.insert(runtime & 2 != 0)
            }
        }
        let permission = permissions.isEmpty ? "미측정" : permissions.count > 1 ? "허용·비허용 상태 모두 관측" : permissions.contains(true) ? "허용 상태 관측" : "비허용 상태 관측"
        let build = (object["build"] as? String).flatMap { $0.range(of: "^[0-9]{1,9}$", options: .regularExpression) != nil ? $0 : nil } ?? "미확인"
        var coverage = [DiagnosticReviewField(label: "기록 당시 앱 빌드", value: build),
                        .init(label: "캐시된 손쉬운 사용 권한", value: permission),
                        field("최근 관측 덮어쓰기 수", object["discardedOldFrames"])]
        if let preservation = object["capturePreservation"] as? [String: Any] {
            coverage.append(field("후속 관측 초과 수", preservation["postOmittedFrames"]))
            if preservation["postMetadataLimited"] as? Bool == true {
                coverage.append(.init(label:"부가 정보 제한",value:"메모리 한도로 일부 상태 기준값, 앱 정보 또는 누적 통계가 생략됐습니다."))
            }
            if preservation["endedForStorageAccess"] as? Bool == true {
                coverage.append(.init(label: "중단 사유", value: "저장 권한 문제로 후속 기록 구간이 짧아졌습니다."))
            }
            if preservation["endedForLowSpace"] as? Bool == true {
                coverage.append(.init(label: "중단 사유", value: "저장 공간 부족으로 후속 기록 구간이 짧아졌습니다."))
            }
            if let ended = preservation["endedOnShutdown"] as? Bool, ended {
                coverage.append(.init(label: "종료 상태", value: "앱 종료로 후속 기록 구간이 짧아졌습니다."))
            }
            let reasons = [1: "영문 결과 불일치", 2: "영문·한글 혼합 삽입", 3: "분리 자모", 4: "중단된 조합", 5: "조각난 조합",
                           6: "검증된 선택 대체", 7: "첫 자음 분리", 8: "지연된 첫 단어", 9: "확정 뒤 지연된 첫 단어", 10: "세부 사유 미측정"]
            if let requests = preservation["requests"] as? [[String: Any]],
               let request = requests.first(where: { integer($0["trigger"]) == 6 }), let detail = integer(request["detail"]) {
                coverage.append(.init(label: "최초 보정 감지 사유", value: reasons[detail] ?? "해석하지 못한 감지 사유"))
            }
        }
        var sections = [DiagnosticReviewSection(title: "확인 범위", fields: coverage),
                        .init(title: "관측된 처리 상태", fields: counts.isEmpty ? [.init(label: "처리 상태", value: "기록된 내역 없음")] : counts.keys.sorted().map { .init(label: $0, value: "\(counts[$0]!)회") }),
                        .init(title: "처리 시간", fields: [
                            .init(label: "최대 입력 처리 시간", value: maxCallback.map { "\($0)µs (기록된 부분 구간·미계측 포함)" } ?? "미측정"),
                            .init(label: "최대 접근성 조회 시간", value: maxRead.map { "\($0)µs (완료된 조회 구간)" } ?? "미측정"),
                            .init(label: "같은 스레드 CPU 최대", value: measuredCPU == 0 ? "미측정" : "\(maxCPU)µs"),
                            .init(label: "CPU 미계측 관측 수", value: "\(cpuStates[0, default: 0])"),
                            .init(label: "CPU 조회 실패 관측 수", value: "\(cpuStates[2, default: 0])"),
                            .init(label: "스레드 변경 관측 수", value: "\(cpuStates[3, default: 0])"),
                            .init(label: "CPU 계수 역전 관측 수", value: "\(cpuStates[4, default: 0])"),
                            .init(label: "시각 역전 관측 수", value: "\(cpuStates[5, default: 0])")])]
        let sourceNames = [0: "미확인", 1: "두벌식", 2: "세벌식", 3: "세벌식 390", 4: "공진청 로마자", 5: "한컴 로마자", 6: "시스템 키보드 배열", 7: "기타 입력 소스"]
        if !sources.isEmpty {
            sections.append(.init(title: "기록 당시 관측한 입력 소스 분류", fields: [("selected", "조회값"), ("confirmed", "관찰기로 확인한 값"), ("target", "전환 목표")].map { key, label in
                .init(label: label, value: sources[key].map { $0.sorted().map { sourceNames[$0] ?? "미확인" }.joined(separator: " · ") } ?? "미측정")
            }))
        }
        for (key, title) in [("observationDelivery", "관측 전달 · 실행 누적"), ("decisionDelivery", "판단 전달 · 실행 누적"), ("captureBacklog", "저장 요청 · 실행 누적")] {
            guard let counters = object[key] as? [String: Any] else { continue }
            let names = [("overflow", "자리 부족"), ("omitted", "관측 생략"), ("coalesced", "반복 관측 묶음"),
                         ("requestOverflow", "요청 자리 부족"), ("windowOverflow", "보호 구간 초과"),
                         ("postOverflow", "후속 관측 초과"), ("discardedOnDisable", "수집 OFF로 취소")]
            let fields = names.compactMap { key, label -> DiagnosticReviewField? in
                guard let values = counters[key] as? [String: Any] else { return nil }
                let total = values.values.compactMap(integer).reduce(0) { min(9_000_000_000_000_000, $0 + $1) }
                return .init(label: label, value: "\(total)")
            }
            if !fields.isEmpty { sections.append(.init(title: title, fields: fields)) }
        }
        if let applicationInfo {
            let fields=applicationFields(applicationInfo,targets:applicationTargets,owners:applicationOwners)
            if !fields.isEmpty{sections.insert(.init(title:"전후 구간에서 관측한 앱",fields:fields),at:1)}
        }
        return DiagnosticReviewDocument(phase == 0 ? "발생 전 상태" : "발생 후 상태", sections)
    }
    private static func storageDocument(_ status: [String: Any]) -> DiagnosticReviewDocument {
        func usage(_ prefix: String) -> String {
            let count = integer(status[prefix + "Files"]).map { "\($0)개" } ?? "파일 수 미확인"
            let bytes = integer(status[prefix + "Bytes"]).map {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
            } ?? "용량 미확인"
            return count + " · " + bytes
        }
        var issues = [("limited", "한도로 저장 생략"), ("retired", "기한 경과로 저장 생략"),
                      ("unavailable", "저장 불가"), ("encodingFailures", "진단 파일 생성 실패"),
                      ("statusWriteFailures", "저장 상태 기록 실패")].compactMap { key, label -> DiagnosticReviewField? in
            guard let count = integer(status[key]) else { return .init(label: label, value: "미확인") }
            return count > 0 ? .init(label: label, value: "\(count)회") : nil
        }
        if let budget=status["writeBudget"] as? [String:Any] {
            for (key,label) in [("suppressedAutomatic","누적 쓰기 한도로 자동 기록 생략"),
                                ("suppressedManual","누적 쓰기 한도로 수동 기록 생략"),
                                ("persistenceFailures","쓰기 예산 저장 실패")] {
                if let count=integer(budget[key]),count>0{issues.append(.init(label:label,value:"\(count)회"))}
            }
        }
        return DiagnosticReviewDocument("저장 상태", [
            .init(title: "보관 중인 파일", fields: [
                .init(label: "자동 기록", value: usage("automatic")), .init(label: "수동 기록", value: usage("manual"))]),
            .init(title: "저장 실패·생략 내역 (누적)", fields: issues.isEmpty
                ? [.init(label: "저장 실패·생략", value: "기록된 내역 없음")] : issues)])
    }
    func files(selected: Set<String>, environment: DiagnosticReviewEnvironment,request:DiagnosticSnapshotRequest=DiagnosticSnapshotRequest(),allPending:Bool=false) throws -> [DiagnosticReviewFile] {
        try request.check()
        if allPending && !hasPendingCopies { throw DiagnosticReviewError.emptySelection }
        let available = allPending ? pendingIncidents : incidents
        let chosen = available.filter { selected.contains($0.id) }
        guard (!chosen.isEmpty || !criticalFiles.isEmpty), chosen.count == selected.count else { throw DiagnosticReviewError.emptySelection }
        guard allPending ? selected==pendingIncidentIDs:chosen.count <= Self.selectionLimit else { throw DiagnosticReviewError.tooManySelections }
        var warnings=exportWarnings
        if chosen.contains(where:{!$0.complete}){warnings.append("선택한 기록 중 발생 전 또는 후 기록이 없는 항목이 있습니다. 보관된 부분만 포함합니다.")}
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "ko_KR"); formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let preview = DiagnosticReviewDocument("요약", [
            .init(title: "선택한 기록", fields: [.init(label: "기록 수", value: "\(chosen.count)건")])
        ] + chosen.enumerated().map { index, incident in
            let phases = incident.complete ? "발생 전·후 모두 있음"
                : (incident.originals[0] == nil ? "발생 전 기록 없음" : "발생 후 기록 없음")
            return DiagnosticReviewSection(title: "기록 \(index + 1) · \(incident.title)", fields: [
                .init(label: "저장 시각", value: incident.savedAt.map(formatter.string) ?? "미확인"),
                .init(label: "전후 기록", value: phases)])
        })
        var files = [DiagnosticReviewFile(summary: preview), try DiagnosticReviewFile(environment: environment)]
        let applications = DiagnosticReviewApplications()
        var dependencies:[String:DiagnosticArchiveReader.FileEvidence]=[:]
        for (index, incident) in chosen.enumerated() {
            for phase in [0, 1] {
                if let original = incident.originals[phase] {
                    try request.check()
                    let reviewed=try original.review(request:request,applications:applications)
                    warnings+=reviewed.document.exportWarnings
                    for (name,evidence) in reviewed.dependencies {
                        guard dependencies[name].map({$0==evidence}) ?? true else{throw DiagnosticReviewError.invalidCapture}
                        dependencies[name]=evidence
                    }
                    files.append(DiagnosticReviewFile(original.filename, "사건 \(index + 1) · \(reviewed.document.title)",
                        source:original.source,preview:reviewed.document))
                }
            }
        }
        var included=Set(files.map(\.path))
        for name in dependencies.keys.sorted() where included.insert(name).inserted {
            try request.check()
            let url=directory.appendingPathComponent(name)
            let verified=dependencies[name]!
            let source=DiagnosticReviewSource(owner:owner,url:url,bytes:verified.bytes,digest:verified.digest)
            try source.verify(request)
            files.append(DiagnosticReviewFile(name,"공유 전후 관측",source:source,preview:DiagnosticReviewDocument("공유 전후 관측",[.init(title:"함께 저장하는 자료",fields:[.init(label:"내용",value:"선택한 사건을 복원하는 공유 관측과 메타데이터입니다. 공유 구간과 공통 정보에 필요한 다른 사건의 일부 정보가 포함될 수 있습니다.")])]),sharedDependency:true))
        }
        let selectedOriginals=chosen.flatMap{Array($0.originals.values)}.map(\.filename).sorted()
        let sharedDependencies=files.map(\.path).filter{DiagnosticSharedStore.validName($0) && !selectedOriginals.contains($0)}.sorted()
        if !sharedDependencies.isEmpty || selectedOriginals.contains(where:DiagnosticSharedStore.validName){
            let manifest=try JSONSerialization.data(withJSONObject:["schema":1,"captures":selectedOriginals,"sharedDependencies":sharedDependencies],options:[.sortedKeys])
            files.append(DiagnosticReviewFile("selection-manifest.json","선택한 원본과 공유 자료",original:manifest,preview:DiagnosticReviewDocument("선택한 원본과 공유 자료",[.init(title:"내보내기 구성",fields:[.init(label:"선택한 원본 파일",value:selectedOriginals.joined(separator:"\n")),.init(label:"공유 자료 수",value:"\(sharedDependencies.count)")])])))
        }
        if let sharedStatus{files.append(sharedStatus)}
        if var pending=pendingExport {
            let selectedNames=Set(selectedOriginals)
            pending.captures=pending.captures.filter{selectedNames.contains($0.file)}
            let data=try JSONEncoder().encode(pending)
            let hasCopies = !pending.captures.isEmpty || !pending.journalFiles.isEmpty
            let title=hasCopies ? "아직 앱에 저장되지 않은 기록":"포함하지 못한 자료"
            var fields:[DiagnosticReviewField]=[]
            if hasCopies {
                fields.append(.init(label:"포함한 기록",value:"아직 앱에 저장되지 않은 기록을 이번 ZIP에 포함했습니다."))
                if !pending.captures.isEmpty{fields.append(.init(label:"상세 구간",value:"\(pending.captures.count)개"))}
                if !pending.journalFiles.isEmpty{fields.append(.init(label:"사건 기록",value:"\(pending.journalFiles.values.reduce(0,+))개"))}
                var components:Set<DiagnosticStorageIssue.Component> = pending.captures.isEmpty ? []:[.detail]
                for name in pending.journalFiles.keys {
                    if name.hasPrefix("critical-memory-v3-errors-"){components.insert(.criticalErrors)}
                    else if name.hasPrefix("critical-memory-v3-observations-"){components.insert(.observations)}
                    else if name.hasPrefix("critical-memory-v3-terminal-"){components.insert(.termination)}
                    else{components.formUnion([.criticalErrors,.observations,.termination])}
                }
                let states=storageIssueSnapshot?.issues.filter{components.contains($0.component)} ?? []
                let retry=states.isEmpty ? "이 자료만으로 자동 재시도 상태를 확인할 수 없습니다.":states.map{$0.component.title+": "+$0.retry.message}.joined(separator:"\n")
                fields.append(.init(label:"앱의 저장 상태",value:retry))
                warnings.append("아직 앱에 저장되지 않은 상세 구간 \(pending.captures.count)개와 사건 기록 \(pending.journalFiles.values.reduce(0,+))개를 이번 ZIP에 포함했습니다.\n"+retry)
            }
            if !pending.unavailableSources.isEmpty{fields.append(.init(label:"빠진 자료",value:"원래 저장소에서 읽지 못한 파일이 있습니다. 읽을 수 있는 자료와 메모리에 남은 사본만 포함했습니다."))}
            var file=DiagnosticReviewFile("pending-export.json",title,original:data,preview:DiagnosticReviewDocument(title,[.init(title:"내보내기에 포함한 범위",fields:fields)]))
            file.archiveOnly = !hasCopies && pending.unavailableSources.isEmpty
            files.append(file)
        }
        if allPending {
            let pendingFiles = pendingExport?.journalFiles ?? [:]
            files += criticalFiles.filter { pendingFiles[$0.path] != nil || $0.path == "storage-issues.json" || $0.path == "critical-storage-status.json" }
        } else {
            files.append(contentsOf: criticalFiles)
        }
        for file in files {
            if let included = journalApplicationsByFile[file.path] { applications.merge(included) }
        }
        if !applications.isEmpty { files.insert(try applications.file(), at: 2) }
        if applications.incomplete { warnings.append("포함된 원본의 일부 앱 정보를 확인할 수 없습니다.") }
        files.append(DiagnosticReviewFile("storage-status.json", "저장 상태", original: storageData, preview: storage))
        var seen=Set<String>();warnings=warnings.filter{seen.insert($0).inserted}
        let notes=warnings.isEmpty ? []:[DiagnosticReviewSection(title:"포함 범위 안내",fields:warnings.map{.init(label:"확인된 제한",value:$0)})]
        files[0]=DiagnosticReviewFile(summary:DiagnosticReviewDocument(preview.title,notes+preview.sections,exportWarnings:warnings))
        return files
    }
    fileprivate static func coverageWarnings(_ value:[String:Any],phase:Int)->[String] {
        var result:[String]=[]
        if let p=value["capturePreservation"] as? [String:Any],phase==1 {
            if (integer(p["postOmittedFrames"]) ?? 0)>0{result.append("선택한 기록에 용량 제한으로 담지 못한 후속 관측이 있습니다.")}
            if p["postMetadataLimited"] as? Bool == true { result.append("메모리 한도로 후속 기록의 일부 상태 기준값, 앱 정보 또는 누적 통계가 생략됐습니다.") }
            if p["endedForStorageAccess"] as? Bool == true { result.append("저장 권한 문제로 후속 기록 구간이 짧아진 항목이 있습니다.") }
            if p["endedForLowSpace"] as? Bool == true { result.append("저장 공간 부족으로 후속 기록 구간이 짧아진 항목이 있습니다.") }
            if p["endedOnShutdown"] as? Bool == true{result.append("앱 종료로 후속 기록 구간이 짧아진 항목이 있습니다.")}
        }
        if let coverage=value["coverage"] as? [String:Any],(integer(coverage["sequenceGaps"]) ?? 0)>0{result.append("선택한 기록의 관측 순번에 공백이 있습니다. 실제 키 입력의 누락을 뜻하지는 않습니다.")}
        return result
    }
}

final class DiagnosticReviewArchive {
    let directory: URL
    let url: URL
    let files: [DiagnosticReviewFile]
    let bytes: Int
    let sourceBytes: Int
    var warningMessage:String? {
        let warnings=files.first?.previewDocument?.exportWarnings ?? []
        return warnings.isEmpty ? nil:warnings.joined(separator:"\n")
    }
    private let digest: String
    init(files: [DiagnosticReviewFile],request:DiagnosticSnapshotRequest=DiagnosticSnapshotRequest()) throws {
        try request.check()
        guard !files.isEmpty, Set(files.map(\.path)).count == files.count,
              files.allSatisfy({ file in
                  !file.path.hasPrefix("/") && !file.path.hasSuffix("/") &&
                  file.path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
              }) else { throw DiagnosticReviewError.invalidArchive }
        self.files = files; sourceBytes = files.reduce(0) { $0 + $1.bytes }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("HanQ-Review-ZIP-" + UUID().uuidString)
        url = directory.appendingPathComponent("진단기록.zip")
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let space=try fm.attributesOfFileSystem(forPath:directory.path)[.systemFreeSize] as? NSNumber
            guard let space,space.uint64Value>=UInt64(sourceBytes)*2+256*1024*1024 else{throw DiagnosticLogExport.Failure.insufficientSpace}
            let contents = directory.appendingPathComponent("HanQ-Diagnostics")
            try fm.createDirectory(at: contents, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for file in files {
                try request.check()
                let target = contents.appendingPathComponent(file.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try file.copy(to:target,request:request)
            }
            try DiagnosticLogExport.compress(contents, to: url,request:request)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let verified=try DiagnosticArchiveIO.scan(url,maximum:Int.max,check:request.check)
            bytes=verified.bytes;digest=verified.digest
        } catch { try? fm.removeItem(at: directory); throw error }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
    /// Publish the already-reviewed ZIP, not a fresh read of the live store.
    func save(to destination: URL) throws {
        let fm = FileManager.default
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".HanQ-Review-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temporary) }
        guard bytes>0 else{throw DiagnosticReviewError.invalidArchive}
        try DiagnosticArchiveIO.copy(url,to:temporary,bytes:bytes,digest:digest)
        guard rename(temporary.path, destination.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}
