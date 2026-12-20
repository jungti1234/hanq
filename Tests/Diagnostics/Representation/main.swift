import Foundation
import ApplicationServices
var checks=0
func check(_ v:@autoclosure()->Bool,_ message:String){checks+=1;if !v(){fatalError(message)}}
let nfc="\u{AC04} ",nfd="\u{1100}\u{1161}\u{11AB} ",compat="\u{3131}\u{314F}\u{3134} "
check(nfc==nfd && !nfc.utf16.elementsEqual(nfd.utf16) && nfc != compat,"canonical ambiguity oracle")
func read(_ s:String)->InputIncidentUnicodeEvidence{.read(s,NSRange(location:s.utf16.count,length:0))}
for (s,classes,canonical) in [(nfc,1,false),(nfd,4,true),(compat,2,false),("\u{AC00}\u{11AB}",5,true),("\u{1100}",4,false),("\u{1161}\u{1100}",4,false),("\u{A960}",8,false),("\u{11FF}",8,false),(nfc+nfd+compat,7,true),("",0,false),("private_ascii",0,false)] {
    let v=read(s);check(v.scope==1 && v.classes==classes && v.canonicalPattern==canonical,"fixed Unicode classes/pattern")
}
check(read(String(repeating:compat,count:10000)).leftClipped,"bounded long suffix")
check(read(nfd+String(repeating:"a",count:32)).classes==0,"prefix outside scan cannot leak")
check(!read("\u{1100}"+String(repeating:"a",count:31)+"\u{1161}").canonicalPattern,"no composition across truncated boundary")
check(InputIncidentUnicodeEvidence.read(nfc,NSRange(location:0,length:1)).scope==2,"selection not treated as caret")
for r in [NSRange(location:NSNotFound,length:0),NSRange(location:-1,length:0),NSRange(location:0,length:100),NSRange(location:0,length:-1)] {check(InputIncidentUnicodeEvidence.read(nfc,r).scope==3,"invalid range bounded")}
var probe=InputIncidentShapeProbe()
let a=probe.observe(identity:1,text:nfc,selection:NSRange(location:2,length:0),generation:1)
let b=probe.observe(identity:1,text:nfd,selection:NSRange(location:4,length:0),generation:1)
check(a.unicode?.classes==1 && b.content && b.unicode?.classes==4,"literal change preserved with new evidence")
check(probe.observe(identity:1,text:nfd,selection:NSRange(location:4,length:0),generation:1).unicode==b.unicode,"unchanged cached evidence")
check(probe.observe(identity:1,text:compat,selection:NSRange(location:4,length:0),generation:2).known==false,"generation resets continuity")
var prep=InputIncidentPreparationProbe(),calls=0
let source="com.apple.inputmethod.Korean.390Sebulshik"
func sample(_ t:Double,_ g:Int32=1,_ secure:Bool=false,_ after:String?=nil)->InputIncidentTrace.PreparationEvidence? {
    prep.observe(selected:source,generation:g,time:t,secure:secure){calls+=1;return ("com.apple.keylayout.390Hangul","com.apple.keylayout.390Hangul",after ?? source)}
}
check(sample(0)?.layout==3 && calls==1,"source/layout fixed classification")
check(sample(0.01)==nil && calls==1,"notification flood rate limited")
check(sample(0.2)?.coherent==true && calls==2,"settlement poll available")
_ = sample(1.2);let count=calls
check(sample(1.3)==nil && calls==count,"steady state at most once per second")
check(sample(2.3,1,false,"com.apple.keylayout.ABC")?.coherent==false,"torn query not ready")
check(sample(3,0)==nil && sample(4,1,true)==nil && calls==count+1,"OFF/secure read nothing")
check(sample(4.1)?.clientState==0,"external client explicitly unavailable")
var captures:[InputIncidentTrace.Capture]=[]
let trace=InputIncidentTrace(destination:nil,writer:{captures.append($0)})
trace.shape(.mismatchAX,identity:1,count:nfd.utf16.count,selected:false,editing:false,change:b)
var evidence=InputIncidentTrace.SourceEvidence(selected:3,confirmed:3,target:3,observedAtMilliseconds:10,targetEventMilliseconds:nil,ageClipped:false,confirmedAtMilliseconds:nil,targetAtMilliseconds:nil,confirmedAgeMicros:nil,targetAgeMicros:nil,committed:true,deferred:false,candidatePreserved:false,historyPreserved:false)
evidence.preparation=sample(5.2)
trace.sourceEvidence(.observed,evidence);trace.flush();trace.mark();trace.flush()
let data=try JSONEncoder().encode(captures.last!),decoded=try RecorderTrace.decode(data)
check(decoded.shapeBaselines?.first?.current.evidence.unicode?.classes==4,"strict suffix evidence roundtrip")
check(decoded.frames.first{$0.sourceEvidence != nil}?.sourceEvidence?.preparation?.clientState==0,"strict preparation roundtrip")
let json=String(decoding:data,as:UTF8.self)
for secret in [nfc,nfd,compat,source,"390Hangul","private_ascii"]{check(!json.contains(secret),"no text/ID serialized")}
var object=try JSONSerialization.jsonObject(with:data) as! [String:Any]
func rejects(_ o:[String:Any]){check((try? RecorderTrace.decode(JSONSerialization.data(withJSONObject:o)))==nil,"strict rejects malformed/private evidence")}
let bases=object["shapeBaselines"] as! [[String:Any]],point=bases[0]["current"] as! [String:Any],shape=point["evidence"] as! [String:Any]
for (key,bad) in [("scope",4 as Any),("classes",16),("classes",true),("canonicalPattern",1),("text","private"),("scope",NSNull())] {
    var u=shape["unicode"] as! [String:Any];u[key]=bad;var e=shape;e["unicode"]=u;var p=point;p["evidence"]=e;var bs=bases[0];bs["current"]=p;var o=object;o["shapeBaselines"]=[bs];rejects(o)
}
let rows=object["frames"] as! [[String:Any]],index=rows.firstIndex{$0["sourceEvidence"] != nil}!,se=rows[index]["sourceEvidence"] as! [String:Any]
for (key,bad) in [("layout",8 as Any),("queryMicros",-1),("coherent",1),("clientState",1),("text","private"),("layout",true)] {
    var p=se["preparation"] as! [String:Any];p[key]=bad;var e=se;e["preparation"]=p;var r=rows;r[index]["sourceEvidence"]=e;var o=object;o["frames"]=r;rejects(o)
}
// Legacy records remain valid and explicitly lack these measurements.
func strip(_ p:[String:Any])->[String:Any] {var p=p;var e=p["evidence"] as! [String:Any];e.removeValue(forKey:"unicode");p["evidence"]=e;return p}
var oldBases=bases;oldBases[0]["current"]=strip(point);object["shapeBaselines"]=oldBases
var oldRows=rows
for i in oldRows.indices {
    if var e=oldRows[i]["shapeEvidence"] as? [String:Any]{e.removeValue(forKey:"unicode");oldRows[i]["shapeEvidence"]=e}
    if var e=oldRows[i]["sourceEvidence"] as? [String:Any]{e.removeValue(forKey:"preparation");oldRows[i]["sourceEvidence"]=e}
}
object["frames"]=oldRows
let legacy=try RecorderTrace.decode(JSONSerialization.data(withJSONObject:object))
check(legacy.shapeBaselines?.first?.current.evidence.unicode==nil,"old absence means unmeasured")
if CommandLine.arguments.count>1{try data.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))}
print("PASS \(checks) Unicode/privacy/readiness/throttle/strict/legacy checks; no AX or global input")
