import Foundation
@main enum EvidenceLoaderTests {
 static func main(){
  var ticks=0,finished=false
  let original:[String:Any] = ["downSequenceUptime":[100.001,100.041,100.081],"postedDowns":3,"passed":true]
  let began=ProcessInfo.processInfo.systemUptime
  let timer=Timer.scheduledTimer(withTimeInterval:0.002,repeats:true){_ in ticks+=1}
  LongSenderEvidenceLoader.load(URL(fileURLWithPath:"/unused-injected-reader"),read:{_ in
   precondition(!Thread.isMainThread)
   Thread.sleep(forTimeInterval:0.08)
   return original
  }){value,evidence in
   precondition(Thread.isMainThread && evidence["readOffMainThread"] as? Bool==true && evidence["deliveredOnMainThread"] as? Bool==true)
   precondition(value?["downSequenceUptime"] as? [Double] == original["downSequenceUptime"] as? [Double])
   precondition(value?["postedDowns"] as? Int==3 && value?["passed"] as? Bool==true)
   precondition(evidence["readEndedUptime"] as! Double >= evidence["beganUptime"] as! Double)
   precondition(evidence["deliveredUptime"] as! Double >= evidence["readEndedUptime"] as! Double)
   finished=true
  }
  while !finished && ProcessInfo.processInfo.systemUptime-began<2{RunLoop.main.run(until:Date().addingTimeInterval(0.002))}
  timer.invalidate();precondition(finished && ticks>=5,"blocked AppKit/main event loop during evidence read")
  var nilFinished=false
  LongSenderEvidenceLoader.load(URL(fileURLWithPath:"/unused-injected-reader"),read:{_ in nil}){value,evidence in
   precondition(value==nil && evidence["deliveredOnMainThread"] as? Bool==true);nilFinished=true
  }
  while !nilFinished && ProcessInfo.processInfo.systemUptime-began<3{RunLoop.main.run(until:Date().addingTimeInterval(0.002))}
  precondition(nilFinished)
  print("PASS blocked-reader main-loop responsiveness, complete original data/timestamps, main callback and failed evidence delivery; no AX/keys/source actions")
 }
}
