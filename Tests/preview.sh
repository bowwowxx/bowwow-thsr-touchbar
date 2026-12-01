#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/bowwow-thsr-preview.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
output=${1:-"$PWD/build/preview-tests"}
xcrun swiftc Sources/RailwaySimulation.swift Sources/THSRModels.swift Sources/RouteTimetable.swift Sources/THSRService.swift Sources/TimetableStore.swift \
    Sources/PreviewWindow.swift Sources/TouchBarView.swift Sources/PixelTrain.swift Sources/RailwayPlayground.swift \
    Sources/PrivateTouchBar.swift Sources/TouchBarController.swift Tests/PreviewTests.swift \
    -o "$scratch/preview-tests"
"$scratch/preview-tests" "$output"
