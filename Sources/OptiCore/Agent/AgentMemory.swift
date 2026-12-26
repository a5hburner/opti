import Foundation

/// Something the agent was told to keep, such as "my accountant is sam@example.com".
public struct MemoryFact: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var key: String        // normalized: "accountant", "sam", "mum"
    public var value: String
    public var said: String       // how it was put, for showing back: "your accountant"
    public var date = Date()

    public init(key: String, value: String, said: String) {
        self.key = key; self.value = value; self.said = said
    }

    public var isEmail: Bool { value.contains("@") }
}

/// Long-term memory, kept on this Mac only.
public enum AgentMemory {
    static var file: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Opti/agent-memory.json")
    }

    /// Overridable for tests.
    nonisolated(unsafe) public static var fileOverride: URL?
    static var url: URL { fileOverride ?? file }

    public static func load() -> [MemoryFact] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MemoryFact].self, from: data)) ?? []
    }

    public static func save(_ facts: [MemoryFact]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(facts).write(to: url)
    }

    /// "My Accountant's email address" → "accountant".
    public static func normalize(_ phrase: String) -> String {
        var k = phrase.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        k = k.replacingOccurrences(of: #"^(my|your|the|our|to)\s+"#, with: "", options: .regularExpression)
        k = k.replacingOccurrences(of: #"('s|’s)?\s*(email address|email|e-mail|address)$"#, with: "", options: .regularExpression)
        k = k.replacingOccurrences(of: #"('s|’s)$"#, with: "", options: .regularExpression)
        return k.trimmingCharacters(in: .whitespaces)
    }

    @discardableResult
    public static func remember(_ phrase: String, _ value: String) -> MemoryFact {
        var facts = load()
        let key = normalize(phrase)
        let said = "your " + key
        facts.removeAll { $0.key == key }
        let fact = MemoryFact(key: key, value: value.trimmingCharacters(in: .whitespacesAndNewlines), said: said)
        facts.append(fact)
        save(facts)
        return fact
    }

    @discardableResult
    public static func forget(_ phrase: String) -> Bool {
        var facts = load()
        let key = normalize(phrase)
        let before = facts.count
        facts.removeAll { $0.key == key || $0.value.lowercased() == key }
        save(facts)
        return facts.count < before
    }

    public static func forget(id: UUID) {
        save(load().filter { $0.id != id })
    }

    /// Email address remembered for a name like "your accountant" or "Sam".
    public static func email(for phrase: String) -> String? {
        let key = normalize(phrase)
        return load().first { $0.key == key && $0.isEmail }?.value
    }
}
