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
mkdir -p "$app/Contents/MacOS"
cp Experiments/AudioRouting/Info.plist "$app/Contents/Info.plist"
cp "$binary" "$app/Contents/MacOS/RoutingExperiment"
codesign --force --sign - "$app" 2>/dev/null
: > "$output"

if $direct; then
    "$binary" "$@" > "$output" 2>&1 &
else
    open -n -W --stdout "$output" --stderr "$output" "$app" --args "$@" &
fi
launcher=$!
tail -n +1 -f "$output" &
follower=$!
trap 'kill "$follower" 2>/dev/null || true' EXIT

read_value() { sed -n "s/^$1: //p" "$output" | head -n 1; }

pid=""
interrupted=false
trap 'interrupted=true; [[ -z "$pid" ]] || kill -INT "$pid" 2>/dev/null || true' INT TERM

started=$SECONDS
while kill -0 "$launcher" 2>/dev/null; do
    if [[ -z "$pid" ]]; then
        pid="$(read_value pid)"
        if [[ -n "$pid" ]] && $interrupted; then
            kill -INT "$pid" 2>/dev/null || true
        elif [[ -z "$pid" ]] && (( SECONDS - started > 30 )); then
            echo "The experiment did not start." >&2
            kill "$launcher" 2>/dev/null || true
            exit 1
        fi
    elif (( SECONDS - started > $(read_value limit) )); then
        echo "The internal deadline failed. Killing process $pid." >&2
        kill -KILL "$pid" 2>/dev/null || true
        break
    fi
    sleep 0.5 || true
done
wait "$launcher" 2>/dev/null || true
sleep 0.5
echo "log: ${output#"$PWD"/}" >&2

if grep -q '^result: passed$' "$output"; then
    exit 0
fi
grep -qE '^(result|error): ' "$output" || echo "The process ended without a result." >&2
exit 1
