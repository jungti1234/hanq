import Foundation
import Darwin

struct Usage:Codable {
    let time,readBegan,readEnded,cpuSeconds:Double
    let readBytes,writtenBytes,logicalWrites,wakeups:UInt64
}
var scale=mach_timebase_info_data_t();mach_timebase_info(&scale)
let clockScale=Double(scale.numer)/Double(scale.denom)/1e9
func uptime()->Double{Double(mach_absolute_time())*clockScale}
func sample(_ pid:pid_t)throws->Usage {
    var value=rusage_info_v4();let began=uptime()
    let status=withUnsafeMutableBytes(of:&value){proc_pid_rusage(pid,RUSAGE_INFO_V4,$0.baseAddress!.assumingMemoryBound(to:rusage_info_t?.self))}
    let ended=uptime()
    guard status==0 else{throw NSError(domain:"sample_unavailable",code:Int(errno))}
    return .init(time:(began+ended)/2,readBegan:began,readEnded:ended,cpuSeconds:Double(value.ri_user_time+value.ri_system_time)*Double(scale.numer)/Double(scale.denom)/1e9,readBytes:value.ri_diskio_bytesread,writtenBytes:value.ri_diskio_byteswritten,logicalWrites:value.ri_logical_writes,wakeups:value.ri_interrupt_wkups)
}
func selfCPU()->Double {var r=rusage();getrusage(RUSAGE_SELF,&r);return Double(r.ru_utime.tv_sec+r.ru_stime.tv_sec)+Double(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6}
if CommandLine.arguments.count==2,CommandLine.arguments[1]=="--clock" {print(ProcessInfo.processInfo.systemUptime);exit(0)}
if CommandLine.arguments.count==2,CommandLine.arguments[1]=="--self-test" {
    // Prove that direct Mach timestamps share the fixture's Foundation epoch.
    // Read-call scheduling is enclosed by actual before/after timestamps.
    for _ in 0..<10000 {
        let before=uptime(),reference=ProcessInfo.processInfo.systemUptime,after=uptime()
        guard before-0.000001<=reference,reference<=after+0.000001 else{fatalError("clock epoch mismatch")}
    }
    let a=try sample(getpid()),x=selfCPU();var sum=0.0
    for i in 0..<2_000_000{sum+=Double(i).squareRoot()}
    let z=selfCPU(),b=try sample(getpid()),delta=b.cpuSeconds-a.cpuSeconds
    guard sum>0,delta>0.001,abs(delta-(z-x))<max(0.002,delta*0.02) else{fatalError("CPU unit/timebase mismatch")}
    print("PASS directMach/Foundation epoch10000 and process CPU mach-timebase vs getrusage self control; no AX/keys/source actions")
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
// Independent bounded-counter protocol: take actual samples on both sides.
// No sample is assigned the scheduled timestamp and no value is interpolated.
struct Result:Encodable {
    let pid:Int;let plan:LongCadencePlan;let idleStart,inputStart,end:Usage
    let samples:[Usage];let sameProcess:Bool;let samplerCPUSeconds:Double
    let identityChecks:Int,maximumIdentityInterval:Double
    let samplingPolicy="counters1s+dense12ms;identity25ms"
    let sourceChanges=0;let method="bounded-counter-v1"
    let scope="HanQ process only; cumulative mach CPU; actual read intervals bracketing fixed boundaries; no interpolation"
}
let boundaries=[plan.idleStart,plan.inputStart,plan.end]
var samples:[Usage]=[],nextIdentity=uptime(),nextCounter=uptime(),lastRead=0.0
var lastIdentity=uptime(),identityChecks=0,maximumIdentityInterval=0.0
while uptime() < plan.end+0.04 {
    let now=uptime()
    guard !FileManager.default.fileExists(atPath:root.appendingPathComponent("quit").path),samples.count<2000 else{exit(3)}
    if now>=nextIdentity {
        guard identity.alive else{exit(3)}
        identityChecks+=1;maximumIdentityInterval=max(maximumIdentityInterval,now-lastIdentity)
        lastIdentity=now;nextIdentity=now+0.025
    }
    let dense=boundaries.contains{abs($0-now)<=0.012001}
    if now>=nextCounter || (dense && now-lastRead>=0.001) {
        guard identity.alive else{exit(3)}
        let point=try sample(pid_t(pid));samples.append(point);lastRead=point.time
        nextCounter=now+1
    }
    let denseEntry=boundaries.map{$0-0.012}.filter{$0>now}.min() ?? Double.infinity
    let nextRead=dense ? lastRead+0.001:nextCounter
    let deadline=min(nextIdentity,nextCounter,nextRead,denseEntry,plan.end+0.04)
    Thread.sleep(forTimeInterval:max(0.0001,deadline-uptime()))
}
func after(_ instant:Double)->Usage {
    guard let value=samples.first(where:{$0.readBegan>=instant}),samples.contains(where:{$0.readEnded<=instant}) else{fatalError("unbracketed boundary")}
    return value
}
try write("cpu-result.json",Result(pid:pid,plan:plan,idleStart:after(plan.idleStart),inputStart:after(plan.inputStart),end:after(plan.end),samples:samples,sameProcess:identity.alive,samplerCPUSeconds:selfCPU()-samplerBeganCPU,identityChecks:identityChecks,maximumIdentityInterval:maximumIdentityInterval))
