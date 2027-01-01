#!/usr/bin/env bash
# Vspice
# Copyright (C) 2026 Mohamoud Ali
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# GUI smoke test (Linux): opens an example, runs it with ngspice, probes two
# signals and saves a screenshot, on a virtual display when xvfb-run exists.
#
#   tests/gui_smoke.sh [path/to/vspice]
#   KEEP_SCREENSHOTS=1 keeps the work folder.
set -u
bin=${1:-./vspice}
case "$bin" in /*) ;; *) bin="$PWD/$bin" ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/tests/check_range.sh"

work=$(mktemp -d)
[ -z "${KEEP_SCREENSHOTS:-}" ] && trap 'rm -rf "$work"' EXIT
export VSPICE_CONFIG_DIR="$work/cfg" VSPICE_SCALE=1 VSPICE_WINDOW=1400x900
cp "$root/examples/rc_lowpass.edn" "$work/"

run() { # screenshot name, actions[, schematic]
	local xvfb=()
	command -v xvfb-run >/dev/null 2>&1 && xvfb=(xvfb-run -a -s "-screen 0 1600x1000x24")
	VSPICE_ACTIONS="$2" VSPICE_SCREENSHOT="$work/$1.png" timeout 120 "${xvfb[@]}" "$bin" "${3:-$work/rc_lowpass.edn}" \
		>>"$work/log.txt" 2>&1
}

run start ""
if command -v ngspice >/dev/null 2>&1; then
	run probed "sim/run;trace:V(out);trace:I(R1);wave/cursor1;wave/cursor2"
	# the waveforms in their own window, a process of its own (screenshot popout-waves.png), then
	# docked from inside it: the traces changed there come back (V(out) removed, I(R1) added)
	run popout "sim/run;trace:V(out);wave/pop-out"
	run docked "sim/run;trace:V(out);wave/pop-out;in-waves:wave/clear;in-waves:trace:I(R1);in-waves:wave/pop-out" || {
		echo "FAIL: docking the waveform window from inside it (exit $?)"
		tail -20 "$work/log.txt"
		exit 1
	}
	# the waveform window crashes: the schematic's process goes on, and says so
	run crashed "sim/run;trace:V(out);wave/pop-out;in-waves:crash" || {
		echo "FAIL: the schematic's process ended with its waveform window (exit $?)"
		tail -20 "$work/log.txt"
		exit 1
	}
	if ! grep -q "waveform viewer of rc_lowpass.edn stopped (it crashed" "$work/cfg/state/vspice.log" ||
		[ ! -f "$work/crashed.png" ]; then
		echo "FAIL: a crash of the waveform window was not noticed by the schematic's process"
		grep -i "viewer\|crash" "$work/cfg/state/vspice.log" | tail -5
		exit 1
	fi
	# a theme picked in the schematic's window goes to its waveform window, and the other way round
	run theme "sim/run;trace:V(out);wave/pop-out;menu:View/Theme/Nord;in-waves:menu:View/Theme/Dracula"
	for t in Nord Dracula; do
		if [ "$(grep -c "theme $t\$" "$work/cfg/state/vspice.log")" -ne 2 ]; then
			echo "FAIL: the theme $t was not taken by both the schematic's and the waveform window"
			grep "theme " "$work/cfg/state/vspice.log" | tail -5
			exit 1
		fi
	done
	run themeback "menu:View/Theme/Dark"
	# :waves-window :own-window: a run opens the waveform window by itself (screenshot
	# ownwindow-waves.png); docked by hand, the next run leaves the waveforms docked
	mkdir -p "$work/cfg-own"
	printf '{:ui {:waves-window :own-window}}\n' >"$work/cfg-own/settings.edn"
	VSPICE_CONFIG_DIR="$work/cfg-own" run ownwindow "sim/run;trace:V(out)"
	VSPICE_CONFIG_DIR="$work/cfg-own" run owndocked \
		"sim/run;trace:V(out);wave/pop-out;in-waves:wave/pop-out;wait:2;sim/run;wait:2"
	if [ "$(grep -c "waveform viewer started" "$work/cfg-own/state/vspice.log")" -ne 2 ] ||
		[ ! -f "$work/ownwindow-waves.png" ] ||
		! grep -q "waveforms back in the schematic's window" "$work/cfg-own/state/vspice.log"; then
		echo "FAIL: :waves-window :own-window: a run opens the window once, and not again after it was docked"
		grep "viewer\|waveform" "$work/cfg-own/state/vspice.log" | tail -8
		exit 1
	fi
	# what the waveforms show is the same in their own window, and docked again: random actions on a
	# .step run's (its runs hidden by clicks on their values, zooms …), what each window has compared
	# (wave-state writes it into the log); a second time with :keep-traces false
	cp "$root/examples/step.edn" "$work/"
	RANDOM=${HANDOVER_SEED:-1228}
	for n in ${HANDOVER_ROUNDS:-1 2}; do
		mkdir -p "$work/cfg-hand$n"
		[ $((n % 2)) = 0 ] && printf '{:waveform {:keep-traces false}}\n' >"$work/cfg-hand$n/settings.edn"
		ops=("trace:V(in)" "pane:I(R1)" "pane:V(out)*2" "fft:V(out)" wave/add-pane wave/split-pane wave/log-x \
			wave/log-y wave/cursor1 wave/cursor2 wave/new-tab wave/zoom-back wave/delete-trace \
			"drag:0.2,0.2,0.5,0.35" "drag:0.4,0.25,0.7,0.3" "click:0.1364,0.1356")
		here="click:0.1143,0.1356;click:0.1614,0.1356" there=""
		for _ in 1 2 3 4 5 6 7; do
			here="$here;${ops[RANDOM % ${#ops[@]}]}"
			there="$there;in-waves:${ops[RANDOM % 13]}"
		done
		# (no screenshot: a window ends once it has taken one)
		xvfb=()
		command -v xvfb-run >/dev/null 2>&1 && xvfb=(xvfb-run -a -s "-screen 0 1600x1000x24")
		VSPICE_CONFIG_DIR="$work/cfg-hand$n" VSPICE_ACTIONS="sim/run;wait:1;$here;wait:0.5;wave-state;wave/pop-out;\
wait:2;in-waves:wave-state$there;wait:0.5;in-waves:wave-state;in-waves:wave/pop-out;wait:1.5;wave-state;file/quit" \
			timeout 60 "${xvfb[@]}" "$bin" "$work/step.edn" >>"$work/log.txt" 2>&1
		grep -o "wave state: .*" "$work/cfg-hand$n/state/vspice.log" >"$work/hand$n.txt"
		if [ "$(wc -l <"$work/hand$n.txt")" -ne 4 ] ||
			[ "$(sed -n 1p "$work/hand$n.txt")" != "$(sed -n 2p "$work/hand$n.txt")" ] ||
			[ "$(sed -n 3p "$work/hand$n.txt")" != "$(sed -n 4p "$work/hand$n.txt")" ]; then
			echo "FAIL: the waveforms differ docked and in their own window (here: $here; there: $there)"
			cat "$work/hand$n.txt"
			exit 1
		fi
	done
	# a results file opened in the waveform window: docked (there, or from the schematic's window), the
	# window closes, and the file's waveforms are shown in the schematic's window; popped out again, there
	for from in in-waves:wave/pop-out wave/pop-out; do
		cfg="$work/cfg-file-${from%%[:/]*}"
		xvfb=()
		command -v xvfb-run >/dev/null 2>&1 && xvfb=(xvfb-run -a -s "-screen 0 1600x1000x24")
		VSPICE_CONFIG_DIR="$cfg" VSPICE_ACTIONS="sim/run;wait:1;trace:V(out);wave/pop-out;wait:2;\
in-waves:results:$work/rc_lowpass/rc_lowpass.raw;in-waves:trace:V(in);wait:1;$from;wait:2;wave-state;\
wave/pop-out;wait:2;in-waves:wave-state;wait:1;file/quit" \
			timeout 60 "${xvfb[@]}" "$bin" "$work/rc_lowpass.edn" >>"$work/log.txt" 2>&1
		if ! grep -q "1 results file(s) docked" "$cfg/state/vspice.log" ||
			! grep -q "waveform viewer (pid .*) ended" "$cfg/state/vspice.log" ||
			[ "$(grep "wave state: " "$cfg/state/vspice.log" | grep -cF '["V(in)"]')" -ne 2 ]; then
			echo "FAIL: a results file in the waveform window is lost when the waveforms are docked ($from)"
			tail -12 "$cfg/state/vspice.log"
			exit 1
		fi
	done
	# the spectrum of V(out) in a pane of its own
	run fft "sim/run;trace:V(out);fft:V(out)"
	# right-click on the plot: the menu with "FFT of V(out)", and in the spectrum pane its settings
	run fftmenu "sim/run;trace:V(out);rclick:0.5,0.18"
	run fftpanemenu "sim/run;trace:V(out);fft:V(out);rclick:0.5,0.36"
	# double-click on the plot: the marker / cursor menu
	run dblclick "sim/run;trace:V(out);dblclick:0.5,0.25"
	shots="start probed popout popout-waves docked crashed ownwindow ownwindow-waves owndocked fft fftmenu \
fftpanemenu dblclick"
else
	echo "ngspice is not installed: no simulation screenshot"
	shots="start"
fi
run picker "place/component"
shots="$shots picker"
# the model table: from a kind's tile (a double-click on a row places a part with that model),
# and from a part's editor
run models "models:Diodes/Zener;dblclick:0.3,0.254"
run choose "choose:D1"
shots="$shots models choose"
if ! grep -q "placing zener with the model 1N4733" "$work/cfg/state/vspice.log"; then
	echo "FAIL: a double-click on the model table's first Zener did not place a 1N4733"
	grep -i "placing\|error" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# a loose resistor dragged onto a wire, and one placed on another wire with the mouse: both end up
# in series (each wire cut in two), not shorted
cat >"$work/drop.edn" <<'EDN'
{:vspice-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "10" :at [0 0]}
              {:symbol "res" :ref "R1" :value "1k" :at [384 0]}
              {:symbol "res" :ref "R2" :value "1k" :at [240 208] :rot 90}]
 :wires [[0 16 400 16] [0 96 400 96] [400 96 400 160]]
 :flags [{:name "0" :at [400 160]}]
 :texts [{:at [0 256] :text ".op" :directive true}]}
EDN
run drop "drag:0.4907,0.7289,0.4907,0.2167;click:0.3557,0.05;click:0.5,0.4133;key:escape;wait:0.3;file/save" \
	"$work/drop.edn"
wires=$(tr -s ' \n' ' ' <"$work/drop.edn")
if [[ $wires != *"[400 16 224 16] [144 16 0 16]"* || $wires != *"[0 96 144 96] [224 96 400 96]"* ]]; then
	echo "FAIL: parts dropped on wires are not in series with them"
	grep -E ':wires|"R[0-9]"' "$work/drop.edn"
	exit 1
fi
shots="$shots drop"
# the waveform viewer by itself: a table (CSV) and an LTspice text export of an AC analysis
printf 'time,V(out),I(R1)\n0,0,1e-3\n1e-3,0.5,0.5e-3\n2e-3,0.75,0.25e-3\n3e-3,0.875,0.125e-3\n' >"$work/t.csv"
printf 'Freq.\tV(out)\n10\t(0dB,0\xc2\xb0)\n1000\t(-3.0103dB,-45\xc2\xb0)\n100000\t(-40dB,-89.4\xc2\xb0)\n' \
	>"$work/ac.txt"
xvfb=()
command -v xvfb-run >/dev/null 2>&1 && xvfb=(xvfb-run -a -s "-screen 0 1600x1000x24")
VSPICE_SCREENSHOT="$work/viewer.png" timeout 120 "${xvfb[@]}" "$bin" --waves "$work/t.csv" "$work/ac.txt" \
	>>"$work/log.txt" 2>&1
if [ ! -f "$work/viewer.png" ] || ! grep -q "(waves) .*ac.txt: 1 plot" "$work/cfg/state/vspice.log"; then
	echo "FAIL: vspice --waves did not open a CSV file and an LTspice text export"
	grep -i "(waves)" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
shots="$shots viewer"
# two panes, then Remove (legend menu) of the second pane's only trace: the pane goes with it, in
# the frame that still had the mouse over it (an index out of range once)
VSPICE_ACTIONS="trace:V(out);pane:I(R1);rclick:0.08,0.534;click:0.12,0.73" VSPICE_SCREENSHOT="$work/viewer-remove.png" \
	timeout 120 "${xvfb[@]}" "$bin" --waves "$work/t.csv" >>"$work/log.txt" 2>&1
if [ ! -f "$work/viewer-remove.png" ] || grep -q "out of range" "$work/log.txt"; then
	echo "FAIL: removing the last trace of a pane crashed the waveform viewer"
	grep -E "out of range|FATAL" "$work/log.txt" | tail -3
	exit 1
fi
shots="$shots viewer-remove"
# the schematic changed outside Vspice while it is open (vspice --mcp, the command line): the tab
# reloads it; then a run of it in another process: its results are shown, here a .step run's,
# whose files are in the run folder's step/
cp "$root/examples/rc_lowpass.edn" "$work/outside.edn"
(
	log="$work/cfg-outside/state/vspice.log"
	for _ in $(seq 100); do grep -q "GUI ready" "$log" 2>/dev/null && break; sleep 0.2; done
	sleep 1
	VSPICE_CONFIG_DIR="$work/cfg-outside" "$bin" --add "$work/outside.edn" res RX --value 47k --at 400,-100 </dev/null \
		>/dev/null 2>&1
	VSPICE_CONFIG_DIR="$work/cfg-outside" "$bin" --add "$work/outside.edn" directive ".step param k LIST 1 2" \
		--at 0,224 </dev/null >/dev/null 2>&1
	VSPICE_CONFIG_DIR="$work/cfg-outside" "$bin" --set-panes "$work/outside.edn" "V(out), V(in)" "I(R1)" </dev/null \
		>/dev/null 2>&1
	if command -v ngspice >/dev/null 2>&1; then
		sleep 1
		VSPICE_CONFIG_DIR="$work/cfg-outside" "$bin" --run "$work/outside.edn" </dev/null >/dev/null 2>&1
	fi
) &
VSPICE_CONFIG_DIR="$work/cfg-outside" VSPICE_ACTIONS="wait:8;file/save" VSPICE_SCREENSHOT="$work/outside.png" \
	timeout 120 "${xvfb[@]}" "$bin" "$work/outside.edn" >>"$work/log.txt" 2>&1
wait
if ! grep -q "reloaded .*outside.edn: changed outside Vspice" "$work/cfg-outside/state/vspice.log"; then
	echo "FAIL: an open schematic changed on disk was not reloaded"
	tail -5 "$work/cfg-outside/state/vspice.log"
	exit 1
fi
# the panes set outside are the tab's: shown, and kept when it saves
if ! flat "$work/outside.edn" | grep -qF ':panes [["V(out)" "V(in)"] ["I(R1)"]]'; then
	echo "FAIL: the waveform panes set outside Vspice were not taken by the open tab"
	grep -o ':waves.*' "$work/outside.edn"
	exit 1
fi
if command -v ngspice >/dev/null 2>&1 &&
	! grep -q "results of .*outside.edn changed outside Vspice" "$work/cfg-outside/state/vspice.log"; then
	echo "FAIL: the results of a run in another process were not shown"
	tail -5 "$work/cfg-outside/state/vspice.log"
	exit 1
fi
shots="$shots outside"
# a run stopped by hand: what it drew stays, not taken for a run made outside Vspice and read
# again from its files; those files load with the points written (ngspice's "No. Points: 0")
if command -v ngspice >/dev/null 2>&1; then
	sed -e 's/\.tran 20u/.tran 1u 10/' -e 's/:texts \[/:texts [{:at [0 208] :text ".save V(out)" :directive true} /' \
		"$root/examples/rc_lowpass.edn" >"$work/stopped.edn"
	VSPICE_CONFIG_DIR="$work/cfg-stopped" VSPICE_ACTIONS="wait:1;sim/run;wait:1.5;sim/stop;wait:4" \
		VSPICE_SCREENSHOT="$work/stopped.png" \
		timeout 120 "${xvfb[@]}" "$bin" "$work/stopped.edn" >>"$work/log.txt" 2>&1
	if grep -q "stopped.edn changed outside Vspice" "$work/cfg-stopped/state/vspice.log"; then
		echo "FAIL: a run stopped by hand was read again as a run made outside Vspice"
		grep "outside" "$work/cfg-stopped/state/vspice.log" | tail -3
		exit 1
	fi
	loaded=$(VSPICE_CONFIG_DIR="$work/cfg-stopped" "$bin" --text --do "$work/stopped.edn" sim/load-results 2>&1)
	if ! grep -qE "\(stopped\.raw, [1-9][0-9]* points\)" <<<"$loaded"; then
		echo "FAIL: the results of a run stopped by hand do not load"
		head -5 <<<"$loaded"
		exit 1
	fi
	# popped out after it was stopped: the waveform window has what the run had written
	VSPICE_LOG=debug VSPICE_CONFIG_DIR="$work/cfg-stopped" \
		VSPICE_ACTIONS="wait:1;sim/run;wait:1.5;sim/stop;wait:1;wave/pop-out;wait:2" \
		VSPICE_SCREENSHOT="$work/stopped-popout.png" \
		timeout 120 "${xvfb[@]}" "$bin" "$work/stopped.edn" >>"$work/log.txt" 2>&1
	if ! grep -q "(waves) waveform window: .*: 1 plot" "$work/cfg-stopped/state/vspice.log"; then
		echo "FAIL: a run stopped by hand, then popped out: the waveform window has no results"
		tail -5 "$work/cfg-stopped/state/vspice.log"
		exit 1
	fi
	shots="$shots stopped stopped-popout-waves"
fi
# typed into the picker's search as it opens: the Zener tile with the one model it matches, the
# table with that search, and a double-click on its row places it
run search "place/component;type:1N4742;click:0.307,0.33;dblclick:0.3,0.254"
shots="$shots search"
# Help › Settings (settings.edn): an editor, here a terminal one in a terminal (stand-ins that
# note how they were started), and VSPICE_EDITOR first when it is set
if [ "$(uname)" = Linux ]; then
	mkdir -p "$work/bin"
	for p in wezterm nvim myedit; do
		printf '#!/bin/sh\necho "%s $*" >>"%s/calls.txt"\n' "$p" "$work" >"$work/bin/$p"
		chmod +x "$work/bin/$p"
	done
	PATH="$work/bin:$PATH" run settings "help/settings"
	VSPICE_EDITOR="$work/bin/myedit -w" PATH="$work/bin:$PATH" run settings2 "help/settings"
	PATH="$work/bin:$PATH" run configdir "help/config-folder"
	# :ui :editor of settings.edn, and a toolbar of the user's items
	mkdir -p "$work/cfg2"
	printf \
		'{:ui {:editor "myedit --cfg" :toolbar [:open :sep "res" "njf" {:action "file/export-netlist" :label '\
'"Netlist"} :run]}}\n' \
		>"$work/cfg2/settings.edn"
	VSPICE_CONFIG_DIR="$work/cfg2" PATH="$work/bin:$PATH" run toolbar "help/settings"
	shots="$shots toolbar"
	sleep 1
	if ! grep -q "^myedit --cfg .*/cfg2/settings.edn" "$work/calls.txt"; then
		echo "FAIL: settings.edn :ui :editor was not used"
		cat "$work/calls.txt"
		exit 1
	fi
	if ! grep -q "^wezterm start --cwd .* -- .*/nvim .*/settings.edn" "$work/calls.txt" 2>/dev/null ||
		! grep -q "^myedit -w .*/settings.edn" "$work/calls.txt" ||
		! grep -q "^wezterm start --cwd .*/cfg$" "$work/calls.txt"; then
		echo "FAIL: Help › Settings / Config folder did not start an editor or terminal"
		cat "$work/calls.txt" 2>/dev/null
		exit 1
	fi
