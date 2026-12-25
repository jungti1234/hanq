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
let gate=OnsetInputGate(marker:77);var seen:[CGEventType]=[],reasons:[String]=[]
gate.diagnosticEvent={type,_,_,_,_ in seen.append(type)};gate.failed={reasons.append($0)}
let key=CGEvent(keyboardEventSource:nil,virtualKey:1,keyDown:true)!
gate.stop()
check(gate.receive(.tapDisabledByUserInput,key) != nil && gate.receive(.tapDisabledByTimeout,key) != nil && seen.isEmpty,"a retired gate leaves no switched-off record")
check(gate.receive(.keyDown,key) != nil && seen==[.keyDown],"a key answered after retirement is still recorded")
let live=OnsetInputGate(marker:78);seen=[]
live.diagnosticEvent={type,_,_,_,_ in seen.append(type)};live.failed={reasons.append($0)}
_ = live.receive(.tapDisabledByTimeout,key);RunLoop.main.run(until:Date().addingTimeInterval(0.02))
check(seen==[.tapDisabledByTimeout] && reasons==["tap_disabled"] && !live.healthy(),"a running gate still reports a real switch-off")
print("PASS tap retirement; no OS keys posted")
