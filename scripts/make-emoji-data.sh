#!/usr/bin/env bash
# Regenerates the Emoji plugin's data (Sources/EmojiPlugin/Resources) from Unicode's emoji
# list and CLDR's names and keywords. Needs a network connection; the output is committed.
set -euo pipefail

cd "$(dirname "$0")/.."
swift scripts/make-emoji-data.swift Sources/EmojiPlugin/Resources