fi
# File › Import › Multiple SPICE models…: Select all, Import, then Import (faults repaired): two
# libraries in, a circuit left out
mkdir -p "$work/libs" "$work/cfg"
printf '.SUBCKT GA1 A B\nR1 A B 1k\n.ENDS\n' >"$work/libs/ga.lib"
printf '.SUBCKT GF1 A B\n.PARAM ptrc1 7e-3\nR1 A B {1k*(1+ptrc1)}\n.ENDS\n' >"$work/libs/gf.lib"
printf 'a circuit\nV1 1 0 1\nR1 1 0 1k\n.op\n.end\n' >"$work/libs/gc.cir"
# the wrong kind opened from the picker: Back goes back to the search, another kind opened
run back \
	"place/component;wait:0.2;type:transistor;wait:0.2;click:0.402,0.606;wait:0.2;click:0.163,0.153;wait:0.2;\
click:0.307,0.606;wait:0.2;dblclick:0.3,0.254"
shots="$shots back"
if ! grep -q "placing npn with the model" "$work/cfg/state/vspice.log"; then
	echo "FAIL: PNP opened in the parts picker, then back and NPN: no NPN to place"
	grep -i "placing\|model table\|error" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# (the file dialog starts in the open schematic's folder)
cp "$root/examples/rc_lowpass.edn" "$work/libs/"
run importmany "menu:File/Import/Multiple SPICE models…;click:0.281,0.736;click:0.711,0.777;click:0.726,0.754" \
	"$work/libs/rc_lowpass.edn"
