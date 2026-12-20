import AppKit
import Carbon
NSApplication.shared.setActivationPolicy(.prohibited)
guard AXIsProcessTrusted() else{fatalError("AX unavailable")}
let root=AXUIElementCreateSystemWide();AXUIElementSetMessagingTimeout(root,0.05)
func owner(_ value:CFTypeRef?)->Int {
 guard let value,CFGetTypeID(value)==AXUIElementGetTypeID() else{return -1}
 var pid:pid_t=0;return AXUIElementGetPid(value as! AXUIElement,&pid) == .success ? Int(pid):-1
}
var rows:[[String:Any]]=[]
for i in 0..<60 {
 CFRunLoopRunInMode(.defaultMode,0.00001,false)
 var value:CFTypeRef?,array:CFArray?
 let a=ProcessInfo.processInfo.systemUptime
 let one=AXUIElementCopyAttributeValue(root,kAXFocusedUIElementAttribute as CFString,&value)
 let z=ProcessInfo.processInfo.systemUptime
 let batch=AXUIElementCopyMultipleAttributeValues(root,[kAXFocusedUIElementAttribute] as CFArray,[],&array)
 let e=ProcessInfo.processInfo.systemUptime
 let values=array as? [AnyObject]
 rows.append(["ordinal":i,"singleStatus":one.rawValue,"batchStatus":batch.rawValue,"singleOwner":owner(value),"batchOwner":owner(values?.first),"singleMs":(z-a)*1000,"batchMs":(e-z)*1000])
 Thread.sleep(forTimeInterval:0.002)
}
print(String(data:try JSONSerialization.data(withJSONObject:["scope":"read-only focus owner/query cost only; no text, keys, source or activation; not ordinaryCPU comparison","rows":rows],options:[.sortedKeys]),encoding:.utf8)!)
