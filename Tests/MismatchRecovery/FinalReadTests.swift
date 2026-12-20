import AppKit
func runFinalReadTests(){
 var count=0
 func check(_ b:Bool){count+=1;probeTestCheck(b)}
 let empty=NSRange(location:1,length:0)
 func run(value:String="abc",range:NSRange?=nil,expected:String?=nil,status:AXError = .success,list:[AnyObject]?=["" as NSString,"abc" as NSString],selectedStatus:AXError = .success,selectedText:String?="",scalar:String?="abc",after:NSRange?=nil,missingRange:Bool=false)->(MismatchTextReader.FinalValues?,[String]){
  var calls:[String]=[];let selection=range ?? empty
  let result=MismatchTextReader.verifiedFinalValues(value:value,selection:selection,expectedSelected:expected,batch:{calls.append("batch");return (status,list)},selected:{calls.append("selected");return (selectedStatus,selectedText)},scalarValue:{calls.append("value");return scalar},finalRange:{calls.append("range");return missingRange ? nil:(after ?? selection)})
  return (result,calls)
 }
 let errors:[AXError]=[.success,.failure,.illegalArgument,.invalidUIElement,.cannotComplete,.attributeUnsupported,.actionUnsupported,.notificationUnsupported,.notImplemented,.notificationAlreadyRegistered,.notificationNotRegistered,.apiDisabled,.noValue,.parameterizedAttributeUnsupported,.notEnoughPrecision]
 for error in errors {
  let (result,calls)=run(status:error)
  let fallback=MismatchTextReader.unsupportedFinalBatch(error)
  check((result != nil)==(error == .success || fallback))
  check(calls==(error == .success ? ["batch","range"]:(fallback ? ["batch","selected","value","range"]:["batch"])))
  var code=error;let wrapped=AXValueCreate(.axError,&code)!
  let (valueResult,valueCalls)=run(list:[NSNull(),wrapped])
  check((valueResult != nil)==fallback)
  check(valueCalls==(fallback ? ["batch","selected","value","range"]:["batch"]))
 }
 for list:[AnyObject]? in [nil,[],["abc" as NSString],["" as NSString,"abc" as NSString,NSNull()],[NSNull(),NSNumber(value:3)]] {
  let (result,calls)=run(list:list);check(result==nil && calls==["batch"])
 }
 for error in errors {
  let (result,calls)=run(status:.attributeUnsupported,selectedStatus:error)
  check(result?.value=="abc" && calls==["batch","selected","value","range"])
 }
 let (changed,changedCalls)=run(list:["" as NSString,"changed" as NSString]);check(changed==nil && changedCalls==["batch"])
 let (caret,caretCalls)=run(after:NSRange(location:2,length:0));check(caret==nil && caretCalls==["batch","range"])
 let (missing,missingCalls)=run(missingRange:true);check(missing==nil && missingCalls==["batch","range"])
 let (notes,notesCalls)=run(value:"",range:NSRange(location:0,length:0),selectedStatus:.noValue,selectedText:nil,scalar:"")
 check(notes?.value=="" && notes?.selected==nil && notesCalls==["selected","value","range"])
 let selected=NSRange(location:1,length:1)
 let (good,calls)=run(range:selected,expected:"b",selectedText:"b");check(good?.selected=="b" && calls==["selected","value","range"])
 let (wrong,wrongCalls)=run(range:selected,expected:"b",selectedText:"c");check(wrong==nil && wrongCalls==["selected"])
 let (denied,deniedCalls)=run(range:selected,expected:"b",selectedStatus:.cannotComplete,selectedText:"b");check(denied==nil && deniedCalls==["selected"])
 let (unicode,unicodeCalls)=run(value:"가",list:[NSNull(),"가" as NSString]);check(unicode != nil && unicodeCalls==["batch","range"])
 let (astral,astralCalls)=run(value:"a🙂b",range:NSRange(location:1,length:2),expected:"🙂",selectedText:"🙂",scalar:"a🙂b");check(astral?.selected=="🙂" && astralCalls==["selected","value","range"])
 let (invalid,invalidCalls)=run(range:NSRange(location:-1,length:0));check(invalid==nil && invalidCalls.isEmpty)
 print("PASS \(count) final AX batch/scalar equivalence, no timeout retry, empty/selected legacy order, complete-body/caret/Unicode checks; injected reads only")
}
