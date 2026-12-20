import AppKit

// AXValue and editable offsets can describe different strings. Never remove
// newlines to manufacture a mapping. Ask the editor for text in its own ranges.
enum MismatchTextReader {
    static func resolveValue(_ value:String?,error:AXError,characterCount:()->Int?)->String? {
        if error == .success{return value}
        // Notes uses AXNoValue for a genuinely empty document. A timeout or
        // unsupported attribute must never be interpreted as an empty string.
        return error == .noValue && characterCount()==0 ? "":nil
    }
    static func value(_ element:AXUIElement,batchValue:AnyObject?=nil)->String? {
        if let value=batchValue as? String{return value}
        var raw:CFTypeRef?
        let status=(BasicMonitorMetrics.shared.measured(.axValue){AXUIElementCopyAttributeValue(element,kAXValueAttribute as CFString,&raw)})
        return resolveValue(raw as? String,error:status){
            var count:CFTypeRef?
            guard (BasicMonitorMetrics.shared.measured(.axSingle){AXUIElementCopyAttributeValue(element,kAXNumberOfCharactersAttribute as CFString,&count)}) == .success else{return nil}
            return (count as? NSNumber)?.intValue
        }
    }
    static func isBoundaryResponse(_ error:AXError)->Bool { error == .illegalArgument || error == .noValue }
    struct Content { let text:String;let selectedText:String? }
    static func unsupportedFinalBatch(_ error:AXError)->Bool {
        [.attributeUnsupported,.notImplemented,.illegalArgument].contains(error)
    }
    static func unsupportedFinalBatchValue(_ value:AnyObject)->Bool {
        guard CFGetTypeID(value)==AXValueGetTypeID(),AXValueGetType(value as! AXValue) == .axError else{return false}
        var error=AXError.success
        return AXValueGetValue(value as! AXValue,.axError,&error) && unsupportedFinalBatch(error)
    }
    struct FinalValues {let selected:String?;let value:String}
    // Only the common nonempty/collapsed case uses a batch. The final range
    // query stays AFTER this body's fresh validation. Empty Notes documents
    // and explicit selections retain the original scalar order and semantics.
    static func finalValues(value:String,selection:NSRange,expectedSelected:String?,
                            batch:()->(AXError,[AnyObject]?),
                            selected:()->(AXError,String?),scalarValue:()->String?)->FinalValues? {
        guard selection.location>=0,selection.length>=0 else{return nil}
        func legacy()->FinalValues? {
            let (status,text)=selected()
            if selection.length>0 {
                guard status == .success,let text,text==expectedSelected else{return nil}
            }
            guard let value=scalarValue() else{return nil}
            return FinalValues(selected:text,value:value)
        }
        guard !value.isEmpty,selection.length==0 else{return legacy()}
        let (status,list)=batch()
        if unsupportedFinalBatch(status){return legacy()}
        guard status == .success,let list,list.count==2 else{return nil}
        if unsupportedFinalBatchValue(list[1]){return legacy()}
        guard let after=list[1] as? String else{return nil}
        return FinalValues(selected:list[0] as? String,value:after)
    }
    static func verifiedFinalValues(value:String,selection:NSRange,expectedSelected:String?,
                                    batch:()->(AXError,[AnyObject]?),selected:()->(AXError,String?),
                                    scalarValue:()->String?,finalRange:()->NSRange?)->FinalValues? {
        guard let final=finalValues(value:value,selection:selection,expectedSelected:expectedSelected,
                                    batch:batch,selected:selected,scalarValue:scalarValue),
              InputFocusAccess.sameText(final.value,value),
              let after=finalRange(),after==selection else{return nil}
        return final
    }
    static func resolve(value:String,selection:NSRange,unavailable:()->Bool={false},read:(NSRange)->String?)->String? {
        let upper=value.utf16.count
        guard selection.location>=0,selection.length>=0,selection.location<=upper,
              selection.length<=upper-selection.location else{return nil}
        var invalidLength=false
        func exact(_ range:NSRange)->String? {
            guard !invalidLength,!unavailable(),let s=read(range),!unavailable() else{return nil}
            guard s.utf16.count==range.length else{invalidLength=true;return nil}
            return s
        }
        let full:String
        if let s=exact(NSRange(location:0,length:upper)){full=s}
        else {
            // AXValue length is only a bounded search ceiling, never a caret offset.
            // Confirm the entire prefix first. A timeout cannot be treated as empty.
            let start=NSMaxRange(selection)
            guard exact(NSRange(location:0,length:start)) != nil else{return nil}
            var low=start,high=upper
            while low<high {
                let mid=low+(high-low+1)/2
                if exact(NSRange(location:0,length:mid)) != nil{low=mid}else{high=mid-1}
            }
            guard let s=exact(NSRange(location:0,length:low)) else{return nil};full=s
        }
        // Verify the coordinate basis locally, including a selection and its context.
        let begin=max(0,selection.location-16),end=min(full.utf16.count,NSMaxRange(selection)+16)
        let r=NSRange(location:begin,length:end-begin)
        guard exact(r)==(full as NSString).substring(with:r),!invalidLength else{return nil}
        return full
    }
    static func read(_ element:AXUIElement,value:String,selection:NSRange)->Content? {
        let monitorSpan=BasicMonitorMetrics.shared.begin(.textCoordinates);defer{BasicMonitorMetrics.shared.end(monitorSpan)}
        var unsupported=false,failed=false
        let text=resolve(value:value,selection:selection,unavailable:{unsupported || failed}){ r in
            var cf=CFRange(location:r.location,length:r.length)
            guard let arg=AXValueCreate(.cfRange,&cf) else{return nil}
            var raw:CFTypeRef?
            let error=(BasicMonitorMetrics.shared.measured(.axRange){AXUIElementCopyParameterizedAttributeValue(element,kAXStringForRangeParameterizedAttribute as CFString,arg,&raw)})
            if error == .parameterizedAttributeUnsupported{unsupported=true}
            // Only an out-of-range response is evidence for a shorter coordinate domain.
            if error != .success && !isBoundaryResponse(error){failed=true}
            return error == .success ? raw as? String:nil
        }
        guard !unsupported,!failed,let text else{return nil}
        let expectedSelected=selection.length>0 ? (text as NSString).substring(with:selection):nil
        guard let final=verifiedFinalValues(value:value,selection:selection,expectedSelected:expectedSelected,batch:{
            var raw:CFArray?
            let status=(BasicMonitorMetrics.shared.measured(.axBatch){AXUIElementCopyMultipleAttributeValues(element,[kAXSelectedTextAttribute,kAXValueAttribute] as CFArray,[],&raw)})
            return (status,raw as? [AnyObject])
        },selected:{
            var raw:CFTypeRef?
            let status=(BasicMonitorMetrics.shared.measured(.axSelectedText){AXUIElementCopyAttributeValue(element,kAXSelectedTextAttribute as CFString,&raw)})
            return (status,raw as? String)
        },scalarValue:{Self.value(element)},finalRange:{
            var raw:CFTypeRef?
            guard (BasicMonitorMetrics.shared.measured(.axSelection){AXUIElementCopyAttributeValue(element,kAXSelectedTextRangeAttribute as CFString,&raw)}) == .success,
                  let raw,CFGetTypeID(raw)==AXValueGetTypeID() else{return nil}
            var r=CFRange()
            guard AXValueGetValue(raw as! AXValue,.cfRange,&r) else{return nil}
            return NSRange(location:r.location,length:r.length)
        }) else{return nil}
        // Reads are asynchronous IPC. Reject a changing value or caret, not a
        // mixed snapshot assembled from two edits.
        return Content(text:text,selectedText:final.selected)
    }
}
