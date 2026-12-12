import AppKit

var assertions = 0
func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    assertions += 1
    guard value() else { fatalError(message) }
}

final class Destination: TemporaryPasteboardDestination {
    var changeCount = 20
    var options: NSPasteboard.ContentsOptions?
    var writes = 0
    var written = true
    var beforeWriteTakeover = false
    var duringWriteTakeover = false
    var objects: [NSPasteboardWriting] = []
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
        self.options = options
        changeCount += 1
        let generation = changeCount
        if beforeWriteTakeover { changeCount += 1 }
        return generation
    }
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        writes += 1; self.objects = objects
        if duringWriteTakeover { changeCount += 1 }
        return written
    }
}

let single = TemporaryPasteboard(string: "안녕")!
let destination = Destination()
var restores = 0
expect(single.publish(to: destination, restore: { generation in expect(generation == 21, "only the owned generation can restore"); restores += 1 }) == 21, "owned generation")
expect(destination.options == .currentHostOnly, "temporary contents stay on this host")
expect(destination.writes == 1 && destination.objects.count == 1, "one complete publication")
let item = destination.objects[0] as! NSPasteboardItem
expect(item.string(forType: .string) == "안녕", "converted text")
expect(item.data(forType: TemporaryPasteboard.transientType) == Data(), "transient present before publication")
expect(Set(item.types) == [.string, TemporaryPasteboard.transientType] && restores == 0, "only text and transient marker")

for fail in [false, true] {
    let takeover = Destination(); takeover.beforeWriteTakeover = true; takeover.written = !fail
    restores = 0
    expect(single.publish(to: takeover, restore: { generation in expect(generation == 21, "only the owned generation can restore"); restores += 1 }) == nil, "prepare takeover stops paste")
    expect(takeover.writes == 0 && restores == 0, "prepare takeover preserves newer copy")
    let during = Destination(); during.duringWriteTakeover = true; during.written = !fail
    expect(single.publish(to: during, restore: { generation in expect(generation == 21, "only the owned generation can restore"); restores += 1 }) == nil, "write takeover stops paste")
    expect(during.writes == 1 && restores == 0, "write takeover preserves newer copy")
}
let failed = Destination(); failed.written = false
restores = 0
expect(single.publish(to: failed, restore: { generation in expect(generation == 21, "only the owned generation can restore"); restores += 1 }) == nil, "failed publication stops paste")
expect(restores == 1, "failed owned publication restores original")

final class RejectingItem: NSPasteboardItem {
    override func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool { false }
}
expect(TemporaryPasteboard(string: "안녕", item: RejectingItem()) == nil, "failed item construction")
_ = NSApplication.shared
let board = NSPasteboard.withUniqueName()
defer { board.releaseGlobally() }
let generation = single.publish(to: board, restore: { _ in fatalError("private board publication failed") })
expect(generation == board.changeCount, "native generation")
expect(board.pasteboardItems?.count == 1, "one native item")
expect(board.data(forType: TemporaryPasteboard.transientType) == Data(), "native transient marker")
expect(board.string(forType: .string) == "안녕", "native payload")
board.clearContents()
expect(board.setString("새 복사", forType: .string), "controlled intervening copy")
expect(board.changeCount != generation && board.data(forType: TemporaryPasteboard.transientType) == nil, "new copy owns a distinct generation")
print("PASS: temporary pasteboard publication, write failures, takeover and native named pasteboard")

// The same restoration API as the product, using only a private named board.
let marker = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
let bytes = NSPasteboard.PasteboardType("in.taek.hanq.test.binary")
let originals: [[(NSPasteboard.PasteboardType, Data)]] = [
    [(.string, Data("원래 자료".utf8)), (marker, Data()), (bytes, Data([0, 1, 255]))],
    [(bytes, Data([3, 0, 4]))]
]
func rawItems() -> [[NSPasteboard.PasteboardType:Data]] {
    (board.pasteboardItems ?? []).map { item in
        Dictionary(uniqueKeysWithValues: item.types.compactMap { type in
            item.data(forType: type).map { (type, $0) }
        })
    }
}
TemporaryPasteboard.restore(originals, to: board, ifCurrent: generation!)
expect(board.string(forType: .string) == "새 복사", "successful publication never overwrites an intervening new copy")
let owned = TemporaryPasteboard(string: "다시")!.publish(to: board, restore: { _ in fatalError("fixture") })!
TemporaryPasteboard.restore(originals, to: board, ifCurrent: owned)
expect(rawItems() == originals.map { Dictionary(uniqueKeysWithValues: $0) }, "original items, binary representations and existing markers restored byte-for-byte")
let temporary = TemporaryPasteboard(string: "표식")!.publish(to: board, restore: { _ in fatalError("fixture") })!
let oldMarker = Data([9])
TemporaryPasteboard.restore([[(bytes, Data([5])), (TemporaryPasteboard.transientType, oldMarker)]], to: board, ifCurrent: temporary)
expect(rawItems() == [[bytes: Data([5]), TemporaryPasteboard.transientType: oldMarker]], "a preexisting transient marker keeps its original bytes")
print("PASS: original item boundaries, binary data, preexisting markers and post-paste ownership on a private board")
