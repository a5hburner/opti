import AppKit
import Carbon.HIToolbox
import ApplicationServices

/// Expands snippet keywords as you type in any app. Off until turned on.
/// Watching keys needs Input Monitoring; typing the snippet needs Accessibility.
/// Nothing happens while macOS's secure input is on (password fields).
@MainActor @Observable
final class SnippetExpander {
    static let shared = SnippetExpander()
    var enabled = UserDefaults.standard.bool(forKey: "snippetExpansionEnabled")
    var status = ""
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    nonisolated(unsafe) private static var buffer = ""
    nonisolated(unsafe) private static var keywords: [String: Snippet] = [:]
    nonisolated(unsafe) private static var expanding = false

    var hasInputMonitoring: Bool { CGPreflightListenEventAccess() }

    func start() {
        guard enabled else { return }
        reloadSnippets()
        guard CGPreflightListenEventAccess() else {
            status = "Needs Input Monitoring: allow Opti in System Settings → Privacy & Security → Input Monitoring, then reopen Opti."
            CGRequestListenEventAccess()
            return
        }
        guard WindowSnap.trusted else {
            status = "Needs Accessibility to type snippets: allow Opti in System Settings → Privacy & Security → Accessibility."
            WindowSnap.requestTrust()
            return
        }
        guard tap == nil else { status = "On"; return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: mask, callback: { _, type, event, _ in
            SnippetExpander.handle(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: nil) else {
            status = "macOS didn't allow Opti to watch typing. Check Input Monitoring in Privacy & Security."
            return
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        status = "On: type a snippet's keyword in any app."
    }

    func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
        status = "Off"
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "snippetExpansionEnabled")
        if on { start() } else { stop() }
    }

    func reloadSnippets() {
        SnippetExpander.keywords = Dictionary(SnippetStore.load().filter { $0.keyword.count >= 2 }.map { ($0.keyword, $0) }, uniquingKeysWith: { a, _ in a })
    }

    nonisolated static func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { return }
        if expanding || IsSecureEventInputEnabled() { buffer = ""; return }
        if type == .leftMouseDown { buffer = ""; return }
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) { buffer = ""; return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if code == Int64(kVK_Delete) { if !buffer.isEmpty { buffer.removeLast() }; return }
        if [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_Tab, kVK_Escape].map(Int64.init).contains(code) {
            buffer = ""; return
        }
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        guard length > 0 else { return }
        buffer += String(utf16CodeUnits: chars, count: length)
        if buffer.count > 40 { buffer.removeFirst(buffer.count - 40) }
        guard let (keyword, snippet) = keywords.first(where: { buffer.hasSuffix($0.key) }) else { return }
        buffer = ""
        // Let the keystroke land, then replace the keyword.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { expand(keyword: keyword, snippet: snippet) }
    }

    @MainActor static func expand(keyword: String, snippet: Snippet) {
        expanding = true
        let (text, cursorFromEnd) = snippet.expanded()
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        ClipboardMonitor.shared.ignoreNext = true
        pb.clearContents(); pb.setString(text, forType: .string)
        let src = CGEventSource(stateID: .combinedSessionState)
        func key(_ k: Int, _ flags: CGEventFlags = []) {
            let d = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(k), keyDown: true)
            let u = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(k), keyDown: false)
            d?.flags = flags; u?.flags = flags
            d?.post(tap: .cghidEventTap); u?.post(tap: .cghidEventTap)
        }
        for _ in 0..<keyword.count { key(kVK_Delete) }
        key(kVK_ANSI_V, .maskCommand)
        if let back = cursorFromEnd, back > 0 { for _ in 0..<back { key(kVK_LeftArrow) } }
        // Put the clipboard back once the paste has happened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            ClipboardMonitor.shared.ignoreNext = true
            pb.clearContents()
            if let saved { pb.setString(saved, forType: .string) }
            expanding = false
        }
    }
}
