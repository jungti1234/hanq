import AppKit
import Darwin

enum AutoHanQConnectionFailure: Error, LocalizedError {
    case productCount(Int), applicationIdentity, argumentsUnavailable, bundleInfo
    var errorDescription: String? {
        switch self {
        case .productCount(let count): return "실행 중인 한Q 본체를 하나 확인해야 합니다. 현재 확인된 앱은 \(count)개입니다."
        case .applicationIdentity: return "실행 중인 한Q의 앱 경로를 확인할 수 없습니다."
        case .argumentsUnavailable: return "실행 중인 한Q의 진단 실행 옵션을 읽을 수 없습니다."
        case .bundleInfo: return "실행 중인 한Q의 버전 정보를 읽을 수 없습니다."
        }
    }
}

struct AutoHanQContext {
    let source: URL
    let product: [String: Any]
    let application: NSRunningApplication
    static func discover() throws -> AutoHanQContext {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "taek.in.hanq").filter { !$0.isTerminated }
        guard apps.count == 1, let app = apps.first else { throw AutoHanQConnectionFailure.productCount(apps.count) }
        guard let url = app.bundleURL,
              let executable = app.executableURL,
              executable.standardizedFileURL == url.appendingPathComponent("Contents/MacOS/HanQ").standardizedFileURL else { throw AutoHanQConnectionFailure.applicationIdentity }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, app.processIdentifier], size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 4, size <= 1024 * 1024 else { throw AutoHanQConnectionFailure.argumentsUnavailable }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0 else { throw AutoHanQConnectionFailure.argumentsUnavailable }
        let args = try RecorderConnectionPolicy.arguments(Data(data.prefix(size)))
        let enabled = CFPreferencesCopyAppValue("inputIncidentDiagnosticsEnabled" as CFString, "taek.in.hanq" as CFString)
            .map { CFGetTypeID($0) == CFBooleanGetTypeID() && CFBooleanGetValue(($0 as! CFBoolean)) } ?? false
        let resolved = try RecorderConnectionPolicy.directory(arguments: args, diagnosticsEnabled: enabled,
            applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        let source = resolved.url
        let fd = try RecorderSession.directoryFD(source); close(fd)
        let infoData = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { throw AutoHanQConnectionFailure.bundleInfo }
        return AutoHanQContext(source: source, product: ["pid": app.processIdentifier, "path": url.path, "version": version, "build": build, "diagnosticMode": resolved.mode, "launchTime": app.launchDate.map { ISO8601DateFormatter().string(from: $0) } ?? ""], application: app)
    }
}
