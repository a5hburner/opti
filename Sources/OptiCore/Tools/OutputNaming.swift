import Foundation

/// Where tools save their results: next to the original, never overwriting anything.
public enum OutputNaming {
    /// "Beach.mov" + "compressed" + "mp4" → "Beach (compressed).mp4", or "Beach (compressed 2).mp4" if taken.
    public static func url(for input: URL, suffix: String, ext: String? = nil, in folder: URL? = nil) -> URL {
        let dir = folder ?? input.deletingLastPathComponent()
        let base = input.deletingPathExtension().lastPathComponent
        let e = ext ?? input.pathExtension
        return unique(dir.appendingPathComponent("\(base) (\(suffix))").appendingPathExtension(e))
    }

    /// A named file in a folder, numbered if taken.
    public static func url(named name: String, ext: String, in dir: URL) -> URL {
        unique(dir.appendingPathComponent(name).appendingPathExtension(ext))
    }

    public static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        var base = url.deletingPathExtension().lastPathComponent
        // "Name (suffix)" → "Name (suffix 2)"; "Name" → "Name 2"
        var closing = ""
        if base.hasSuffix(")") { base.removeLast(); closing = ")" }
        for n in 2... {
            let candidate = dir.appendingPathComponent("\(base) \(n)\(closing)")
            let full = ext.isEmpty ? candidate : candidate.appendingPathExtension(ext)
            if !fm.fileExists(atPath: full.path) { return full }
        }
        return url
    }

    public static func fileSize(_ url: URL) -> Int64 {
        FileScanner.size(of: url)
    }
}

public enum ToolError: LocalizedError {
    case unreadable(URL)
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .unreadable(let u): "Couldn't open \(u.lastPathComponent)."
        case .failed(let why): why
        }
    }
}
