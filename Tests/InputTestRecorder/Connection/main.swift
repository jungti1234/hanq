import Foundation
import Darwin

var checks = 0
func check(_ ok: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(ok(), label) }
let support = URL(fileURLWithPath: "/private/tmp/hanq-support")
let menu = try RecorderConnectionPolicy.directory(arguments: ["HanQ"], diagnosticsEnabled: true, applicationSupport: support)
check(menu.mode == "menu" && menu.url.path == "/private/tmp/hanq-support/HanQ Diagnostics/InputIncidents-v1", "normal launch connects to menu diagnostics")
for args in [["HanQ"], ["HanQ", "--diagnose-input-incidents"], ["HanQ", "--preserve-input-incidents", "relative"], ["HanQ", "--diagnose-input-incidents", "--other"]] {
    do { _ = try RecorderConnectionPolicy.directory(arguments: args, diagnosticsEnabled: false, applicationSupport: support); fatalError("disabled or malformed launch accepted") }
    catch { checks += 1 }
}
for flag in ["--bounded-input-incidents", "--bounded-input-incidents-test"] {
    do {
        _ = try RecorderConnectionPolicy.directory(arguments: ["HanQ", flag, "/private/tmp/test"], diagnosticsEnabled: true, applicationSupport: support)
        fatalError("retired flag fell back to menu diagnostics")
    } catch RecorderConnectionFailure.invalidArguments { checks += 1 }
}
for flag in ["--diagnose-input-incidents", "--preserve-input-incidents"] {
    let result = try RecorderConnectionPolicy.directory(arguments: ["HanQ", flag, "/private/tmp/kept"], diagnosticsEnabled: false, applicationSupport: support)
    check(result.mode == "explicit" && result.url.path == "/private/tmp/kept", "explicit opt-in is independent of saved toggle")
}
let both = try RecorderConnectionPolicy.directory(arguments: ["HanQ", "--diagnose-input-incidents", "/private/tmp/old", "--preserve-input-incidents", "/private/tmp/kept"], diagnosticsEnabled: false, applicationSupport: support)
check(both.url.path == "/private/tmp/kept", "preserve flag takes product launch precedence")
var argc: Int32 = 3
var process = withUnsafeBytes(of: &argc) { Data($0) }
process.append(Data("/Applications/HanQ.app/Contents/MacOS/HanQ\0\0HanQ\0--preserve-input-incidents\0/private/tmp/private\0PRIVATE_ENV=SECRET\0".utf8))
let args = try RecorderConnectionPolicy.arguments(process)
check(args == ["HanQ", "--preserve-input-incidents", "/private/tmp/private"], "bounded argc excludes environment")
for bad in [Data(), Data(process.dropLast(35)), Data([255,255,255,255,0,0])] {
    do { _ = try RecorderConnectionPolicy.arguments(bad); fatalError("malformed process arguments accepted") }
    catch { checks += 1 }
}
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hanq-connection-" + UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: dir) }
let fd = try RecorderSession.directoryFD(dir); close(fd)
let link = dir.appendingPathComponent("link")
try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
do { _ = try RecorderSession.directoryFD(link); fatalError("directory symlink followed") } catch { checks += 1 }
try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
do { _ = try RecorderSession.directoryFD(dir); fatalError("public source accepted") } catch { checks += 1 }
print("PASS: \(checks) normal/explicit/disabled diagnostic connections, bounded process arguments and directory protections; no apps accessed")