shots="$shots importmany"
if [ ! -f "$work/cfg/data/models/ga.lib" ] ||
	! grep -q "Repaired by Vspice" "$work/cfg/data/models/gf.lib" 2>/dev/null ||
	[ -f "$work/cfg/data/models/gc.cir" ]; then
	echo "FAIL: File › Import › Multiple SPICE models… did not import ga.lib and gf.lib (repaired) and leave out gc.cir"
	ls "$work/cfg/data/models"
	exit 1
fi
if ! grep -q "placing zener with the model 1N4742" "$work/cfg/state/vspice.log"; then
	echo "FAIL: typing 1N4742 into the parts search did not lead to a 1N4742 to place"
	grep -i "placing\|error" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# a file whose parts are not certain: Q_X and D_X ticked, then Import. In the model table D_X's
# menu, Not a part; then Hidden models…, Review, D_X ticked again, Save
printf '%s\n' '.model Q_X NPN(BF=100)' '.model D_X D(N=1)' '.SUBCKT GAIN1 A B' 'E1 B 0 A 0 2' '.ENDS' \
	'.SUBCKT BLK A B' 'R1 A B 1k' '.ENDS' '.SUBCKT USES A B' 'X1 A B BLK' '.ENDS' >"$work/mixed.lib"
parts_are() { # what model-info.edn has of the file, the step
	if ! flat "$work/cfg/data/model-info.edn" 2>/dev/null | grep -qF "\"mixed.lib\" {:parts $1}"; then
		echo "FAIL: the parts of a model file, $2: not $1"
		cat "$work/cfg/data/model-info.edn" 2>&1 | tail -3
		exit 1
	fi
}
run partspick "import:$work/mixed.lib;click:0.265,0.3556;click:0.265,0.3844;click:0.711,0.732"
parts_are '["q_x" "d_x"] :hidden ["uses"]' "ticked at the import"
run partshide "choose:D1;wait:0.3;type:d_x;wait:0.3;rclick:0.2,0.254;wait:0.3;click:0.227,0.266;wait:0.3"
parts_are '["q_x"] :hidden ["uses" "d_x"]' "Not a part"
run partsback \
	"choose:D1;wait:0.3;click:0.19,0.843;wait:0.3;click:0.756,0.311;wait:0.3;click:0.265,0.383;click:0.711,0.731"
