import Foundation

/// The newest version a source offers.
public struct AvailableUpdate: Codable, Sendable, Equatable {
    /// The version people see (CFBundleShortVersionString).
    public var version: String
    /// The build (CFBundleVersion), when the feed gives it. Sparkle compares builds.
    public var build: String?
    /// nil for sources barkeep only reports on.
    public var downloadURL: String?
    /// When the vendor published it, if the feed says.
    public var releaseDate: Date?
    public var size: Int64?
    /// Hex SHA-256 of the download, from the feed.
    public var sha256: String?
    /// Base64 SHA-512 of the download (electron-builder).
    public var sha512: String?
    /// Sparkle's base64 Ed25519 signature of the download.
    public var edSignature: String?
    public var minimumSystemVersion: String?
    public var releaseNotesURL: String?

    public init(version: String, build: String? = nil, downloadURL: String? = nil, releaseDate: Date? = nil) {
        self.version = version
        self.build = build
        self.downloadURL = downloadURL
        self.releaseDate = releaseDate
    }

    public var displayVersion: String { AppBundle.displayVersion(short: version, build: build) }

    /// Whether this is newer than what `app` has. Sparkle feeds give the build, which is what
    /// Sparkle itself compares; other feeds give the marketing version.
    public func isNewer(than app: InstalledApp) -> Bool {
        isNewer(thanShort: app.shortVersion, build: app.buildVersion)
    }

    public func isNewer(thanShort short: String?, build installedBuild: String?) -> Bool {
        compare(toShort: short, build: installedBuild) == .orderedDescending
    }

    /// How this release compares with a copy of the app that has these versions.
    public func compare(toShort short: String?, build installedBuild: String?) -> ComparisonResult {
        if let build, let installedBuild, build != version {
            let byBuild = Version.compare(build, installedBuild)
            if byBuild != .orderedSame { return byBuild }
        }
        guard let installed = short ?? installedBuild else { return .orderedDescending }
        return Version.compare(version, installed)
    }

    /// Whether this and `other` are the same release.
    public func isSameRelease(as other: AvailableUpdate) -> Bool {
        compare(toShort: other.version, build: other.build) == .orderedSame
    }
}

public enum Version {
    /// Compares versions by their numeric and alphabetic runs, ignoring punctuation:
    /// "1.10" > "1.9", "2.0" == "2", "7.2.2 (88465)" == "7.2.2.88465", "1.0b2" > "1.0b1", "v2.0.12" == "2.0.12".
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        var left = tokens(a), right = tokens(b)
        let count = max(left.count, right.count)
        left += Array(repeating: "0", count: count - left.count)
        right += Array(repeating: "0", count: count - right.count)
        for (l, r) in zip(left, right) {
            let result = l.compare(r, options: [.numeric, .caseInsensitive])
            if result != .orderedSame { return result }
        }
        return .orderedSame
    }

    static func tokens(_ version: String) -> [String] {
        var result: [String] = []
        var current = ""
        var currentIsDigit: Bool?
        for ch in version {
            let isDigit = ch.isASCII && ch.isNumber
            let isLetter = ch.isASCII && ch.isLetter
            guard isDigit || isLetter else {
                if !current.isEmpty { result.append(current) }
                current = ""
                currentIsDigit = nil
                continue
            }
            if let kind = currentIsDigit, kind != isDigit, !current.isEmpty {
                result.append(current)
                current = ""
            }
            current.append(ch)
            currentIsDigit = isDigit
        }
        if !current.isEmpty { result.append(current) }
        // A leading "v" (Raspberry Pi Imager's "v2.0.12") is not part of the version.
        if result.count > 1, result[0].caseInsensitiveCompare("v") == .orderedSame, result[1].first?.isNumber == true {
            result.removeFirst()
        }
        return result
    }

    /// The version in a release tag: "v1.2.3" and "release-1.2.3" give "1.2.3".
    static func fromTag(_ tag: String) -> String {
        guard let start = tag.firstIndex(where: \.isNumber) else { return tag }
        return String(tag[start...])
    }
}

/// Reads the newest version from a source.
public struct UpdateFinder: Sendable {
    public let config: Configuration
    public let log: Log
    /// The macOS version the update must run on.
    public var systemVersion = ProcessInfo.processInfo.operatingSystemVersion

    public init(config: Configuration, log: Log) {
        self.config = config
        self.log = log
    }

