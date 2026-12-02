import Foundation

public enum RemovalMode: String, CaseIterable, Identifiable, Sendable {
    case trash = "Move to Trash"
    case delete = "Delete Permanently"
    public var id: String { rawValue }
}

public struct RemovalResult: Sendable {
    public var removed: [URL] = []
    public var freedBytes: Int64 = 0
    public var failures: [(URL, String)] = []
    public init() {}
}

/// The only place in Opti that removes anything. Every path goes through `SafetyRules` first.
public struct Remover: Sendable {
    public let rules: SafetyRules
    public let logURL: URL

    public init(rules: SafetyRules = SafetyRules(),
                logURL: URL = URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Logs/Opti/removals.log")) {
        self.rules = rules
        self.logURL = logURL
    }

    public func remove(_ items: [ScannedItem], mode: RemovalMode) -> RemovalResult {
        var result = RemovalResult()
        let fm = FileManager.default
        for item in items {
            if case .denied(let reason) = rules.check(item.url) {
                result.failures.append((item.url, reason))
                continue
            }
            guard fm.fileExists(atPath: item.url.path) else { continue }
            do {
                switch mode {
                case .trash: try fm.trashItem(at: item.url, resultingItemURL: nil)
                case .delete: try fm.removeItem(at: item.url)
                }
                result.removed.append(item.url)
                result.freedBytes += item.size
                log("\(mode == .trash ? "TRASH" : "DELETE")\t\(item.size)\t\(item.url.path)")
            } catch {
                result.failures.append((item.url, (error as NSError).localizedDescription))
            }
        }
        return result
    }

    private func log(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp)\t\(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}
