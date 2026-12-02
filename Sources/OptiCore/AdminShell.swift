import Foundation

/// Runs commands that need administrator rights. macOS shows its own password dialog;
/// Opti never sees or handles the password.
public enum AdminShell {
    public struct Result: Sendable {
        public let ok: Bool
        public let cancelled: Bool
        public let output: String
    }

    /// Quotes a string as an AppleScript string literal.
    public static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Quotes a string for /bin/sh using single quotes.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func run(_ command: String, prompt: String) -> Result {
        let script = "do shell script \(appleScriptString(command)) with prompt \(appleScriptString(prompt)) with administrator privileges"
        let r = Shell.run("/usr/bin/osascript", ["-e", script])
        let cancelled = r.output.contains("User canceled") || r.output.contains("(-128)")
        return Result(ok: r.status == 0, cancelled: cancelled, output: r.output)
    }
}
