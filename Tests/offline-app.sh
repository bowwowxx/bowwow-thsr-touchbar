#!/bin/bash
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $0 /path/to/station-timetable.json [/path/to/routes.json]" >&2
    exit 2
fi
json=$(cd "$(dirname "$1")" && printf '%s/%s' "$PWD" "$(basename "$1")")
routes=""
if [[ $# == 2 ]]; then
    routes=$(cd "$(dirname "$2")" && printf '%s/%s' "$PWD" "$(basename "$2")")
fi
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/bowwow-thsr-offline.XXXXXX")
app_pid=""
cleanup() {
    if [[ -n "$app_pid" ]]; then
        kill "$app_pid" 2>/dev/null || true
        wait "$app_pid" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT

arch=${TEST_ARCH:-$(uname -m)}
app="dist/Bowwow THSR TouchBar.app"
codesign --verify --deep --strict --all-architectures "$app"
mkdir -p "$scratch/home/THSR" "$scratch/home/Library/Preferences"
station=${TEST_STATION_ID:-1020}
[[ "$station" =~ ^[0-9]{4}$ ]] || exit 2
filename="timetable-station-$station.json"
if [[ "$station" == 1020 ]]; then filename="timetable.json"; fi
cp "$json" "$scratch/home/THSR/$filename"
if [[ -n "$routes" ]]; then cp "$routes" "$scratch/home/THSR/routes.json"; fi
binary="$PWD/$app/Contents/MacOS/BowwowTHSRTouchBar"
profile='(version 1)(allow default)(deny network*)'
CFFIXED_USER_HOME="$scratch/home" /usr/bin/arch "-$arch" /usr/bin/sandbox-exec -p "$profile" \
    "$binary" -automaticSync NO -selectedStationID "$station" >"$scratch/stdout" 2>&1 &
app_pid=$!
sleep 2
if ! kill -0 "$app_pid" 2>/dev/null; then
    cat "$scratch/stdout" >&2
    exit 1
fi
predicate="processIdentifier == $app_pid AND subsystem == \"com.bowwow.thsr.touchbar\""
if ! /usr/bin/log show --last 1m --style compact --predicate "$predicate" >"$scratch/log" ||
    ! /usr/bin/grep -F 'Loaded valid local station timetable' "$scratch/log"; then
    cat "$scratch/stdout" "$scratch/log" >&2
    exit 1
fi
cmp "$json" "$scratch/home/THSR/$filename"
if [[ -n "$routes" ]]; then
    /usr/bin/grep -F 'Loaded valid local route timetable' "$scratch/log"
    cmp "$routes" "$scratch/home/THSR/routes.json"
fi
printf 'PASS signed %s app cold start read the local timetable with network blocked\n' "$arch"
