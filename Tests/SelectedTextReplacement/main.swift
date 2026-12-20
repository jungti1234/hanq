import AppKit
var checks = 0
func expect(_ value: Bool, _ message: String) { checks += 1; if !value { fatalError(message) } }
let before = SelectedTextReplacement.Snapshot(text: "앞🙂 dkssud 뒤", selection: NSRange(location: 4, length: 6))
for status: AXError in [.success, .cannotComplete, .attributeUnsupported] {
    var edit = SelectedTextReplacement(original: before, replacement: "안녕")
    var writes = 0
    let access = SelectedTextReplacement.Access(isCurrent: { true }, isWritable: { true }, read: { before }, write: { value in writes += 1; expect(value == "안녕", "write value"); return status })
    expect(edit.expected?.text == "앞🙂 안녕 뒤", "UTF16 surrounding text")
    expect(edit.expected?.selection == NSRange(location: 6, length: 0), "UTF16 caret")
    expect(edit.request(access) == status, "setter result")
    expect(edit.request(access) == nil && writes == 1, "never retry ambiguous write")
}
for mode in 0..<7 {
    var edit = SelectedTextReplacement(original: before, replacement: "안녕")
    var calls = 0, writes = 0
    let access = SelectedTextReplacement.Access(isCurrent: { calls += 1; return mode != 0 && !(mode == 1 && calls > 1) }, isWritable: { mode != 2 }, read: {
        if mode == 3 { return nil }
        if mode == 4 { return .init(text: "changed", selection: before.selection) }
        if mode == 5 { return .init(text: before.text, selection: NSRange(location: 0, length: 0)) }
        if mode == 6 { return .init(text: before.text.replacingOccurrences(of: "앞", with: "앞"), selection: before.selection) }
        return before
    }, write: { _ in writes += 1; return .success })
    expect(edit.request(access) == nil && writes == 0 && !edit.attempted, "changed context rejected \(mode)")
}
for range in [NSRange(location: -1, length: 1), NSRange(location: 0, length: 0), NSRange(location: 999, length: 1), NSRange(location: 0, length: Int.max)] {
    let edit = SelectedTextReplacement(original: .init(text: "abc", selection: range), replacement: "x")
    expect(edit.expected == nil, "invalid range")
}
print("Selected text replacement: \(checks) checks passed")
