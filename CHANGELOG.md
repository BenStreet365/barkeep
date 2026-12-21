# Changelog

Release notes for barkeep. The release workflow publishes the section for each version as its
GitHub Release notes, so write them for admins.

## 0.5.3

### Fixed

- Barkeep.app now labels App Store apps **Managed by the App Store** in grey and
  excludes them from the count of monitored apps. They're hidden by default.
  Choose **Filter → Managed by the App Store** to see them and any newer versions
  Barkeep found. The App Store or your MDM handles installation.

## 0.5.2

### Fixed

- Antigravity update checks now use Google's Apple silicon feed. The default feed returned
  HTTP 404.
- Bambu Studio, Etcher and Raspberry Pi Imager update checks now recognise the current
  Mac download filenames on GitHub and still accept the older names.
- Barkeep no longer shows empty parentheses after the version when an app such as Bambu
  Studio leaves its build number blank.

## 0.5.1

### Fixed

- **Security** — If the daemon cannot run its extraction helper as `nobody`, it now refuses
  the zip or tar update. Previously it could extract the archive as root.
- **Privacy** — When a network user leaves the console, their apps stay private in other
  users' status reports, update requests and launch guard leases, even when an absolute
  scan path also covers their home folder.
- Apps sharing a JSON feed now use their own `ReleaseDatePath` when calculating cooling-off
  periods. A date from another app could previously make an update eligible too soon.
- After a macOS upgrade, barkeep checks Sparkle feeds again for compatible releases even
  when the feed itself hasn't changed.
- If a feed check fails and there is no known update, Barkeep.app and `barkeep doctor`
  keep showing the error between retries until a check succeeds.
- Barkeep.app now sends the final five-minute warning even when the daemon's state stays
  unchanged during the grace period.
- A manual check for Barkeep updates keeps its result when the daemon next runs, even if
  the last automatic check reported something different.
- Daemon startup, self-update reports and command-line checks run as root now use the same
  lock as app updates when saving state, preventing concurrent writes from losing changes
  or invalidating the state seal.

## 0.5.0

### Added

- `barkeep doctor [--json]` checks the daemon, binary path safety, Gatekeeper mode, profile
  warnings, state freshness, App Management (exit 44) errors, failed apps and barkeep's own
  update status in one place, for troubleshooting and MDM scripts.
- **Barkeep → Check for Barkeep Updates…** (and the right-click menu bar menu and Settings)
  checks barkeep itself for updates and lets users install a ready update when policy allows.
  Checking monitored apps is now clearly labelled **Check Apps** / **Check Apps for Updates**
  (`⌘R` in the File menu, toolbar and popover).
- **Update All** in Barkeep.app's toolbar and menu bar popover installs all ready updates in
  sequence when more than one app is ready.
- **Release Notes…** link in Barkeep.app's inspector when a Sparkle appcast provides an HTTPS
  release notes URL.
- Barkeep's Settings window and `State.json` now show barkeep's own self-update status and last
  check time.
- Conditional `If-None-Match` (ETag) caching for GitHub, electron-builder, Sparkle and JSON
  feeds, plus per-cycle feed deduplication when multiple installs share a feed, to avoid hitting
  GitHub's unauthenticated rate limit behind corporate NAT.

### Changed

- **Security:** XML feed and package metadata parsing disables external entity and DTD loading
  (`.nodeLoadExternalEntitiesNever`).
- **Security:** Zip and tar archives are now extracted as `nobody` with an uncompressed size
  limit, and LaunchServices registration drops privileges via barkeep's own helper instead of
  calling `sudo`.
- **Security:** Installer packages whose `PackageInfo` declares the app's version are checked
  for downgrades and pinned cooling-off ceilings before `/usr/sbin/installer` runs as root;
  post-install fallback verification now runs a full code-signature check instead of reading
  unverified claimed identity.
- **Security:** Daemon XPC handling bounds concurrent requests, deduplicates in-flight updates
  per app, and rate-limits rapid `.updateNow` requests.
- Barkeep.app's menu bar badge now appears only for actionable states (ready to quit, closing
  soon, or failed), staying quiet while updates are still cooling off.
- Closing-soon notifications now respect `RelaunchAfterUpdate`, warn that unsaved work may be
  lost when `ForceQuitAtDeadline` is enabled, and send a final 5-minute warning for grace
  periods of 10 minutes or longer.
- Daemon profile warnings are logged at `WARN` only when they change instead of repeating at
  `DEBUG` every minute.

### Fixed

- `barkeep update` now preserves the specific failure exit code (such as `44` for App Management,
  `20` for feed errors, or `22`–`27` for signature, Gatekeeper, checksum and downgrade failures)
  instead of returning generic `50`.
- Unknown keys in configuration profiles, `AppSources`, and `AppSettings` now produce warnings
  in `barkeep show-config` and `barkeep doctor` (while ignoring standard `Payload*` metadata).
- `AppSettings` bundle ID matching is now case-insensitive, matching `ExcludedBundleIdentifiers`,
  `IncludedBundleIdentifiers`, and `AppSources`.
- Notifications and the Update Now confirmation dialog now display the version actually being
  installed (the selected cooled-off release) for frequently-updating apps.
- `AppScanner` now includes a logged-in network console user's home folder when scanning `~`,
  matching `Visibility`.

## 0.4.1

### Fixed