parts_are '["q_x" "d_x"] :hidden ["uses"]' "ticked again"
shots="$shots partspick partshide partsback"
"$bin" --model-parts mixed --forget >/dev/null
# the model table's editor: a rating and a datasheet link typed in and saved go to model-info.edn
run save \
	"place/component;type:1N4742;click:0.307,0.33;click:0.3,0.254;click:0.379,0.731;type:0.2;click:0.464,0.799;\
type:https://example.com/1n4742.pdf;click:0.739,0.767"
shots="$shots save"
if ! flat "$work/cfg/data/model-info.edn" 2>/dev/null |
	grep -qF '{"1n4742" {:I 0.2 :datasheet "https://example.com/1n4742.pdf"}}'; then
	echo "FAIL: IF = 0.2 and a datasheet typed in the model table's editor and saved are not in model-info.edn"
	cat "$work/cfg/data/model-info.edn" 2>&1 | tail -5
	exit 1
fi
# Enter in the editor's datasheet field saves it, and does not place the model too (it did: the
# Enter that ended the typing was Place's, and what was typed was lost)
placed() { grep -c "placing zener with the model 1N4742" "$work/cfg/state/vspice.log"; }
n=$(placed)
run dsenter \
	"place/component;type:1N4742;click:0.307,0.33;click:0.3,0.254;click:0.464,0.799;\
type:https://example.com/enter.pdf;key:enter"
shots="$shots dsenter"
if ! { flat "$work/cfg/data/model-info.edn" | grep -qF ':datasheet "https://example.com/enter.pdf"'; } 2>/dev/null ||
	[ "$(placed)" != "$n" ]; then
	echo \
		"FAIL: Enter in the model table's datasheet field: not saved, or the model placed ($n placings before, \
$(placed) after)"
	cat "$work/cfg/data/model-info.edn" 2>&1 | tail -3
	exit 1
