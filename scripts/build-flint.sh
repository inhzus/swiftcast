#!/usr/bin/env bash
# Builds GMP, MPFR and FLINT (which includes Arb) as static libraries for CalculatorCore, at
# pinned versions, into .build/flint/<OS>-<arch>/{include,lib}. Does nothing when that's
# already built from this script. Static, so the app stays one executable with nothing to
# bundle; see THIRD_PARTY_NOTICES.md for the licences (LGPL-3.0+).
#
#   scripts/build-flint.sh            # prints the prefix
#   scripts/build-flint.sh --sources  # only downloads and checks the source archives
#
# Needs a C compiler, make and m4. Takes a few minutes the first time.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"

GMP=gmp-6.3.0
GMP_URL="https://ftp.gnu.org/gnu/gmp/$GMP.tar.xz"
GMP_SHA=a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898
MPFR=mpfr-4.2.2
MPFR_URL="https://ftp.gnu.org/gnu/mpfr/$MPFR.tar.xz"
MPFR_SHA=b67ba0383ef7e8a8563734e2e889ef5ec3c3b898a01d00fa0a6869ad81c6ce01
FLINT=flint-3.6.0
FLINT_URL="https://flintlib.org/download/$FLINT.tar.gz"
FLINT_SHA=b95e2c7792f5eea4a1c8d2d42c4098434756832e57a094b295eb5dfdc9b4c36b

BASE="$ROOT/.build/flint"
PREFIX="$BASE/$(uname -s)-$(uname -m)"
STAMP="$PREFIX/.built"
if command -v sha256sum >/dev/null; then sha() { sha256sum "$1" | cut -d' ' -f1; }
else sha() { shasum -a 256 "$1" | cut -d' ' -f1; }; fi
SCRIPT_HASH="$(sha "$ROOT/scripts/build-flint.sh")"

SRC="$BASE/src"
mkdir -p "$SRC"
fetch() {  # url sha256
    local file="$SRC/$(basename "$1")"
    if [[ ! -f "$file" || "$(sha "$file")" != "$2" ]]; then
        echo "Downloading $1" >&2
        curl -fsSL --retry 3 -o "$file.part" "$1"
        mv "$file.part" "$file"
    fi
    if [[ "$(sha "$file")" != "$2" ]]; then
        echo "Checksum mismatch for $file" >&2
        exit 1
    fi
}

if [[ "${1:-}" == --sources ]]; then
    fetch "$GMP_URL" "$GMP_SHA"; fetch "$MPFR_URL" "$MPFR_SHA"; fetch "$FLINT_URL" "$FLINT_SHA"
    echo "$SRC"
    exit 0
fi

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$SCRIPT_HASH" ]]; then
    echo "$PREFIX"
    exit 0
fi

JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
WORK="$BASE/work-$(uname -s)-$(uname -m)"
rm -rf "$PREFIX" "$WORK"
mkdir -p "$WORK" "$PREFIX"

# Objects go into the app's executable: position-independent, and on macOS built for the
# app's deployment target. GMP otherwise tunes for the build machine's exact CPU; a fat x86
# build picks code at run time instead, and arm64 builds are generic already.
export MACOSX_DEPLOYMENT_TARGET=26.0
COMMON=(--prefix="$PREFIX" --enable-static --disable-shared --with-pic)
GMP_EXTRA=()
[[ "$(uname -m)" == x86_64 ]] && GMP_EXTRA=(--enable-fat)

for archive in "$GMP_URL $GMP_SHA" "$MPFR_URL $MPFR_SHA" "$FLINT_URL $FLINT_SHA"; do
    set -- $archive
    fetch "$1" "$2"
    tar -xf "$SRC/$(basename "$1")" -C "$WORK"
done

{
    echo "Building $GMP" >&2
    (cd "$WORK/$GMP" && ./configure "${COMMON[@]}" "${GMP_EXTRA[@]}" && make -j"$JOBS" && make install)
    echo "Building $MPFR" >&2
    (cd "$WORK/$MPFR" && ./configure "${COMMON[@]}" --with-gmp="$PREFIX" && make -j"$JOBS" && make install)
    echo "Building $FLINT" >&2
    # A section per function, so the linker keeps only what's used: FLINT merges each module
    # into one object file, and an app linking arb would otherwise carry most of FLINT.
    (cd "$WORK/$FLINT" && CFLAGS="-O2 -ffunction-sections -fdata-sections" \
        ./configure "${COMMON[@]}" --with-gmp="$PREFIX" --with-mpfr="$PREFIX" \
        && make -j"$JOBS" && make install)
} > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log" >&2; exit 1; }

rm -rf "$WORK" "$PREFIX/share" "$PREFIX/lib/pkgconfig" "$PREFIX/lib"/*.la
echo "$SCRIPT_HASH" > "$STAMP"
echo "$PREFIX"