- Updating barkeep now stops every copy of Barkeep.app that's running, so the old version no
  longer stays open beside the new one. Before, only the copy started at login was restarted, so
  a copy opened from Finder kept running. Barkeep.app is also restarted for every logged-in user
  now, not only the one at the screen.

## 0.4.0

### Added

- Apps barkeep can't update show as **Not supported**, with the reason, and barkeep leaves them
  alone. The first is Island, the enterprise browser (`io.island.island`), which manages its own
  updates. This list will grow over time. Some apps can't be updated automatically, for example
  because their downloads need a sign-in. An `AppSources` entry for the same bundle ID overrides
  the list, at your own risk.
- Exit code 14: `barkeep update` was asked to update an app barkeep doesn't support.

## 0.3.1

### Fixed

- VS Code forks that don't run VS Code's update API, such as Kiro, are updated. They showed
  "Cannot check for updates" with HTTP 403. barkeep now falls back to the static update file
  these apps read themselves. `Squirrel` entries in `AppSources` can also name such a file
  directly with a `FeedURL` ending in `.json`.

## 0.3.0

### Added

- Apps that release often are now updated. An app that released more often than `CoolingOffHours`
  never had a newest release old enough to install. barkeep now remembers each release it sees
  and installs the newest one that has cooled off, then the next: an app that releases daily is
  kept `CoolingOffHours` behind, and no further. `barkeep status` and Barkeep.app show which
  release is next. Nothing to configure.
- What barkeep remembers (releases, and when it first saw them) is sealed. The daemon throws away
  a `State.json` that was changed by anything else and starts again, which can only delay an
  update. See "What barkeep remembers" in docs/SECURITY.md.
- Macs with Gatekeeper turned off get updates. barkeep used to refuse every update there, because
  Gatekeeper can't say whether one is notarised. It now checks the notarisation itself on those
  Macs. Updates that aren't notarised are still refused unless `RequireGatekeeperAssessment` is
  false. The Settings window says which applies.
- Barkeep.app stays running. Command-Q and Quit in the Dock close its windows and leave it in the
  menu bar. A right click on the menu bar icon gives Check for Updates, Open Barkeep, Settings,
  About Barkeep and Quit, which is the one way to quit it (until the next login).
- The daemon restarts itself if a pass makes no progress for three hours.
- Barkeep.app's window follows the macOS 27 design: the status is the window's subtitle, the
  selected app's details are in an inspector (its update source and identity under More Info),
  and the menus are the standard ones.

### Changed

- Feeds are checked several at a time, so a check is quicker on a Mac with many apps.
- A feed that can't be read is asked again after 15 minutes (then 30, and so on) rather than
  after `CheckIntervalMinutes`, and an update barkeep already knows about installs meanwhile.
- Installing barkeep's package turns the daemon and the agent back on if `launchctl disable` had
  turned them off.

### Fixed

- "Last checked" in Barkeep.app only moved on Check for Updates, not on barkeep's own checks.
- Barkeep.app didn't notice the daemon's first report if it was opened before the daemon had run.

## 0.2.0

### Added

- A Filter menu in Barkeep.app's window chooses which apps to show by status, and whether to
  show the Source and Location columns. By default it hides apps with an unknown source and
  apps updated elsewhere, and the Source and Location columns. Each user's choices, including
  All Apps or Updates and the table's column order and widths, are remembered.

## 0.1.1

### Added

- The Settings window shows every setting. Settings the configuration profile sets are locked;
  an administrator can change the rest for the Mac, with their name and password. They are saved
  in `/Library/Application Support/uk.street365.barkeep/Settings.plist`, and the profile always
  wins over them.
- Catalog sources for ChatGPT, Claude, Tailscale, Obsidian, UTM, balenaEtcher, Thonny,
  Bambu Studio, Raspberry Pi Imager, Mullvad Browser and Decant.
- `DownloadPath` for `JSON` sources: a dot path to the download URL in the feed, for downloads
  whose names can't be worked out from the version.

### Fixed

- The Settings window opened empty.
- Sparkle feeds whose download links are relative to the feed (Tailscale's) now work.
- Versions that start with "v" (Raspberry Pi Imager's `v2.0.12`) now compare correctly, so their
  updates are found.

## 0.1.0

### Added

- First release. barkeep finds the apps in `/Applications` and every user's `~/Applications`,
  works out how each one updates (Sparkle, electron-builder, Squirrel/VS Code, GitHub, any JSON
  or web page, a built-in catalog, or `AppSources` in the profile), and installs updates while
  apps are closed, after a cooling-off period, with deadlines for apps that stay open.
- Every update must match its feed's checksum or EdDSA signature, be signed by the installed
  copy's team, satisfy its designated requirement, pass Gatekeeper and be newer.
- Barkeep.app: menu bar status, a window listing every app, Update Now, the launch guard,
  notifications before an app is closed, and reopening afterwards.
- Configuration profile for every setting, example profiles for common setups, and a
  permissions profile (App Management, notifications and managed login items).
- Defaults: a 7-day cooling-off period, and a 14-day deadline counted from the vendor's release.
- Standard users see only their own apps and the shared ones, in Barkeep.app and the `barkeep`
  command; apps in other people's home folders are still updated, and administrators see them all.
- `OpenAtLogin` and `ShowInMenuBar` can be left to users or set by the profile;
  `AllowUserInitiatedUpdates` stops users starting updates.
