import Foundation
import CryptoKit

public struct DuplicateGroup: Identifiable, Sendable {
    public let id = UUID()
    public let size: Int64
    /// Oldest file first: that's the one Opti suggests keeping.
    public let files: [ScannedItem]
    public var wasted: Int64 { size * Int64(files.count - 1) }

    public init(size: Int64, files: [ScannedItem]) {
        self.size = size
        self.files = files
    }
}

/// Finds files with identical contents: same size, then same first 64 KB, then same full SHA-256.
public enum DuplicateFinder {
    public static func find(in root: URL, minSize: Int64 = 100_000, excluding: [URL] = [],
                            progress: (@Sendable (String) -> Void)? = nil) -> [DuplicateGroup] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
                                      .fileSizeKey, .totalFileAllocatedSizeKey, .creationDateKey]
        let excluded = Set(excluding.map { SafetyRules.normalize($0.path) })
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return [] }
        var bySize: [Int64: [(URL, Date?, Int64)]] = [:]
        var seen = 0
        for case let url as URL in e {
            if Task.isCancelled { return [] }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isDirectory == true {
                if excluded.contains(SafetyRules.normalize(url.path)) || v.isPackage == true { e.skipDescendants() }
                continue
            }
            guard v.isRegularFile == true, v.isSymbolicLink != true, let s = v.fileSize, Int64(s) >= minSize else { continue }
            bySize[Int64(s), default: []].append((url, v.creationDate, Int64(v.totalFileAllocatedSize ?? s)))
            seen += 1
            if seen % 2000 == 0 { progress?("Looked at \(seen.formatted()) files…") }
        }

        var groups: [DuplicateGroup] = []
        let candidates = bySize.filter { $0.value.count > 1 }
        var checked = 0
        for (size, files) in candidates {
            if Task.isCancelled { return [] }
            checked += 1
            if checked % 50 == 0 { progress?("Comparing contents… \(checked) of \(candidates.count)") }
            // Quick pass on the first 64 KB, then a full hash for the ones that still match.
            let byHead = Dictionary(grouping: files) { headHash($0.0) ?? UUID().uuidString }
            for (_, sameHead) in byHead where sameHead.count > 1 {
                let byFull = Dictionary(grouping: sameHead) { fullHash($0.0) ?? UUID().uuidString }
                for (_, same) in byFull where same.count > 1 {
                    let items = same.sorted { ($0.1 ?? .distantFuture) < ($1.1 ?? .distantFuture) }
                        .map { ScannedItem(url: $0.0, size: $0.2, isDirectory: false, modified: $0.1) }
                    groups.append(DuplicateGroup(size: items.first?.size ?? size, files: items))
                }
            }
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    static func headHash(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 65_536) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fullHash(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