    static let feedLimit = 8 * 1024 * 1024

    func get(_ raw: String, headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse?) {
        guard let url = URL(string: raw) else { throw BarkeepError(.feedError, "\(raw) is not a URL") }
        return try HTTPClient.get(url, maxBytes: Self.feedLimit, headers: headers, allowFile: config.allowFileURLs)
    }

    func getConditional(_ raw: String, headers: [String: String] = [:], etag: String?) throws -> (Data?, HTTPURLResponse?) {
        guard let url = URL(string: raw) else { throw BarkeepError(.feedError, "\(raw) is not a URL") }
        var reqHeaders = headers
        if let etag, !etag.isEmpty { reqHeaders["If-None-Match"] = etag }
        let accepting: Set<Int> = (etag?.isEmpty == false) ? [200, 304] : [200]
        let (data, response) = try HTTPClient.get(url, maxBytes: Self.feedLimit, headers: reqHeaders,
                                                  accepting: accepting, allowFile: config.allowFileURLs)
        if response?.statusCode == 304 { return (nil, response) }
        return (data, response)
    }

    /// A stable key identifying the feed query for ETag caching and per-cycle deduplication.
    public static func cacheKey(for app: InstalledApp, source: AppSourceDefinition,
                                systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String? {
        switch source.kind {
        case .gitHub:
            return "github:\((source.repository ?? "").lowercased()):\(source.assetPattern ?? "")"
        case .electronBuilder:
            if let repo = source.repository {
                return "eb-gh:\(repo.lowercased()):\(source.channel ?? "latest"):\(source.assetPattern ?? "")"
            }
            return "eb:\(source.feedURL ?? ""):\(source.channel ?? "latest"):\(source.assetPattern ?? "")"
        case .sparkle:
            // The cached releases have already been filtered by minimum and maximum macOS version.
            return "sparkle:\(systemVersion.majorVersion).\(systemVersion.minorVersion).\(systemVersion.patchVersion):\(source.feedURL ?? "")"
        case .json:
            // Keep paths distinct from patterns and literals. Colons can occur in any field.
            let fields = [source.feedURL, source.versionPath, source.versionPattern, source.releaseDatePath,
                          source.downloadURL, source.downloadPath]
            return "json2:" + fields.map { field in
                field.map { "\($0.utf8.count):\($0)" } ?? "-"
            }.joined()
        case .squirrel:
            return "squirrel:\(source.feedURL ?? ""):\(source.channel ?? "stable"):\(app.metadata.architectures == ["x86_64"] ? "x64" : "arm64")"
        case .appStore:
            return "mas:\(app.bundleIdentifier.lowercased())"
        case .vendor, .none:
            return nil
        }
    }

    /// Every release the source offers now, oldest first, so the last is the newest. Most feeds
    /// only name their newest; a Sparkle appcast can list earlier ones too, each with its own
    /// date, download and signature.
    public func releases(for app: InstalledApp, source: AppSourceDefinition) throws -> [AvailableUpdate] {
        try fetchReleases(for: app, source: source, cached: nil).releases
    }

    /// Fetches releases using an optional cached ETag entry; returns the releases and updated cache entry (if any).
    public func fetchReleases(for app: InstalledApp, source: AppSourceDefinition,
                              cached: FeedCacheEntry?) throws -> (releases: [AvailableUpdate], cache: FeedCacheEntry?) {
        switch source.kind {
        case .sparkle:
            let (data, response) = try getConditional(source.feedURL ?? "", etag: cached?.etag)
            guard let data else { return (cached?.releases ?? [], cached) }
            let updates = try parseSparkleReleases(data, source: source)
            let entry = response?.value(forHTTPHeaderField: "ETag").flatMap { $0.isEmpty ? nil : FeedCacheEntry(etag: $0, releases: updates) }
            return (updates, entry)
        case .gitHub:
            return try gitHubCached(app, source, cached: cached)
        case .electronBuilder:
            return try electronBuilderCached(app, source, cached: cached)
        case .json:
            let (data, response) = try getConditional(source.feedURL ?? "", etag: cached?.etag)
            guard let data else { return (cached?.releases ?? [], cached) }
            let update = try parseJSON(data, source: source)
            let updates = update.map { [$0] } ?? []
            let entry = response?.value(forHTTPHeaderField: "ETag").flatMap { $0.isEmpty ? nil : FeedCacheEntry(etag: $0, releases: updates) }
            return (updates, entry)
        case .squirrel, .appStore, .vendor, .none:
            let updates = try latest(for: app, source: source).map { [$0] } ?? []
            return (updates, nil)
        }
    }

    public func latest(for app: InstalledApp, source: AppSourceDefinition) throws -> AvailableUpdate? {
        switch source.kind {
        case .sparkle: try sparkleReleases(app, source).last
        case .electronBuilder: try electronBuilder(app, source)
        case .squirrel: try squirrel(app, source)
        case .gitHub: try gitHub(app, source)
        case .json: try json(app, source)
        case .appStore: try appStore(app)
        case .vendor, .none: nil
        }
    }

    // MARK: Sparkle

    /// How many of an appcast's releases are kept: the newest ones.
    static let sparkleReleaseLimit = 30

    func sparkleReleases(_ app: InstalledApp, _ source: AppSourceDefinition) throws -> [AvailableUpdate] {
        let (data, _) = try get(source.feedURL ?? "")
        return try parseSparkleReleases(data, source: source)
    }

    func parseSparkleReleases(_ data: Data, source: AppSourceDefinition) throws -> [AvailableUpdate] {
        let items = try SparkleAppcast.parse(data)
        let usable = items.filter { item in
            !item.informational && item.channel == nil && item.isForMac
                && item.minimumSystemVersion.map { Self.systemSatisfies($0, systemVersion) } ?? true
                && item.maximumSystemVersion.map { !Self.systemSatisfies(Self.bump($0), systemVersion) } ?? true
                && (item.hardwareRequirements.isEmpty || item.hardwareRequirements.contains("arm64"))
        }
        var seen = Set<String>()
        return usable.sorted { Version.compare($0.build, $1.build) == .orderedAscending }
            .filter { seen.insert($0.build).inserted }
            .suffix(Self.sparkleReleaseLimit)
            .map { item in
                var update = AvailableUpdate(version: item.shortVersion ?? item.build, build: item.build,
                                             downloadURL: Self.resolve(item.url, against: source.feedURL), releaseDate: item.date)
                update.size = item.length
                update.edSignature = item.edSignature
                update.minimumSystemVersion = item.minimumSystemVersion
                update.releaseNotesURL = item.releaseNotesURL
                return update
            }
    }

    /// An enclosure URL relative to the appcast (Tailscale's `Tailscale-1.104.2-macos.zip`), made
    /// absolute. The download itself must still be HTTPS.
    static func resolve(_ url: String, against feed: String?) -> String {
        guard let feed, let base = URL(string: feed), let resolved = URL(string: url, relativeTo: base) else { return url }
        return resolved.absoluteString
    }

    /// The next minor version, so a maximum of "15.99" still accepts 15.99.1.
    static func bump(_ version: String) -> String { version + ".999" }

    static func systemSatisfies(_ minimum: String, _ system: OperatingSystemVersion) -> Bool {
        let current = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        return Version.compare(current, minimum) != .orderedAscending
    }

    // MARK: electron-builder

    func electronBuilder(_ app: InstalledApp, _ source: AppSourceDefinition) throws -> AvailableUpdate? {
        try electronBuilderCached(app, source, cached: nil).releases.last
    }

    func electronBuilderCached(_ app: InstalledApp, _ source: AppSourceDefinition,
                               cached: FeedCacheEntry?) throws -> (releases: [AvailableUpdate], cache: FeedCacheEntry?) {
        let channel = (source.channel ?? "latest") + "-mac.yml"
        let yml: String
        var resolve: (String) -> String?
        var published: Date?
        var etag: String?
        if let repository = source.repository {
            let (release, responseETag) = try latestGitHubReleaseConditional(repository, etag: cached?.etag)
            guard let release else { return (cached?.releases ?? [], cached) }
            etag = responseETag
            published = release.publishedAt
            guard let asset = release.assets.first(where: { $0.name == channel }) else {
                throw BarkeepError(.feedError, "The newest release of \(repository) has no \(channel)")
            }
            yml = String(decoding: try get(asset.browserDownloadUrl).0, as: UTF8.self)
            resolve = { name in release.assets.first { $0.name == name }?.browserDownloadUrl }
        } else {
            let base = (source.feedURL ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let (data, response) = try getConditional("\(base)/\(channel)", etag: cached?.etag)
            guard let data else { return (cached?.releases ?? [], cached) }
            etag = response?.value(forHTTPHeaderField: "ETag")
            yml = String(decoding: data, as: UTF8.self)
            resolve = { name in name.hasPrefix("https://") ? name : "\(base)/\(name)" }
        }
        let top = SimpleYAML.parseFlat(yml)
        guard let version = top["version"] else { throw BarkeepError(.feedError, "\(channel) has no version") }
        let files = SimpleYAML.parseFiles(yml)
        guard let file = Self.pickElectronFile(files, pattern: source.assetPattern), let name = file["url"],
              let url = resolve(name) else {
            throw BarkeepError(.feedError, "\(channel) lists no download for Apple silicon")
        }
        var update = AvailableUpdate(version: version, downloadURL: url,
                                     releaseDate: top["releaseDate"].flatMap(DateParsing.parse) ?? published)
        update.sha512 = file["sha512"]
        update.size = file["size"].flatMap { Int64($0) }
        let updates = [update]
        let entry = etag.flatMap { $0.isEmpty ? nil : FeedCacheEntry(etag: $0, releases: updates) }
        return (updates, entry)
    }

    /// Prefers an arm64 zip, then a universal zip, then the same as dmg. x64-only files are skipped.
    static func pickElectronFile(_ files: [[String: String]], pattern: String?) -> [String: String]? {
        let regex = pattern.flatMap { try? NSRegularExpression(pattern: $0) }
        let candidates = files.filter { file in
            guard let url = file["url"]?.lowercased() else { return false }
            guard url.hasSuffix(".zip") || url.hasSuffix(".dmg") else { return false }
            if let regex { return regex.firstMatch(in: file["url"]!, range: NSRange(file["url"]!.startIndex..., in: file["url"]!)) != nil }
            return !(url.contains("x64") || url.contains("x86_64") || url.contains("intel"))
        }
        func score(_ file: [String: String]) -> Int {
            let url = file["url"]!.lowercased()
            return (url.contains("arm64") ? 4 : url.contains("universal") ? 2 : 0) + (url.hasSuffix(".zip") ? 1 : 0)
        }
        return candidates.max { score($0) < score($1) }
    }

    // MARK: Squirrel (VS Code and its forks)

    /// VS Code's update API, or a static Squirrel.Mac JSON file. A `FeedURL` ending in `.json` is
    /// read as the static file. Otherwise it is the update server: barkeep asks VS Code's API
    /// first and, when that fails, the static file VS Code forks such as Kiro publish instead,
    /// `<FeedURL>/<quality>/metadata-darwin-<arch>-<quality>.json`.
    func squirrel(_ app: InstalledApp, _ source: AppSourceDefinition) throws -> AvailableUpdate? {
        let base = (source.feedURL ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if base.lowercased().hasSuffix(".json") { return try squirrelStatic(base) }
        let quality = source.channel ?? "stable"
        let intelOnly = app.metadata.architectures == ["x86_64"]
        do {
            return try squirrelAPI(base, platform: intelOnly ? "darwin" : "darwin-arm64", quality: quality)
        } catch let apiError {
            let file = "\(base)/\(quality)/metadata-darwin-\(intelOnly ? "x64" : "arm64")-\(quality).json"
            do {
                let update = try squirrelStatic(file)
                log.debug("\(app.name): no VS Code update API at \(base) (\(apiError)); read \(file)")
                return update
            } catch {
                throw BarkeepError(.feedError, "\(apiError). Nor as a VS Code fork: \(error)")
            }
        }
    }

    /// VS Code's API: `<base>/api/update/<platform>/<quality>/latest`, 204 when nothing is newer.
    func squirrelAPI(_ base: String, platform: String, quality: String) throws -> AvailableUpdate? {
        let url = "\(base)/api/update/\(platform)/\(quality)/latest"
        guard let parsedURL = URL(string: url) else { throw BarkeepError(.feedError, "\(url) is not a URL") }
        let (data, response) = try HTTPClient.get(parsedURL, maxBytes: Self.feedLimit, accepting: [200, 204],
                                                  allowFile: config.allowFileURLs)
        if response?.statusCode == 204 { return nil }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let download = json["url"] as? String else {
            throw BarkeepError(.feedError, "Unexpected response from \(url)")
        }
        let version = json["productVersion"] as? String ?? json["name"] as? String ?? ""
        guard !version.isEmpty else { throw BarkeepError(.feedError, "\(url) gave no version") }
        var update = AvailableUpdate(version: version, downloadURL: download,
                                     releaseDate: (json["timestamp"] as? NSNumber).flatMap { DateParsing.fromEpoch($0.doubleValue) })
        update.sha256 = (json["sha256hash"] as? String)?.lowercased()
        return update
    }

    /// A static Squirrel.Mac file (Electron's `serverType: "json"`): `currentRelease` names the
    /// newest entry in `releases`, whose `updateTo` has its `url` and `pub_date`. It carries no
    /// checksum, so the download is trusted on its signature and notarisation alone.
    func squirrelStatic(_ url: String) throws -> AvailableUpdate {
        let (data, _) = try get(url)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let current = json["currentRelease"] as? String, !current.isEmpty,
              let releases = json["releases"] as? [[String: Any]] else {
            throw BarkeepError(.feedError, "Unexpected response from \(url)")
        }
        guard let release = releases.first(where: { $0["version"] as? String == current }),
              let updateTo = release["updateTo"] as? [String: Any],
              let download = updateTo["url"] as? String, !download.isEmpty else {
            throw BarkeepError(.feedError, "\(url) has no download for \(current)")
        }
        return AvailableUpdate(version: updateTo["version"] as? String ?? current,
                               downloadURL: Self.resolve(download, against: url),
                               releaseDate: updateTo["pub_date"].flatMap(DateParsing.parseAny))
    }

    // MARK: GitHub

    struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: String
            let size: Int64?
            let digest: String?
        }
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let publishedAt: Date?
        let assets: [Asset]
    }

    func latestGitHubRelease(_ repository: String) throws -> GitHubRelease {
        guard let release = try latestGitHubReleaseConditional(repository, etag: nil).0 else {
            throw BarkeepError(.feedError, "Unexpected empty response for \(repository)")
        }
        return release
    }

    func latestGitHubReleaseConditional(_ repository: String, etag: String?) throws -> (GitHubRelease?, String?) {
        let (data, response) = try getConditional("https://api.github.com/repos/\(repository)/releases/latest",
                                                  headers: ["Accept": "application/vnd.github+json"], etag: etag)
        guard let data else { return (nil, etag) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        do {
            let release = try decoder.decode(GitHubRelease.self, from: data)
            return (release, response?.value(forHTTPHeaderField: "ETag"))
        } catch {
            throw BarkeepError(.feedError, "Cannot read the newest release of \(repository): \(error.localizedDescription)")
        }
    }

    func gitHub(_ app: InstalledApp, _ source: AppSourceDefinition) throws -> AvailableUpdate? {
        try gitHubCached(app, source, cached: nil).releases.last
    }

    func gitHubCached(_ app: InstalledApp, _ source: AppSourceDefinition,
                      cached: FeedCacheEntry?) throws -> (releases: [AvailableUpdate], cache: FeedCacheEntry?) {
        let repository = source.repository ?? ""
        let (release, etag) = try latestGitHubReleaseConditional(repository, etag: cached?.etag)
        guard let release else { return (cached?.releases ?? [], cached) }
        guard !release.draft, !release.prerelease else {
            let entry = etag.flatMap { $0.isEmpty ? nil : FeedCacheEntry(etag: $0, releases: []) }
            return ([], entry)
        }
        guard let asset = Self.pickGitHubAsset(release.assets, pattern: source.assetPattern) else {
            throw BarkeepError(.feedError, "The newest release of \(repository) has no Mac download\(source.assetPattern.map { " matching \($0)" } ?? "")")
        }
        var update = AvailableUpdate(version: Version.fromTag(release.tagName), downloadURL: asset.browserDownloadUrl,
                                     releaseDate: release.publishedAt)
        update.size = asset.size
        if let digest = asset.digest, digest.hasPrefix("sha256:") { update.sha256 = String(digest.dropFirst(7)).lowercased() }
        let updates = [update]
        let entry = etag.flatMap { $0.isEmpty ? nil : FeedCacheEntry(etag: $0, releases: updates) }
        return (updates, entry)
    }

    static func pickGitHubAsset(_ assets: [GitHubRelease.Asset], pattern: String?) -> GitHubRelease.Asset? {
        if let pattern, let regex = try? NSRegularExpression(pattern: pattern) {
            return assets.first { regex.firstMatch(in: $0.name, range: NSRange($0.name.startIndex..., in: $0.name)) != nil }
        }
        let installable = assets.filter { asset in
            let n = asset.name.lowercased()
            return [".dmg", ".zip", ".pkg"].contains { n.hasSuffix($0) }
                && !["x64", "x86_64", "intel", "win", "linux", "blockmap", "src", "source"].contains { n.contains($0) }
        }
        func score(_ asset: GitHubRelease.Asset) -> Int {
            let n = asset.name.lowercased()
            var s = 0
            if n.contains("arm64") || n.contains("aarch64") || n.contains("apple-silicon") { s += 8 }
            if n.contains("universal") { s += 6 }
            if n.contains("mac") || n.contains("darwin") || n.contains("osx") || n.contains("macos") { s += 4 }
            if n.hasSuffix(".dmg") { s += 2 } else if n.hasSuffix(".zip") { s += 1 }
            return s
        }
        return installable.max { score($0) < score($1) }
    }

    // MARK: JSON / text

    func json(_ app: InstalledApp, _ source: AppSourceDefinition) throws -> AvailableUpdate? {
        let (data, _) = try get(source.feedURL ?? "")
        return try parseJSON(data, source: source)
    }

    func parseJSON(_ data: Data, source: AppSourceDefinition) throws -> AvailableUpdate? {
        var version: String?
        var date: Date?
        let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        if let path = source.versionPath {
            version = object.flatMap { JSONPath.value(at: path, in: $0) }.flatMap(JSONPath.string)
            if let datePath = source.releaseDatePath, let object {
                date = JSONPath.value(at: datePath, in: object).flatMap(DateParsing.parseAny)
            }
        } else if let pattern = source.versionPattern, let regex = try? NSRegularExpression(pattern: pattern) {
            let text = String(decoding: data, as: UTF8.self)
            if let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: match.numberOfRanges > 1 ? 1 : 0), in: text) {
                version = String(text[range])
            }
        }
        guard let version, !version.isEmpty, !version.containsControlCharacters else {
            throw BarkeepError(.feedError, "No version found in \(source.feedURL ?? "")")
        }
        let download: String
        if let path = source.downloadPath {
            guard let url = object.flatMap({ JSONPath.value(at: path, in: $0) }).flatMap(JSONPath.string),
                  !url.isEmpty, !url.containsControlCharacters else {
                throw BarkeepError(.feedError, "No download URL at \(path) in \(source.feedURL ?? "")")
            }
            download = url
        } else {
            let encoded = version.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? version
            download = (source.downloadURL ?? "").replacingOccurrences(of: "{version}", with: encoded)
        }
        return AvailableUpdate(version: version, downloadURL: download, releaseDate: date)
    }

