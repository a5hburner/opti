import Foundation
import UniformTypeIdentifiers

/// Sorts the loose files in a folder (usually Downloads) into subfolders by kind. Reversible.
public enum DownloadsOrganizer {
    public struct Move: Codable, Hashable, Sendable {
        public let from: URL
        public let to: URL
    }

    public static let folderNames = ["Images", "Videos", "Music & Audio", "Documents", "Archives & Disk Images", "Installers", "Other"]

    public static func category(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ["pkg", "mpkg"].contains(ext) || url.pathExtension == "app" { return "Installers" }
        if ["dmg", "iso", "zip", "gz", "tgz", "tar", "rar", "7z", "bz2", "xz", "xip"].contains(ext) { return "Archives & Disk Images" }
        guard let type = UTType(filenameExtension: ext) else { return "Other" }
        if type.conforms(to: .image) { return "Images" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "Videos" }
        if type.conforms(to: .audio) { return "Music & Audio" }
        if type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .presentation)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .rtf)
            || ["doc", "docx", "pages", "key", "numbers", "xls", "xlsx", "ppt", "pptx", "csv", "epub"].contains(ext) {
            return "Documents"
        }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return "Archives & Disk Images" }
        return "Other"
    }

    /// Plans moves for the folder's top-level files (subfolders and unfinished downloads stay put).
    public static func plan(_ folder: URL) -> [Move] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        var taken = Set<String>()
        return items.compactMap { url in
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if v?.isDirectory == true && v?.isPackage != true { return nil }
            if ["download", "crdownload", "part"].contains(url.pathExtension.lowercased()) { return nil }
            let dir = folder.appendingPathComponent(category(for: url))
            var dest = dir.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: dest.path) || taken.contains(dest.path) {
                let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
                for n in 2... {
                    let c = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
                    if !fm.fileExists(atPath: c.path) && !taken.contains(c.path) { dest = c; break }
                }
            }
            taken.insert(dest.path)
            return Move(from: url, to: dest)
        }
    }

    /// Performs the moves and returns the ones that worked, so they can be undone.
    public static func apply(_ moves: [Move]) -> [Move] {
        let fm = FileManager.default
        var done: [Move] = []
        for m in moves {
            do {
                try fm.createDirectory(at: m.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: m.from, to: m.to)
                done.append(m)
            } catch { continue }
        }
        saveUndo(done)
        return done
    }

    /// Moves files back and removes category folders that end up empty.
    @discardableResult
    public static func undo(_ moves: [Move]) -> Int {
        let fm = FileManager.default
        var restored = 0
        for m in moves where fm.fileExists(atPath: m.to.path) && !fm.fileExists(atPath: m.from.path) {
            if (try? fm.moveItem(at: m.to, to: m.from)) != nil { restored += 1 }
        }
        for dir in Set(moves.map { $0.to.deletingLastPathComponent() }) {
            if let left = try? fm.contentsOfDirectory(atPath: dir.path), left.filter({ $0 != ".DS_Store" }).isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
        saveUndo([])
        return restored
    }

    static var undoFile: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/organize-undo.json")
    }

    static func saveUndo(_ moves: [Move]) {
        try? FileManager.default.createDirectory(at: undoFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(moves).write(to: undoFile)
    }

    public static func lastMoves() -> [Move] {
        (try? JSONDecoder().decode([Move].self, from: Data(contentsOf: undoFile))) ?? []
    }
}
