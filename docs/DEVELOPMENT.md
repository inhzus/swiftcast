# Developing SwiftCast

## Building

Requires an Apple silicon Mac and Xcode 26 or its Command Line Tools (the macOS 26 SDK).

```sh
scripts/make-dev-cert.sh         # once per Mac: a signing certificate for dev builds
scripts/test.sh                  # run the tests
scripts/bundle.sh                # build an arm64 "build/SwiftCast Dev.app"
open "build/SwiftCast Dev.app" --args --show
```

`scripts/test.sh` and `scripts/bundle.sh` first generate the Emoji plugin's data with
`scripts/make-emoji-data.sh`, which isn't in git. The first run needs a network connection, and
if the download fails the build fails. Later runs skip it while the data is up to date. Before
a plain `swift build` or building in Xcode, run `scripts/make-emoji-data.sh` once.

`--show` opens the launcher at startup and `--settings` opens Settings. Set
`SWIFTCAST_PERF=1` to log open and keystroke latency to stderr.

The app logs info and errors (`Log` in `SwiftCastPluginKit`) to
`~/Library/Application Support/io.zunish.swiftcast/Logs/swiftcast.log`, rolled at 1 MB with
the three older files kept as `swiftcast.1.log` to `swiftcast.3.log`; Settings → About shows it
in Finder. The same lines go to the unified log:
`log stream --predicate 'subsystem == "io.zunish.swiftcast"'`. Never log what the user types or
copies.

### Dev and release builds

`scripts/bundle.sh` builds **SwiftCast Dev** by default: bundle ID `io.zunish.swiftcast.dev`,
so it keeps its own settings, data folder (`~/Library/Application Support/io.zunish.swiftcast.dev`),
log subsystem and permission grants, and runs beside an installed SwiftCast without touching
it. `FLAVOR=release scripts/bundle.sh` builds `build/SwiftCast.app` with the real ID, as
`scripts/package.sh` and CI do.

macOS remembers a permission grant by the app's signing identity. An ad-hoc signature
changes with every build, so its grants would be lost on each rebuild. `scripts/make-dev-cert.sh`
puts a self-signed "SwiftCast Development" certificate in your login keychain, and
`bundle.sh` signs dev builds with it, so you grant SwiftCast Dev Full Disk Access and
Accessibility once and they survive every rebuild. The certificate stays on your Mac; it is
not the release certificate. `scripts/reset-dev-permissions.sh` forgets the dev build's
grants, to test first-run prompts.

The icon is drawn by `scripts/make-icon.swift`; run `scripts/make-icon.sh` to regenerate
`Resources/AppIcon.icns`.

## Architecture

Every feature is a plugin, a SwiftPM target with a clear border:

| Target | What it is | May depend on |
| --- | --- | --- |
| `SwiftCastPluginKit` | The plugin contract (`LauncherPlugin`, `ResultItem`, `Effect`), settings descriptions, `Shortcut`, the SQLite `Database` helper, the shared `FuzzyMatcher` | `SQLiteData`, system frameworks |
| `AppsPlugin` | App search: indexing, pinyin, search folders | `SwiftCastPluginKit`, `SQLiteData` |
| `CalculatorPlugin` | Quick math | `SwiftCastPluginKit` |
| `ClipboardPlugin` | Clipboard history: pasteboard monitor, store, its own view | `SwiftCastPluginKit`, `SQLiteData` |
| `SnippetPlugin` | Snippets: saved text to paste, searched in its own view, created in a form subview, found by exact keyword in the search | `SwiftCastPluginKit`, `SQLiteData` |
| `SystemSettingsPlugin` | System Settings panes and the items inside them, read from the Settings extensions in `/System/Library/ExtensionKit/Extensions` | `SwiftCastPluginKit` |
| `MenuBarPlugin` | Menu bar apps: shows and hides apps' menu bar icons by changing macOS 27's list in Control Center's preferences (learned from [ClearBar](https://github.com/limingming66/clear-bar); see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)) | `SwiftCastPluginKit`, `SQLiteData` |
| `EmojiPlugin` | Emoji picker: a grid of emoji, recently used first, searched by name and keyword in English and the user's languages. Its data (`Sources/EmojiPlugin/Resources`) is generated from Unicode's emoji list and CLDR by `scripts/make-emoji-data.sh` at build time (not in git) | `SwiftCastPluginKit`, `SQLiteData` |
| `SwiftCastCore` | Host logic without UI: the launcher view model, `PluginHost` (which plugins are on, their lifecycle), shortcut rules, search history, usage, ranking across plugins | `SwiftCastPluginKit`, `SQLiteData` |
| `SwiftCast` | The AppKit app: panel (`PanelController`), hotkeys (`HotKeyController`), settings window, carrying out effects | all of the above |

