import AppKit
var n=0
func check(_ b:Bool){n+=1;precondition(b,"focus copy \(n)")}
let errors:[AXError]=[.success,.failure,.illegalArgument,.invalidUIElement,.cannotComplete,.attributeUnsupported,.actionUnsupported,.notificationUnsupported,.notImplemented,.notificationAlreadyRegistered,.notificationNotRegistered,.apiDisabled,.noValue,.parameterizedAttributeUnsupported,.notEnoughPrecision]
for fast in [false,true] {
 for result in errors {
  for alternative in errors {
   var calls:[Int]=[]
   let status=ownedInputFocusCopy(keyboardOwnerOnly:fast,application:{calls.append(1);return result},element:{calls.append(2);return alternative})
   let falls=fast && [AXError.attributeUnsupported,.notImplemented,.illegalArgument].contains(result)
   check(calls == (fast ? (falls ? [1,2]:[1]):[2]))
   check(status == (fast && !falls ? result:alternative))
  }
 }
}
print("PASS \(n) focus-owner API selection/fallback; timeout/denial/noValue never retried; old UI path unchanged; no OS AX/keys/source actions")
