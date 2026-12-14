<p align="center">
  <img src="docs/icon.png" width="128" alt="SwiftCast icon">
</p>

<h1 align="center">SwiftCast</h1>

<p align="center">
  A fast, native macOS launcher: apps, quick math, clipboard history, snippets, emoji and menu bar apps.
  <br>
  <a href="https://github.com/inhzus/swiftcast/actions/workflows/ci.yml"><img src="https://github.com/inhzus/swiftcast/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/inhzus/swiftcast/releases/latest"><img src="https://img.shields.io/github/v/release/inhzus/swiftcast" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/inhzus/swiftcast" alt="License"></a>
</p>

Press a shortcut, type a few letters, press ↩. SwiftCast stores history locally with
[SQLiteData](https://github.com/pointfreeco/sqlite-data). It needs no special permissions, except Accessibility access to paste from
clipboard history, snippets or the emoji picker and Full Disk Access to show and hide menu bar apps. Settings → General
lists what the features you turned on need, and whether SwiftCast has it.

## Features

- **Apps.** Fuzzy search by prefix, initials (`vsc` → Visual Studio Code) or scattered letters.
- **Quick math.** Arithmetic, percentages, functions and unit conversions.
- **Clipboard history.** Text and images you copy, searchable; open it with ⌃⌥⇧⌘C. ↩ pastes into the app you're in, ⌘↩ just copies.
- **Snippets.** Text you reuse, such as an address or a reply. Type "snip" for
  **Search Snippets**, which searches their titles, keywords and text (↩ pastes, ⌘↩ copies,
  ⌃⌫ twice deletes), and **Create Snippet**, a form with a title, the text and an optional
  keyword (Tab moves between fields, ⌘↩ saves, esc discards). Type a snippet's keyword
  (`addr`) and it's the first result.
- **Emoji.** Type "emoji" and press ↩ for a grid of emoji, the ones you used lately first.
  Search by name or keyword in English or your language (`fire`, `笑哭`), move with the arrow
  keys, and press ↩ to paste into the app you're in (it stays on the clipboard), ⌘↩ to just copy.
- **Menu bar apps.** Type "menu bar" to list every app that can show icons in the menu bar,
  and press ↩ to show or hide one; the list stays open so you can change several. At its
  top, **Hide Menu Bar Apps** hides them all at once and **Restore Menu Bar Apps** brings
  back the ones it hid. The same switches as System Settings → Menu Bar; macOS 27 or later,
  and needs Full Disk Access.
- **Learns what you pick.** Results you choose often rise to the top, across all features.
- **Search history.** ↑/↓ in an empty field steps through past searches.

| Type | Result |
| --- | --- |
| `200 + 10%` | 220 |
| `1.5 GB in MB` | 1,536 MB |
| `60 mph in km/h` | 96.56 km/h |
| `72 F to C` | 22.22 °C |

## Install

Requires an Apple silicon Mac running macOS 26 Tahoe or later.

**Homebrew**

```sh
brew install --cask inhzus/tap/swiftcast
```

**Manual:** download `SwiftCast-<version>.zip` from
[Releases](https://github.com/inhzus/swiftcast/releases/latest), unzip it, and move
`SwiftCast.app` to `/Applications`.

> [!NOTE]
> Releases are not notarized yet, so on first launch macOS says it can't check the app for
> malware. Clear the quarantine flag once:
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/SwiftCast.app
> ```
>
> or open it, then choose **Open Anyway** in System Settings → Privacy & Security.
> The Homebrew cask does this for you.

Releases are signed with the same certificate every time, so permissions you grant (like
Accessibility) carry over when you update. Builds before the first one signed this way were
ad-hoc signed, so updating from one of those asks for the grant one last time.

## Usage

SwiftCast lives in the menu bar. Open it with **⌥Space**, or pick another shortcut in
SwiftCast's Settings.

| Key | Action |
| --- | --- |
| ↩ | Open app · copy result · open clipboard history · paste clipboard entry or snippet |
| ⌘↩ | Show app in Finder · copy clipboard entry or snippet · save a form |
| ⌃⌫ ⌃⌫ | Delete the selected snippet (the first press asks to confirm) |
| ↑ ↓ | Move selection; in an empty field, browse past searches |
| ⌘, | Settings: shortcuts, search folders, features on/off |
| esc | Back · close |

## Development

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for building, architecture and releasing.

## Acknowledgements

Menu bar apps learns from [ClearBar](https://github.com/limingming66/clear-bar) by Marco
Lee (MIT), which found how macOS 27 keeps the menu bar's list of apps and how to change it.
See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[Apache License 2.0](LICENSE)
