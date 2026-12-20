import Foundation

// Only fixed generated candidates yield labels. Unexpected text is never saved.
func classify390Insertion(_ text:String,prefix:String,suffix:String)->[String:Any] {
    let all=Array(text.utf16),left=Array(prefix.utf16),right=Array(suffix.utf16)
    guard all.count>=left.count+right.count,
          all.prefix(left.count).elementsEqual(left),all.suffix(right.count).elementsEqual(right) else {
        return ["shape":"surroundings_changed","surroundingsExact":false,"totalUTF16":all.count]
    }
    let value=Array(all.dropFirst(left.count).dropLast(right.count))
    let kinds:[(String,String,[String])]=[
        ("joined","간 ",["","ㄱ","가","간"]),
        ("compatibility_jamo","ㄱㅏㄴ ",["","ㄱ","ㄱㅏ","ㄱㅏㄴ"]),
        ("conjoining_jamo","간 ",["","ᄀ","가","간"]),
        ("roman","kfs ",["","k","kf","kfs"]),
        ("two_set_keys","ㅏㄹㄴ ",["","ㅏ","ㅏㄹ","ㅏㄹㄴ"])]
    for (name,word,tails) in kinds {
        for n in 0...32 {
            for (tailIndex,tail) in tails.enumerated() where (n<32 || tailIndex==0) {
                if value.elementsEqual((String(repeating:word,count:n)+tail).utf16) {
                    return ["shape":value.isEmpty ? "empty":name,"words":n,"tail":tailIndex,"insertedUTF16":value.count,"surroundingsExact":true]
                }
            }
        }
    }
    return ["shape":"other","insertedUTF16":value.count,"surroundingsExact":true]
}
