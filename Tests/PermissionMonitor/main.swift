import Foundation

// No taps, permission requests or real keyboard events.
let mode=CommandLine.arguments.last!
let done=DispatchSemaphore(value:0)
let started=DispatchSemaphore(value:0)
let gate=FreshPermissionGate()
let lock=NSLock()
var count=0, ok=0, denials=0, rejected=[OperationalStage]()
var dirs=[URL]()
var tried=false
let fake=NSError(domain:NSPOSIXErrorDomain,code:Int(EIO))
let revoked=["revoked","deniedAX","deniedPost","result-before-error"].contains(mode)
let monitor=FreshPermissionMonitor(interval:0.12,timeout:0.22,retryBase:0.08,createDirectory:{ url in
    if mode=="directory" && !tried {tried=true;throw fake}
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
},launchProbe:{url,reply in
    lock.lock()
    count+=1
    let attempt=count
    dirs.append(url)
    lock.unlock()
    started.signal()
    var token=url.lastPathComponent
    let path=url.appendingPathComponent("result.json")
    var ax:Bool?=true,post=true,pid=getpid()+1
    if attempt==1 {
        switch mode {
        case "launch-error":reply(fake);return
        case "missing-result","stop":reply(nil);return
        case "stalled-launch":Thread.sleep(forTimeInterval:0.35);reply(nil);return
        case "late":
            Thread.sleep(forTimeInterval:0.30)
            precondition(!FileManager.default.fileExists(atPath:url.path))
            reply(nil);return
        case "read-error":try! FileManager.default.createDirectory(at:path,withIntermediateDirectories:false);reply(nil);return
        case "write-error":
            let bad=url.appendingPathComponent("absent/result.json")
            do{try Data([1]).write(to:bad);fatalError("write should fail")}catch{reply(nil);return}
        case "wrong-token":token="old"
        case "corrupt-result":try! Data("{".utf8).write(to:path,options:.atomic);reply(nil);return
        case "missingAX":ax=nil
        case "selfPID":pid=getpid()
        case "badPID":pid=0
        default:break
        }
    } else if revoked {ax=false;post=mode=="deniedAX"}
    let result=PermissionProbeResult(token:token,pid:pid,ax:ax,post:post)
    try! JSONEncoder().encode(result).write(to:path,options:.atomic)
    reply(mode=="result-before-error" ? fake : nil)
},changed:{update in
    lock.lock();defer{lock.unlock()}
    switch update {
    case .unavailable(let reason):
        rejected.append(reason.stage)
        let stale=gate.block()
        _=gate.block()
        precondition(!gate.restore(stale) && !gate.allowsInput && !revoked)
    case .granted:
        ok+=1
        if !revoked {
            precondition(!rejected.isEmpty && !gate.allowsInput)
            let id=gate.generation
            precondition(gate.restore(id) && !gate.restore(id) && gate.allowsInput)
            done.signal()
        }
    }
},terminate:{reason in
    lock.lock();defer{lock.unlock()}
    precondition(reason=="permission-denied" && revoked)
    denials+=1;done.signal()
})
monitor.start()
precondition(started.wait(timeout:.now()+3) == .success)
if mode=="stop" {
    monitor.stop()
    precondition(done.wait(timeout:.now()+0.40) == .timedOut)
} else {
    precondition(done.wait(timeout:.now()+4) == .success)
    monitor.stop()
}
Thread.sleep(forTimeInterval:0.03)
lock.lock()
precondition(dirs.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
if revoked {precondition(count==2 && ok==1 && denials==1 && rejected.isEmpty)}
else if mode=="stop" {precondition(ok==0 && denials==0 && rejected.isEmpty)}
else {
    let kind:[String:OperationalStage]=["directory":.probeDirectory,"wrong-token":.probeToken,"corrupt-result":.probeDecode,"read-error":.probeRead,"launch-error":.probeLaunch,"badPID":.probeDecode,"selfPID":.probeDecode,"missingAX":.probeDecode]
    precondition(denials==0 && ok==1 && rejected.first==(kind[mode] ?? .probeTimeout))
}
print("PASS: helper",mode,"grants",ok,"denials",denials,"errors",rejected.map{$0.rawValue})
lock.unlock()
