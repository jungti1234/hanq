import Foundation

enum RecorderConnectionFailure: Error, LocalizedError {
    case diagnosticsDisabled, invalidArguments
    var errorDescription: String? {
        switch self {
        case .diagnosticsDisabled: return "한Q 메뉴의 ‘진단 및 로그 → 진단 기록 활성화’를 켜 주세요. 한Q 재실행은 필요하지 않습니다."
        case .invalidArguments: return "한Q의 진단 실행 경로를 확인할 수 없습니다."
        }
    }
}

// Mirrors HanQ's launch precedence without changing its preferences or process.
enum RecorderConnectionPolicy {
    static func directory(arguments: [String], diagnosticsEnabled: Bool, applicationSupport: URL) throws -> (url: URL, mode: String) {
        guard !arguments.contains(where: { $0.hasPrefix("--bounded-input-incidents") }) else {
            throw RecorderConnectionFailure.invalidArguments
        }
        for flag in ["--preserve-input-incidents", "--diagnose-input-incidents"] {
            if let index = arguments.firstIndex(of: flag) {
                guard index + 1 < arguments.count, arguments[index + 1].hasPrefix("/") else {
                    throw RecorderConnectionFailure.invalidArguments
                }
                return (URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL, "explicit")
            }
        }
        guard diagnosticsEnabled else { throw RecorderConnectionFailure.diagnosticsDisabled }
        return (applicationSupport.appendingPathComponent("HanQ Diagnostics/InputIncidents-v1", isDirectory: true), "menu")
    }

    static func arguments(_ data: Data) throws -> [String] {
        guard data.count > 4, data.count <= 1024 * 1024 else { throw RecorderConnectionFailure.invalidArguments }
        let argc = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard (1...128).contains(argc) else { throw RecorderConnectionFailure.invalidArguments }
        let bytes = Array(data); var offset = 4
        func end() throws -> Int {
            guard offset < bytes.count, let last = bytes[offset...].firstIndex(of: 0) else { throw RecorderConnectionFailure.invalidArguments }
            return last
        }
        offset = try end() + 1 // executable path
        while offset < bytes.count && bytes[offset] == 0 { offset += 1 }
        var args = [String]()
        for _ in 0..<argc {
            let last = try end()
            guard let argument = String(bytes: bytes[offset..<last], encoding: .utf8) else { throw RecorderConnectionFailure.invalidArguments }
            args.append(argument); offset = last + 1
        }
        return args // environment variables after argc are never read or recorded
    }
}
