import SwiftUI
import AppKit

@MainActor @Observable
final class ProtectionModel {
    var checks: [ProtectionCheck] = []
    var loading = false

    var needsAttention: [ProtectionCheck] { checks.filter { $0.state != .on } }

    func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            checks = await Task.detached(priority: .userInitiated) { SecurityStatus.checks() }.value
            loading = false
        }
    }
}

struct ProtectionView: View {
    @Bindable var model: ProtectionModel

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                FeatureHeader(section: .protection, subtitle: "Is your Mac's built-in security switched on?") {
                    Button("Recheck", systemImage: "arrow.clockwise") { model.refresh() }
                        .disabled(model.loading)
                }
                .padding(.horizontal, -20)

                if model.checks.isEmpty {
                    ProgressView().controlSize(.large).padding(60)
                } else {
                    summary
                    ForEach(model.checks) { CheckCard(check: $0) }
                    Text("XProtect is the malware scanner built into macOS; it updates and scans on its own. Opti reports whether these protections are on but doesn't scan for malware itself.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .onAppear { if model.checks.isEmpty { model.refresh() } }
    }

    var summary: some View {
        let issues = model.needsAttention.count
        let ok = issues == 0
        return HStack(spacing: 16) {
            Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 44)).foregroundStyle(ok ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(ok ? "All protections are on" : "\(issues) protection\(issues == 1 ? "" : "s") need\(issues == 1 ? "s" : "") attention")
                    .font(.title3.weight(.semibold))
                Text(ok ? "Your Mac is using all of its built-in security features."
                        : "See below for how to fix each one.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 14).fill((ok ? Color.green : Color.orange).opacity(0.12)))
    }
}

struct CheckCard: View {
    let check: ProtectionCheck

    var color: Color {
        switch check.state {
        case .on: .green
        case .off: .orange
        case .unknown: .gray
        }
    }
    var badge: String {
        switch check.state {
        case .on: "On"
        case .off: check.id == "xprotect" ? "Out of date" : "Off"
        case .unknown: "Unknown"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.15))
                Image(systemName: check.symbol).font(.title3).foregroundStyle(color)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(check.title).font(.headline)
                    Spacer()
                    Text(badge).font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(color.opacity(0.18)))
                        .foregroundStyle(check.state == .unknown ? Color.secondary : color)
                }
                Text(check.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if check.state != .on {
                    Text(check.state == .unknown ? "Opti couldn't read this setting. " + check.advice : check.advice)
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if let link = check.settingsURL, let url = URL(string: link) {
                        Button("Open Settings") { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(.background.secondary))
    }
}
