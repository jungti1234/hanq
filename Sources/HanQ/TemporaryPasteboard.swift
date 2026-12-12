import AppKit

protocol TemporaryPasteboardDestination {
    var changeCount: Int { get }
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: TemporaryPasteboardDestination {}

/// Only the temporary conversion payload uses these protections. Original
/// clipboard data is restored separately, with its original types and bytes.
struct TemporaryPasteboard {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private let item: NSPasteboardItem

    init?(string: String, item: NSPasteboardItem = NSPasteboardItem()) {
        guard item.setString(string, forType: .string),
              item.setData(Data(), forType: Self.transientType) else { return nil }
        self.item = item
    }

    static func restore(_ originals: [[(NSPasteboard.PasteboardType, Data)]],
                        to board: NSPasteboard, ifCurrent generation: Int) {
        guard board.changeCount == generation else { return }
        var items: [NSPasteboardItem] = []
        for representations in originals {
            let item = NSPasteboardItem()
            for (type, data) in representations {
                guard item.setData(data, forType: type) else { return }
            }
            items.append(item)
        }
        guard board.changeCount == generation else { return }
        let clearedGeneration = board.clearContents()
        if !items.isEmpty, board.changeCount == clearedGeneration { board.writeObjects(items) }
    }

    /// Build every representation before publishing once. Never paste or
    /// restore over a newer clipboard generation, including a failed write.
    func publish(to board: TemporaryPasteboardDestination, restore: (Int) -> Void) -> Int? {
        let generation = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == generation else { return nil }
        let written = board.writeObjects([item])
        guard written, board.changeCount == generation else {
            if board.changeCount == generation { restore(generation) }
            return nil
        }
        return generation
    }
}