fi
# typed and not saved, then Place: kept with the model placed
run dsplace \
	"place/component;type:1N4742;click:0.307,0.33;click:0.3,0.254;click:0.464,0.799;\
type:https://example.com/place.pdf;click:0.826,0.843"
shots="$shots dsplace"
if ! { flat "$work/cfg/data/model-info.edn" | grep -qF ':datasheet "https://example.com/place.pdf"'; } 2>/dev/null ||
	[ "$(placed)" != "$((n + 1))" ]; then
	echo "FAIL: a datasheet typed in the model table and then Place: not saved, or not placed"
	cat "$work/cfg/data/model-info.edn" 2>&1 | tail -3
	exit 1
fi
# a datasheet: Browse… in D1's editor starts in the schematic's folder; its PDF picked, OK and
# saved, it is kept relative to the schematic. Then Open datasheet in D1's menu opens it (with
# the program VSPICE_OPEN_WITH names: one that notes what it was given)
mkdir -p "$work/ds"
cp "$root/examples/rc_lowpass.edn" "$work/ds/g.edn"
printf '%%PDF-1.4\n' >"$work/ds/d1.pdf"
run dsbrowse "edit:D1;click:0.639,0.371;dblclick:0.29,0.294;click:0.676,0.776;file/save" "$work/ds/g.edn"
shots="$shots dsbrowse"
if ! flat "$work/ds/g.edn" | grep -qF ':attrs {"datasheet" "d1.pdf"}'; then
	echo "FAIL: the datasheet picked in D1's editor is not saved as d1.pdf"
	flat "$work/ds/g.edn" | grep -o ':ref "D1"[^}]*}'
	exit 1
