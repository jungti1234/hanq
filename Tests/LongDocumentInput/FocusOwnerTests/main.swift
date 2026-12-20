import AppKit
import Carbon
final class FocusPanel:NSPanel {override var canBecomeKey:Bool{true}}
final class Delegate:NSObject,NSApplicationDelegate {
 let root:URL,panel:Bool
 var window:NSWindow!,field:NSTextField!,timer:Timer?
 var activity:NSObjectProtocol?
 init(root:URL,panel:Bool){self.root=root;self.panel=panel}
 func applicationDidFinishLaunching(_ notification:Notification){
  let frame=NSRect(x:panel ? 650:100,y:330,width:450,height:160)
  if panel {
   let p=FocusPanel(contentRect:frame,styleMask:[.titled,.closable,.nonactivatingPanel],backing:.buffered,defer:false)
   p.isFloatingPanel=true;p.becomesKeyOnlyIfNeeded=false;window=p
  }else{window=NSWindow(contentRect:frame,styleMask:[.titled,.closable],backing:.buffered,defer:false)}
  window.title=panel ? "HanQ owned nonactivating focus test":"HanQ owned focus test"
  field=NSTextField(frame:NSRect(x:20,y:55,width:400,height:30));field.stringValue="synthetic focus owner test";window.contentView?.addSubview(field)
  window.makeKeyAndOrderFront(nil);window.makeFirstResponder(field)
  if !panel{NSApp.activate(ignoringOtherApps:true)}
  try! JSONSerialization.data(withJSONObject:["pid":getpid(),"panel":panel]).write(to:root.appendingPathComponent(panel ? "panel-ready.json":"regular-ready.json"),options:.atomic)
  timer=Timer.scheduledTimer(withTimeInterval:0.05,repeats:true){[weak self] _ in
   guard let self else{return}
   let request=self.root.appendingPathComponent("activity-request.json")
   if let data=try? Data(contentsOf:request),let command=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let on=command["on"] as? Bool {
    try? FileManager.default.removeItem(at:request)
    if on && self.activity==nil{self.activity=ProcessInfo.processInfo.beginActivity(options:[.userInitiatedAllowingIdleSystemSleep,.latencyCritical],reason:"Owned focus response timing test")}
    if !on,let activity=self.activity{ProcessInfo.processInfo.endActivity(activity);self.activity=nil}
    try? JSONSerialization.data(withJSONObject:["on":self.activity != nil,"sequence":command["sequence"] as? Int ?? -1]).write(to:self.root.appendingPathComponent("activity-state.json"),options:.atomic)
   }
   if FileManager.default.fileExists(atPath:self.root.appendingPathComponent(self.panel ? "close-panel":"close-regular").path){self.window.close();NSApp.terminate(nil)}
  }
 }
 func applicationWillTerminate(_ notification:Notification){if let activity{ProcessInfo.processInfo.endActivity(activity);self.activity=nil}}
}
let args=CommandLine.arguments;guard args.count==3 else{exit(2)}
let app=NSApplication.shared,panel=args[2]=="panel";app.setActivationPolicy(panel ? .accessory:.regular)
let delegate=Delegate(root:URL(fileURLWithPath:args[1]),panel:panel);app.delegate=delegate
withExtendedLifetime(delegate){app.run()}
