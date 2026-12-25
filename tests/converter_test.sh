#!/usr/bin/env bash
# TI's converter models in the circuits of tests/converters, on Xyce and VACASK (and the TPS785
# on ngspice): the outputs in their ranges. They need steps short enough for the pulses of the
# models' logic and long ones where it sits still. TI's models are not in this repository: a
# circuit whose model is not in the models folder is skipped, as is a simulator not installed.
#
#   tests/converter_test.sh [path/to/vspice] [models folder]
set -u
bin=${1:-./vspice}
case "$bin" in /*) ;; *) bin="$PWD/$bin" ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
models=${2:-$("$bin" --paths | sed -n 's/^data  *\([^ ]*\).*/\1/p')/models}
if command -v cygpath >/dev/null 2>&1; then models=$(cygpath -m "$models"); fi
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
. "$root/tests/check_range.sh"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; }

run() { # circuit, low, high (volts), simulators
	local c=$1 lo=$2 hi=$3 lib s d exe
	shift 3
	lib=$(sed -n 's/^\.include "@MODELS@\/\(.*\)"$/\1/p' "$root/tests/converters/$c.cir")
	if [ ! -f "$models/$lib" ]; then echo "skip $c: no $lib in $models"; return; fi
	for s in "$@"; do
		exe=$s; [ "$s" = xyce ] && exe=Xyce
		if ! command -v "$exe" >/dev/null 2>&1; then echo "skip $c on $s: not installed"; continue; fi
		d="$work/$c.$s"
		mkdir -p "$d/cfg" && echo '{:simulation {:timeout 300}}' >"$d/cfg/settings.edn"
		sed "s|@MODELS@|$models|" "$root/tests/converters/$c.cir" >"$d/$c.cir"
		VSPICE_CONFIG_DIR="$d/cfg" check_range "$c on $s" vo "$lo" "$hi" "$bin" --text --run "$d/$c.cir" --sim "$s" \
			>"$d/result" &
	done
}

run tps785 3.27 3.29 ngspice xyce vacask
run lmr33620c 0.26 0.31 xyce vacask
run lmr36503 0.25 0.30 xyce vacask
run lmr50410 3.3 3.8 xyce vacask
run lm5158 17.9 19.2 xyce vacask
wait
cat "$work"/*/result 2>/dev/null
if grep -q '^FAIL' "$work"/*/result 2>/dev/null; then exit 1; fi
