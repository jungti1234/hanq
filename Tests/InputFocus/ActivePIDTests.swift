import AppKit
import Carbon

private struct FrontStep {let status:Int16;let high:UInt32;let low:UInt32}
private final class PIDScript {
    var fronts:[FrontStep]
    var status:Int32
    var value:pid_t
    var calls:[String]=[]
    init(_ fronts:[FrontStep],_ status:Int32=0,_ value:pid_t=12345){self.fronts=fronts;self.status=status;self.value=value}
}
private var pidScript:PIDScript?
private func scriptedFront(_ pointer:UnsafeMutablePointer<ProcessSerialNumber>)->Int16 {
    guard let script=pidScript,!script.fronts.isEmpty else{fputs("FAIL: unscripted front call\n",stderr);exit(1)}
    script.calls.append("front");let row=script.fronts.removeFirst();pointer.pointee=ProcessSerialNumber(highLongOfPSN:row.high,lowLongOfPSN:row.low);return row.status
}
private func scriptedPID(_ pointer:UnsafePointer<ProcessSerialNumber>,_ output:UnsafeMutablePointer<pid_t>)->Int32 {
    guard let script=pidScript else{exit(1)};script.calls.append("pid");output.pointee=script.value;return script.status
}
func runActiveApplicationPIDTests() {
    var assertions=0
    func require(_ value:Bool,_ reason:String) {assertions+=1;if !value{fputs("FAIL: active PID \(reason)\n",stderr);exit(1)}}
    let a=FrontStep(status:0,high:1,low:2),b=FrontStep(status:0,high:1,low:3),high=FrontStep(status:0,high:2,low:2),bad=FrontStep(status:-50,high:1,low:2)
    for mode in ["steady","first-error","pid-error","pid-zero","pid-negative","last-error","low-changed","high-changed","nil-fallback"] {
        let frames:[FrontStep]
        switch mode {case "first-error","nil-fallback":frames=[bad];case "last-error":frames=[a,bad];case "low-changed":frames=[a,b];case "high-changed":frames=[a,high];default:frames=[a,a]}
        let script=PIDScript(frames,mode=="pid-error" ? -600:0,mode=="pid-zero" ? 0:(mode=="pid-negative" ? -1:12345));pidScript=script
        var fallbacks=0
        let result=ActiveApplicationPID.resolve(front:scriptedFront,pid:scriptedPID,fallback:{fallbacks+=1;return mode=="nil-fallback" ? nil:54321})
        require(result==(mode=="steady" ? 12345:(mode=="nil-fallback" ? nil:54321)),mode+" wrong result")
        require(fallbacks==(mode=="steady" ? 0:1),mode+" fallback duplicated or skipped")
        let expected:[String]
        if ["first-error","nil-fallback"].contains(mode){expected=["front"]}
        else if ["pid-error","pid-zero","pid-negative"].contains(mode){expected=["front","pid"]}
        else{expected=["front","pid","front"]}
        require(script.calls==expected,mode+" API order")
    }
    for pid in [pid_t(12345),pid_t(54321),pid_t(12345)] {
        pidScript=PIDScript([a,a],0,pid)
        require(ActiveApplicationPID.resolve(front:scriptedFront,pid:scriptedPID,fallback:{nil})==pid,"cached prior PID")
    }
    var fallbackCalls=0
    require(ActiveApplicationPID.current(allowFast:false,mainThread:true,fallback:{fallbackCalls+=1;return 99})==99,"unknown OS fallback")
    require(ActiveApplicationPID.current(allowFast:true,mainThread:false,fallback:{fallbackCalls+=1;return 100})==100,"worker thread fallback")
    require(fallbackCalls==2,"fallback freshness")
    for version in [OperatingSystemVersion(majorVersion:13,minorVersion:0,patchVersion:0),.init(majorVersion:15,minorVersion:7,patchVersion:8),.init(majorVersion:15,minorVersion:7,patchVersion:10),.init(majorVersion:16,minorVersion:0,patchVersion:0)] {require(!ActiveApplicationPID.verifiedOS(version),"unvalidated OS enabled")}
    require(ActiveApplicationPID.verifiedOS(.init(majorVersion:15,minorVersion:7,patchVersion:9)),"validated OS disabled")
    require(ActiveApplicationPID.load(path:"/private/tmp/hanq-no-such-front-api.dylib")==nil,"missing library not refused")
    require(ActiveApplicationPID.load(path:"/usr/lib/libSystem.B.dylib")==nil,"missing symbols not refused")
    pidScript=nil
    print("PASS \(assertions) fresh active PID checks; stable double-read, invalid/error/change fallback, no stale reuse, unknown OS/worker/missing symbols fallback; no keys, source or focus changes")
}
