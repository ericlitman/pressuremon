#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REQUIRED_BLOOD_VERSION="0.0.26"
BLOOD=${BLOOD:-}
if [ -z "$BLOOD" ]; then
    BLOOD=$(command -v blood || true)
fi
if [ -z "$BLOOD" ]; then
    BLOOD="$HOME/.blood/bin/blood"
fi
if [ ! -x "$BLOOD" ]; then
    echo "Blood compiler not found or not executable: $BLOOD" >&2
    exit 1
fi
case "$($BLOOD --version)" in
    "blood $REQUIRED_BLOOD_VERSION "*) ;;
    *) echo "Blood compiler must be version $REQUIRED_BLOOD_VERSION: $($BLOOD --version)" >&2; exit 1 ;;
esac
mkdir -p "$ROOT/.build/blood"
cd "$ROOT/Core/pressuremon-core"
"$BLOOD" build --release --emit staticlib --emit-header "$ROOT/Sources/CPressuremonCore/include/pressuremon_core.h" -o "$ROOT/.build/blood/libpressuremon_core.a"
