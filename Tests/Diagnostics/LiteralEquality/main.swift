import Foundation
var checks=0
func check(_ value:Bool){checks+=1;if !value{fatalError("literal diagnostic equality check \(checks)")}}
func original(_ a:String,_ b:String)->Bool {CFStringCompare(a as CFString,b as CFString,CFStringCompareFlags(rawValue:0)) == .compareEqualTo}
func verify(_ a:String,_ b:String) {
 let expected=a.utf16.elementsEqual(b.utf16)
 check(original(a,b)==expected)
 check(InputIncidentLiteralText.same(a,b)==expected)
 check(InputIncidentAXEvidence.same(a,b)==expected)
 var probe=InputIncidentShapeProbe()
 let range=NSRange(location:0,length:0)
 let first=probe.observe(identity:1,text:a,selection:range,generation:1)
 let next=probe.observe(identity:1,text:b,selection:range,generation:1)
 check(!first.known && next.known && next.content == !expected)
 check(!probe.observe(identity:1,text:a,selection:range,generation:2).known)
}
let corpus=["","a","b","가","간","간","ㄱㅏㄴ","é","e\u{301}","Å","Å","🙂","\u{fffd}","\u{0000}","\n","\r\n","a\u{301}\u{323}","a\u{323}\u{301}"]
let prefix=String(repeating:"한",count:10000)+"🙂e\u{301} "
for a in corpus {for b in corpus {verify(a,b);verify(prefix+a,prefix+b)}}
var seed:UInt64=275
for i in 0..<1000 {
 seed=seed&*6364136223846793005&+1;let a=prefix+corpus[Int(seed%UInt64(corpus.count))]
 seed=seed&*6364136223846793005&+1;let b=prefix+corpus[Int(seed%UInt64(corpus.count))]
 verify(i%2==0 ? String(NSMutableString(string:a)):a,i%3==0 ? String(NSMutableString(string:b)):b)
}
check("간"=="간" && !InputIncidentLiteralText.same("간","간"))
check(corpus[16]==corpus[17] && !InputIncidentLiteralText.same(corpus[16],corpus[17]))
print("PASS \(checks) production diagnostic literal equality/shape-generation checks; fixed synthetic UTF16, native/NSString storage, growth/deletion, same-length substitutions and canonical order; no AX/global keys/source changes")
