#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BLOOD=${BLOOD:-/Users/ericlitman/.blood/bin/blood}
mkdir -p "$ROOT/.build/blood"
cd "$ROOT/Core/pressuremon-core"
"$BLOOD" build --release --emit staticlib --emit-header "$ROOT/Sources/CPressuremonCore/include/pressuremon_core.h" -o "$ROOT/.build/blood/libpressuremon_core.a"