fi
printf '#!/bin/sh\necho "$1" >>"%s/opened.txt"\n' "$work" >"$work/openwith.sh"
chmod +x "$work/openwith.sh"
VSPICE_OPEN_WITH="$work/openwith.sh" run dsopen "rclick:0.774,0.4;click:0.813,0.683" "$work/ds/g.edn"
shots="$shots dsopen"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$work/opened.txt" ] && break; sleep 0.1; done
if ! grep -qx "$work/ds/d1.pdf" "$work/opened.txt" 2>/dev/null; then
	echo "FAIL: Open datasheet in D1's menu did not open $work/ds/d1.pdf (got: $(cat "$work/opened.txt" 2>/dev/null))"
	exit 1
fi
# Show SPICE model in D1's menu: its card in the text window
run spicemodel "rclick:0.774,0.4;click:0.813,0.709" "$work/ds/g.edn"
shots="$shots spicemodel"
if ! grep -q "showing D1: the SPICE model 1N4148" "$work/cfg/state/vspice.log"; then
	echo "FAIL: Show SPICE model in D1's menu did not show 1N4148's model"
	grep -i "showing\|error" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# the parts in their own window: a group of models clicked there shows its model table there
# (it was a dialog of the main window, which may be behind it), with the search to type in
mkdir -p "$work/cfgp"
printf '{:parts-own-window true}\n' >"$work/cfgp/prefs.edn"
VSPICE_CONFIG_DIR="$work/cfgp" run partsmodels "place/component;in-parts:models:Diodes/Zener"
shots="$shots partsmodels partsmodels-parts"
if ! grep -q "the model table (Diodes: pick a model to place) in the parts window" "$work/cfgp/state/vspice.log"; then
	echo "FAIL: a group of models clicked in the parts window: its model table is not shown there"
	grep -i "model table\|parts" "$work/cfgp/state/vspice.log" | tail -5
	exit 1
fi
# a run that fails in the simulator: its log shown straight away (it was a message pointing to
# View › Simulator log)
if command -v ngspice >/dev/null 2>&1; then
	printf '* fails in ngspice\nV1 a 0 1\nR1 a b 1k\nD1 b 0 DX\n.model DX D(Is=1e-14 n=)\n.tran 1u 10u\n.end\n' \
		>"$work/fail.cir"
	run failed "sim/run" "$work/fail.cir"
	shots="$shots failed"
	if ! grep -q "shown: ngspice failed – log" "$work/cfg/state/vspice.log"; then
		echo "FAIL: a failed ngspice run did not show its log"
		grep -i "shown\|fail" "$work/cfg/state/vspice.log" | tail -5
		exit 1
	fi
fi
# the symbol editor in a tab of its own: the schematic's tab clicked shows the schematic again,
# the editor staying open
run symtab "symbol/new;click:0.039,0.082"
shots="$shots symtab"
if ! grep -q "tab: rc_lowpass.edn (the symbol editor stays open in its tab)" "$work/cfg/state/vspice.log"; then
	echo "FAIL: the symbol editor is not in a tab of its own beside the schematic's"
	grep -i "symbol editor\|tab:" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# two more sheets opened beside one with unsaved changes (its model taken out, fitted again): each
# has its own tab, and the first, shown again and saved, has its model
# (the model is the sheet's last key: its lines, to the end, out)
sed '/^ :model /,$d' "$root/examples/demofet.datasheet.edn" >"$work/kept.datasheet.edn"
echo "}" >>"$work/kept.datasheet.edn"
run datasheets "click:0.763,0.112;model/datasheet;model/datasheet;click:0.16,0.082;file/save" "$work/kept.datasheet.edn"
shots="$shots datasheets"
if [ "$(grep -c "opened a new sheet" "$work/cfg/state/vspice.log")" != 2 ] || ! flat "$work/kept.datasheet.edn" |
	grep -q ":model {"; then
	echo "FAIL: a new datasheet sheet took the place of the one with unsaved changes"
	grep -i "datasheet" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# the datasheet model editor: a MOSFET's sheet opened in its tab, Fit clicked, then a curve
cp "$root/examples/demofet.datasheet.edn" "$work/"
run datasheet "click:0.763,0.112;click:0.089,0.211" "$work/demofet.datasheet.edn"
shots="$shots datasheet"
if ! grep -q "datasheet model editor: fitted DEMOFET, the worst curve 0\.[0-2] % RMS" "$work/cfg/state/vspice.log"; then
	echo "FAIL: the datasheet model editor did not open the sheet and fit it"
	grep -i "datasheet" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# a sheet that gives its picture's path: saved, the picture is in the file
cat >"$work/pic.datasheet.edn" <<EOS
{:vspice-datasheet 1 :device :mosfet :name "PIC"
 :curves [{:kind :ciss :points [[1 1e-9] [10 5e-10]] :image {:file "start.png" :x [100 0 900 20] :y [800 0 100 2e-9] :set [0 1 2 3]}}]}
EOS
run datasheet-picture "file/save" "$work/pic.datasheet.edn"
# (in lines of 100)
if ! grep -q "^$(base64 -w0 "$work/start.png" | cut -c1-100)$" "$work/pic.datasheet.edn"; then
	echo "FAIL: saving a datasheet's sheet did not save its picture in it"
	tail -5 "$work/log.txt"
	exit 1
