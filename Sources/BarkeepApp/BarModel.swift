import AppKit
import BarkeepCore
import Foundation
import Observation

/// What Barkeep.app shows: the daemon's `State.json` (for a standard user, their own view of it,
/// without other people's apps), reloaded whenever the daemon writes it, and the requests the
/// user makes to the daemon.
@MainActor @Observable
final class BarModel {
    private(set) var state: State?
    private(set) var selfUpdateState: SelfUpdateState?
    private(set) var configuration = Configuration()
    private(set) var configurationWarnings: [String] = []
    /// Shown under the toolbar while a request runs, and after it only if it failed. A successful
    /// answer ("2 updates found") would repeat the summary and go stale as the state moves on.
    var banner: String?
    private(set) var checking = false
    private(set) var checkingSelfUpdate = false
    /// Paths being updated at the user's request.
    private(set) var updating: Set<String> = []
    /// Called after every reload, for the agent's duties.
    @ObservationIgnored var onReload: ((State) -> Void)?

    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let startedFrom = Bundle.main.executablePath.flatMap(FileIdentity.init(path:))

    init() {
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.model.reload(checkClock: true) }
        }
    }

    var apps: [AppRecord] { state?.apps ?? [] }
    var waiting: [AppRecord] { apps.filter { $0.available != nil && $0.status != .managedElsewhere } }
    var actionable: [AppRecord] { apps.filter { [.closingSoon, .waitingForQuit, .failed].contains($0.status) } }
    var attention: [AppRecord] { actionable }
    var readyToUpdate: [AppRecord] { apps.filter { $0.available != nil && ![.coolingOff, .installing, .managedElsewhere].contains($0.status) } }
    var popoverApps: [AppRecord] {
        func priority(_ status: AppStatus) -> Int {
            switch status {
            case .closingSoon: 0
            case .waitingForQuit: 1
            case .failed: 2
            case .installing: 3
            case .coolingOff: 4
            default: 5
            }
        }
        return apps.filter { ($0.available != nil && $0.status != .managedElsewhere) || $0.status == .failed }
            .sorted {
                let p0 = priority($0.status), p1 = priority($1.status)
                if p0 != p1 { return p0 < p1 }
                return $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
            }
    }
    var userUpdatesAllowed: Bool { state?.allowUserInitiatedUpdates ?? configuration.allowUserInitiatedUpdates }
    var selfUpdateReport: SelfUpdateReport? { state?.selfUpdate ?? selfUpdateState?.lastReport }

    var summary: String {
        guard let state else { return "Barkeep's service hasn't reported yet" }
        let monitored = state.apps.filter { ![.excluded, .unsupported, .apple, .noSource].contains($0.status) && !$0.managedByAppStore }.count
        let installing = apps.filter { $0.status == .installing }.count
        let ready = readyToUpdate.count
        let failedOnly = apps.filter { $0.status == .failed && $0.available == nil }.count
        let cooling = waiting.filter { $0.status == .coolingOff }.count
        if installing > 0 {
            return "Installing \(installing) update\(installing == 1 ? "" : "s")…"
        } else if ready > 0 {
            return "\(ready) update\(ready == 1 ? "" : "s") ready"
        } else if failedOnly > 0 {
            return "\(failedOnly) update problem\(failedOnly == 1 ? "" : "s")"
        } else if cooling > 0 {
            return "\(cooling) update\(cooling == 1 ? "" : "s") cooling off"
        }
        return monitored == 0 ? "No monitored apps" : "All \(monitored) monitored apps are up to date"
    }

    func reload(checkClock: Bool = false) {
        // A new Barkeep.app was installed: as the agent, exit so launchd starts the new one.
        if CommandLine.arguments.contains(BarkeepApp.agentArgument), let startedFrom,
           Bundle.main.executablePath.flatMap(FileIdentity.init(path:)) != startedFrom {
            exit(1)
        }
        // The daemon's folder may not have existed when Barkeep started (a first install).
        if watcher == nil { watch() }
        let (config, warnings) = ConfigurationLoader().load()
        configuration = config
        configurationWarnings = warnings
        selfUpdateState = SelfUpdateState.load()
        let fresh = State.loadForCurrentUser()
        guard fresh != state else {
            if checkClock, let fresh, fresh.notifyUsers,
               fresh.apps.contains(where: { $0.finalWarningMinutes(at: Date()) != nil }) {
                onReload?(fresh)
            }
            return
        }
        state = fresh
        if let fresh { onReload?(fresh) }
    }

    /// `State.json` is replaced on every save, so watch its folder rather than the file.
    private func watch() {
        let fd = open(State.directory, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.model.reload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // MARK: Requests

    func checkNow() {
        guard !checking else { return }
        checking = true
        banner = "Checking for updates…"
        Task.detached {
            let failure = Self.failure(of: .checkNow)
            await MainActor.run {
                self.checking = false
                self.banner = failure
                self.reload()
            }
        }
    }

    /// Asks the daemon to update one app now. If it is open, the daemon asks Barkeep to quit it
    /// first, so the caller confirms with the user before this.
    func updateNow(_ record: AppRecord) {
        let path = record.app.path
        guard !updating.contains(path) else { return }
        updating.insert(path)
        banner = "Updating \(record.app.name)…"
        Task.detached {
            let failure = Self.failure(of: .updateNow(path: path))
            await MainActor.run {
                self.updating.remove(path)
                self.banner = failure
                self.reload()
            }
        }
    }

    /// Updates a list of ready apps one at a time, collecting any failures.
    func updateAll(_ records: [AppRecord]) {
        let targets = records.filter { !updating.contains($0.app.path) }
        guard !targets.isEmpty else { return }
        for record in targets { updating.insert(record.app.path) }
        let items = targets.map { (path: $0.app.path, name: $0.app.displayName) }
        Task.detached {
            var failures: [String] = []
            for (index, item) in items.enumerated() {
                await MainActor.run {
                    self.banner = "Updating \(item.name) (\(index + 1) of \(items.count))…"
                }
                if let failure = Self.failure(of: .updateNow(path: item.path)) {
                    failures.append("\(item.name): \(failure)")
                }
                await MainActor.run {
                    self.updating.remove(item.path)
                    self.reload()
                }
            }
            let summary = failures.isEmpty ? nil : failures.joined(separator: " · ")
            await MainActor.run {
                self.banner = summary
            }
        }
    }

    /// Asks the daemon to check whether a newer release of Barkeep itself is available.
    func checkSelfUpdate(completion: @escaping @MainActor (SelfUpdateReport?, String?) -> Void) {
        guard !checkingSelfUpdate else { return }
        checkingSelfUpdate = true
        Task.detached {
            let result: (SelfUpdateReport?, String?)
            do {
                let reply = try DaemonClient.send(.selfUpdate(checkOnly: true))
                result = (reply.selfUpdate, reply.ok ? nil : reply.message)
            } catch {
                result = (nil, "\(error)")
            }
            await MainActor.run {
                self.checkingSelfUpdate = false
                self.reload()
                completion(result.0, result.1)
            }
        }
    }

    /// Asks the daemon to install an available update to Barkeep itself and restart.
    func installSelfUpdate() {
        guard !checkingSelfUpdate else { return }
        checkingSelfUpdate = true
        banner = "Updating Barkeep…"
        Task.detached {
            let result: (Bool, String?)
            do {
                let reply = try DaemonClient.send(.selfUpdate(checkOnly: false))
                result = (reply.ok, reply.ok ? nil : reply.message)
            } catch {
                result = (false, "\(error)")
            }
            await MainActor.run {
                self.checkingSelfUpdate = false
                self.banner = result.0 ? "Barkeep updated; restarting…" : result.1
                self.reload()
            }
        }
    }

    /// Sends a request to the daemon and returns why it failed, or nil if it worked.
    private nonisolated static func failure(of request: DaemonRequest) -> String? {
        do {
            let reply = try DaemonClient.send(request)
            return reply.ok ? nil : reply.message
        } catch {
            return "\(error)"
        }
    }

    func isRunning(_ record: AppRecord) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL.path == record.app.path }
    }
}

extension AppRecord {
    static let appStoreLabel = "Managed by the App Store"
    var statusLabel: String { managedByAppStore ? Self.appStoreLabel : status.label }
}

extension AppStatus {
    var label: String {
        switch self {
        case .upToDate: "Up to date"
        case .excluded: "Excluded"
        case .unsupported: "Not supported"
        case .apple: "Apple"
        case .noSource: "Unknown source"
        case .managedElsewhere: "Updated elsewhere"
        case .coolingOff: "Cooling off"
        case .waitingForQuit: "Waiting to close"
        case .closingSoon: "Closing soon"
        case .installing: "Installing"
        case .updated: "Updated"
        case .failed: "Problem"
        }
    }

    var symbol: String {
        switch self {
        case .upToDate, .updated: "checkmark.circle.fill"
        case .excluded: "minus.circle"
        case .unsupported: "nosign"
        case .apple: "apple.logo"
        case .noSource: "questionmark.circle"
        case .managedElsewhere: "arrow.triangle.2.circlepath"
        case .coolingOff: "hourglass"
        case .waitingForQuit: "clock"
        case .closingSoon: "exclamationmark.circle.fill"
        case .installing: "arrow.down.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}
