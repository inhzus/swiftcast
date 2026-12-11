#!/usr/bin/env bash
# Generates the Emoji plugin's data in Sources/EmojiPlugin/Resources (not in git) from Unicode's
# emoji list and CLDR's names and keywords, with scripts/make-emoji-data.swift. bundle.sh and
# test.sh run it before SwiftPM. It does nothing when the data is up to date; --force
# regenerates it anyway. Generating needs a network connection, and if the download fails this
# fails, which stops the build. Not meant to run more than once at a time.
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --force ) ]]; then
    echo "usage: $0 [--force]" >&2
    exit 2
fi

cd "$(dirname "$0")/.."

OUT=Sources/EmojiPlugin/Resources
# Line 1: the SHA-256 of the generator (make-emoji-data.swift and this script) that made the
# data; then one file name per line.
STAMP=Sources/EmojiPlugin/.emoji-data.stamp
# Fewer lines than this means a broken file (there are about 1,900 emoji).
MIN=1000
HASH="$(cat scripts/make-emoji-data.swift scripts/make-emoji-data.sh | shasum -a 256 | cut -d' ' -f1)"

lines() { wc -l < "$1" | tr -d ' '; }

# Whether the data was made by this version of the generator and every file it wrote is intact.
fresh() {
    [[ -f "$STAMP" && "$(head -1 "$STAMP")" == "$HASH" ]] || return 1
    local n=0 f
    while read -r f; do
        [[ -f "$OUT/$f" && $(lines "$OUT/$f") -ge $MIN ]] || return 1
        n=$((n + 1))
    done < <(tail -n +2 "$STAMP")
    [[ $n -gt 0 ]]
}

if [[ -z "${1:-}" ]] && fresh; then
    exit 0
fi

# Generate into a temporary folder, so a failed run leaves the existing data as it was.
mkdir -p .build
TMP="$(mktemp -d .build/emoji-data.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT # harmless once TMP has been moved into place
echo "Generating emoji data…" >&2
if ! swift scripts/make-emoji-data.swift "$TMP"; then
    echo "error: couldn't generate the emoji data (needs unicode.org and raw.githubusercontent.com); the build stops here." >&2
    exit 1
fi
shopt -s nullglob
files=("$TMP"/*.tsv)
[[ ${#files[@]} -gt 0 && -f "$TMP/emoji.tsv" ]] || { echo "error: no emoji data generated" >&2; exit 1; }
for f in "${files[@]}"; do
    [[ $(lines "$f") -ge $MIN ]] || { echo "error: $(basename "$f") has too few lines" >&2; exit 1; }
done

rm -f "$STAMP"
rm -rf "$OUT"
mv "$TMP" "$OUT"
chmod 755 "$OUT"
# Written last, so an interrupted run leaves no stamp and the next one starts over.
{ echo "$HASH"; (cd "$OUT" && ls *.tsv); } > "$STAMP"
