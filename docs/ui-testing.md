# UI testing

UI tests run offscreen, in `swift test`, on the `SwiftCastTests` target. They never show a
window, make one key, activate the app, or touch live system state (input sources, permissions,
the pasteboard, login items).

## Offscreen harness

`Tests/SwiftCastTests/Support/OffscreenHost.swift`:

- `OffscreenHost(size:appearance:)` hosts an `NSView` (`host(_:)`) or SwiftUI view
  (`host(rootView:)`) in an `OffscreenWindow` that ignores every attempt to order it in or make
  it key, and counts them.
- `settle()` runs layout, display and a run-loop turn; `render(scale:)` draws into an sRGB
  bitmap at a fixed scale (default 2x), whatever the screen.
- `focus(_:)`, `press(_:modifiers:via:)`, `type(_:)` and `click(at:)` drive responders with
  synthetic events. `NSApp.currentEvent` is not set by them. Use `performClick(_:)` for
  `NSControl`s.
- Call `host.expectNeverPresented()` at the end of each test.

Write suites as `@MainActor @Suite(.serialized)` with `@testable import SwiftCast`. When code
under test would reach the system or needs to render deterministically, add a minimal internal
injection point whose default is the production behavior (e.g. `GlassSurface.Style`: the app
uses `.native`, tests pass `.flat`).

Test three layers: **behavior** (state, callbacks, key handling), **layout** (frames, sizes) and
**rendering** (`SnapshotCheck`).

## Snapshots

`Tests/SwiftCastTests/Support/SnapshotCheck.swift`, via `host.expectSnapshot(named:)` or
`SnapshotCheck.verify(...)`:

1. Always, CI included: the bitmap has the expected pixel size and isn't blank (minimum distinct
   colors and inked fraction).
2. `CI=true`: stops there. References are never compared or written.
3. Locally, only on macOS 27 (`SnapshotCheck.referenceOSMajor`): checks the reference's
   `.metadata.json` (macOS major, scale, accent color, accessibility display settings) matches
   this Mac, then compares against the PNG in `Tests/SwiftCastTests/__Snapshots__/<TestFile>/`
   (precision 0.99, perceptual 0.98). Other macOS versions print a note and skip comparing.
4. Only `SNAPSHOT_TESTING_RECORD=all` writes PNGs and metadata. Any other value, or none, never
   writes; a missing reference fails.

## Running

```fish
scripts/test.sh --filter SwiftCastTests          # app tests, including UI
scripts/test.sh --filter Snapshot                # tests whose names match "Snapshot"
env SNAPSHOT_TESTING_RECORD=all scripts/test.sh --filter SwiftCastTests   # record (macOS 27 only)
```

A recording run intentionally fails even when every write succeeds, so a recording is never
mistaken for a passing comparison. Rerun without `SNAPSHOT_TESTING_RECORD` to compare against
the new references; only that run passing means the snapshots match.

After recording, review every new or changed PNG and metadata file (`git diff`, open the
images) before committing. Never record to make a failing comparison pass without checking the
render is actually right.

## CI

`.github/workflows/ci.yml` runs `scripts/test.sh` once on `macos-26` with `CI=true` set
explicitly: behavior, layout and rendering tests all run, and snapshot content is checked, but
no reference is compared. Comparisons happen only locally on macOS 27.

## Live UI (LCU)

Use LCU against the real app only for what offscreen tests can't cover: real macOS
integration (activation, key windows, global hotkeys, input methods, permissions, Liquid Glass
over real content), or a bug that doesn't reproduce offscreen. When it finds a bug, add an
offscreen regression test if the bug can be reproduced there.
