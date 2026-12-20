import AppKit
@main enum DisplayCadenceTests {
 static func main(){
  if CommandLine.arguments.count>1 {
   NSApplication.shared.setActivationPolicy(.prohibited)
   LongDisplayCalibration().collect(display:CGMainDisplayID()){phase,data in
    var out=data
    if let phase,let base=phase.base(now:ProcessInfo.processInfo.systemUptime){out["base"]=base;out["firstDown"]=base+6.5}else{exit(1)}
    print(String(data:try! JSONSerialization.data(withJSONObject:out,options:[.sortedKeys]),encoding:.utf8)!)
    NSApplication.shared.terminate(nil)
   }
   NSApplication.shared.run();return
  }
  var checks=0
  func check(_ value:Bool){checks+=1;precondition(value)}
  for period in [0.005,1.0/120,1.0/60,0.02,0.04] {
   let frames=(0..<20).map{100+Double($0)*period}
   let phase=LongDisplayPhase.make(frames:frames)!
   for delta in [-0.001,0,0.001,0.03,0.1] {
    let now=frames.last!+delta,base=phase.base(now:now)!
    check(base>=now-1e-8 && base-now<=period+1e-8)
    let fractional=(base+6.5-phase.reference)/phase.period
    check(abs((fractional-floor(fractional))-0.5)<1e-8)
   }
  }
  for fraction in [0.0,0.35,0.45,0.75,0.99] {
   let p=LongDisplayPhase(reference:100,period:1.0/60),base=LongDisplayPhase(reference:100,period:1.0/60).base(now:100.01,fraction:fraction)!
   let cycles=(base+6.5-p.reference)/p.period
   check(abs((cycles-floor(cycles))-fraction)<1e-8 || (fraction==0 && abs(cycles-cycles.rounded())<1e-8))
  }
  for fraction in [-1,1,Double.nan,Double.infinity]{check(LongDisplayPhase(reference:100,period:1.0/60).base(now:100.01,fraction:fraction)==nil)}
  for period in [0.005,1.0/120,1.0/60,0.02,0.04] {
   let phase=LongDisplayPhase(reference:100,period:period)
   let base=phase.base(now:100.01,fraction:0.45,alignedOffset:14.68)!
   let cycles=(base+6.5+14.68-phase.reference)/period
   check(base>=100.01-1e-8 && base-100.01<=period+1e-8)
   check(abs((cycles-floor(cycles))-0.45)<1e-8)
  }
  for offset in [-1,17,Double.nan,Double.infinity]{check(LongDisplayPhase(reference:100,period:1.0/60).base(now:100.01,alignedOffset:offset)==nil)}
  check(LongFramePhaseSelection.fraction(raw:nil,frameGrid:true)==0.45)
  check(LongFramePhaseSelection.fraction(raw:nil,frameGrid:false)==0.5)
  for raw in ["0.35","0.45"] {
   check(LongFramePhaseSelection.fraction(raw:raw,frameGrid:true)==Double(raw))
   check(LongFramePhaseSelection.fraction(raw:raw,frameGrid:false)==nil)
   let proof:[String:Any]=["targetPhaseFraction":Double(raw)!,"phaseSelectionSchema":1,"phaseOverrideRequested":true]
   check(LongFramePhaseSelection.proofMatches(proof,raw:raw))
   check(!LongFramePhaseSelection.proofMatches(proof,raw:nil))
   for key in proof.keys {var missing=proof;missing.removeValue(forKey:key);check(!LongFramePhaseSelection.proofMatches(missing,raw:raw))}
   var mismatched=proof;mismatched["targetPhaseFraction"]=Double(raw)==0.35 ? 0.45:0.35
   check(!LongFramePhaseSelection.proofMatches(mismatched,raw:raw))
  }
  check(LongFramePhaseSelection.proofMatches(["targetPhaseFraction":0.45],raw:nil))
  for raw in ["","0.3","0.5","-1","NaN","inf"] {check(LongFramePhaseSelection.fraction(raw:raw,frameGrid:true)==nil)}
  let invalid:[[Double]]=[[],[1],Array(repeating:1.0,count:10),(0..<20).map{Double($0)*0.1},(0..<7).map{100+Double($0)*0.016},[100,100.016,100.032,Double.nan,100.064,100.08,100.096,100.112]]
  for frames in invalid {check(LongDisplayPhase.make(frames:frames)==nil)}
  let p=LongDisplayPhase(reference:100,period:1.0/60)
  for now in [-1,0,Double.nan,Double.infinity,99,101]{check(p.base(now:now)==nil)}
  print("PASS \(checks) display cadence grid, fixed phase, stale/invalid clocks and unsupported periods; no AX/keys/source actions")
 }
}
