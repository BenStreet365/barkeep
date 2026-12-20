import BarkeepCore
import SwiftUI

/// The menu bar popover: how the bar is, what's waiting, and a way into the full window.
struct MenuView: View {
    let model: BarModel
    let delegate: AppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: model.actionable.isEmpty && model.waiting.isEmpty ? "checkmark.seal.fill" : "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(model.actionable.isEmpty && model.waiting.isEmpty ? .green : (model.actionable.contains(where: { $0.status == .closingSoon || $0.status == .failed }) ? .orange : .accentColor))
                Text(model.summary).font(.headline)
            }

            if !model.popoverApps.isEmpty {
                Divider()
                ForEach(model.popoverApps.prefix(8)) { record in
                    WaitingRow(record: record, model: model, delegate: delegate)
                }
                if model.popoverApps.count > 8 {
                    Text("and \(model.popoverApps.count - 8) more…").font(.caption).foregroundStyle(.secondary)
                }
            }

            if let banner = model.banner {
                Text(banner).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                if model.userUpdatesAllowed {
                    Button(model.checking ? "Checking…" : "Check Apps") { model.checkNow() }
                        .disabled(model.checking)
                        .help("Check monitored apps for updates")
                    if model.readyToUpdate.count > 1 {
                        Button("Update All") { delegate.confirmAndUpdateAll(model.readyToUpdate) }
                            .disabled(!model.updating.isEmpty)
                    }
                }
                Spacer()
                Button("Open Barkeep") { delegate.showMainWindow() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

struct WaitingRow: View {
    let record: AppRecord
    let model: BarModel
    let delegate: AppDelegate

    var body: some View {
        HStack(spacing: 8) {
            AppIcon(path: record.app.path, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.app.displayName).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(record.status == .closingSoon ? .orange : .secondary).lineLimit(2)
            }
            Spacer()
            if model.userUpdatesAllowed, record.status != .coolingOff, record.status != .installing {
                Button(model.updating.contains(record.app.path) ? "…" : "Update") { delegate.confirmAndUpdate(record) }
                    .controlSize(.small)
                    .disabled(model.updating.contains(record.app.path))
            }
        }
    }

    var detail: String {
        // The release that will be installed: for an app that releases often, not always the newest.
        let version = "\(record.app.displayVersion) → \((record.selected ?? record.available)?.displayVersion ?? "?")"
        switch record.status {
        case .coolingOff: return "\(version) · after \(record.installableAfter.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")"
        case .closingSoon: return "\(version) · closes \(record.closeAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? "soon")"
        case .waitingForQuit: return "\(version) · when it quits"
        case .installing: return "\(version) · installing"
        case .failed: return record.message
        default: return version
        }
    }
}

/// The Finder icon of an app.
struct AppIcon: View {
    let path: String
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .frame(width: size, height: size)
    }
}
