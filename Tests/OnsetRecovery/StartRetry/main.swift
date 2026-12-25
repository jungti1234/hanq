import AppKit

// A gate that could not start because the new front app was not readable yet is
// not a failure. Real failures keep their backoff. No event tap is created here.
func check(_ ok:Bool,_ name:String){if !ok{FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8));exit(1)};print("ok \(name)")}
func wait(_ seconds:Double,until done:()->Bool={false}){
    let end=ProcessInfo.processInfo.systemUptime+seconds
    while ProcessInfo.processInfo.systemUptime<end,!done(){RunLoop.main.run(until:Date().addingTimeInterval(0.002))}
}
func make(_ launch:@escaping(OnsetRecoveryController,OnsetRecoveryEngine)->Void)->OnsetRecoveryController{
    let c=OnsetRecoveryController();c.active=true
    c.launchEngine={[weak c] e in guard let c else{return};launch(c,e)}
    return c
}
var front:pid_t=42,launches=0

// Unreadable twice, then readable: back within a fraction of the old one second.
var c=make{_,e in launches+=1;if launches>2{e.gate=OnsetInputGate(marker:e.marker);e.enabled=true}}
c.testConditions={(true,true,false,front)}
let began=ProcessInfo.processInfo.systemUptime;c.tick()
check(launches==1 && c.engine?.enabled==false && !c.failed,"an unreadable front app is not counted as a failure")
wait(0.5,until:{c.engine?.enabled==true})
check(c.engine?.enabled==true && launches==3 && ProcessInfo.processInfo.systemUptime-began<0.4,"observation starts as soon as the app is readable")
check(c.retryDelay==1 && c.startRetries==0,"backoff untouched and retries reset")
wait(0.1);check(launches==3,"no further restart once running")

// Never readable: a bounded burst, then only the periodic tick. Held keys move along.
launches=0;c=make{_,_ in launches+=1};c.testConditions={(true,true,false,front)}
c.tick();c.engine!.retainedInput=[CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true)!]
wait(0.5);check(launches==11,"short retries are bounded")
c.tick();wait(0.1);check(launches==12,"the periodic tick still looks once each time")
check(c.engine!.retainedInput.count==1 && c.engine!.pending.isEmpty,"held input survives the retries")
front=43;c.tick();wait(0.5);check(launches==23,"another app gets its own retries")

// Lost permission or stop during the burst ends it.
launches=0;var ready=true;c=make{_,_ in launches+=1};c.testConditions={(true,ready,false,front)}
c.tick();ready=false;wait(0.1);check(launches==1,"no retry without permission")
launches=0;ready=true;c=make{_,_ in launches+=1};c.testConditions={(true,ready,false,front)}
c.tick();c.stop();wait(0.1);check(launches==1,"no retry after stop")

// A gate that was made and then failed is a real failure and still waits.
launches=0;c=make{_,e in launches+=1;e.gate=OnsetInputGate(marker:e.marker)};c.testConditions={(true,true,false,front)}
c.tick();wait(0.3);c.tick()
check(launches==1 && c.failed && c.retryDelay==2,"a gate that failed keeps the one second backoff")
print("PASS start retry; no OS keys posted")
