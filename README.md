<p align="center">
  <img src="docs/icon.png" width="128" alt="SwiftCast icon">
</p>

<h1 align="center">SwiftCast</h1>

<p align="center">
  A fast, native macOS launcher for apps, quick math, clipboard history, snippets, emoji, and more.
  <br>
  <a href="https://github.com/inhzus/swiftcast/actions/workflows/ci.yml"><img src="https://github.com/inhzus/swiftcast/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/inhzus/swiftcast/releases/latest"><img src="https://img.shields.io/github/v/release/inhzus/swiftcast" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/inhzus/swiftcast" alt="License"></a>
</p>

## Features

- **Apps & System Settings** — Fuzzy search applications and System Settings panes (`vsc` → Visual Studio Code).
- **Quick math** — Arithmetic, percentages, functions, and unit conversions (`200 + 10%`, `1.5 GB in MB`, `72 F to C`).
- **Clipboard history** — Searchable history of copied text and images (`⌃⌥⇧⌘C`).
- **Snippets** — Reusable text templates searchable by title, keyword, or content.
- **Emoji** — Searchable emoji picker by name or localized keyword (`fire`, `笑哭`).
- **Menu bar apps** — Show, hide, or batch-toggle menu bar icons (macOS 27+, requires Full Disk Access).
- **Adaptive ranking & history** — Learns what you pick most often; browse past searches with `↑`/`↓`.

## Install

Requires an Apple silicon Mac running macOS 26 Tahoe or later.

**Homebrew**

```sh
brew install --cask inhzus/tap/swiftcast
```

**Manual**

Download `SwiftCast-<version>.zip` from [Releases](https://github.com/inhzus/swiftcast/releases/latest), unzip it, and move `SwiftCast.app` to `/Applications`.

## Usage

SwiftCast lives in the menu bar. Open it with **⌥Space** (customizable in Settings). Pasting from clipboard history, snippets, or the emoji picker requires Accessibility access.

| Key | Action |
| --- | --- |
| `↩` | Open, paste, or copy the selected item |
| `⌘↩` | Secondary action (reveal in Finder, copy without pasting, or save form) |
| `⌃⌫` `⌃⌫` | Delete the selected snippet |
| `↑` `↓` | Move selection, or browse past searches when empty |
| `⌘,` | Open Settings |
| `esc` | Back or close |

## Development

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for building, architecture, and releasing.

## Acknowledgements

Menu bar apps is inspired by [ClearBar](https://github.com/limingming66/clear-bar) by Marco Lee (MIT). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for full third-party notices.

## License

[Apache License 2.0](LICENSE)
