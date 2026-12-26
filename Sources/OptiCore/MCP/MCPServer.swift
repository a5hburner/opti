import Foundation

/// Opti's tools for AI apps (Claude, ChatGPT/Codex, Cursor, LM Studio) over the Model Context Protocol.
/// Every tool either only reads, or makes a new file next to the original. None moves or deletes anything.
public enum MCPServer {
    public static let name = "opti"
    public static let version = "1.3"

    struct Tool {
        let name: String
        let description: String
        let properties: [String: [String: Any]]
        let required: [String]
        let run: ([String: Any]) async throws -> String
    }

    static func str(_ d: String, enumValues: [String]? = nil) -> [String: Any] {
        var p: [String: Any] = ["type": "string", "description": d]
        if let enumValues { p["enum"] = enumValues }
        return p
    }
    static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    static let path = str("Absolute path to the file, or ~/… for the home folder")

    static func file(_ args: [String: Any], _ key: String = "path") throws -> URL {
        guard let raw = args[key] as? String, !raw.isEmpty else { throw ToolError.failed("Missing \(key).") }
        let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError.failed("No file at \(raw).") }
        return url
    }

    static func made(_ urls: [URL], from input: URL? = nil) -> String {
        let lines = urls.map { "\($0.path) (\(OutputNaming.fileSize($0).bytesString))" }
        let before = input.map { " from \($0.lastPathComponent) (\(OutputNaming.fileSize($0).bytesString))" } ?? ""
        return "Made\(before):\n" + lines.joined(separator: "\n") + "\nThe original was not changed."
    }

    static let tools: [Tool] = [
        Tool(name: "mac_health", description: "Check this Mac's health: storage, memory, performance, security, backups, stability and startup items. Returns a score out of 100 and what needs attention. Read-only.",
             properties: [:], required: []) { _ in
            let r = HealthChecker.quick()
            return "Health score \(r.score)/100. \(r.sentence)\n" + r.findings.map { "[\($0.area.rawValue)] \($0.title): \($0.detail)" }.joined(separator: "\n")
        },
        Tool(name: "system_status", description: "Live processor load, memory use and pressure, free disk space, temperature state and uptime. Read-only.",
             properties: [:], required: []) { _ in
            [MacInfo.cpu, .memory, .diskSpace, .uptime, .macosVersion].map(MacSettings.info).joined(separator: "\n")
                + "\nTemperature: " + {
                    switch SystemActivity.thermalState {
                    case .nominal: "normal"
                    case .fair: "warm"
                    case .serious: "hot, slowing down"
                    case .critical: "very hot, slowing down a lot"
                    @unknown default: "unknown"
                    }
                }()
        },
        Tool(name: "find_files", description: "Find files on this Mac by place, kind, part of the name, age and size. Read-only.",
             properties: ["place": str("Where to look", enumValues: FileFilter.Place.allCases.map(\.rawValue)),
                          "kind": str("Kind of file", enumValues: FileFilter.Kind.allCases.map(\.rawValue)),
                          "name_contains": str("Part of the file name"),
                          "older_than_days": num("Only files last changed more than this many days ago"),
                          "newer_than_days": num("Only files changed within this many days"),
                          "min_size_mb": num("Only files at least this many MB")], required: []) { a in
            let f = FileFilter(place: (a["place"] as? String).flatMap(FileFilter.Place.init(rawValue:)) ?? .home,
                               kind: (a["kind"] as? String).flatMap(FileFilter.Kind.init(rawValue:)),
                               nameContains: a["name_contains"] as? String,
                               olderThanDays: (a["older_than_days"] as? NSNumber)?.intValue,
                               newerThanDays: (a["newer_than_days"] as? NSNumber)?.intValue,
                               minSizeMB: (a["min_size_mb"] as? NSNumber)?.doubleValue)
            let files = f.resolve()
            if files.isEmpty { return "No \(f.summary) found." }
            return "Found \(files.count) \(f.summary):\n" + files.prefix(100).map { "\($0.path) (\(OutputNaming.fileSize($0).bytesString))" }.joined(separator: "\n")
                + (files.count > 100 ? "\n…and \(files.count - 100) more." : "")
        },
        Tool(name: "trust_check", description: "List the apps on this Mac with who made each one and whether Apple checked it. Read-only.",
             properties: [:], required: []) { _ in
            TrustCheck.apps().map { "\($0.name): \($0.status.label)\($0.maker.map { ", by \($0)" } ?? "")\($0.source.map { ", \($0)" } ?? "")" }.joined(separator: "\n")
        },
        Tool(name: "app_updates", description: "Check which apps on this Mac have newer versions (App Store and apps with update feeds). Read-only.",
             properties: [:], required: []) { _ in
            let s = await UpdateChecker.check(AppInventory.list())
            let lines = s.compactMap { st -> String? in
                if case .available(let o) = st.state { return "\(st.app.name): \(st.app.version ?? "?") → \(o.latest) (\(o.source.rawValue))" }
                return nil
            }
            return lines.isEmpty ? "No updates found for apps that can be checked." : lines.joined(separator: "\n")
        },
        Tool(name: "compress_video", description: "Make a smaller copy of a video next to the original.",
             properties: ["path": path, "quality": str("high, medium or small", enumValues: ["high", "medium", "small"])], required: ["path"]) { a in
            let u = try file(a)
            let q = VideoQuality(rawValue: ((a["quality"] as? String) ?? "medium").capitalized) ?? .medium
            return made([try await MediaTools.compressVideo(u, quality: q)], from: u)
        },
        Tool(name: "convert_video", description: "Save a copy of a video as MP4 or MOV.",
             properties: ["path": path, "format": str("mp4 or mov", enumValues: ["mp4", "mov"])], required: ["path"]) { a in
            let u = try file(a)
            return made([try await MediaTools.convertVideo(u, to: (a["format"] as? String) == "mov" ? .mov : .mp4)], from: u)
        },
        Tool(name: "trim_video", description: "Save the part of a video between start and end (in seconds) as a new file, without re-encoding.",
             properties: ["path": path, "start": num("Start, in seconds"), "end": num("End, in seconds")], required: ["path", "start", "end"]) { a in
            let u = try file(a)
            return made([try await MediaTools.trim(u, start: (a["start"] as? NSNumber)?.doubleValue ?? 0, end: (a["end"] as? NSNumber)?.doubleValue ?? 0)], from: u)
        },
        Tool(name: "video_to_gif", description: "Make a looping GIF from the start of a video.",
             properties: ["path": path, "seconds": num("How many seconds to use (default 10)"), "width": num("Width in pixels (default 480)")], required: ["path"]) { a in
            let u = try file(a)
            return made([try await MediaTools.videoToGIF(u, maxWidth: (a["width"] as? NSNumber)?.intValue ?? 480,
                                                         maxSeconds: (a["seconds"] as? NSNumber)?.doubleValue ?? 10)], from: u)
        },
        Tool(name: "extract_audio", description: "Save the sound from a video as an M4A file.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); return made([try await MediaTools.extractAudio(u)], from: u)
        },
        Tool(name: "convert_image", description: "Save a copy of an image as JPEG, PNG, HEIC or TIFF.",
             properties: ["path": path, "format": str("Target format", enumValues: ["jpeg", "png", "heic", "tiff"])], required: ["path", "format"]) { a in
            let u = try file(a)
            let f = ImageFormat.allCases.first { $0.rawValue.lowercased() == ((a["format"] as? String) ?? "jpeg").lowercased() } ?? .jpeg
            return made([try ImageTools.export(u, format: f, quality: 0.9, suffix: "converted")], from: u)
        },
        Tool(name: "resize_image", description: "Save a smaller copy of an image whose longest side is at most max_size pixels.",
             properties: ["path": path, "max_size": num("Longest side in pixels")], required: ["path", "max_size"]) { a in
            let u = try file(a)
            let px = (a["max_size"] as? NSNumber)?.intValue ?? 1600
            return made([try ImageTools.export(u, format: .matching(u), quality: 0.9, maxDimension: px, suffix: "\(px)px")], from: u)
        },
        Tool(name: "compress_image", description: "Save a smaller copy of a photo (JPEG or HEIC).",
             properties: ["path": path, "quality": str("high, medium or low", enumValues: ["high", "medium", "low"])], required: ["path"]) { a in
            let u = try file(a)
            let q = ["high": 0.8, "medium": 0.6, "low": 0.4][(a["quality"] as? String) ?? "medium"] ?? 0.6
            return made([try ImageTools.export(u, format: ImageFormat.matching(u) == .heic ? .heic : .jpeg, quality: q, suffix: "compressed")], from: u)
        },
        Tool(name: "remove_photo_location", description: "Save a copy of a photo without its GPS location (or without all its details, with all=true).",
             properties: ["path": path, "all": ["type": "boolean", "description": "Also remove camera, date and other details"]], required: ["path"]) { a in
            let u = try file(a); return made([try ImageTools.removeMetadata(u, locationOnly: !((a["all"] as? Bool) ?? false))], from: u)
        },
        Tool(name: "remove_background", description: "Cut the main subject out of a photo and save it as a transparent PNG.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); return made([try ImageTools.removeBackground(u)], from: u)
        },
        Tool(name: "merge_pdfs", description: "Join PDFs and pictures, in the order given, into one new PDF.",
             properties: ["paths": ["type": "array", "items": ["type": "string"], "description": "Files in order"]], required: ["paths"]) { a in
            let paths = (a["paths"] as? [String]) ?? []
            let urls = try paths.map { try file(["path": $0]) }
            return made([try PDFTools.merge(urls)])
        },
        Tool(name: "split_pdf", description: "Save each page of a PDF as its own PDF, in a new folder.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); let pages = try PDFTools.split(u)
            return "Saved \(pages.count) pages in \(pages.first?.deletingLastPathComponent().path ?? ""). The original was not changed."
        },
        Tool(name: "compress_pdf", description: "Save a smaller copy of a PDF (best for scans and photo-heavy PDFs).",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); return made([try PDFTools.compress(u)], from: u)
        },
        Tool(name: "summarize", description: "Summarize a document, PDF or scanned page with Apple's on-device model, saving a .txt next to it.",
             properties: ["path": path, "length": str("short or detailed", enumValues: ["short", "detailed"])], required: ["path"]) { a in
            let u = try file(a)
            let out = try await AITools.summarize(u, length: (a["length"] as? String) ?? "short")
            return (try String(contentsOf: out, encoding: .utf8)) + "\n\n(Saved to \(out.path).)"
        },
        Tool(name: "extract_text", description: "Read all the text in a picture, screenshot or scanned PDF (Live Text), saving a .txt next to it.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); let out = try AITools.extractText(u)
            return String((try String(contentsOf: out, encoding: .utf8)).prefix(20_000)) + "\n\n(Saved to \(out.path).)"
        },
        Tool(name: "translate_document", description: "Translate a document's text on this Mac into another language, saving a .txt next to it.",
             properties: ["path": path, "language": str("Target language code, like fr, es, de, en")], required: ["path", "language"]) { a in
            let u = try file(a); return made([try await AITools.translate(u, to: (a["language"] as? String) ?? "en")], from: u)
        },
        Tool(name: "transcribe", description: "Write down what's said in an audio or video file, on this Mac, saving a .txt next to it.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); let out = try await AITools.transcribe(u)
            return (try String(contentsOf: out, encoding: .utf8)) + "\n\n(Saved to \(out.path).)"
        },
        Tool(name: "text_to_speech", description: "Read a document aloud into an M4A audio file next to it.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); return made([try await AITools.speak(u)], from: u)
        },
        Tool(name: "remove_pdf_details", description: "Save a copy of a PDF without its hidden title, author, app and dates.",
             properties: ["path": path], required: ["path"]) { a in
            let u = try file(a); return made([try PDFTools.removeMetadata(u)], from: u)
        },
    ]

    // MARK: JSON-RPC

    static func toolList() -> [[String: Any]] {
        tools.map { t in
            ["name": t.name, "description": t.description,
             "inputSchema": ["type": "object", "properties": t.properties, "required": t.required]]
        }
    }

    /// Handles one JSON-RPC message; returns the reply, or nil for notifications.
    public static func handle(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return reply(id: NSNull(), error: (-32700, "Parse error"))
        }
        let id = msg["id"]
        let method = msg["method"] as? String ?? ""
        let params = msg["params"] as? [String: Any] ?? [:]
        guard let id else { return nil }   // notifications (e.g. notifications/initialized) need no reply

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? "2025-06-18"
            return reply(id: id, result: ["protocolVersion": asked,
                                          "capabilities": ["tools": ["listChanged": false]],
                                          "serverInfo": ["name": name, "version": version],
                                          "instructions": "Opti's tools work on files on this Mac. Read-only tools report; file tools save a new file next to the original and never change or delete it."])
        case "ping":
            return reply(id: id, result: [:])
        case "tools/list":
            return reply(id: id, result: ["tools": toolList()])
        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            guard let tool = tools.first(where: { $0.name == toolName }) else {
                return reply(id: id, error: (-32602, "Unknown tool: \(toolName)"))
            }
            do {
                let text = try await tool.run(args)
                return reply(id: id, result: ["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                return reply(id: id, result: ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return reply(id: id, error: (-32601, "Method not found: \(method)"))
        }
    }

    static func reply(id: Any, result: [String: Any]? = nil, error: (Int, String)? = nil) -> String {
        var obj: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let result { obj["result"] = result }
        if let error { obj["error"] = ["code": error.0, "message": error.1] }
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Adds Opti to AI apps' MCP settings. Each app's settings file is backed up before it's changed.
public enum MCPConnect {
    public enum App: String, CaseIterable, Identifiable, Sendable {
        case claudeDesktop = "Claude"
        case claudeCode = "Claude Code"
        case codex = "ChatGPT (Codex)"
        case cursor = "Cursor"
        case lmStudio = "LM Studio"
        public var id: String { rawValue }

        var configFile: URL? {
            let home = URL(fileURLWithPath: NSHomeDirectory())
            switch self {
            case .claudeDesktop: return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
            case .cursor: return home.appendingPathComponent(".cursor/mcp.json")
            case .lmStudio: return home.appendingPathComponent(".lmstudio/mcp.json")
            case .codex: return home.appendingPathComponent(".codex/config.toml")
            case .claudeCode: return nil
            }
        }

        /// Whether the app seems to be installed.
        public var installed: Bool {
            switch self {
            case .claudeDesktop: FileManager.default.fileExists(atPath: "/Applications/Claude.app")
            case .cursor: FileManager.default.fileExists(atPath: "/Applications/Cursor.app")
            case .lmStudio: FileManager.default.fileExists(atPath: "/Applications/LM Studio.app")
            case .codex: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex") || MCPConnect.which("codex") != nil
            case .claudeCode: MCPConnect.which("claude") != nil
            }
        }
    }

    static func which(_ tool: String) -> String? {
        for dir in ["/usr/local/bin", "/opt/homebrew/bin", NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/.claude/local"] {
            let p = dir + "/" + tool
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public static func isConnected(_ app: App) -> Bool {
        if app == .claudeCode {
            guard let claude = which("claude") else { return false }
            return Shell.run(claude, ["mcp", "get", MCPServer.name]).status == 0
        }
        guard let f = app.configFile, let text = try? String(contentsOf: f, encoding: .utf8) else { return false }
        return app == .codex ? text.contains("[mcp_servers.\(MCPServer.name)]") : text.contains("\"\(MCPServer.name)\"")
    }

    /// Adds (or updates) Opti in the app's MCP settings. Returns a sentence describing what happened.
    public static func connect(_ app: App, helper: URL) throws -> String {
        switch app {
        case .claudeCode:
            guard let claude = which("claude") else { throw ToolError.failed("Claude Code isn't installed.") }
            Shell.run(claude, ["mcp", "remove", "--scope", "user", MCPServer.name])
            let r = Shell.run(claude, ["mcp", "add", "--scope", "user", MCPServer.name, "--", helper.path])
            guard r.status == 0 else { throw ToolError.failed(r.output) }
            return "Added to Claude Code. New sessions can use Opti's tools."
        case .codex:
            let f = app.configFile!
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            var text = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
            try backup(f)
            text = removeTomlTable(text, "mcp_servers.\(MCPServer.name)")
            text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + "\n[mcp_servers.\(MCPServer.name)]\ncommand = \"\(helper.path)\"\nargs = []\n"
            try text.write(to: f, atomically: true, encoding: .utf8)
            return "Added to ChatGPT's Codex. Restart Codex to use Opti's tools."
        default:
            let f = app.configFile!
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            var json: [String: Any] = [:]
            if let data = try? Data(contentsOf: f), !data.isEmpty {
                guard let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw ToolError.failed("\(app.rawValue)'s settings file couldn't be read, so it was left alone.")
                }
                json = existing
                try backup(f)
            }
            var servers = json["mcpServers"] as? [String: Any] ?? [:]
            servers[MCPServer.name] = ["command": helper.path, "args": [String]()]
            json["mcpServers"] = servers
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: f, options: .atomic)
            return "Added to \(app.rawValue). Quit and reopen \(app.rawValue) to use Opti's tools."
        }
    }

    public static func disconnect(_ app: App) throws {
        switch app {
        case .claudeCode:
            if let claude = which("claude") { Shell.run(claude, ["mcp", "remove", "--scope", "user", MCPServer.name]) }
        case .codex:
            guard let f = app.configFile, let text = try? String(contentsOf: f, encoding: .utf8) else { return }
            try backup(f)
            try removeTomlTable(text, "mcp_servers.\(MCPServer.name)").write(to: f, atomically: true, encoding: .utf8)
        default:
            guard let f = app.configFile, let data = try? Data(contentsOf: f),
                  var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            try backup(f)
            var servers = json["mcpServers"] as? [String: Any] ?? [:]
            servers.removeValue(forKey: MCPServer.name)
            json["mcpServers"] = servers
            try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: f, options: .atomic)
        }
    }

    static func backup(_ f: URL) throws {
        guard FileManager.default.fileExists(atPath: f.path) else { return }
        let b = f.appendingPathExtension("opti-backup")
        try? FileManager.default.removeItem(at: b)
        try FileManager.default.copyItem(at: f, to: b)
    }

    /// Removes a [table] and its keys from TOML text.
    static func removeTomlTable(_ text: String, _ table: String) -> String {
        var out: [Substring] = []
        var skipping = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") { skipping = (t == "[\(table)]" || t.hasPrefix("[\(table).")) }
            if !skipping { out.append(line) }
        }
        return out.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }
}
