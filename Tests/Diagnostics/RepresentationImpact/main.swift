import Foundation
import ApplicationServices
import Darwin
import Carbon
func cpu()->Double {var r=rusage();getrusage(RUSAGE_SELF,&r);return Double(r.ru_utime.tv_sec+r.ru_stime.tv_sec)+Double(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6}
let mode=CommandLine.arguments[1],iterations=Int(CommandLine.arguments[2])!
let count=10000
let prefix=String(repeating:"\u{AC04} ",count:count/2)
let bodies=(0..<16).map {i in (NSMutableString(string:prefix+String(repeating:"\u{3131}\u{314F}\u{3134} ",count:i+1)).copy() as! NSString) as String}
var probe=InputIncidentShapeProbe(),checksum=0
let startCPU=cpu(),start=ProcessInfo.processInfo.systemUptime
for i in 0..<iterations {
    let index=mode=="stable" ? 0:(i%16)
    let body=bodies[index]
    let caret=mode=="caret" ? body.utf16.count-i%32:body.utf16.count
    let value=probe.observe(identity:1,text:body,selection:NSRange(location:caret,length:0),generation:1)
    checksum+=value.content ? 1:0
}
let elapsed=ProcessInfo.processInfo.systemUptime-start,used=cpu()-startCPU
let row:[String:Any]=["mode":mode,"iterations":iterations,"cpuSeconds":used,"wallSeconds":elapsed,"cpuPercent":used/elapsed*100,"cpuMicrosPerObservation":used*1e6/Double(iterations),"checksum":checksum,"globalInput":false,"scope":"isolated snapshot classifier path, no AX/source/capture"]
print(String(data:try JSONSerialization.data(withJSONObject:row,options:[.sortedKeys]),encoding:.utf8)!)
