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
case "$BLOOD" in
    /*) ;;
    */*) BLOOD="$(CDPATH= cd -- "$(dirname -- "$BLOOD")" && pwd)/$(basename -- "$BLOOD")" ;;
esac
if [ ! -x "$BLOOD" ]; then
    echo "Blood compiler not found or not executable: $BLOOD" >&2
    exit 1
fi
ACTUAL_VERSION=$("$BLOOD" --version)
case "$ACTUAL_VERSION" in
    "blood $REQUIRED_BLOOD_VERSION "*) ;;
    *) echo "Blood compiler must be version $REQUIRED_BLOOD_VERSION: $ACTUAL_VERSION" >&2; exit 1 ;;
esac
mkdir -p "$ROOT/.build/blood"
cd "$ROOT/Core/pressuremon-core"
"$BLOOD" build --release --emit staticlib --emit-header "$ROOT/Sources/CPressuremonCore/include/pressuremon_core.h" -o "$ROOT/.build/blood/libpressuremon_core.a"
