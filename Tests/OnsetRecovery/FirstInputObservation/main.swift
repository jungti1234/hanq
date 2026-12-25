import AppKit
// The same scenarios run on the released engine (BASE) and on the candidate.
var checks=0,failures=0
func check(_ v:Bool,_ name:String){checks+=1;if !v{failures+=1;print("FAIL",name)}}
func key(_ code:UInt16,_ down:Bool=true)->CGEvent{let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!;e.flags=[];return e}
final class Case {
 let e=OnsetRecoveryEngine();let field=AXUIElementCreateApplication(1234);var g:OnsetInputGate!
 var inside=false,text="",caret=0,length=0,source=onsetKoreanID,failure="not_supported_text_field",reads=0,edits=0,posts=0
 init(){
  g=OnsetInputGate(marker:e.marker);g.beat();e.gate=g;e.enabled=true
  #if !HANQ_OLD_FIRST_READ
  e.awaitingFirstObservation=true
  #endif
  e.testCommitComposition={_ in true};e.testSource={self.source};e.testCanSelect={true}
  e.testSnapshot={self.reads+=1;guard self.inside else{self.e.unavailableReason=self.failure;return nil}
   return OnsetSnapshot(element:self.field,text:self.text,selection:NSRange(location:self.caret,length:self.length))}
  e.testSetRange={_,r in self.edits+=1;self.caret=r.location;self.length=r.length;return .success}
  e.testPost={v in self.posts+=1;_ = self.g.receive(v.type,v);self.caret=self.text.utf16.count;self.length=0}
 }
 // The page moves focus on keydown and inserts the uncomposed onset itself.
 func first(_ v:CGEvent=key(1),into prior:String="",body:String?=nil){
  e.observeDeferredBeforeInput(v.type,v);let r=reads
  check(g.receive(v.type,v) != nil,"first key always passes");check(g.held.isEmpty,"first key never holds input")
  readsBeforeKey=r;inside=true;text=body ?? prior+"ㄴ";caret=text.utf16.count
  _ = g.receive(.keyUp,key(1,false))
 }
 var readsBeforeKey=0
 func settle(){e.sample();RunLoop.current.run(until:Date().addingTimeInterval(0.05))}
}
let result:(Case)->String={ $0.edits==1 && $0.posts==2 && !$0.e.recovering ? "보정":"그대로" }
let unseen=Case();unseen.first();unseen.settle();print("RESULT 재시작 뒤 조회 없이 첫 S:",result(unseen),"S 전 조회",unseen.readsBeforeKey)
let seen=Case();seen.e.sample();seen.first();seen.settle();print("RESULT 정기 조회 뒤 첫 S:",result(seen),"S 전 조회",seen.readsBeforeKey)
check(result(seen)=="보정","an observed session repairs in both builds")
#if !HANQ_OLD_FIRST_READ
check(result(unseen)=="보정","an unobserved session repairs after one read");check(unseen.readsBeforeKey==1,"exactly one read before the key")
check(seen.readsBeforeKey==1,"no extra read after a conclusive periodic read")
do{let c=Case();c.first();c.settle();let n=c.reads;c.e.observeDeferredBeforeInput(.keyUp,key(1,false));c.e.observeFirstInput(.keyDown,key(31));check(c.reads==n,"later keys add no first read")}
do{let c=Case();c.failure="focused_element_unreadable";c.e.observeDeferredBeforeInput(.keyDown,key(1));c.e.observeDeferredBeforeInput(.keyDown,key(1));check(c.reads==1,"an unreadable app is read once, not on every key")
 _ = c.g.receive(.keyDown,key(1));check(c.g.reservation()==nil,"an unreadable focus is not treated as outside")}
do{let c=Case();c.failure="focused_element_unreadable";c.e.sample();c.failure="not_supported_text_field";let n=c.reads;c.first();c.settle();check(c.readsBeforeKey==n+1 && result(c)=="보정","a failed periodic read does not use up the first read")}
do{let c=Case();c.first(into:"가나");c.settle();check(c.edits==0 && c.posts==0,"unknown prior text is never edited")}
do{let c=Case();c.first(body:"ㄱㄴ");c.settle();check(c.edits==0 && c.posts==0,"an extra jamo is never edited")}
do{let c=Case();c.inside=true;c.first();check(c.g.reservation()==nil,"focus already in the editor reserves nothing");c.settle();check(c.edits==0 && c.posts==0,"typing in the editor is not repaired")}
do{let c=Case();c.source="com.apple.keylayout.ABC";c.e.observeDeferredBeforeInput(.keyDown,key(1));check(c.reads==0,"ABC adds no read")}
for (name,flags) in [("command",CGEventFlags.maskCommand),("control",.maskControl),("option",.maskAlternate),("caps",.maskAlphaShift)]{let c=Case();let v=key(1);v.flags=flags;c.e.observeDeferredBeforeInput(.keyDown,v);check(c.reads==0,"\(name) adds no read")}
do{let c=Case();let v=key(1);v.setIntegerValueField(.keyboardEventAutorepeat,value:1);c.e.observeDeferredBeforeInput(.keyDown,v);check(c.reads==0,"autorepeat adds no read")}
do{let c=Case();c.e.observeDeferredBeforeInput(.keyDown,key(40));c.e.observeDeferredBeforeInput(.keyDown,key(49));check(c.reads==0,"a vowel or space adds no read")}
do{let c=Case();c.e.observeDeferredBeforeInput(.leftMouseDown,CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:.zero,mouseButton:.left)!);check(c.reads==0,"a click adds no read")}
do{let c=Case();c.e.waitingForContext=true;c.e.observeFirstInput(.keyDown,key(1));check(c.reads==0,"a paused engine adds no read")}
do{let c=Case();c.e.enabled=false;c.e.observeFirstInput(.keyDown,key(1));check(c.reads==0,"a stopped engine adds no read")}
#endif
print("\(failures==0 ? "PASS":"FAIL") \(checks) checks; no OS keys posted");exit(failures==0 ? 0:1)
