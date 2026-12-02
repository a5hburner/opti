import Foundation

public struct ScannedItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let size: Int64
    public let isDirectory: Bool
    public let lastUsed: Date?
    public let modified: Date?

    public init(url: URL, size: Int64, isDirectory: Bool, lastUsed: Date? = nil, modified: Date? = nil) {
        self.url = url
        self.size = size
        self.isDirectory = isDirectory
        self.lastUsed = lastUsed
        self.modified = modified
    }

    public var name: String { url.lastPathComponent }
}

public enum FileScanner {
    static let sizeKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
    ]

    /// Allocated size on disk of a file or directory tree. Symlinks are not followed.
    public static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        guard let values = try? url.resourceValues(forKeys: sizeKeys) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard let e = fm.enumerator(at: url, includingPropertiesForKeys: Array(sizeKeys),
                                    options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let child as URL in e {
            if Task.isCancelled { break }
            guard let v = try? child.resourceValues(forKeys: sizeKeys),
                  v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Immediate children of a folder, each with its total size. Missing folder → [].
    /// Throws `ScanError.permissionDenied` when the folder exists but can't be read.
    public static func children(of folder: URL) throws -> [ScannedItem] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(at: folder,
                                                  includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                  options: [])
        } catch {
            throw ScanError.permissionDenied(folder)
        }
        return contents.compactMap { url in
            if Task.isCancelled { return nil }
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
            if v?.isSymbolicLink == true { return nil }
            let s = size(of: url)
            return ScannedItem(url: url, size: s, isDirectory: v?.isDirectory ?? false,
                               modified: v?.contentModificationDate)
        }
    }

    /// Walks a tree and returns regular files at least `minSize` bytes,
    /// skipping any directory whose path is in `excluding` and package contents.
    public static func largeFiles(in root: URL, minSize: Int64, excluding: [URL] = [],
                                  progress: (@Sendable (Int) -> Void)? = nil) -> [ScannedItem] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                                      .contentAccessDateKey, .contentModificationDateKey]
        let excluded = Set(excluding.map { SafetyRules.normalize($0.path) })
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles],
                                                     errorHandler: { _, _ in true }) else { return [] }
        var results: [ScannedItem] = []
        var seen = 0
        for case let url as URL in e {
            if Task.isCancelled { break }
            seen += 1
            if seen % 2000 == 0 { progress?(seen) }
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isDirectory == true {
                if excluded.contains(SafetyRules.normalize(url.path)) { e.skipDescendants(); continue }
                // Treat bundles/packages (e.g. .app, .photoslibrary) as opaque: don't descend.
                if v.isPackage == true { e.skipDescendants() }
                continue
            }
            guard v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            let size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
            if size >= minSize {
                results.append(ScannedItem(url: url, size: size, isDirectory: false,
                                           lastUsed: lastUsedDate(url) ?? v.contentAccessDate,
                                           modified: v.contentModificationDate))
            }
        }
        progress?(seen)
        return results
    }

    /// Spotlight "last opened" date, if known.
    public static func lastUsedDate(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}

public enum ScanError: Error, Equatable {
    case permissionDenied(URL)
}
