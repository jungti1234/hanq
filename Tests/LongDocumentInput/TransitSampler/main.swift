import ApplicationServices
import Foundation
import Darwin

final class Endpoint {let owner:Probe,location:Int;init(_ owner:Probe,_ location:Int){self.owner=owner;self.location=location}}
final class Probe {
 let root:URL,producer:LongProductIdentity,recorder:LongTransitRecorder
 var taps:[CFMachPort]=[],sources:[CFRunLoopSource]=[],endpoints:[Endpoint]=[],timer:CFRunLoopTimer?
 var plan:LongCadencePlan?,finished=false,disabled=0,invalidSender=false
 init(root:URL,pid:Int){self.root=root;producer=LongProductIdentity(pid:pid,path:root.appendingPathComponent("sender").path);recorder=LongTransitRecorder(producerPID:pid)}
 func write(_ name:String,_ value:Any){do{try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]).write(to:root.appendingPathComponent(name),options:.atomic)}catch{exit(2)}}
 func install()->Bool {
  guard producer.alive else{return false}
  let places:[(CGEventTapLocation,CGEventTapPlacement)]=[(.cghidEventTap,.headInsertEventTap),(.cghidEventTap,.tailAppendEventTap),(.cgSessionEventTap,.headInsertEventTap),(.cgSessionEventTap,.tailAppendEventTap),(.cgAnnotatedSessionEventTap,.headInsertEventTap)]
  for (index,pair) in places.enumerated(){
   let (location,place)=pair
   let context=Endpoint(self,index);endpoints.append(context)
   guard let tap=CGEvent.tapCreate(tap:location,place:place,options:.listenOnly,eventsOfInterest:CGEventMask(1)<<CGEventType.keyDown.rawValue,callback:{_,type,event,raw in
    guard let raw else{return Unmanaged.passUnretained(event)}
    let context=Unmanaged<Endpoint>.fromOpaque(raw).takeUnretainedValue(),owner=context.owner
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {owner.disabled+=1;return Unmanaged.passUnretained(event)}
    let time=ProcessInfo.processInfo.systemUptime
    if type == .keyDown,let plan=owner.plan,time>=plan.firstDown-0.02,time<plan.end,!owner.finished {
     owner.recorder.observe(location:context.location,timestamp:event.timestamp,sourcePID:Int(event.getIntegerValueField(.eventSourceUnixProcessID)),tag:event.getIntegerValueField(.eventSourceUserData),time:time)
    }
    return Unmanaged.passUnretained(event)
   },userInfo:Unmanaged.passUnretained(context).toOpaque()),let source=CFMachPortCreateRunLoopSource(nil,tap,0) else{return false}
   taps.append(tap);sources.append(source);CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
  }
  return taps.count==5 && taps.allSatisfy{CGEvent.tapIsEnabled(tap:$0)}
 }
 func tick(){
  guard !finished else{return}
  if plan==nil,let data=try? Data(contentsOf:root.appendingPathComponent("cpu-plan.json")),let p=try? JSONDecoder().decode(LongCadencePlan.self,from:data),p.valid {plan=p}
  if !producer.alive {invalidSender=true;finish();return}
  if FileManager.default.fileExists(atPath:root.appendingPathComponent("quit").path) || plan.map({ProcessInfo.processInfo.systemUptime >= $0.end+0.03}) == true {finish()}
 }
 func finish(){
  guard !finished else{return};finished=true
  let enabled=taps.map{CGEvent.tapIsEnabled(tap:$0)}
  if let timer{CFRunLoopTimerInvalidate(timer)}
  for (tap,source) in zip(taps,sources){CGEvent.tapEnable(tap:tap,enable:false);CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes);CFMachPortInvalidate(tap)}
  let data=(try? JSONEncoder().encode(recorder.points)) ?? Data("[]".utf8)
  write("transit-profile.json",["producerPID":recorder.producerPID,"points":(try? JSONSerialization.jsonObject(with:data)) ?? [],"admittedTimestamps":recorder.admitted.count,"admittedOriginTags":recorder.tags.count,"stages":["HID head","HID tail","session head","session tail","annotated head"],"clipped":recorder.clipped,"disabled":disabled,"allOwnTapsEnabled":enabled.count==5 && enabled.allSatisfy{$0},"producerIdentityValid":!invalidSender,"keysPosted":0,"sourceChanges":0,"modifiesEvents":false,"actualTextStored":false,"scope":"separate listen-only synthetic-producer profile; original event timestamps and native uptime; no keycodes/text/flags; not ordinary CPU evidence"])
  CFRunLoopStop(CFRunLoopGetMain())
 }
 func run(){
  let ready=install();write("transit-ready.json",["ready":ready,"pid":getpid(),"producerPID":recorder.producerPID,"listenPreflight":CGPreflightListenEventAccess(),"axTrusted":AXIsProcessTrusted(),"keysPosted":0,"sourceChanges":0,"modifiesEvents":false])
  guard ready else{finish();exit(3)}
  timer=CFRunLoopTimerCreateWithHandler(nil,CFAbsoluteTimeGetCurrent()+0.025,0.025,0,0){[weak self] _ in self?.tick()}
  if let timer{CFRunLoopAddTimer(CFRunLoopGetMain(),timer,.commonModes)}
  CFRunLoopRun()
 }
}
@main enum Main {
 static func main(){
  if CommandLine.arguments.count==2,CommandLine.arguments[1]=="--preflight" {
   let data=try! JSONSerialization.data(withJSONObject:["listen":CGPreflightListenEventAccess(),"ax":AXIsProcessTrusted(),"keysPosted":0,"sourceChanges":0],options:.sortedKeys);print(String(data:data,encoding:.utf8)!);return
  }
  guard CommandLine.arguments.count==3,let pid=Int(CommandLine.arguments[2]),pid>0 else{exit(2)}
  let probe=Probe(root:URL(fileURLWithPath:CommandLine.arguments[1]),pid:pid);probe.run()
 }
}