fi
# a setting Vspice no longer has, in a version that already checked the files: asked to remove
# it (Apply clicked), the old file kept
cp "$work/cfg/settings.edn" "$work/settings.keep"
sed -i 's/^  :hover-readout /  :old-thing 5 ; gone\n&/' "$work/cfg/settings.edn"
run config-remove "click:0.754,0.798"
shots="$shots config-remove"
if grep -q ":old-thing" "$work/cfg/settings.edn" || ! cmp -s "$work/cfg/settings.edn" "$work/settings.keep" ||
	! grep -q ":old-thing" "$work/cfg/settings.edn.bak"; then
	echo "FAIL: a setting no longer used was not offered for removal at the start"
	diff "$work/settings.keep" "$work/cfg/settings.edn"
	exit 1
fi
# zoomed in to the largest text and out again, its letters made for each size and dropped
zooms="view/fit;wait:0.2"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do zooms="$zooms;view/zoom-in;wait:0.05"; done
run zoomed "$zooms;view/fit;wait:0.1;view/zoom-in;view/zoom-in;view/zoom-in;view/zoom-in" || {
	echo "FAIL: zooming the schematic in and out (exit $?)"
	tail -20 "$work/log.txt"
	exit 1
}
shots="$shots zoomed"
# its Start from searched (there are thousands of symbols): "opamp" typed, Use starts from the op-amp
run symsearch "symbol/new;click:0.9,0.409;type:opamp;click:0.976,0.444"
shots="$shots symsearch"
if ! grep -q "symbol editor: started from opamp" "$work/cfg/state/vspice.log"; then
	echo "FAIL: \"opamp\" typed in the symbol editor's Start from search, then Use: not started from the op-amp"
	grep -i "symbol editor" "$work/cfg/state/vspice.log" | tail -5
	exit 1
fi
# menu items picked as a click picks them: an action, a submenu item (saved in prefs.edn)
run menus "menu:View/Move the waveforms;menu:View/Theme/Oscilloscope"
shots="$shots menus"
if ! grep -q '"Oscilloscope"' "$work/cfg/prefs.edn"; then
	echo "FAIL: View › Theme › Oscilloscope did not save the theme in prefs.edn"
	tail -20 "$work/log.txt"
	exit 1
fi

# a directive typed on the schematic ("." starts it, with the "."), Enter places it, saved
cp "$root/examples/rc_lowpass.edn" "$work/dir.edn"
run directive "key:.;type:param k=2;key:enter;file/save" "$work/dir.edn"
shots="$shots directive"
if ! flat "$work/dir.edn" | grep -q '".param k=2" :directive true'; then
	echo "FAIL: \".\" then \"param k=2\" and Enter on the schematic did not place the directive .param k=2"
	grep -n "texts" -A4 "$work/dir.edn"
	exit 1
fi

# File › Update models from the library: the library's versions of the copies that differ, saved
cat >"$work/upd.edn" <<'EOS'
{:vspice-schematic 1
 :components [{:symbol "diode" :ref "D1" :value "1N4148" :at [0 0]}]
 :wires []
 :flags [{:name "0" :at [0 64]}]
 :embedded [{:name "1n4148" :from "old.lib" :text ".model 1N4148 D(IS=1e-9)"}]}
EOS
run update "menu:File/Update models from the library;file/save" "$work/upd.edn"
shots="$shots update"
if grep -q "IS=1e-9" "$work/upd.edn"; then
	echo "FAIL: File › Update models from the library did not save the library's 1N4148"
	tail -20 "$work/log.txt"
	exit 1
fi

# File › Export PDF after a run, the circuit changed since (R1): Enter exports into the results
# folder (pdf/pdf.pdf); the waveform page says the results are of the circuit before
if command -v ngspice >/dev/null 2>&1; then
	cp "$root/examples/rc_lowpass.edn" "$work/pdf.edn"
	VSPICE_CONFIG_DIR="$work/cfgpdf" VSPICE_SCALE=1 run pdf \
		"sim/run;trace:V(out);edit:R1;type:2.2k;key:enter;file/export-pdf;key:enter" "$work/pdf.edn"
	if [ "$(head -c 5 "$work/pdf/pdf.pdf" 2>/dev/null)" != "%PDF-" ]; then
		echo "FAIL: File › Export PDF wrote no PDF in the results folder"
		tail -20 "$work/log.txt"
		exit 1
	fi
	if command -v pdftotext >/dev/null 2>&1 && ! pdftotext "$work/pdf/pdf.pdf" - |
		grep -q "changed after this simulation"; then
		echo "FAIL: the PDF of a changed circuit does not say its waveforms are of the circuit before"
		exit 1
	fi
fi

# Tab saves a field and goes on to the next; a field's right-click menu copies (Name) and pastes
# (Power rating)
cp "$root/examples/rc_lowpass.edn" "$work/tabs.edn"
VSPICE_CONFIG_DIR="$work/cfgtab" VSPICE_SCALE=1 run tabs \
	"edit:R1;type:2.2k;key:tab;type:https://x.com/r.pdf;key:tab;type:5n;key:tab;rclick:0.55,0.337;click:0.57,0.380;\
rclick:0.55,0.608;click:0.57,0.677;click:0.676,0.696;file/save" \
	"$work/tabs.edn"
shots="$shots tabs"
if ! flat "$work/tabs.edn" |
	grep -q ':value "2.2k" .*:attrs {"lser" "5n" "pmax" "R1" "datasheet" "https://x.com/r.pdf"}'; then
	echo "FAIL: Tab and the fields' copy and paste: $(flat "$work/tabs.edn" | grep -o '{:symbol "res"[^}]*}')"
	tail -20 "$work/log.txt"
	exit 1
