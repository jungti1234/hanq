import Foundation
import Darwin

func require(_ value:@autoclosure ()->Bool,_ message:String){if !value(){fputs("FAIL: \(message)\n",stderr);exit(1)}}
func row(_ report:[String:Any],_ region:String)->[String:Any] {
    (report["regions"] as! [[String:Any]]).first{$0["region"] as? String==region}!
}
func number(_ row:[String:Any],_ key:String)->Int64 {(row[key] as! NSNumber).int64Value}
@inline(never) func busy(_ iterations:Int)->Double {
    var value=0.0
    for i in 1...iterations {value+=sqrt(Double(i))}
    return value
}
if CommandLine.arguments.contains("--signal-fixture") {
    BasicMonitorMetrics.shared.installControls()
    let timer=DispatchSource.makeTimerSource(queue:.global())
    timer.schedule(deadline:.now(),repeating:.milliseconds(1))
    timer.setEventHandler{_ = BasicMonitorMetrics.shared.measured(.onsetTick){busy(100)}}
    timer.resume();dispatchMain()
}
let disabled=BasicMonitorMetrics(mode:.disabled)
require(!disabled.start(),"disabled cannot collect")
require(disabled.begin(.onsetTick)==nil,"disabled has no span")
require(disabled.measured(.onsetTick){42}==42,"return value unchanged")
require(number(row(disabled.report(),"onsetTick"),"calls")==0,"disabled counts stay zero")

let counts=BasicMonitorMetrics(mode:.counts)
require(counts.start(),"counts starts once");require(!counts.start(),"no reset of an active capture")
DispatchQueue.concurrentPerform(iterations:8){_ in
    for _ in 0..<10_000 {
        counts.count(.idleRequestAttempt)
        require(counts.measured(.mismatchSample){17}==17,"concurrent return")
    }
}
counts.stop();counts.stop()
let countReport=counts.report(),cr=row(countReport,"mismatchSample")
require(number(cr,"calls")==80_000 && number(cr,"finished")==80_000,"atomic counts exact under concurrency")
require(number(cr,"wall")==0 && number(cr,"cpu")==0 && number(cr,"measured")==0,"count-only skips clocks")
require((countReport["events"] as! [String:Int64])["idleRequestAttempt"]==80_000,"event counts exact")

let full=BasicMonitorMetrics(mode:.full);require(full.start(),"full starts")
let outer=full.begin(.onsetTick)
let sleeper=full.begin(.axFocus);usleep(20_000);full.end(sleeper)
let queue=full.queued();usleep(2_000);full.dequeued(queue,.workerQueue)
let cpuSpan=full.begin(.applicationPID);require(busy(300_000)>0,"work executes");full.end(cpuSpan)
full.end(outer)
let wrong=full.begin(.applicationTermination)
DispatchQueue.global().sync{full.end(wrong)}
// DispatchQueue.sync may execute inline; force a genuinely different thread.
let wrong2=full.begin(.textEquality),done=DispatchSemaphore(value:0)
DispatchQueue.global().async{full.end(wrong2);done.signal()};done.wait()
full.stop()
let report=full.report(),sleepRow=row(report,"axFocus"),cpuRow=row(report,"applicationPID"),outerRow=row(report,"onsetTick"),qr=row(report,"workerQueue")
require(number(sleepRow,"wall")>=15_000_000,"AX wall covers the wait")
require(number(sleepRow,"nonrunning")>10_000_000,"wall and CPU are distinct")
require(number(cpuRow,"cpu")>0,"thread CPU measured")
require(number(outerRow,"cpu")>=number(cpuRow,"cpu"),"parent is explicitly inclusive")
require(number(qr,"wall")>0 && number(qr,"cpu")==0 && number(qr,"nonrunning")==0,"queue interval is not thread CPU")
require(number(row(report,"textEquality"),"threadMismatch")==1,"cross-thread CPU span refused")
require(number(row(report,"textEquality"),"measured")==0,"cross-thread span has no fabricated duration")
require(number(cpuRow,"cpuFailure")==0,"CPU clock available")
let hist=cpuRow["cpuHistogram"] as! [Int64]
require(hist.reduce(0,+)==number(cpuRow,"measured"),"histogram count reconciles")
let serialized=String(data:try! JSONSerialization.data(withJSONObject:report),encoding:.utf8)!
for forbidden in ["PRIVATE_TYPED_PAYLOAD","PRIVATE_CLIPBOARD_PAYLOAD","keyboardEventKeycode","sourceID","bundleID"] {
    require(!serialized.contains(forbidden),"private content absent")
}
require(report["nestedRegionsMustNotBeSummed"] as? Bool==true,"overlap caveat exported")
require(report["nonrunningIncludesSchedulerAndIPC"] as? Bool==true,"AX wait caveat exported")
let boundary=BasicMonitorMetrics(mode:.full);require(boundary.start(),"boundary starts")
let pending=boundary.begin(.axBatch);boundary.stop()
require(number(row(boundary.report(),"axBatch"),"pendingAtExport")==1,"pending span explicit")
boundary.end(pending)
let br=row(boundary.report(),"axBatch")
require(number(br,"crossedBoundary")==1 && number(br,"measured")==0 && number(br,"pendingAtExport")==0,"boundary duration excluded")
require(!boundary.start(),"one capture per process; no pointer reset races")
print("PASS: disabled/count/full, exact 80,000 concurrent spans/events, CPU/wait/queue distinction, nested overlap, wrong thread, boundary, histograms and closed-schema privacy")