    // MARK: Mac App Store

    func appStore(_ app: InstalledApp) throws -> AvailableUpdate? {
        let id = app.bundleIdentifier.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? app.bundleIdentifier
        let (data, _) = try get("https://itunes.apple.com/lookup?bundleId=\(id)&entity=macSoftware")
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = (json["results"] as? [[String: Any]])?.first,
              let version = result["version"] as? String else { return nil }
        var update = AvailableUpdate(version: version, releaseDate: (result["currentVersionReleaseDate"] as? String).flatMap(DateParsing.parse))
        update.minimumSystemVersion = result["minimumOsVersion"] as? String
        return update
    }
}

/// Dot paths into decoded JSON: `a.b.0.c`.
enum JSONPath {
    static func value(at path: String, in object: Any) -> Any? {
        var current: Any? = object
        for key in path.split(separator: ".").map(String.init) {
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else if let array = current as? [Any], let index = Int(key), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }

    static func string(_ value: Any) -> String? {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }
}

public enum DateParsing {
    private static let rfc822Formats = [
        "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm zzz",
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd",
    ]

    /// ISO 8601 (with or without fractions), RFC 822 and a few common variants.
    public static func parse(_ text: String) -> Date? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in rfc822Formats {
            formatter.dateFormat = format
            if let d = formatter.date(from: s) { return d }
        }
        return nil
    }

    static func parseAny(_ value: Any) -> Date? {
        if let s = value as? String { return parse(s) ?? Double(s).flatMap(fromEpoch) }
        if let n = value as? NSNumber { return fromEpoch(n.doubleValue) }
        return nil
    }

    /// Seconds or milliseconds since 1970.
    static func fromEpoch(_ value: Double) -> Date? {
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 1e11 ? value / 1000 : value)
    }
}