fi

# a subcircuit parameter's field emptied in the part dialog: the parameter out of the value
# (the model's default again), the others kept; its own settings (an earlier run set the UI scale)
cat >"$work/fb.edn" <<'EOS'
{:vspice-schematic 1
 :components [{:symbol "ferrite" :ref "FB1" :value "ferrite R=1k C=1p" :at [0 0]}]
 :flags [{:name "a" :at [16 16]} {:name "0" :at [16 96]}]}
EOS
# and "Show the parameters on the schematic" ticked: saved with the part
VSPICE_CONFIG_DIR="$work/cfgfb" run fbparam \
	"edit:FB1;click:0.486,0.627;key:backspace;key:backspace;click:0.39,0.432;click:0.676,0.677;file/save" "$work/fb.edn"
shots="$shots fbparam"
if ! flat "$work/fb.edn" | grep -q ':value "ferrite C=1p"'; then
	echo \
		"FAIL: an emptied parameter field did not take R=1k out of the value: $(flat "$work/fb.edn" | grep -o ':value '\
'"[^"]*"')"
	tail -20 "$work/log.txt"
	exit 1
fi
if ! flat "$work/fb.edn" | grep -q ':show-params true'; then
	echo "FAIL: \"Show the parameters on the schematic\" ticked was not saved with the part"
	tail -20 "$work/log.txt"
	exit 1
fi

# File › Open recent: fb.edn (opened above, with cfgfb) opened from it, after rc_lowpass.edn
# (the run's own): so it comes first in the list again; then the list cleared
VSPICE_CONFIG_DIR="$work/cfgfb" run recent "menu:File/Open recent/fb.edn"
shots="$shots recent"
if ! flat "$work/cfgfb/prefs.edn" | grep -q ':recent \["[^"]*/fb.edn"'; then
	echo \
		"FAIL: File › Open recent › fb.edn did not open it: $(flat "$work/cfgfb/prefs.edn" | grep -o ':recent '\
'\[[^]]*\]')"
	tail -20 "$work/log.txt"
	exit 1
fi
VSPICE_CONFIG_DIR="$work/cfgfb" run recentclear "menu:File/Open recent/Clear the list"
if ! flat "$work/cfgfb/prefs.edn" | grep -q ':recent \[\]'; then
	echo "FAIL: File › Open recent › Clear the list left $(flat "$work/cfgfb/prefs.edn" | grep -o ':recent \[[^]]*\]')"
	exit 1
fi

# Save as the name of a file that is there: a question of its own. Enter pressed again keeps the
# file; only a click on its Replace button writes over it
mkdir -p "$work/rep"
cp "$root/examples/rc_lowpass.edn" "$work/rep/a.edn"
ask="file/save-as;wait:0.2;type:there;key:enter;wait:0.3"
echo '{:vspice-schematic 1}' >"$work/rep/there.edn"
run replaceask "$ask;key:enter;key:enter;wait:0.2" "$work/rep/a.edn"
if [ "$(cat "$work/rep/there.edn")" != '{:vspice-schematic 1}' ]; then
	echo "FAIL: Save as: Enter alone replaced a file that was there"
	exit 1
fi
run replaced "$ask;click:0.64,0.577;wait:0.3" "$work/rep/a.edn"
shots="$shots replaceask replaced"
if ! grep -q ':symbol' "$work/rep/there.edn"; then
	echo "FAIL: Save as: Replace did not write the file"
	tail -20 "$work/log.txt"
	exit 1
fi

# A schematic's own symbol, saved from the symbol editor; then the block's schematic opened from
# the one that uses it
cp "$root/examples/lowpass_stage.edn" "$root/examples/lowpass_4th_order.edn" "$work/"
run block-symbol "wait:1;file/create-symbol;wait:1;file/save;wait:0.5" "$work/lowpass_stage.edn"
run block-open "wait:1;view/fit;wait:0.5;rclick:0.4,0.3;wait:0.3;click:0.44,0.64;wait:0.5" "$work/lowpass_4th_order.edn"
shots="$shots block-symbol block-open"
if ! grep -rq 'lowpass_stage.edn' "$work/cfg/data/symbols/my-symbols.edn"; then
	echo "FAIL: the symbol of a schematic was not saved"
	tail -20 "$work/log.txt"
	exit 1
fi
if [ "$(grep -c "opened .*lowpass_stage.edn" "$work/cfg/state/vspice.log")" -lt 2 ]; then
	echo "FAIL: Open its schematic did not open the block's schematic"
	tail -20 "$work/log.txt"
	exit 1
fi

# Its ports changed: saving it asks, and Update gives the symbol the new pin and takes the old one
sed 's/"out"/"vo"/' "$work/lowpass_stage.edn" >"$work/stage.tmp"
mv "$work/stage.tmp" "$work/lowpass_stage.edn"
run block-ports "wait:1;file/save;wait:0.5;key:enter;wait:0.5" "$work/lowpass_stage.edn"
shots="$shots block-ports"
if ! grep -q ':name "vo"' "$work/cfg/data/symbols/my-symbols.edn" ||
	grep -q ':name "out"' "$work/cfg/data/symbols/my-symbols.edn"; then
	echo "FAIL: the symbol did not follow the schematic's ports"
	tail -20 "$work/log.txt"
	exit 1
fi

for f in $shots; do
	if [ ! -s "$work/$f.png" ]; then
		echo "FAIL: no screenshot $f.png"
		tail -20 "$work/log.txt"
		exit 1
	fi
done
echo "GUI smoke test passed (screenshots: $work)"
