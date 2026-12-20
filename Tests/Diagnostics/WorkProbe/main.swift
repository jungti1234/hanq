import Foundation
import ApplicationServices
var checks=0
func check(_ value:@autoclosure()->Bool,_ message:String){checks+=1;if !value(){fputs("FAIL: work probe \(message)\n",stderr);exit(1)}}
var time=10.0,cpu:UInt64=1_000_000,calls=0
let off=InputWorkProbe(enabled:false,wall:{calls+=1;return time},cpu:{calls+=1;return cpu})
off.start();check(off.begin(.onsetSnapshot)==nil,"disabled span");off.stage(1);off.commit(key:123,owner:42);check(calls==0 && off.snapshot().isEmpty,"disabled does not read clocks, owner, create records")
let probe=InputWorkProbe(enabled:true,capacity:8,wall:{time},cpu:{cpu})
probe.start();let span=probe.begin(.onsetSnapshot);time+=0.02;cpu+=3_000;probe.end(span)
let row=probe.snapshot()[0]
check(row.site==2 && abs(row.ended-row.began-0.02)<0.0000001,"native wall interval")
check(row.cpuNanos==3000 && !row.threadChanged && !row.cpuInvalid && !row.clockInvalid,"same-thread CPU independent of non-running wall")
check(row.main && row.timestamp==0 && row.tag==0,"AX span has no input identity")
let back=probe.begin(.mismatchSnapshot);time-=1;cpu-=1;probe.end(back);let invalid=probe.snapshot()[1]
check(invalid.clockInvalid && invalid.cpuInvalid && invalid.cpuNanos==nil,"backwards samples explicitly invalid, not zero time")
let changed=probe.begin(.workerRead),finished=DispatchSemaphore(value:0)
Thread{probe.end(changed);finished.signal()}.start()
check(finished.wait(timeout:.now()+2) == .success,"different-thread completion returned")
let cross=probe.snapshot()[2];check(cross.threadChanged && cross.cpuInvalid && cross.cpuNanos==nil,"cross-thread CPU never subtracted")
probe.stage(64);probe.stage(0);probe.stage(65)
check(probe.snapshot().count==4 && probe.snapshot()[3].stage==64 && probe.snapshot()[3].cpuNanos==nil,"closed bounded stage code, non-interval point")
probe.commit(key:123,owner:42);probe.commit(key:124,owner:42)
check(probe.snapshot()[4].direction==1 && probe.snapshot()[5].direction==2,"direction classes only")
check(probe.snapshot()[4].ownerMatch==0,"recipient unknown until independent owner configured")
let secret="PRIVATE_WORK_PROBE_PAYLOAD"
let event=CGEvent(keyboardEventSource:nil,virtualKey:37,keyDown:true)!
event.keyboardSetUnicodeString(stringLength:secret.utf16.count,unicodeString:Array(secret.utf16));event.timestamp=123456;event.setIntegerValueField(.eventSourceUserData,value:7788)
let key=probe.callback(.keyDown,event);time+=0.001;cpu+=20;probe.end(key)
let frame=probe.snapshot().last!;check(frame.timestamp==123456 && frame.tag==7788 && frame.eventType==10,"caller-time scalar event identity only")
let json=String(data:try! JSONEncoder().encode(probe.snapshot()),encoding:.utf8)!
for value in [secret,"keyCode","characters","clipboard","ownerPID"]{check(!json.contains(value),"private payload omitted")}
probe.stopAndWrite();check(probe.begin(.mainCallback)==nil,"stop closes new spans")
probe.stage(1);check(probe.snapshot().count==7,"no new points after stop")
let cap=InputWorkProbe(enabled:true,capacity:1,wall:{10},cpu:{1});cap.start()
for _ in 0..<20{let s=cap.begin(.workerRead);cap.end(s)}
check(cap.snapshot().count==1 && cap.accounting.lost==19,"bounded buffer exposes overflow")
check(cap.accounting.started==20 && cap.accounting.ended==20,"span accounting distinct from omission")
let nan=InputWorkProbe(enabled:true,wall:{Double.nan},cpu:{0});nan.start();nan.end(nan.begin(.workerRead))
check(nan.snapshot().isEmpty && nan.accounting.lost==1,"nonfinite clock cannot invalidate the whole JSON document")
let directory=URL(fileURLWithPath:"/private/tmp/hanq-work-unit-"+UUID().uuidString)
try! FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
let owner=directory.appendingPathComponent("expected-owner.json"),output=directory.appendingPathComponent("work.json")
try! Data("{\"pid\":42}".utf8).write(to:owner);try! FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:owner.path)
let owned=InputWorkProbe(enabled:true,output:output);owned.start()
let deadline=Date().timeIntervalSinceReferenceDate+2
repeat{owned.commit(key:123,owner:42);if owned.snapshot().last?.ownerMatch==1{break};Thread.sleep(forTimeInterval:0.01)}while Date().timeIntervalSinceReferenceDate<deadline
check(owned.snapshot().last?.ownerMatch==1,"independently supplied recipient acknowledged")
owned.commit(key:124,owner:43);check(owned.snapshot().last?.ownerMatch==2,"wrong recipient explicit without raw PID export")
owned.stopAndWrite();let saved=try! Data(contentsOf:output),object=try! JSONSerialization.jsonObject(with:saved) as! [String:Any]
check(object["expectedOwnerConfigured"] as? Bool==true && object["actualTextStored"] as? Bool==false,"closed profile exported only at stop")
let permissions=(try! FileManager.default.attributesOfItem(atPath:output.path)[.posixPermissions] as! NSNumber).intValue
check(permissions==0o600,"owner-only output")
try! FileManager.default.removeItem(at:directory)
do {
 var wallCalls=0,cpuCalls=0
 let probe=InputWorkProbe(enabled:true,onlyLeft:true,wall:{wallCalls+=1;return 1},cpu:{cpuCalls+=1;return 0})
 probe.start()
 check(probe.begin(.onsetSnapshot)==nil,"left-only does not instrument the preceding snapshot")
 probe.stage(1);probe.commit(key:124,owner:12345)
 check(wallCalls==0 && cpuCalls==0 && probe.snapshot().isEmpty,"no clock or records before native left")
 probe.commit(key:123,owner:12345)
 let records=probe.snapshot()
 check(wallCalls==1 && cpuCalls==0 && records.count==1 && records[0].direction==1,"single numeric record after native left only")
 check(!probe.capturesStages && probe.accounting.started==0,"no full spans or stage lookup in left-only mode")
 probe.stopAndWrite()
}
print("PASS \(checks) numeric work profile checks; disabled clocks0, same-thread CPU, invalid/cross-thread omission, bounds, scalar privacy; no OS keys posted")
