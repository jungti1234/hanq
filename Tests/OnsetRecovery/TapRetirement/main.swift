import AppKit

// Keys handed to a gate before it closes must be answered. A plain Mach port stands
// in for the event tap, so no global tap is made and no key is posted.
func check(_ ok:Bool,_ name:String){if !ok{FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8));exit(1)};print("ok \(name)")}
var order:[String]=[]
func makePort()->(CFMachPort,CFRunLoopSource){
    let port=CFMachPortCreate(nil,{_,message,_,_ in
        order.append("key\(message!.assumingMemoryBound(to:mach_msg_header_t.self).pointee.msgh_id)")
    },nil,nil)!
    let source=CFMachPortCreateRunLoopSource(nil,port,0)!
    CFRunLoopAddSource(CFRunLoopGetCurrent(),source,.commonModes)
    return(port,source)
}
func hand(_ id:Int32,_ port:CFMachPort){
    var header=mach_msg_header_t();header.msgh_bits=UInt32(MACH_MSG_TYPE_MAKE_SEND)
    header.msgh_size=UInt32(MemoryLayout<mach_msg_header_t>.size);header.msgh_remote_port=CFMachPortGetPort(port);header.msgh_id=id
    let sent=mach_msg(&header,MACH_SEND_MSG|MACH_SEND_TIMEOUT,header.msgh_size,0,0,100,0)
    check(sent==KERN_SUCCESS,"key \(id) handed over")
}
let (port,source)=makePort()
hand(1,port);hand(2,port)
OnsetGateThread.retire(port){order.append("disabled");hand(3,port)}
check(order==["key1","key2","disabled","key3"],"queued keys answered before the disable, late one before the port closes")
check(!CFMachPortIsValid(port),"port closed afterwards")
CFRunLoopRemoveSource(CFRunLoopGetCurrent(),source,.commonModes)

// Nothing waiting: closing must not stall the thread that owns the gate.
let (idle,idleSource)=makePort();let began=ProcessInfo.processInfo.systemUptime
OnsetGateThread.retire(idle){}
check(ProcessInfo.processInfo.systemUptime-began<0.08 && !CFMachPortIsValid(idle),"idle gate closes promptly")
CFRunLoopRemoveSource(CFRunLoopGetCurrent(),idleSource,.commonModes)

// A steady stream cannot keep a closing gate alive.
order=[];let (busy,busySource)=makePort();var sending=true;let done=DispatchSemaphore(value:0)
DispatchQueue.global().async{while sending{var h=mach_msg_header_t();h.msgh_bits=UInt32(MACH_MSG_TYPE_MAKE_SEND);h.msgh_size=UInt32(MemoryLayout<mach_msg_header_t>.size);h.msgh_remote_port=CFMachPortGetPort(busy);h.msgh_id=9;_=mach_msg(&h,MACH_SEND_MSG|MACH_SEND_TIMEOUT,h.msgh_size,0,0,1,0)};done.signal()}
let start=ProcessInfo.processInfo.systemUptime;OnsetGateThread.retire(busy){};let took=ProcessInfo.processInfo.systemUptime-start
sending=false;done.wait();check(took<0.3 && !CFMachPortIsValid(busy),"bounded while keys keep coming")
CFRunLoopRemoveSource(CFRunLoopGetCurrent(),busySource,.commonModes)

// The switched-off notice is recorded for a running gate only. Keys still are after it.
var captures:[InputIncidentTrace.Capture]=[],reasons:[String]=[]
let trace=InputIncidentTrace(secureInput:{false},destination:nil,writer:{captures.append($0)})
func tracedGate(_ marker:Int64)->OnsetInputGate {
    let result=OnsetInputGate(marker:marker)
    result.incidentTrace=trace;result.enableIncidentTrace()
    result.failed={reasons.append($0)}
    result.monitorTransition(.started)
    return result
}
let gate=tracedGate(77)
let key=CGEvent(keyboardEventSource:nil,virtualKey:1,keyDown:true)!
key.timestamp=123456789
gate.stop();gate.monitorTransition(.closing)
check(gate.receive(.tapDisabledByUserInput,key) != nil && gate.receive(.tapDisabledByTimeout,key) != nil,"a retired gate passes switched-off notices")
let live=tracedGate(78)
check(gate.receive(.keyDown,key) != nil && live.receive(.keyDown,key) != nil,"both monitors pass the same private event")
gate.monitorTransition(.ended)
_ = live.receive(.tapDisabledByTimeout,key);RunLoop.main.run(until:Date().addingTimeInterval(0.02))
check(reasons==["tap_disabled"] && !live.healthy(),"a running gate still reports a real switch-off")
trace.flush();trace.mark();trace.flush()
let frames=captures.last!.frames.filter{$0.lane == .onset}
let events=frames.filter{$0.kind == .event}
let transitions=frames.filter{$0.kind == .onsetMonitor}.compactMap{$0.onsetMonitor}
check(transitions.map{$0.phase} == [.started,.closing,.started,.ended],"lifecycle distinct from repair stages")
let old=transitions[0].id,new=transitions[2].id
check(old<new && transitions.map{$0.id} == [old,old,new,old],"separate identities survive interleaving")
check(events.count==3 && events[0].event==events[1].event && events[0].event>0 && !events[0].consumed && !events[1].consumed,"no retired notice, no loss or hidden consumption")
check(events.compactMap{$0.onsetMonitor} == [
    .init(id:old,phase:.draining,eventType:CGEventType.keyDown.rawValue),
    .init(id:new,phase:.active,eventType:CGEventType.keyDown.rawValue),
    .init(id:new,phase:.active,eventType:CGEventType.tapDisabledByTimeout.rawValue)
],"retiring and active observers, real disable distinct from scroll")
let codec=DiagnosticPackedCodec()
let decoded=try codec.decode([InputIncidentTrace.Frame].self,from:codec.encode(frames))
check(decoded.map{$0.onsetMonitor}==frames.map{$0.onsetMonitor},"monitor survives packed archive")
var legacy=events[0];legacy.onsetMonitor=nil
let older=try codec.decode(InputIncidentTrace.Frame.self,from:codec.encode(legacy))
check(older.onsetMonitor==nil,"legacy frames remain unlabelled")
for secure in [false,true] {
    var saved:[InputIncidentTrace.Capture]=[]
    let quiet=InputIncidentTrace(secureInput:{secure},destination:nil,initiallyEnabled:secure,writer:{saved.append($0)})
    let test=OnsetInputGate(marker:79);test.incidentTrace=quiet;test.enableIncidentTrace()
    test.monitorTransition(.started);_ = test.receive(.keyDown,key)
    quiet.flush();quiet.mark();quiet.flush()
    check(!saved.flatMap{$0.frames}.contains{$0.onsetMonitor != nil},"no monitor details when disabled or secure")
    if !secure{
        quiet.setCollectionEnabled(true);quiet.flush()
        _ = test.receive(.keyDown,key);quiet.flush();quiet.mark();quiet.flush()
        check(saved.flatMap{$0.frames}.contains{$0.onsetMonitor?.phase == .active},"enabling collection mid-session labels subsequent events")
    }
}
print("PASS tap retirement; no OS keys posted")
