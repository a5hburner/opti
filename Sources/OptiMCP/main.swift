import Foundation
import OptiCore

// Opti's MCP helper: AI apps start it and talk to it over standard input/output, one JSON message per line.
setvbuf(stdout, nil, _IOLBF, 0)

for try await line in FileHandle.standardInput.bytes.lines {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { continue }
    if let reply = await MCPServer.handle(trimmed) {
        FileHandle.standardOutput.write(Data((reply + "\n").utf8))
    }
}
