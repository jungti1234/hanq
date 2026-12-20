import AppKit
import Carbon
let root=URL(fileURLWithPath:CommandLine.arguments[1])
var expected:pid_t=0,records:[[String:Any]]=[],clipped=false,disabled=false
let tap=CGEvent.tapCreate(tap:.cghidEventTap,place:.headInsertEventTap,options:.listenOnly,eventsOfInterest:[CGEventType.keyDown,.keyUp,.flagsChanged].reduce(0){$0|(1 << $1.rawValue)},callback:{_,type,event,_ in
 if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput{disabled=true;return Unmanaged.passUnretained(event)}
 if expected>0,event.getIntegerValueField(.eventSourceUnixProcessID)==Int64(expected) {
  if records.count<2000{records.append(["type":type.rawValue,"sourcePID":expected,"targetPID":event.getIntegerValueField(.eventTargetUnixProcessID),"time":ProcessInfo.processInfo.systemUptime])}else{clipped=true}
 }
 return Unmanaged.passUnretained(event)
},userInfo:nil)
guard let tap,let source=CFMachPortCreateRunLoopSource(nil,tap,0) else{exit(2)}
CFRunLoopAddSource(CFRunLoopGetCurrent(),source,.commonModes)
try JSONSerialization.data(withJSONObject:["ready":true,"listenOnly":true,"scope":"metadata for the bound synthetic sender only; no key codes/text, no filtering/mutation"] ).write(to:root.appendingPathComponent("target-probe-ready.json"),options:.atomic)
let until=ProcessInfo.processInfo.systemUptime+45
while ProcessInfo.processInfo.systemUptime<until && !FileManager.default.fileExists(atPath:root.appendingPathComponent("stop").path) {
 if expected==0,let data=try? String(contentsOf:root.appendingPathComponent("trial/sender-pid.txt"),encoding:.utf8),let pid=pid_t(data.trimmingCharacters(in:.whitespacesAndNewlines)){expected=pid}
 RunLoop.current.run(until:Date().addingTimeInterval(0.005))
}
CGEvent.tapEnable(tap:tap,enable:false);CFMachPortInvalidate(tap)
try JSONSerialization.data(withJSONObject:["scope":"separate metadata profiling only; all original AX guards retained; no key codes or actual text","sourcePID":expected,"disabled":disabled,"clipped":clipped,"records":records],options:[.sortedKeys]).write(to:root.appendingPathComponent("target-metadata.json"),options:.atomic)
