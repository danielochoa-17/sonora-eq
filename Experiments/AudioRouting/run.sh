#!/bin/bash
# Builds the experiment and runs it from a locally signed app bundle.
# Usage: run.sh list | snapshot | run --output UID [options]
#        run.sh --direct run ...   runs the bare executable instead of the bundle
set -euo pipefail

cd "$(dirname "$0")/../.."
direct=false
if [[ "${1:-}" == "--direct" ]]; then
    direct=true
    shift
fi

swift build --product RoutingExperiment >&2
binary="$(swift build --show-bin-path)/RoutingExperiment"

# Commands that only read need no permission.
if [[ "${1:-}" != "run" ]]; then
    exec "$binary" "$@"
fi

work="$PWD/.build/routing-experiment"
app="$work/Sonora Routing Experiment.app"
output="$work/$(date +%Y%m%d-%H%M%S)-$$.log"
mkdir -p "$work"
if ! mkdir "$work/lock" 2>/dev/null; then
    echo "Another run is active. If it is not, run: rmdir '$work/lock'" >&2
    exit 1
fi
follower=""
trap 'rmdir "$work/lock"; [[ -z "$follower" ]] || kill "$follower" 2>/dev/null || true' EXIT

if $direct; then executable="$binary"; else executable="$app/Contents/MacOS/RoutingExperiment"; fi
# Identifies the experiment by its full path, never by a number read from a file.
find_experiment() {
    ps -axo pid=,comm= | while read -r id path; do
        if [[ "$path" == "$executable" ]]; then echo "$id"; fi
    done
}
signal_experiment() {
    local id
    for id in $(find_experiment); do kill "-$1" "$id" 2>/dev/null || true; done
}

if [[ -n "$(find_experiment)" ]]; then
    echo "The experiment is already running." >&2
    exit 1
fi

mkdir -p "$app/Contents/MacOS"
cp Experiments/AudioRouting/Info.plist "$app/Contents/Info.plist"
cp "$binary" "$app/Contents/MacOS/RoutingExperiment"
codesign --force --sign - "$app" 2>/dev/null
: > "$output"

# The internal limits, plus a margin. The experiment prints a shorter limit when it starts.
limit=800
grace=15
stop_at=0
forced=false
trap '(( stop_at > 0 )) || stop_at=$((SECONDS + grace)); signal_experiment INT' INT TERM HUP

if $direct; then
    "$binary" "$@" > "$output" 2>&1 &
else
    open -n -W --stdout "$output" --stderr "$output" "$app" --args "$@" &
fi
launcher=$!
tail -n +1 -f "$output" &
follower=$!

started=$SECONDS
has_limit=false
# The app can appear after open returns, so keep looking for up to 10 seconds.
is_active() {
    kill -0 "$launcher" 2>/dev/null || [[ -n "$(find_experiment)" ]] \
        || { ! grep -qE '^(result|error): ' "$output" && (( SECONDS - started < 10 )); }
}
while is_active; do
    if ! $has_limit; then
        # An unreadable log must not end supervision. The default limit still applies.
        value="$(sed -n 's/^limit: \([0-9]\{1,3\}\)$/\1/p' "$output" 2>/dev/null | head -n 1 || true)"
        if [[ -n "$value" ]]; then
            has_limit=true
            value=$((10#$value))
            if (( value < limit )); then limit=$value; fi
        fi
    fi
    if (( stop_at > 0 )); then signal_experiment INT; fi
    if (( SECONDS - started > limit || (stop_at > 0 && SECONDS > stop_at) )); then
        # Kill first: writing the message fails if the terminal is gone.
        forced=true
        signal_experiment KILL
        kill "$launcher" 2>/dev/null || true
        echo "The experiment did not stop in time. It was killed." >&2 || true
        break
    fi
    sleep 0.5 || true
done
status=0
wait "$launcher" 2>/dev/null || status=$?
sleep 0.5
echo "log: ${output#"$PWD"/}" >&2

if ! $forced && (( status == 0 )) && [[ "$(tail -n 1 "$output")" == "result: passed" ]]; then
    exit 0
fi
grep -qE '^(result|error): ' "$output" || echo "The process ended without a result." >&2
exit 1
