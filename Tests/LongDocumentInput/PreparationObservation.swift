import AppKit
import Carbon

func probe390Context(_ field:LongField)->[String:Any] {
    func kind(_ id:String?)->Int {
        guard let id,!id.isEmpty,id != "unknown" else{return 0}
        let sources=["2SetKorean","3SetKorean","390Sebulshik","GongjinCheongRomaja","HNCRomaja"]
        let layouts=["2SetHangul","3SetHangul","390Hangul","GJCRomaja","HNCRomaja"]
        for i in sources.indices where id=="com.apple.inputmethod.Korean."+sources[i] || id=="com.apple.keylayout."+layouts[i]{return i+1}
        return id.hasPrefix("com.apple.keylayout.") ? 6:7
    }
    let before=longSource(),client=field.inputContext?.selectedKeyboardInputSource
    let layout=(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()).map(longSourceID)
    let override=(TISCopyInputMethodKeyboardLayoutOverride()?.takeRetainedValue()).map(longSourceID)
    let after=longSource()
    return ["uptime":ProcessInfo.processInfo.systemUptime,
            "selected":kind(before),"layout":kind(layout),"override":kind(override),"client":kind(client),
            "coherent":before==after,"clientMatchesSelected":client==before,
            "hasMarkedText":field.hasMarkedText(),"ownedFocus":ownedInputSourceLocalFocus(),
            "firstResponder":NSApp.keyWindow?.firstResponder === field]
}

final class Long390Observation {
    let prefix:String,suffix:String,keys:[LongKey]
    var samples:[[String:Any]]=[]
    init(prefix:String,suffix:String,keys:[LongKey]) {self.prefix=prefix;self.suffix=suffix;self.keys=keys}
    func record(_ field:LongField,_ phase:String,_ event:NSEvent?=nil,repair:Bool=false) {
        guard samples.count<310 else{return}
        var row=probe390Context(field)
        row["phase"]=phase;row["ordinal"]=field.observedOriginalDowns;row["repair"]=repair
        row["content"]=classify390Insertion(field.string,prefix:prefix,suffix:suffix)
        let expected=prefix+String(repeating:"\u{AC04} ",count:32)+suffix
        row["whole390CanonicalEqual"]=field.string==expected
        row["whole390LiteralEqual"]=field.string.utf16.elementsEqual(expected.utf16)
        if let event {
            // Fixed classes only, limited to this owned synthetic trial.
            let units=Array((event.characters ?? "").utf16.prefix(16))
            row["payloadClass"]=units.isEmpty ? 0:units.allSatisfy{(32...126).contains($0)} ? 1:units.contains{(0x3130...0x318F).contains($0)} ? 2:units.contains{(0x1100...0x11FF).contains($0)} ? 3:units.contains{(0xAC00...0xD7A3).contains($0)} ? 4:5
            let i=field.observedOriginalDowns-1
            if keys.indices.contains(i) {
                let expected=keys[i],mask:NSEvent.ModifierFlags=[.shift,.control,.option,.command,.capsLock]
                let actual=event.modifierFlags.intersection(mask)
                let flags:NSEvent.ModifierFlags=expected.shift ? [.shift]:[]
                row["expectedKeyMatched"]=Int(event.keyCode)==expected.code
                row["expectedModifiersMatched"]=actual==flags
            }else{row["expectedKeyMatched"]=false;row["expectedModifiersMatched"]=false}
        }
        samples.append(row)
    }
    var json:[String:Any] {["samples":samples,"clipped":samples.count>=310,"actualTextStored":false,"changesSource":false,"scope":"observational fixed-content labels and input context metadata; may perturb timing; not CPU/latency comparison; original uninstrumented fixture is a separate control"]}
}
