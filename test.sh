#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/bowwow-thsr-tests.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
arch=${TEST_ARCH:-$(uname -m)}
case "$arch" in
    x86_64) minimum=10.15 ;;
    arm64) minimum=11.0 ;;
    *) echo "Unsupported test architecture: $arch" >&2; exit 2 ;;
esac

xcrun --sdk macosx swiftc -target "$arch-apple-macosx$minimum" \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    Sources/RailwaySimulation.swift Sources/THSRModels.swift Sources/RouteTimetable.swift Sources/THSRService.swift Sources/TimetableStore.swift Tests/TimetableTests.swift \
    -o "$scratch/tests"

TZ=America/Los_Angeles "$scratch/tests" "$@"
