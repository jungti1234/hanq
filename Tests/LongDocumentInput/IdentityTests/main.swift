import Foundation
import Darwin
var count=0
func check(_ v:Bool){count+=1;precondition(v,"identity \(count)")}
let child=Process();child.executableURL=URL(fileURLWithPath:"/bin/sleep");child.arguments=["10"];try child.run()
let pid=Int(child.processIdentifier)
let identity=LongProductIdentity(pid:pid,path:"/bin/sleep")
check(identity.alive)
check(!LongProductIdentity(pid:pid,path:"/bin/false").alive)
check(!LongProductIdentity(pid:0,path:"/bin/sleep").alive)
for _ in 0..<100{check(identity.alive)}
child.terminate();child.waitUntilExit();check(!identity.alive)
check(!LongProductIdentity(pid:pid,path:"/bin/sleep").alive)
print("PASS \(count) live kernel identity, wrong path/PID and fresh rejection after termination; no keys/AX/source actions")
