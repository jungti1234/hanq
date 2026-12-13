import Foundation
import Carbon
import CryptoKit
var checks=0
func check(_ test:@autoclosure () throws->Bool,_ message:String){checks+=1;if (try? test()) != true{fputs("FAIL \(message)\n",stderr);exit(1)}}
do {
let fm=FileManager.default
let root=URL(fileURLWithPath:"/private/tmp").appendingPathComponent("hanq-migration-"+UUID().uuidString)
try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
defer{try? fm.removeItem(at:root)}
func dir(_ name:String)throws->URL{let u=root.appendingPathComponent(name);try fm.createDirectory(at:u,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return u}
func hashes(_ u:URL)throws->[String:String]{
 var result:[String:String]=[:]
 guard let e=fm.enumerator(at:u,includingPropertiesForKeys:[.isRegularFileKey],options:[]) else{throw DiagnosticLogExport.Failure.unavailable}
 for case let file as URL in e {var info=stat();guard lstat(file.path,&info)==0 else{throw DiagnosticLogExport.Failure.unavailable};if info.st_mode&S_IFMT==S_IFREG{result[String(file.path.dropFirst(u.path.count+1))]=SHA256.hash(data:try Data(contentsOf:file)).map{String(format:"%02x",$0)}.joined()}}
 return result
}

let old=try dir("old"),fresh=try dir("fresh")
let suite="HanQMigrationTests-"+UUID().uuidString
let defaults=UserDefaults(suiteName:suite)!
defer{defaults.removePersistentDomain(forName:suite)}
let oldKey = "inputIncidentBoundedDirectory"
let locations = "inputIncidentLegacyDirectories"
defaults.set(old.path,forKey:oldKey)
defaults.set([old.path],forKey:locations)
defaults.set(false,forKey:InputIncidentPreferences.key)
let option = InputIncidentPreferences.launch(arguments:["HanQ"],defaults:defaults)
check(option.valid && !option.preserve && !option.enabled,"ordinary startup respects OFF")
let previousRoot = option.directory.deletingLastPathComponent().appendingPathComponent("InputIncidents")
check(option.directory.lastPathComponent == "InputIncidents-v1" && option.directory != previousRoot,"pre-release storage is outside the new retention tree")
for args in [["HanQ","--bounded-input-incidents",old.path],["HanQ","--bounded-input-incidents"],["HanQ","--bounded-input-incidents="+old.path],["HanQ","--bounded-input-incidents",old.path,"--preserve-input-incidents",fresh.path]] {
    check(!InputIncidentPreferences.launch(arguments:args,defaults:defaults).valid,"retired CLI explicitly fails")
}
let explicit = InputIncidentPreferences.launch(arguments:["HanQ","--preserve-input-incidents", fresh.path], defaults:defaults)
check(explicit.valid && explicit.enabled && explicit.preserve && explicit.directory.path == fresh.path, "explicit investigation uses its exact root")
let dangling=root.appendingPathComponent("dangling"), target=root.appendingPathComponent("future")
try fm.createSymbolicLink(at:dangling,withDestinationURL:target)
for folder in [dangling, dangling.appendingPathComponent("subfolder")] {
    check(!InputIncidentPreferences.launch(arguments:["HanQ","--preserve-input-incidents",folder.path],defaults:defaults).valid, "active root cannot follow dangling aliases")
}
for name in [DiagnosticSharedStore.directoryName] + DiagnosticCriticalJournal.laneDirectories {
    let alias=fresh.appendingPathComponent(name)
    try fm.createSymbolicLink(at:alias,withDestinationURL:target)
    check(!InputIncidentPreferences.safeDestination(fresh), "reject an alias before opening a writer")
    try fm.removeItem(at:alias)
}
check(!fm.fileExists(atPath:target.path),"link target not created")
defaults.set(dangling.path,forKey:oldKey)
defaults.set(["broken":1],forKey:locations)
defaults.set(true,forKey:InputIncidentPreferences.key)
let restarted = InputIncidentPreferences.launch(arguments:["HanQ","--permission-recovery"],defaults:defaults)
check(restarted.valid && restarted.enabled && restarted.directory == option.directory, "retired preferences cannot block recovery")
check(defaults.string(forKey:oldKey)==dangling.path && defaults.dictionary(forKey:locations) != nil, "retired settings stay untouched")
let run=UUID().uuidString
let fixture=LegacyFixtureStore(directory:old,policy:.incidentDefault,persistentOwnership:true)
for n in 1...3 {for phase in 0...1 {
 let data=try JSONSerialization.data(withJSONObject:["schema":1,"build":"312","runID":run,"incident":n,"phase":phase,"trigger":n==3 ? 1:2,"frames":[["kind":2,"category":2,"sequence":n*2+phase,"milliseconds":n*1000,"durationMicros":1000]]])
 check(fixture.save(data,incident:n,phase:phase,automatic:n != 3) == .saved,"legacy fixture created")
}}

let previous = DiagnosticSharedStore(directory:old, preserve:true)
check(previous.submit(.init(metadata:.object(["schema":.integer(1)]), frames:[], run:run, incident:999, phase:0, trigger:1, milliseconds:1)), "old development capture")
let savedZIP = old.appendingPathComponent("exported.zip")
try Data("preserve".utf8).write(to:savedZIP)
let before=try hashes(old)
let environment=DiagnosticReviewEnvironment(appVersion:"test",build:"migration",macOSVersion:"test",modelIdentifier:"test",keyboardLayout:.twoSet,koreanKeyEnabled:true,hanjaKeyEnabled:true,hudEnabled:false,capsLockSwitchEnabled:false,loginItemState:.notRegistered,diagnosticsEnabled:true,inputMonitoringEnabled:false,cachedAccessibilityPermission:false,updateRestricted:false)

// Exercise an explicit working directory that still contains unrelated,
// malformed files. They are neither storage authority nor export inputs.
let stale=[".automatic-ownership-v1.index",".storage-old.status","incident-71-0-old.json",
           ".critical-events-v2-0.jsonl",".write-budget-v1.ledger","exported.zip"]
for name in stale { try Data("unexpected".utf8).write(to:fresh.appendingPathComponent(name)) }
let originals=try hashes(fresh)
let off = InputIncidentTrace(destination:fresh, initiallyEnabled:false, persistentOwnership:true)
off.flush()
check(try hashes(fresh)==originals, "OFF does not create files or import a prior store")
off.stopAndFlush()
let trace=InputIncidentTrace(destination:fresh, persistentOwnership:true, preserve:explicit.preserve)
trace.flush()
func snapshot(_ name:String)throws -> URL {
    let dst = root.appendingPathComponent(name)
    let done = DispatchSemaphore(value:0)
    var result: Result<Void, Error>?
    trace.prepareExport(to:dst) { result=$0; done.signal() }
    guard done.wait(timeout:.now()+10) == .success, let result else { throw DiagnosticLogExport.Failure.timedOut }
    try result.get()
    return dst
}
do { _ = try snapshot("old-only"); check(false,"legacy-only inputs are not exportable") }
catch DiagnosticLogExport.Failure.noLogs { check(true,"no empty archive") }
trace.captureForTest(.manual);trace.flush();trace.finishCaptureWindowsForTest();trace.flush()
check(trace.sharedStatsForTest()?.saved==2, "new pre and post saved")
let snapshotURL=try snapshot("current")
let review=try DiagnosticReviewSnapshot(directory:snapshotURL)
check(review.incidents.count==1 && review.incidents.first?.number==1 && review.incidents.first?.complete==true, "only current pair is listed")
let files=try review.files(selected:Set(review.incidents.map(\.id)),environment:environment)
check(files.contains{$0.path=="shared-storage-status.json"},"shared status included")
let names=Set(try fm.contentsOfDirectory(atPath:snapshotURL.path)).union(files.map(\.path))
check(names.isDisjoint(with:Set(stale+["critical-events-v2-0.jsonl","review-catalog.json","storage-status.json","review-dates.json"])), "only current files copied")
let archive=try DiagnosticReviewArchive(files:files), zip=root.appendingPathComponent("current.zip")
try archive.save(to:zip)
let restored=try dir("restored"),proc=Process()
proc.executableURL=URL(fileURLWithPath:"/usr/bin/ditto")
proc.arguments=["-x","-k",zip.path,restored.path]; try proc.run();proc.waitUntilExit()
check(proc.terminationStatus==0,"current ZIP restores")
for file in files {
    check(try Data(contentsOf:restored.appendingPathComponent("HanQ-Diagnostics").appendingPathComponent(file.path))==file.data,"ZIP original bytes")
}
trace.stopAndFlush()
let after=try hashes(fresh)
check(originals.allSatisfy{after[$0.key]==$0.value},"every old file in explicit root is unchanged")
check(try hashes(old)==before, "previous JSON files, index, shared store and ZIP unchanged")
let bad=try dir("blocked")
let linked=bad.appendingPathComponent(DiagnosticSharedStore.directoryName)
check(InputIncidentPreferences.safeDestination(bad),"directory checked before replacement")
try fm.createSymbolicLink(at:linked,withDestinationURL:old)
let wrong=DiagnosticSharedStore(directory:bad)
check(!wrong.prepare(), "writer refuses a symlink substituted after preflight")
check(try hashes(old)==before,"writer never followed the replacement")
print("PASS \(checks) checks for isolated storage, preserved originals and current ZIP")
} catch {fputs("FAIL isolation: \(error)\n",stderr);exit(1)}
