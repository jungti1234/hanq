import AppKit
import Carbon

struct MismatchSnapshotResult {
    let snapshot:MismatchSnapshot?
    let reason:String
    var completedAt:Double=ProcessInfo.processInfo.systemUptime
    var durationMs:Double=0
    var focusMs:Double=0
    var attributesMs:Double=0
    var diagnosticRead:InputIncidentTrace.ReadSpan?=nil
    var verifiedRead=false
    var compositionBlocksResume = false
}

// This worker owns its AX roots. It never reads or mutates MismatchRecoveryEngine state,
// sends keys, edits text, or touches UI. Results are consumed on the main queue.
final class MismatchSnapshotWorker {
    private let queue=DispatchQueue(label:"hanq.mismatch.snapshot",qos:.userInitiated)
    private let readOperation:((pid_t)->MismatchSnapshotResult)?
    init(read:((pid_t)->MismatchSnapshotResult)?=nil){readOperation=read}
    func request(pid:pid_t,semantics:Bool=false,local:Bool=false,preferred:EditorTextWindow?=nil,
                 start:InputIncidentTrace.ReadStart?=nil,checkComposition:Bool=false,completion:@escaping (MismatchSnapshotResult)->Void){
        queue.async {
            var result=self.readOperation?(pid) ?? Self.read(pid:pid,semantics:semantics,local:local,preferred:preferred,start:start)
            if checkComposition, self.readOperation == nil, let field = result.snapshot?.element {
                var raw: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(field, "AXMarkedTextRange" as CFString, &raw)
                result.compositionBlocksResume = Self.blocksResume(status, raw)
            }
            let finished = result
            DispatchQueue.main.async{completion(finished)}
        }
    }
    // An optional mark can veto passive observation. Its absence cannot
    // establish a commit or authorize editing the previous composition.
    static func blocksResume(_ status: AXError, _ raw: CFTypeRef?) -> Bool {
        if status == .attributeUnsupported || status == .noValue { return false }
        var range = CFRange()
        guard status == .success, let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
              AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return true }
        return range.length != 0
    }
    static func read(pid:pid_t,semantics:Bool=false,local:Bool=false,preferred:EditorTextWindow?=nil,
                     start:InputIncidentTrace.ReadStart?=nil)->MismatchSnapshotResult {
        let began=ProcessInfo.processInfo.systemUptime
        let trace=InputIncidentTrace.shared
        let incidentRead=trace.beginRead(.mismatchAX,start:start)
        let audit=incidentRead == nil ? nil : AXReadAudit()
        var success=false,fallback=false,secure=false
        let focusAccess=InputFocusAccess()
        var applications: DiagnosticApplicationPIDs?
        if incidentRead != nil {
            focusAccess.observeForeignElement = { element, owner in
                // This worker has no edit target in the other process. Read
                // only the two classification attributes, never its text.
                guard applications == nil, InputIncidentTrace.shared.enabled, !IsSecureEventInputEnabled() else { return }
                AXUIElementSetMessagingTimeout(element, 0.05)
                var values: CFArray?
                let names = [kAXRoleAttribute, kAXSubroleAttribute]
                let error=AXUIElementCopyMultipleAttributeValues(element,names as CFArray,[],&values)
                audit?.recordBatch(error,values:values,names:names)
                guard error == .success,
                      let rows = InputFocusAccess.attributeRows(values), rows.count == 2 else { return }
                if rows[1] as? String == "AXSecureTextField" {secure=true}
                applications = .observed(target: pid, owner: owner, role: rows[0], subrole: rows[1])
            }
        }
        defer {
            trace.endRead(.mismatchAX,incidentRead,secureField:secure,applications:applications,
                          evaluation:.init(success:success,failed:audit?.failed ?? true,
                                           fallback:fallback || audit?.fallback == true,
                                           code:audit?.errorCode,unsupported:audit?.optionalUnavailable ?? 0))
        }
        let application=AXUIElementCreateApplication(pid)
        let timeoutStatus=AXUIElementSetMessagingTimeout(application,0.05)
        audit?.record(timeoutStatus)
        var focusMs=0.0,attributesMs=0.0
        let diagnosticGeneration=InputIncidentTrace.shared.collectionGeneration
        let collectSemantics=semantics && InputIncidentTrace.shared.enabled
        var route=0
        func result(_ snapshot:MismatchSnapshot?=nil,_ reason:String="")->MismatchSnapshotResult {
            success=snapshot != nil
            return MismatchSnapshotResult(snapshot:snapshot,reason:reason,durationMs:(ProcessInfo.processInfo.systemUptime-began)*1000,focusMs:focusMs,attributesMs:attributesMs,diagnosticRead:start == nil ? nil : incidentRead,
                verifiedRead:start != nil && success && !secure && !fallback &&
                    audit?.failed==false && audit?.fallback==false)
        }
        func focused()->AXUIElement? {
            let start=ProcessInfo.processInfo.systemUptime
            defer{focusMs+=(ProcessInfo.processInfo.systemUptime-start)*1000}
            let element=focusAccess.focusedElement(application:application,pid:pid,audit:audit)
            let current=focusAccess.lastRoute
            if current != 0{route=route==0 || route==current ? current:3}
            return element
        }
        guard let element=focused() else{return result(nil,"focused_element_unreadable")}
        let attributesBegan=ProcessInfo.processInfo.systemUptime
        var values:CFArray?
        let baseNames=[kAXRoleAttribute,kAXSubroleAttribute,local ? kAXNumberOfCharactersAttribute:kAXValueAttribute,kAXSelectedTextRangeAttribute]
        // One optional attribute batch on the existing bounded idle worker;
        // input callbacks never perform these supplemental IPCs or await it.
        let names=baseNames + (collectSemantics ? ["AXPlaceholderValue",kAXTitleAttribute,kAXDescriptionAttribute,kAXNumberOfCharactersAttribute,kAXWindowAttribute]:[])
        var error=AXUIElementCopyMultipleAttributeValues(element,names as CFArray,[],&values)
        audit?.recordBatch(error,values:values,names:names)
        if error != .success,collectSemantics {
            fallback=true
            values=nil
            error=AXUIElementCopyMultipleAttributeValues(element,baseNames as CFArray,[],&values)
            audit?.recordBatch(error,values:values,names:baseNames)
        }
        attributesMs=(ProcessInfo.processInfo.systemUptime-attributesBegan)*1000
        guard error == .success,let list=InputFocusAccess.attributeRows(values),list.count>=4 else{return result(nil,"attribute_batch_unreadable")}
        guard let role=list[0] as? String,["AXTextArea","AXTextField"].contains(role) else{return result(nil,"not_supported_text_field")}
        guard list[1] as? String != "AXSecureTextField" else{secure=true;applications=nil;return result(nil,"secure_text_field")}
        if incidentRead != nil { applications = .observed(target: pid, owner: focusAccess.lastOwner, role: role, subrole: list[1]) }
        if local {
            guard let view=EditorTextWindow.read(element,count:list[2],selected:list[3],preferred:preferred,audit:audit) else{
                // Keep the full read independent. Only the original periodic
                // request can be confirmed by the main-queue callback.
                fallback=true
                var full=Self.read(pid:pid,semantics:semantics)
                success=full.snapshot != nil
                if full.reason=="secure_text_field" {secure=true;applications=nil}
                full.diagnosticRead=start == nil ? nil : incidentRead
                full.verifiedRead=false
                return full
            }
            guard let final=focused(),CFEqual(element,final) else{return result(nil,"focus_changed_during_snapshot")}
            var evidence:InputIncidentAXEvidence?,window:AXUIElement?
            if collectSemantics,list.count>=9 {
                if view.window == .entire {
                    var measured=InputIncidentAXEvidence.attributes(list,value:view.text,verified:view.text,route:route)
                    measured.0.representation=0 // AXValue was not requested.
                    (evidence,window)=measured
                } else if CFGetTypeID(list[8])==AXUIElementGetTypeID() {window=(list[8] as! AXUIElement)}
            }
            return result(MismatchSnapshot(element:element,text:view.text,selection:view.selection,observation:view.window,incidentAX:evidence,incidentWindow:window,incidentGeneration:diagnosticGeneration,diagnosticApplications:applications))
        }
        guard let text=MismatchTextReader.value(element,batchValue:list[2]) else{return result(nil,"text_unreadable")}
        let raw=list[3]
        guard CFGetTypeID(raw)==AXValueGetTypeID() else{return result(nil,"selection_unreadable")}
        var range=CFRange()
        guard AXValueGetValue(raw as! AXValue,.cfRange,&range),range.location>=0,range.length>=0,
              range.location+range.length<=text.utf16.count else{return result(nil,"selection_invalid")}
        // Reject a focus change during the potentially slow attribute query.
        guard let after=focused() else{return result(nil,"focused_element_unreadable")}
        guard CFEqual(element,after) else{return result(nil,"focus_changed_during_snapshot")}
        let selection=NSRange(location:range.location,length:range.length)
        guard let content=MismatchTextReader.read(element,value:text,selection:selection) else{return result(nil,"editor_coordinates_unverified")}
        guard let finalFocus=focused(),CFEqual(element,finalFocus) else{return result(nil,"focus_changed_during_snapshot")}
        var evidence:InputIncidentAXEvidence?,window:AXUIElement?
        if collectSemantics,InputIncidentTrace.shared.collectionGeneration==diagnosticGeneration,InputIncidentTrace.shared.enabled {
            (evidence,window)=InputIncidentAXEvidence.attributes(list,value:text,verified:content.text,route:route)
        }
        return result(MismatchSnapshot(element:element,text:content.text,selection:selection,selectedText:content.selectedText,incidentAX:evidence,incidentWindow:window,incidentGeneration:diagnosticGeneration,diagnosticApplications:applications))
    }
}
