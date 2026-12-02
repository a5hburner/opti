@_exported import OptiCore
import SwiftUI
import AppKit
import QuickLookUI


/// Header used at the top of each feature screen.
struct FeatureHeader<Trailing: View>: View {
    let section: Section
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(section.tint.gradient)
                Image(systemName: section.symbol).font(.title2.weight(.semibold)).foregroundStyle(.white)
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(section.rawValue).font(.title2.weight(.bold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
    }
}

/// Bottom bar: removal-mode picker, selection total, and the action button with confirmations.
struct RemovalBar: View {
    let selectedCount: Int
    let selectedBytes: Int64
    @Binding var mode: RemovalMode
    var actionTitle = "Clean"
    let perform: (RemovalMode) -> Void

    private let confirming = State(initialValue: false)

    var body: some View {
        HStack(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    modePicker.pickerStyle(.segmented).frame(width: 290)
                    Spacer(minLength: 8)
                    summary
                }
                HStack(spacing: 10) {
                    modePicker.pickerStyle(.menu).fixedSize()
                    Spacer(minLength: 8)
                    summary
                }
            }
            Button {
                confirming.wrappedValue = true
            } label: {
                Text(actionTitle).frame(minWidth: 80)
            }
            .buttonStyle(.borderedProminent)
            .tint(mode == .delete ? .red : .accentColor)
            .controlSize(.large)
            .disabled(selectedCount == 0)
            .confirmationDialog(confirmTitle, isPresented: confirming.projectedValue, titleVisibility: .visible) {
                Button(mode == .delete ? "Delete Permanently" : "Move to Trash",
                       role: mode == .delete ? .destructive : nil) { perform(mode) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(mode == .delete
                     ? "These items will be erased immediately. This cannot be undone."
                     : "Items go to the Trash. You can put them back from the Trash until you empty it.")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    var modePicker: some View {
        Picker("", selection: $mode) {
            ForEach(RemovalMode.allCases) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
    }

    var summary: some View {
        Text(selectedCount == 0 ? "Nothing selected" : "\(selectedCount) items · \(selectedBytes.bytesString)")
            .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
    }

    var confirmTitle: String {
        "\(mode == .delete ? "Delete" : "Move") \(selectedCount) items (\(selectedBytes.bytesString))?"
    }
}

/// Result banner shown after a clean.
struct ResultBanner: View {
    let result: RemovalOutcome
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: result.failures.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.failures.isEmpty ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Freed \(result.freed.bytesString) · \(result.removedCount) items removed")
                    .font(.callout.weight(.semibold))
                if !result.failures.isEmpty {
                    Text("\(result.failures.count) skipped: \(result.failures.prefix(2).joined(separator: "; "))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button("Dismiss", action: dismiss).buttonStyle(.borderless)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.6)))
        .padding(.horizontal, 20)
    }
}

struct RemovalOutcome: Equatable {
    var freed: Int64
    var removedCount: Int
    var failures: [String]

    init(_ r: RemovalResult) {
        freed = r.freedBytes
        removedCount = r.removed.count
        failures = r.failures.map { "\($0.0.lastPathComponent): \($0.1)" }
    }
}

/// Banner for folders we couldn't read without Full Disk Access.
struct PermissionBanner: View {
    let folders: [URL]
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("\(folders.count) location\(folders.count == 1 ? "" : "s") need Full Disk Access to scan.")
                .font(.callout)
            Spacer()
            Button("Open Privacy Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
        .padding(.horizontal, 20)
    }
}

/// Large centered prompt shown before the first scan.
struct ScanPrompt: View {
    let section: Section
    let message: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle().fill(section.tint.opacity(0.15)).frame(width: 150, height: 150)
                Circle().fill(section.tint.gradient).frame(width: 104, height: 104)
                Image(systemName: section.symbol).font(.system(size: 44, weight: .semibold)).foregroundStyle(.white)
            }
            Text(message).font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Button(button, action: action)
                .buttonStyle(.borderedProminent).tint(section.tint).controlSize(.extraLarge)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScanningView: View {
    let text: String
    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(text).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum Finder {
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    static func quickLook(_ url: URL) {
        QuickLookCoordinator.shared.show(url)
    }
}

final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookCoordinator()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url as NSURL? }
}

extension Date {
    var relative: String {
        RelativeDateTimeFormatter().localizedString(for: self, relativeTo: Date())
    }
}

/// File icon from the workspace.
struct FileIcon: View {
    let url: URL
    var size: CGFloat = 20
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable().frame(width: size, height: size)
    }
}
