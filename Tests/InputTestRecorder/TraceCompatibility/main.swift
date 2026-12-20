import Foundation

guard CommandLine.arguments.count > 1 else {
    fputs("expected at least one synthetic capture path\n", stderr)
    exit(64)
}
var count = 0
for path in CommandLine.arguments.dropFirst() {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let trace = try RecorderTrace.decode(data)
    let restored = try RecorderTrace.decode(JSONEncoder().encode(trace))
    precondition(restored.frames.count == trace.frames.count && restored.build == trace.build)
    precondition(restored.capturePreservation?.postMetadataLimited == trace.capturePreservation?.postMetadataLimited)
    precondition(zip(restored.frames, trace.frames).allSatisfy { $0.readOutcome == $1.readOutcome && $0.focusEvidence?.role == $1.focusEvidence?.role })
    count += 1
}
print("PASS: \(count) preserved captures strict decode/encode, including current read/focus evidence; no app access")
