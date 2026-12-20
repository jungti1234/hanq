import AppKit

/// One AX write at most. A successful setter is a request, not proof of editing.
/// Callers must keep the original element and verify text and caret afterwards.
struct SelectedTextReplacement {
    struct Snapshot {
        let text: String
        let selection: NSRange
        func matches(_ other: Snapshot) -> Bool {
            text.utf8.elementsEqual(other.text.utf8) && selection == other.selection
        }
    }
    struct Access {
        var isCurrent: () -> Bool
        var isWritable: () -> Bool
        var read: () -> Snapshot?
        var write: (String) -> AXError
    }
    let original: Snapshot
    let replacement: String
    private(set) var attempted = false
    var expected: Snapshot? {
        let range = original.selection, count = original.text.utf16.count
        guard range.location >= 0, range.length > 0, range.location <= count,
              range.length <= count - range.location else { return nil }
        let text = (original.text as NSString).replacingCharacters(in: range, with: replacement)
        return Snapshot(text: text, selection: NSRange(location: range.location + replacement.utf16.count, length: 0))
    }
    mutating func request(_ access: Access) -> AXError? {
        guard !attempted, expected != nil, access.isCurrent(), access.isWritable(),
              let live = access.read(), live.matches(original), access.isCurrent() else { return nil }
        attempted = true
        return access.write(replacement)
    }
    static func canWrite(_ element: AXUIElement) -> Bool {
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success && writable.boolValue
    }
    static func read(_ element: AXUIElement) -> Snapshot? {
        var text: CFTypeRef?, raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &text) == .success,
              let text = text as? String,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cfRange, &range),
              range.location >= 0, range.length >= 0, range.location <= text.utf16.count,
              range.length <= text.utf16.count - range.location else { return nil }
        return Snapshot(text: text, selection: NSRange(location: range.location, length: range.length))
    }
    static func write(_ element: AXUIElement, _ replacement: String) -> AXError {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFString)
    }
}