Plugins return rows and their actions as values; the app draws the rows and carries out the
actions (open, reveal, copy, open the plugin's view), so plugins never touch the panel. A
plugin can't import the app or another plugin.

- **Ranking.** Each row says how well it matched (`ResultItem.match`). The app sorts every
  plugin's rows by that, then by how often and how recently the user picked them, then by
  registry order. Plugins can read their rows' usage through `PluginContext`.
- **Views.** A plugin with a `viewTitle` can show its own list (`Effect.openView`,
  `viewResults(for:)`), beside the selected row's preview when its rows have one and at
  full width when none do, and declare a global shortcut that opens it
  (`defaultViewShortcut`). A view can instead be a grid (`viewLayout = .grid`, as Emoji's
  is): each cell shows its row's title large, the arrow keys move across it, and the
  selected row's `previewDetail` shows below it.
- **Subviews and forms.** Besides its own view, a plugin can show more views by ID
  (`Effect.openSubview(id:)`, `viewTitle(for:)`, `viewLayout(for:)`,
  `viewResults(for:in:)`); by default each falls back to the plugin's own view. Esc goes
  back to where the subview was opened from (the plugin's view or the search). A subview laid
  out as `.form([FormField])` shows fields instead of rows and hides the search field: Tab
  and ⇧Tab move between fields, ↩ inserts a newline in multi-line fields and does nothing in
  single-line fields, the Save button or ⌘↩ submits, and Esc discards. The app checks required fields,
  then calls `submitForm(viewID:values:)`; `.done(message:)` opens the plugin's view showing
  the message, `.invalid(fieldID:message:)` keeps the form open with the error under that
  field. View shortcuts (`defaultViewShortcut`) only ever open a plugin's own view.
- **Deleting rows.** An action with `isDestructive` runs on ⌃⌫, never on ↩ or ⌘↩. The first
  press only asks to confirm (the hints say so); a second press on the same row runs it,
  keeps the panel open and refreshes the rows, keeping the selection in place. Moving,
  typing or a refresh cancels the confirmation. ⌃⌫ is recognized from its key event, since
  AppKit sends it as `deleteBackwardByDecomposingPreviousCharacter:`, so it never edits the
  query or leaves the view on a row that has such an action.
- **Plugin actions.** A row whose action is `Effect.custom(id)` just closes the panel; the
  plugin carries the action out itself in `didPerform(_:on:)`. An action with
  `keepsPanelOpen` leaves the panel open instead and refreshes the rows, keeping the
  selection, for actions the user repeats (Menu Bar Apps' show/hide).
- **Permissions.** A plugin lists the macOS permissions it needs (`permissions`, e.g.
  Accessibility for Clipboard History's paste, Full Disk Access for Menu Bar Apps). Settings →
  General shows each one an enabled plugin needs, whether it's granted and a button to grant
  it; the sidebar badge and a "Permissions Needed…" menu item point there while one's missing.
- **Settings.** Each plugin gets a page with an on/off switch, plus the sections it describes
  in `settingsSections()`; the app draws them. A disabled plugin is never asked for results.
- **Settings vs. data.** What the user chooses lives in `UserDefaults`
  (`~/Library/Preferences/io.zunish.swiftcast.plist`): the app's keys at the top level, and
  each plugin's settings as one dictionary under its `id` (`PluginPreferences`), e.g.
  `defaults write io.zunish.swiftcast clipboard -dict-add maxItems -int 500`. Changes made
  outside the app are picked up while it runs. Data that belongs to this Mac (history, usage,
  clipboard entries, where the panel sits) lives in SQLite.
- **Data.** Each plugin keeps its data in its own SQLite file under
  `~/Library/Application Support/io.zunish.swiftcast/db/`, and the app keeps search history,
  usage, daily usage statistics (shown on the Statistics page in Settings) and small
  per-Mac state (`LocalState`) in `swiftcast.db`. A plugin opts in to per-row statistics
  with `tracksItemStatistics`; every plugin's total is counted. The development app uses
  a separate `io.zunish.swiftcast.dev` folder. SQLiteData opens each file in WAL mode.
  The `baseline` migration creates missing tables and adopts existing ones in place.
  For future schema changes, register a new migration for the affected store after
  the baseline in `Database.swift`. Keep the baseline compatible with existing files.
  Group related writes in one `database.write` closure and let errors propagate to roll back.
  `database.write` returns `nil` on any error (a constraint violation included), so a store
  that saves what the user typed, like Snippets, checks for conflicts in memory first and
  reports a `nil` write, or a database that fell back to memory (`isPersistent`), as not
  saved rather than keeping the item in memory. Snippets has no edit yet: changing its
  table needs a migration registered after the baseline.

Menu Bar Apps reads and writes `trackedApplications` in
`~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter`
through `defaults export`/`import`, and only ever flips an entry's `isAllowed`. MenuBarAgent
doesn't notice the change on its own, so each change restarts it (`killall MenuBarAgent`;
launchd starts it again), which redraws the apps' menu bar icons. That format is
undocumented and new in macOS 27, so a later macOS may change it; the plugin then offers
nothing. Before its first change it saves the original to
`~/Library/Application Support/io.zunish.swiftcast/MenuBar/controlcenter-backup.plist`. To
try it from a local build, grant the dev build Full Disk Access once (see "Dev and release
builds").

To add a plugin, create a target that depends on `SwiftCastPluginKit`, implement
`LauncherPlugin`, and list it in `Sources/SwiftCast/PluginRegistry.swift`. Units for quick
math live in tables under `Sources/CalculatorPlugin/Units/`. A plugin's resources (such as
Emoji's data) are a SwiftPM resource bundle, which `scripts/bundle.sh` copies into the app's
`Contents/Resources`, where the plugin looks for it before `Bundle.module`.

## Releasing

Bump `CFBundleShortVersionString` in `Resources/Info.plist`, merge, then push a version tag:

```sh
git tag v1.2.3 && git push origin v1.2.3
```

The [release workflow](../.github/workflows/release.yml) tests, builds an arm64 app, zips
it, and publishes a GitHub release. These repository secrets are optional and each turns on
a step:

| Secret | Turns on |
| --- | --- |
| `MACOS_CERT_P12`, `MACOS_CERT_PASSWORD` | Signing with a Developer ID or the self-signed release certificate (base64 of the `.p12`, and its password) |
| `NOTARY_KEY`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | Notarization with an App Store Connect API key (contents of the `.p8`) |
| `TAP_DEPLOY_KEY` | Pushing the updated cask to [`inhzus/homebrew-tap`](https://github.com/inhzus/homebrew-tap) (the private half of a deploy key with write access there) |

### Signing

Releases are signed with a self-signed certificate. Ad-hoc signatures change with every
build, so macOS would ask users to grant Accessibility again after each update. A fixed
certificate gives every release the same designated requirement, and the grant carries over.
`scripts/make-signing-cert.sh` creates the certificate once and prints the commands that
upload it as the secrets above. The certificate is kept in 1Password as "SwiftCast release
signing certificate".

The next step is a Developer ID certificate with notarization: its designated requirement
names the team rather than one certificate, so it survives renewals, and Gatekeeper stops
warning. Moving to it costs every user one re-grant, so do it once.

Never commit the `.p12`. Anyone with its private key can sign a binary that macOS treats as
SwiftCast and gives SwiftCast's permissions to. A new certificate makes every user re-grant
once, so don't rotate it without a reason. Notarization still needs a Developer ID
certificate.

The cask template is [`packaging/homebrew/swiftcast.rb`](../packaging/homebrew/swiftcast.rb).
Once releases are notarized, drop its `postflight_steps` block and the quarantine note in
the README.

Locally, `VERSION=1.2.3 scripts/package.sh` builds the same zip and prints its SHA-256.
