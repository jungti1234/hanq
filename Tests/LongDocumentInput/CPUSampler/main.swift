import Foundation
import Darwin

struct Usage:Codable {
    let time,readBegan,readEnded,cpuSeconds:Double
    let readBytes,writtenBytes,logicalWrites,wakeups:UInt64
}
var scale=mach_timebase_info_data_t();mach_timebase_info(&scale)
func sample(_ pid:pid_t)throws->Usage {
    var value=rusage_info_v4();let began=ProcessInfo.processInfo.systemUptime
    let status=withUnsafeMutableBytes(of:&value){proc_pid_rusage(pid,RUSAGE_INFO_V4,$0.baseAddress!.assumingMemoryBound(to:rusage_info_t?.self))}
    let ended=ProcessInfo.processInfo.systemUptime
    guard status==0 else{throw NSError(domain:"sample_unavailable",code:Int(errno))}
    return .init(time:(began+ended)/2,readBegan:began,readEnded:ended,cpuSeconds:Double(value.ri_user_time+value.ri_system_time)*Double(scale.numer)/Double(scale.denom)/1e9,readBytes:value.ri_diskio_bytesread,writtenBytes:value.ri_diskio_byteswritten,logicalWrites:value.ri_logical_writes,wakeups:value.ri_interrupt_wkups)
}
func selfCPU()->Double {var r=rusage();getrusage(RUSAGE_SELF,&r);return Double(r.ru_utime.tv_sec+r.ru_stime.tv_sec)+Double(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6}
if CommandLine.arguments.count==2,CommandLine.arguments[1]=="--clock" {print(ProcessInfo.processInfo.systemUptime);exit(0)}
if CommandLine.arguments.count==2,CommandLine.arguments[1]=="--self-test" {
    let a=try sample(getpid()),x=selfCPU();var sum=0.0
    for i in 0..<2_000_000{sum+=Double(i).squareRoot()}
    let z=selfCPU(),b=try sample(getpid()),delta=b.cpuSeconds-a.cpuSeconds
    guard sum>0,delta>0.001,abs(delta-(z-x))<max(0.002,delta*0.02) else{fatalError("CPU unit/timebase mismatch")}
    print("PASS process CPU mach-timebase vs getrusage self control; no AX/keys/source actions")
    exit(0)
}
guard CommandLine.arguments.count==2 else{exit(2)}
_ = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE,0)
let samplerBeganCPU=selfCPU()
let root=URL(fileURLWithPath:CommandLine.arguments[1])
func write<T:Encodable>(_ name:String,_ value:T)throws{try JSONEncoder().encode(value).write(to:root.appendingPathComponent(name),options:.atomic)}
let record=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("product.json"))) as! [String:Any]
let pid=record["main_pid"] as! Int,app=record["app"] as! [String:Any],path=app["path"] as! String
let identity=LongProductIdentity(pid:pid,path:path+"/Contents/MacOS/HanQ")
guard identity.alive else{exit(2)}
let waitEnd=ProcessInfo.processInfo.systemUptime+30
var plan:LongCadencePlan?
while ProcessInfo.processInfo.systemUptime<waitEnd {
    if FileManager.default.fileExists(atPath:root.appendingPathComponent("quit").path){exit(3)}
    if let data=try? Data(contentsOf:root.appendingPathComponent("cpu-plan.json")),let value=try? JSONDecoder().decode(LongCadencePlan.self,from:data){plan=value;break}
    Thread.sleep(forTimeInterval:0.01)
}
guard let plan,plan.valid,plan.idleStart-ProcessInfo.processInfo.systemUptime>0.1,identity.alive else{exit(2)}
try write("cpu-sampler-ready.json",["ready":true])
struct Result:Encodable {let pid:Int;let plan:LongCadencePlan;let idleStart,inputStart,end:Usage;let samples:[Usage];let sameProcess:Bool;let samplerCPUSeconds:Double;let sourceChanges=0;let scope="HanQ process only; mach CPU time; ProcessInfo monotonic clock; fixed boundaries, no interpolation"}
var samples:[Usage]=[],boundaries:[Usage]=[]
for boundary in [plan.idleStart,plan.inputStart,plan.end] {
    var next=ProcessInfo.processInfo.systemUptime
    while true {
        let now=ProcessInfo.processInfo.systemUptime
        if now>=boundary{boundaries.append(try sample(pid_t(pid)));break}
        if boundary-now<=0.015 {
            guard LongDeadlineWait.wait(until:boundary,spin:0.002) else{exit(3)}
            continue
        }
        if now>=next && boundary-now>0.003 {
            guard identity.alive,!FileManager.default.fileExists(atPath:root.appendingPathComponent("quit").path) else{exit(3)}
            samples.append(try sample(pid_t(pid)));next=now+0.025
        }
        Thread.sleep(forTimeInterval:max(0.0001,min(0.005,boundary-ProcessInfo.processInfo.systemUptime)))
    }
}
try write("cpu-result.json",Result(pid:pid,plan:plan,idleStart:boundaries[0],inputStart:boundaries[1],end:boundaries[2],samples:samples,sameProcess:identity.alive,samplerCPUSeconds:selfCPU()-samplerBeganCPU))
