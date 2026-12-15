import Foundation

/// A folder or file in the disk map. Small files inside a folder are summed into one "Smaller files" node
/// so a whole home folder fits in memory.
public final class DiskNode: Identifiable, @unchecked Sendable {
    public let id = UUID()
    public let url: URL
    public let name: String
    public internal(set) var size: Int64
    public let isDirectory: Bool
    public internal(set) var children: [DiskNode]
    public let isAggregate: Bool
    public internal(set) var unreadable: Bool

    init(url: URL, name: String? = nil, size: Int64 = 0, isDirectory: Bool, children: [DiskNode] = [],
         isAggregate: Bool = false, unreadable: Bool = false) {
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.size = size
        self.isDirectory = isDirectory
        self.children = children
        self.isAggregate = isAggregate
        self.unreadable = unreadable
    }

    public var canOpen: Bool { isDirectory && !isAggregate && !children.isEmpty }
}

public enum DiskMap {
    /// Files at least this big get their own node; smaller ones are summed per folder.
    public static let fileThreshold: Int64 = 5_000_000

    public static func scan(_ root: URL, progress: (@Sendable (Int) -> Void)? = nil) -> DiskNode {
        var counter = 0
        return scanFolder(root, counter: &counter, progress: progress)
    }

    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
                                            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]

    static func scanFolder(_ folder: URL, counter: inout Int, progress: (@Sendable (Int) -> Void)?) -> DiskNode {
        let node = DiskNode(url: folder, isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: []) else {
            node.unreadable = true
            return node
        }
        var smallTotal: Int64 = 0
        var children: [DiskNode] = []
        for item in items {
            if Task.isCancelled { break }
            counter += 1
            if counter % 5000 == 0 { progress?(counter) }
            guard let v = try? item.resourceValues(forKeys: keys), v.isSymbolicLink != true else { continue }
            if v.isDirectory == true {
                if v.isPackage == true {
                    let s = FileScanner.size(of: item)
                    if s >= fileThreshold { children.append(DiskNode(url: item, size: s, isDirectory: false)) }
                    else { smallTotal += s }
                } else {
                    let child = scanFolder(item, counter: &counter, progress: progress)
                    if child.size > 0 || child.unreadable { children.append(child) }
                }
            } else {
                let s = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                if s >= fileThreshold { children.append(DiskNode(url: item, size: s, isDirectory: false)) }
                else { smallTotal += s }
            }
        }
        if smallTotal > 0 {
            children.append(DiskNode(url: folder, name: "Smaller files", size: smallTotal, isDirectory: false, isAggregate: true))
        }
        children.sort { $0.size > $1.size }
        node.children = children
        node.size = children.reduce(0) { $0 + $1.size }
        return node
    }

    /// Removes a node from the tree after it was moved to the Trash, updating folder totals.
    public static func remove(_ target: DiskNode, from root: DiskNode) {
        func walk(_ n: DiskNode) -> Bool {
            if let i = n.children.firstIndex(where: { $0 === target }) {
                n.children.remove(at: i)
                n.size -= target.size
                return true
            }
            for c in n.children where c.isDirectory && walk(c) {
                n.size -= target.size
                return true
            }
            return false
        }
        _ = walk(root)
    }
}

/// Lays out rectangles proportional to sizes ("squarified" treemap), in a 0…1 unit square scaled to `bounds`.
public enum Treemap {
    public struct Rect: Equatable, Sendable {
        public var x, y, w, h: Double
        public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    }

    public static func layout(_ sizes: [Double], in bounds: Rect) -> [Rect] {
        let total = sizes.reduce(0, +)
        guard total > 0, bounds.w > 0, bounds.h > 0 else { return sizes.map { _ in Rect(x: bounds.x, y: bounds.y, w: 0, h: 0) } }
        let scale = bounds.w * bounds.h / total
        let areas = sizes.map { $0 * scale }
        var rects = [Rect](repeating: Rect(x: 0, y: 0, w: 0, h: 0), count: sizes.count)
        var free = bounds
        var i = 0
        while i < areas.count {
            let short = min(free.w, free.h)
            var row = [i]
            var rowArea = areas[i]
            var j = i + 1
            while j < areas.count {
                let candidate = rowArea + areas[j]
                if worst(row.map { areas[$0] } + [areas[j]], candidate, short) <= worst(row.map { areas[$0] }, rowArea, short) {
                    row.append(j); rowArea = candidate; j += 1
                } else { break }
            }
            // Lay out the row along the shorter side.
            if free.w >= free.h {
                let colW = rowArea / free.h
                var y = free.y
                for k in row { let h = areas[k] / colW; rects[k] = Rect(x: free.x, y: y, w: colW, h: h); y += h }
                free = Rect(x: free.x + colW, y: free.y, w: free.w - colW, h: free.h)
            } else {
                let rowH = rowArea / free.w
                var x = free.x
                for k in row { let w = areas[k] / rowH; rects[k] = Rect(x: x, y: free.y, w: w, h: rowH); x += w }
                free = Rect(x: free.x, y: free.y + rowH, w: free.w, h: free.h - rowH)
            }
            i = j
        }
        return rects
    }

    static func worst(_ row: [Double], _ sum: Double, _ side: Double) -> Double {
        guard let mx = row.max(), let mn = row.min(), mn > 0, sum > 0 else { return .infinity }
        let s2 = side * side, sum2 = sum * sum
        return max(s2 * mx / sum2, sum2 / (s2 * mn))
    }
}
