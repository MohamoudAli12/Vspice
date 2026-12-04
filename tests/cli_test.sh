#!/usr/bin/env bash
# End-to-end tests of the spicy binary from the command line: config check,
# netlists for every simulator dialect, and real ngspice and Xyce runs (skipped
# when the simulator is not installed). Uses a throw-away config folder.
#
#   tests/cli_test.sh [path/to/spicy]
set -u
bin=${1:-./spicy}
case "$bin" in /*) ;; *) bin="$PWD/$bin" ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)

work=$(mktemp -d)
# Git Bash on Windows: use the folder's Windows name (C:/...), which both bash and the
# Windows binary understand, so no path has to be converted between the two
# macOS: the folder by its real path (/var is a link to /private/var, and spicy writes the
# real one); before the Windows name below (pwd gives Git Bash's /c/... form)
work=$(cd "$work" && pwd -P)
if command -v cygpath >/dev/null 2>&1; then work=$(cygpath -m "$work"); fi
trap 'rm -rf "$work"' EXIT
export SPICY_CONFIG_DIR="$work/cfg"
cp "$root"/examples/*.edn "$work/"

fails=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check_text() { # name, text, output: the output must contain the text
	if grep -qF -- "$2" <<<"$3"; then pass "$1"; else fail "$1"; sed 's/^/     /' <<<"$3"; fi
}
check() { # name, command…, then the text the output must contain (last argument)
	local name=$1; shift
	local want=${!#}
	local out
	out=$("${@:1:$#-1}" 2>&1)
	if grep -qF -- "$want" <<<"$out"; then pass "$name"; else
		fail "$name (wanted \"$want\")"
		sed 's/^/     /' <<<"$out" | head -20
	fi
}

check "version"              "$bin" --version "spicy"
check "config check"         "$bin" --check-config "no problems"
check "ngspice netlist"      "$bin" --netlist "$work/rc_lowpass.edn" "R1 out N001 1k"
check "ngspice model card"   "$bin" --netlist "$work/rc_lowpass.edn" ".model 1N4148 D"
check "xyce netlist"         "$bin" --netlist "$work/rc_lowpass.edn" --sim xyce ".tran"
# the netlist shown and exported is the one that runs: its .print line, for the device currents
check "xyce netlist .print"  "$bin" --netlist "$work/rc_lowpass.edn" --sim xyce ".print tran format=raw V(*) I(*)"
check "vacask netlist"       "$bin" --netlist "$work/rc_lowpass.edn" --sim vacask "analysis tran1 tran"
check "fra netlist: injection" "$bin" --netlist "$work/fra_loop.edn" "VFRA1 N002 N003 SIN(0 0.01 10000 0)"
check "fra netlist: transient" "$bin" --netlist "$work/fra_loop.edn" ".tran 2e-06 0.0007 0 2e-06"
check "fra vacask injection"   "$bin" --netlist "$work/fra_loop.edn" --sim vacask 'vfra1 (n002 n003) vsource type="sine"'
sed 's/:text ".fra dec 10 10k 10Meg"/:text ".tran 1m"/' "$work/fra_loop.edn" >"$work/fra_off.edn"
check "fra part a wire without .fra" "$bin" --netlist "$work/fra_off.edn" "VFRA1 N002 N003 0"
sed 's/:text ".fra dec 10 10k 10Meg"/:text ".fra 10k"/' "$work/fra_loop.edn" >"$work/fra_bad.edn"
check "fra syntax"             "$bin" --netlist "$work/fra_bad.edn" "needs a start and a stop frequency. Correct: .fra 100 100k"
sed 's/{:symbol "fra"[^}]*}//' "$work/fra_loop.edn" >"$work/fra_nopart.edn"
check "fra needs its part"     "$bin" --netlist "$work/fra_nopart.edn" ".fra needs an FRA part in the loop"
# universal op-amps: the level and its parameters on the X line; VACASK's names in lower case,
# numbers plain, an expression with parentheses in a subcircuit kept whole
check "uopamp netlist"         "$bin" --netlist "$work/uopamp.edn" "XU1 0 N001 vp vn out1 uopamp2 Avol=1Meg GBW=10Meg Slew=500k rail=0.5"
check "uopamp subckt"          "$bin" --netlist "$work/uopamp.edn" ".subckt spicy_noise out params: white=0 corner=0"
check "uopamp vacask"          "$bin" --netlist "$work/uopamp.edn" --sim vacask "u1 (0 n001 vp vn out1) uopamp2 avol=1000000.0 gbw=10000000.0 slew=500000.0 rail=0.5"
check "vacask {expr()} in subckt" "$bin" --netlist "$work/uopamp.edn" --sim vacask "rint (int 0) spicy_r r=avol*slew/(6.283185307*gbw)/0.001"
# LTspice's universal op-amps import pin for pin (a follower: In- on the output) with their level
printf 'Version 4\nSHEET 1 880 680\nWIRE -32 -16 -32 -48\nWIRE -32 -48 32 -48\nWIRE 32 -48 32 0\nFLAG -32 16 in\nFLAG 0 -32 vp\nFLAG 0 32 vn\nFLAG 32 0 out\nSYMBOL OpAmps\\\\UniversalOpAmp2 0 0 R0\nSYMATTR InstName U1\nSYMATTR SpiceModel level.1\nSYMATTR Value2 Avol=100k GBW=1Meg\n' >"$work/uop.asc"
check "asc universal op-amp"   "$bin" --netlist "$work/uop.asc" "XU1 in out vp vn out uopamp1 Avol=100k GBW=1Meg"
sed 's/level.1/level.3a/' "$work/uop.asc" >"$work/uop3.asc"
check "asc universal level 3"  "$bin" --netlist "$work/uop3.asc" "XU1 in out vp vn out uopamp3 Avol=100k GBW=1Meg"
sed 's/level.1/level.3b/' "$work/uop.asc" >"$work/uop3b.asc"
check "asc universal level 3b" "$bin" --import-asc "$work/uop3b.asc" "$work/uop3b.edn" "U1: LTspice's universal op-amp level.3b imported as level 3 (uopamp3), without its delay"
sed 's/SYMATTR SpiceModel level.1//' "$work/uop.asc" >"$work/uop2.asc"
check "asc universal default"  "$bin" --netlist "$work/uop2.asc" "XU1 in out vp vn out uopamp2 Avol=100k GBW=1Meg"
# open loop, In- grounded: level 3 with phimargin=60 crosses 0 dB at GBW*sin(60) = 8.66 MHz with
# -120 degrees; level 2 has 117 dB at 10 Hz (VACASK: Avol*Slew = 1e13 must not overflow an integer)
cat >"$work/uop3.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "0 AC 1" :at [0 0]}
              {:symbol "uopamp3" :ref "U1" :value "uopamp3 phimargin=60" :at [320 64]}
              {:symbol "voltage" :ref "V2" :value "5" :at [-192 256]}
              {:symbol "voltage" :ref "V3" :value "5" :at [-192 448]}]
 :wires [[0 16 160 16] [160 16 160 80] [160 80 288 80] [0 96 0 128] [288 48 256 48] [256 48 256 128] [-192 352 -192 464]]
 :flags [{:name "0" :at [0 128]} {:name "0" :at [256 128]} {:name "out" :at [352 64]}
         {:name "vp" :at [320 32]} {:name "vn" :at [320 96]}
         {:name "vp" :at [-192 272]} {:name "0" :at [-192 352]} {:name "vn" :at [-192 544]}]
 :texts [{:at [0 448] :text ".ac dec 20 1 100Meg\n.meas ac g FIND db(V(out)) AT=8.66Meg\n.meas ac ph FIND ph(V(out)) AT=8.66Meg" :directive true}]}
EOS
sed 's/"uopamp3" :ref "U1" :value "uopamp3 phimargin=60"/"uopamp2" :ref "U1" :value "uopamp2"/; s/AT=8.66Meg/AT=10/g' "$work/uop3.edn" >"$work/uop2ac.edn"
# a negative dB or phase is measured as it is (not as a magnitude): the RC's corner
sed 's/:text ".ac dec 50 1k 100Meg"/:text ".ac dec 50 1k 100Meg\\n.meas ac g FIND db(V(out)) AT=159.15k\\n.meas ac ph FIND ph(V(out)) AT=159.15k"/' "$work/rc_ac.edn" >"$work/rc_meas.edn"
# level 2's output impedance: 1 A AC into the output, the inputs grounded: 22.64 ohm (27.1 dB) as
# LTspice's level.2; supplies named +v and -v (VACASK: n_pv, n_nv, and back)
cat >"$work/uozout.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "uopamp2" :ref "U1" :value "uopamp2 Avol=1Meg GBW=10Meg Slew=10Meg" :at [-96 -48]}
              {:symbol "voltage" :ref "V1" :value "5" :at [320 -112]}
              {:symbol "voltage" :ref "V2" :value "-5" :at [464 -112]}
              {:symbol "current" :ref "I1" :value "0 AC 1" :at [16 32]}]
 :wires [[-208 0 -208 -64] [-208 -64 -128 -64] [-128 -32 -208 -32] [16 32 16 -48] [16 -48 -64 -48]]
 :flags [{:name "0" :at [-208 0]} {:name "0" :at [320 -16]} {:name "0" :at [464 -16]}
         {:name "+v" :at [320 -96]} {:name "-v" :at [464 -96]} {:name "+v" :at [-96 -80]} {:name "-v" :at [-96 -16]}
         {:name "0" :at [16 112]}]
 :texts [{:at [-272 128] :text ".ac dec 20 1 100Meg\n.meas ac z FIND db(V(N001)) AT=1k" :directive true}]}
EOS
check "vacask net +v"          "$bin" --netlist "$work/uozout.edn" --sim vacask "v1 (n_pv 0) vsource dc=5"
# the ferrite bead: 1 A AC into it, so V(a) is its impedance; R=1.5k changed, the rest the defaults
# (600 ohm at 100 MHz, the peak at 200 MHz, 0.15 ohm DC)
cat >"$work/ferrite.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "current" :ref "I1" :value "DC 0 AC 1" :at [0 0]}
              {:symbol "ferrite" :ref "FB1" :value "ferrite" :at [160 -16]}
              {:symbol "current" :ref "I2" :value "DC 0 AC 1" :at [320 0]}
              {:symbol "ferrite" :ref "FB2" :value "ferrite R=1.5k" :at [480 -16]}]
 :flags [{:name "0" :at [0 0]} {:name "a" :at [0 80]} {:name "a" :at [176 0]} {:name "0" :at [176 80]}
         {:name "0" :at [320 0]} {:name "b" :at [320 80]} {:name "b" :at [496 0]} {:name "0" :at [496 80]}]
 :texts [{:at [0 200] :text ".ac dec 200 1k 3G\n.meas ac z100 FIND mag(V(a)) AT=100Meg\n.meas ac zpk MAX mag(V(a))\n.meas ac zdc FIND mag(V(a)) AT=1k\n.meas ac zpkb MAX mag(V(b))\n.meas ac ii1 FIND mag(I(I1)) AT=100Meg\n.meas ac ifb1 FIND mag(I(FB1)) AT=100Meg" :directive true}]}
EOS
# a current source's current: from a 0 V source at P (ngspice gives @i1[current] only for DC and
# the time domain, Xyce none), so I(I1) is 1 A in .ac on every simulator
check "current source: sense"  "$bin" --netlist "$work/ferrite.edn" "vsns_i1_p 0 i1_p 0"
check "ferrite: subckt call"   "$bin" --netlist "$work/ferrite.edn" "XFB1 fb1_a fb1_b ferrite"
check "ferrite: parameters"    "$bin" --netlist "$work/ferrite.edn" "XFB2 fb2_a fb2_b ferrite R=1.5k"
check "ferrite: vacask"        "$bin" --netlist "$work/ferrite.edn" --sim vacask "fb2 (fb2_a 0) ferrite r=1500.0"
# the schematic writes FB2's value as "ferrite" unless it shows its parameters: a part's
# choice, saved with it; the netlist has them either way
check "show-params: off"       "$bin" --get "$work/ferrite.edn" FB2 ':show-params false'
check "show-params: set"       "$bin" --set "$work/ferrite.edn" FB2.show-params=true ':changed ["FB2.show-params=true"]'
check "show-params: saved"     cat "$work/ferrite.edn" ':value "ferrite R=1.5k" :at [480 -16] :show-params true'
check "show-params: netlist"   "$bin" --netlist "$work/ferrite.edn" "XFB2 fb2_a fb2_b ferrite R=1.5k"
# F, H, W (their control the current into CP and out of CN), T, K and the 4-pin MOSFETs
# F1 (gain 2) and H1 (1k) see 1 mA: 2 V and 1 V; W1 (0.5 mA, IT=1m) off, W2 (1.5 mA) on
cat >"$work/ccsrc.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "1" :at [-320 0]}
              {:symbol "res" :ref "R1" :value "1k" :at [-224 0]}
              {:symbol "f" :ref "F1" :value "2" :at [0 0]}
              {:symbol "res" :ref "R2" :value "1k" :at [96 0]}
              {:symbol "h" :ref "H1" :value "1k" :at [304 0]}
              {:symbol "current" :ref "IC1" :value "0.5m" :at [-160 192]}
              {:symbol "csw" :ref "W1" :value "CSW" :at [0 192]}
              {:symbol "res" :ref "R3" :value "1k" :at [96 192]}
              {:symbol "current" :ref "IC2" :value "1.5m" :at [-160 320]}
              {:symbol "csw" :ref "W2" :value "CSW" :at [0 320]}
              {:symbol "res" :ref "R4" :value "1k" :at [96 320]}
              {:symbol "voltage" :ref "V5" :value "5" :at [304 192]}]
 :flags [{:name "in" :at [-320 16]}
         {:name "0" :at [-320 96]}
         {:name "in" :at [-208 16]}
         {:name "c" :at [-208 96]}
         {:name "c" :at [-48 32]}
         {:name "c2" :at [-48 80]}
         {:name "c2" :at [256 32]}
         {:name "0" :at [256 80]}
         {:name "0" :at [0 16]}
         {:name "o" :at [0 96]}
         {:name "o" :at [112 16]}
         {:name "0" :at [112 96]}
         {:name "o2" :at [304 16]}
         {:name "0" :at [304 96]}
         {:name "0" :at [-160 192]}
         {:name "k1" :at [-160 272]}
         {:name "k1" :at [-48 224]}
         {:name "0" :at [-48 272]}
         {:name "s1" :at [0 208]}
         {:name "0" :at [0 288]}
         {:name "v5" :at [112 208]}
         {:name "s1" :at [112 288]}
         {:name "0" :at [-160 320]}
         {:name "k2" :at [-160 400]}
         {:name "k2" :at [-48 352]}
         {:name "0" :at [-48 400]}
         {:name "s2" :at [0 336]}
         {:name "0" :at [0 416]}
         {:name "v5" :at [112 336]}
         {:name "s2" :at [112 416]}
         {:name "v5" :at [304 208]}
         {:name "0" :at [304 288]}]
 :texts [{:at [0 448] :text ".op" :directive true}]}
EOS
cat >"$work/tline.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "PULSE(0 1 0 10p 10p 10n 20n)" :at [-208 0]}
              {:symbol "res" :ref "RS" :value "50" :at [-112 -16]}
              {:symbol "tline" :ref "T1" :value "Z0=50 TD=1n" :at [0 0]}
              {:symbol "res" :ref "RL" :value "50" :at [176 0]}]
 :flags [{:name "src" :at [-208 16]}
         {:name "0" :at [-208 96]}
         {:name "src" :at [-96 0]}
         {:name "a" :at [-96 80]}
         {:name "a" :at [0 32]}
         {:name "0" :at [0 80]}
         {:name "b" :at [128 32]}
         {:name "0" :at [128 80]}
         {:name "b" :at [192 16]}
         {:name "0" :at [192 96]}]
 :texts [{:at [0 448] :text ".tran 5p 3n\n.meas tran vb0 FIND V(b) AT=0.8n\n.meas tran vb1 FIND V(b) AT=1.5n" :directive true}]}
EOS
cat >"$work/mos4.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "VDD" :value "5" :at [-304 0]}
              {:symbol "voltage" :ref "VG" :value "2" :at [-208 0]}
              {:symbol "voltage" :ref "VB" :value "-2" :at [-112 0]}
              {:symbol "res" :ref "R1" :value "1k" :at [32 -112]}
              {:symbol "nmos4" :ref "M1" :value "NB" :at [0 0]}
              {:symbol "res" :ref "R2" :value "1k" :at [224 -112]}
              {:symbol "nmos4" :ref "M2" :value "NB" :at [192 0]}]
 :flags [{:name "vdd" :at [-304 16]}
         {:name "0" :at [-304 96]}
         {:name "g" :at [-208 16]}
         {:name "0" :at [-208 96]}
         {:name "vb" :at [-112 16]}
         {:name "0" :at [-112 96]}
         {:name "vdd" :at [48 -96]}
         {:name "d1" :at [48 -16]}
         {:name "d1" :at [48 0]}
         {:name "g" :at [0 80]}
         {:name "0" :at [48 96]}
         {:name "0" :at [80 48]}
         {:name "vdd" :at [240 -96]}
         {:name "d2" :at [240 -16]}
         {:name "d2" :at [240 0]}
         {:name "g" :at [192 80]}
         {:name "0" :at [240 96]}
         {:name "vb" :at [272 48]}]
 :texts [{:at [0 448] :text ".model NB NMOS(LEVEL=1 VTO=1 KP=1m GAMMA=0.5 PHI=0.6)\n.op" :directive true}]}
EOS
cat >"$work/coupling.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "0 AC 1" :at [-112 0]}
              {:symbol "res" :ref "RS" :value "1" :at [-64 -96]}
              {:symbol "ind" :ref "L1" :value "1m" :at [0 0]}
              {:symbol "ind" :ref "L2" :value "1m" :at [96 0]}
              {:symbol "res" :ref "R1" :value "1k" :at [192 0]}
              {:symbol "coupling" :ref "K1" :value "L1 L2 0.999" :at [0 192]}]
 :flags [{:name "src" :at [-112 16]}
         {:name "0" :at [-112 96]}
         {:name "src" :at [-48 -80]}
         {:name "p" :at [-48 0]}
         {:name "p" :at [16 16]}
         {:name "0" :at [16 96]}
         {:name "s" :at [112 16]}
         {:name "0" :at [112 96]}
         {:name "s" :at [208 16]}
         {:name "0" :at [208 96]}]
 :texts [{:at [0 448] :text ".ac dec 10 1k 100k\n.meas ac vs FIND mag(V(s)) AT=10k" :directive true}]}
EOS
check "F: sense source"      "$bin" --netlist "$work/ccsrc.edn" "VF1_c c c2 0"
check "F: element"           "$bin" --netlist "$work/ccsrc.edn" "F1 0 o VF1_c 2"
check "H: element"           "$bin" --netlist "$work/ccsrc.edn" "H1 o2 0 VH1_c 1k"
check "W: element"           "$bin" --netlist "$work/ccsrc.edn" "W1 s1 0 VW1_c CSW"
check "W: model"             "$bin" --netlist "$work/ccsrc.edn" ".model CSW CSW(RON=1 ROFF=1Meg IT=1m IH=0)"
check "F: vacask"            "$bin" --netlist "$work/ccsrc.edn" --sim vacask 'f1 (f1_p f1_n) cccs ctlinst="vf1_c" gain=2'
check "W: vacask"            "$bin" --netlist "$work/ccsrc.edn" --sim vacask 'w1_c (w1_i 0) ccvs ctlinst="vw1_c" gain=1'
check "W: vacask model"      "$bin" --netlist "$work/ccsrc.edn" --sim vacask "model csw spicy_vsw ron=1 roff=1000000 vt=0.001 vh=0 vw=2e-06"
check "T: element"           "$bin" --netlist "$work/tline.edn" "T1 a 0 b 0 Z0=50 TD=1n"
check "T: vacask"            "$bin" --netlist "$work/tline.edn" --sim vacask "t1 (t1_p1 t1_n1 t1_p2 t1_n2) spicy_tl z0=50 td=1e-09"
check "M 4 pins: element"    "$bin" --netlist "$work/mos4.edn" "M2 d2 g 0 vb NB"
check "K: element"           "$bin" --netlist "$work/coupling.edn" "K1 L1 L2 0.999"
check "K: vacask"            "$bin" --netlist "$work/coupling.edn" --sim vacask 'k1 () mutual k=0.999 ind1="l1" ind2="l2"'
# three inductors: each pair (VACASK's mutual couples two)
sed 's|{:symbol "coupling" :ref "K1" :value "L1 L2 0.999" :at \[0 192\]}|{:symbol "coupling" :ref "K1" :value "L1 L2 L3 0.9" :at [0 192]}\n              {:symbol "ind" :ref "L3" :value "1m" :at [288 0]}|' "$work/coupling.edn" >"$work/coupling3.edn"
check "K: three, SPICE"      "$bin" --netlist "$work/coupling3.edn" "K1 L1 L2 L3 0.9"
check "K: three, pair 2-3"   "$bin" --netlist "$work/coupling3.edn" --sim vacask 'k1_2_3 () mutual k=0.9 ind1="l2" ind2="l3"'
# Monte Carlo: mc() … drawn by spicy into the netlist (no simulator reads LTspice's functions)
mc=$("$bin" --netlist "$work/monte_carlo.edn" 2>&1)
if printf '%s' "$mc" | grep -qi 'mc('; then fail "monte carlo: drawn"; else pass "monte carlo: drawn"; fi
check_text "monte carlo: expression"  "R1 out in {((1k)*(1+(tol)*(" "$mc"
# wc(): run -1 nominal, then bit 0 of the run for the first, bit 1 for the second
cat >"$work/wc.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "1" :at [0 0]}
              {:symbol "res" :ref "R1" :value "{wc(1k,0.1)}" :at [96 0]}
              {:symbol "res" :ref "R2" :value "{wc(1k,0.1)}" :at [192 0]}]
 :flags [{:name "a" :at [0 16]} {:name "0" :at [0 96]} {:name "a" :at [112 16]} {:name "0" :at [112 96]}
         {:name "a" :at [208 16]} {:name "0" :at [208 96]}]
 :texts [{:at [0 200] :text ".dc V1 1 2 1\n.step param run -1 3 1\n.meas dc i1 FIND I(R1) AT=1\n.meas dc i2 FIND I(R2) AT=1" :directive true}]}
EOS
check "wc: nominal"           "$bin" --netlist "$work/wc.edn" "R1 a 0 {1000}"
# the temperature: .temp of one value an option of every simulator; .step temp (and a .temp of
# several values) one run per temperature, each netlist at its own
cat >"$work/dtemp.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "1" :at [0 0]}
              {:symbol "res" :ref "R1" :value "1k" :at [96 0]}
              {:symbol "diode" :ref "D1" :value "D" :at [192 0]}]
 :flags [{:name "a" :at [0 16]} {:name "0" :at [0 96]} {:name "a" :at [112 16]} {:name "d" :at [112 96]}
         {:name "d" :at [208 0]} {:name "0" :at [208 64]}]
 :texts [{:at [0 200] :text ".dc V1 0.9 1 0.1\n.temp 125\n.meas dc vd FIND V(d) AT=1" :directive true}]}
EOS
check "temp: ngspice"          "$bin" --netlist "$work/dtemp.edn" ".options temp=125"
check "temp: xyce"             "$bin" --netlist "$work/dtemp.edn" --sim xyce ".options device temp=125"
check "temp: vacask"           "$bin" --netlist "$work/dtemp.edn" --sim vacask "options temp=125"
sed 's/\\n.temp 125/\\n.temp 85\\n.step temp list -40 125/' "$work/dtemp.edn" >"$work/dtstep.edn"
sed 's/\\n.temp 125/\\n.temp -40 125/' "$work/dtemp.edn" >"$work/dtlist.edn"
sed 's/\\n.temp 125/\\n.step temp 0 100/' "$work/dtemp.edn" >"$work/dtbad.edn"
if "$bin" --netlist "$work/dtlist.edn" 2>&1 | grep -qi "temp"; then fail "temp list: not the simulator's"; else pass "temp list: not the simulator's"; fi
check "step temp: wrong"       "$bin" --check "$work/dtbad.edn" '.step \"temp 0 100\": needs a start, a stop and an increment'
# an analysis short of what every simulator needs: an error before the run (ngspice ran
# ".ac dec 1 100Meg" and gave 4 points of nothing, Xyce refused it)
badac() { sed "s|.ac dec 200 1k 3G|$1|" "$work/ferrite.edn" >"$work/badac.edn"; }
badac '.ac dec 1 100Meg'
check "ac: no stop frequency"  "$bin" --check "$work/badac.edn" '.ac \"dec 1 100Meg\": needs the stop frequency after dec'
check "ac: same for vacask"    "$bin" --check "$work/badac.edn" --sim vacask '.ac \"dec 1 100Meg\": needs the stop frequency after dec'
badac '.ac 100 1k 1G'
check "ac: no sweep type"      "$bin" --check "$work/badac.edn" '\"100\" is not dec, oct or lin'
badac '.ac dec 10 0 1G'
check "ac: dec from 0"         "$bin" --check "$work/badac.edn" 'the start frequency 0: above 0 for a dec sweep'
badac '.ac dec 10 1G 1k'
check "ac: stop below start"   "$bin" --check "$work/badac.edn" 'the stop frequency 1k is below the start, 1G'
for ok in '.ac lin 10 0 1G' '.ac dec {n} 1k {fmax}\\n.param n=10 fmax=1G' '.ac oct 3 1 1k'; do
	badac "$ok"
	check "ac fine: $ok" "$bin" --check "$work/badac.edn" ':errors []'
done
badac '.ac dec 10 1k 1G\\n.noise V(a) I1 dec 10 1'
check "noise: no stop frequency" "$bin" --check "$work/badac.edn" '.noise \"V(a) I1 dec 10 1\": needs a source, then dec, oct or lin'
badac '.ac dec 10 1k 1G\\n.dc I1 0 5'
check "dc: no step"            "$bin" --check "$work/badac.edn" '.dc \"I1 0 5\": needs a source, a start, a stop and a step'
# DC: U1 (level 2, rail=0.5 on +-5 V) clips at -4.5 V less Rout's drop, U2 (level 1) gives -6 V
sed 's/"SIN(0 0.6 20k)"/"0.6"/; s/:text ".tran 100u"/:text ".op"/' "$work/uopamp.edn" >"$work/uopamp_op.edn"
# noise of a follower: en=10n with a 100 Hz 1/f corner, 0.1 Hz to 100 kHz: 3.184 uV in all
cat >"$work/uonoise.edn" <<'EOS'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "0 AC 1" :at [0 0]}
              {:symbol "uopamp1" :ref "U1" :value "uopamp1 en=10n enk=100" :at [320 64]}
              {:symbol "voltage" :ref "V2" :value "5" :at [-192 256]}
              {:symbol "voltage" :ref "V3" :value "5" :at [-192 448]}]
 :wires [[0 16 160 16] [160 16 160 80] [160 80 288 80] [0 96 0 128] [288 48 256 48] [256 48 256 -16]
         [256 -16 400 -16] [400 -16 400 64] [352 64 400 64] [-192 352 -192 464]]
 :flags [{:name "0" :at [0 128]} {:name "out" :at [400 64]}
         {:name "vp" :at [320 32]} {:name "vn" :at [320 96]}
         {:name "vp" :at [-192 272]} {:name "0" :at [-192 352]} {:name "vn" :at [-192 544]}]
 :texts [{:at [0 448] :text ".noise V(out) V1 dec 10 0.1 100k" :directive true}]}
EOS
check "vacask diode name"    "$bin" --netlist "$work/rc_lowpass.edn" --sim vacask "m_1n4148"
check "opamp subcircuit"     "$bin" --netlist "$work/opamp_inverting.edn" ".subckt spicy_opamp"
check "switch netlist"       "$bin" --netlist "$work/switch.edn" "S1 out 0 ctl 0 SW"
check "xyce switch model"    "$bin" --netlist "$work/switch.edn" --sim xyce "VSWITCH(RON=1 ROFF=1Meg VON="
check "xyce switch steps"    "$bin" --netlist "$work/switch.edn" --sim xyce ".options timeint erroption=1"
check "transformer netlist" "$bin" --netlist "$work/transformer.edn" "KT1 LT1_P LT1_S 0.999"
check "vacask transformer"  "$bin" --netlist "$work/transformer.edn" --sim vacask "kt1 () mutual k=0.999 ind1=\"lt1_p\" ind2=\"lt1_s\""
check "vacask switch"        "$bin" --netlist "$work/switch.edn" --sim vacask "embed \"spicy_vsw.va\""
# LTspice's SINE(… Ncycles): VACASK's sine, the same while the .tran ends when its cycles do
# (1 cycle of 100 kHz is 10 us; the .tran runs 20 us)
sed 's/:value "PULSE(0 1 0 1n 1n 5u 10u) AC 1"/:value "SINE(0 1 100k 0 0 0 1)"/' "$work/rc_lowpass.edn" >"$work/sine.edn"
# a stop time from a .param: a step for SPICE; for VACASK also a control block variable (its
# analyses do not see the circuit's parameters)
sed 's/:text ".tran 20u"/:text ".tran {ts}\\n.param ts=20u"/' "$work/rc_lowpass.edn" >"$work/tsp.edn"
check "tran stop from a param" "$bin" --netlist "$work/tsp.edn" ".tran {(ts)/1000} {ts}"
# LTspice's step 0 (LTspice picks it; ngspice refuses it): a thousandth of the stop time
sed 's/:text ".tran 20u"/:text ".tran 0 20u 0 10n startup"/' "$work/rc_lowpass.edn" >"$work/tzero.edn"
check "tran step 0"            "$bin" --netlist "$work/tzero.edn" ".tran 20n 20u 0 10n"
check "vacask tran from a param" "$bin" --netlist "$work/tsp.edn" --sim vacask "analysis tran1 tran step=(ts)/1000.0 stop=ts"
check "vacask param as var"  "$bin" --netlist "$work/tsp.edn" --sim vacask "  var ts=2e-05"
check "vacask SINE"          "$bin" --netlist "$work/sine.edn" --sim vacask 'type="sine" sinedc=0 ampl=1 freq=100000 delay=0 theta=0 tdphase=0'
check "vacask SINE cycles"   "$bin" --netlist "$work/sine.edn" --sim vacask "does not stop after Ncycles=1 (at 1e-05 s)"
sed 's/100k 0 0 0 1)/100k 0 0 0 2)/' "$work/sine.edn" >"$work/sine2.edn"
if "$bin" --netlist "$work/sine2.edn" --sim vacask 2>&1 | grep -q "does not stop"; then fail "vacask SINE cycles to the end"; else pass "vacask SINE cycles to the end"; fi

# LTspice import
cat >"$work/imp.asc" <<'EOF'
Version 4
SHEET 1 880 680
WIRE 128 96 32 96
WIRE 32 160 32 96
FLAG 32 240 0
FLAG 128 96 out
SYMBOL voltage 32 144 R0
SYMATTR InstName V1
SYMATTR Value 5
SYMBOL res 112 80 R0
SYMATTR InstName R1
SYMATTR Value 10k
TEXT 0 300 Left 2 !.op
EOF
check "asc import"           "$bin" --import-asc "$work/imp.asc" "$work/imp.edn" ""
check "asc import result"    cat "$work/imp.edn" ":symbol \"res\""
# an LTspice symbol spicy does not have (a chip): kept as a placeholder, so the run stops (it ran
# without the chip, with results that mean nothing), also once saved as .edn
sed 's/^TEXT 0 300 Left 2 !.op$/SYMBOL PowerProducts\\\\LT8648S 256 256 R0\nSYMATTR InstName U1\nTEXT 0 300 Left 2 !.op/' "$work/imp.asc" >"$work/chip.asc"
check "chip: import warning"   "$bin" --import-asc "$work/chip.asc" "$work/chip.edn" '1 × LTspice symbol "PowerProducts\LT8648S" is not in spicy'"'"'s library: kept as a placeholder'
check "chip: kept"             cat "$work/chip.edn" ':symbol "PowerProducts\\LT8648S" :ref "U1"'
check "chip: run stops"        "$bin" --run "$work/chip.asc" 'U1: unknown symbol \"PowerProducts\\LT8648S\": spicy has no symbol of that name, so the circuit cannot run with it'
check "chip: saved run stops"  "$bin" --run "$work/chip.edn" "U1: unknown symbol"
check "chip: check fails"      "$bin" --check "$work/chip.asc" ':ok false'
if "$bin" --run "$work/chip.asc" >/dev/null 2>&1; then fail "chip: run exit status"; else pass "chip: run exit status"; fi
# LTspice's Rser= Lser= Rpar= Cpar= of a SpiceLine: the part's ESR, ESL … (no simulator reads
# them); its data (mfg= pn= …) kept; what spicy has no element for left out, with a warning
cat >"$work/rser.asc" <<'EOF'
Version 4
SHEET 1 880 680
FLAG 0 96 0
FLAG 0 16 out
FLAG 80 16 out
FLAG 80 96 mid
FLAG 80 112 mid
FLAG 80 192 0
FLAG 160 16 out
FLAG 160 80 0
SYMBOL voltage 0 0 R0
SYMATTR InstName V1
SYMATTR Value 5
SYMATTR SpiceLine Rser=1k
SYMBOL ind2 64 0 R0
SYMATTR InstName L1
SYMATTR Value 10u
SYMATTR SpiceLine Ipk=12.5 Rser=1k Rpar=8040 Cpar=5.208p mfg="Wurth Elektronik" pn="7447709100"
SYMBOL res 64 96 R0
SYMATTR InstName R1
SYMATTR Value 1k
SYMBOL cap 144 16 R0
SYMATTR InstName C1
SYMATTR Value 10u
SYMATTR SpiceLine V=25 Irms=1.12 Rser=0.2 Lser=2n Rpar=1Meg Cpar=0 mfg="Vishay" pn="595D107M025R" type="Tantalum Conf Coat"
TEXT 0 300 Left 2 !.op
EOF
check "asc Rser: source"       "$bin" --netlist "$work/rser.asc" "RV1_rser out n_v1_1 1k"
check "asc Rser: inductor"     "$bin" --netlist "$work/rser.asc" "RL1_dcr n_l1_s n_l1_1 1k"
check "asc Rpar: inductor"     "$bin" --netlist "$work/rser.asc" "RL1_rpar n_l1_s mid 8040"
check "asc Cpar: inductor"     "$bin" --netlist "$work/rser.asc" "CL1_cpar n_l1_s mid 5.208p"
check "asc Rser: capacitor"    "$bin" --netlist "$work/rser.asc" "RC1_esr n_c1_s n_c1_1 0.2"
check "asc Lser: capacitor"    "$bin" --netlist "$work/rser.asc" "LC1_esl n_c1_1 n_c1_2 2n"
check "asc Rpar: capacitor"    "$bin" --netlist "$work/rser.asc" "RC1_rleak n_c1_2 0 1Meg"
check "asc Rser: vacask"       "$bin" --netlist "$work/rser.asc" --sim vacask "rc1_esr (c1_a n_c1_1) spicy_r r=0.2"
if "$bin" --netlist "$work/rser.asc" 2>&1 | grep -qiE "rser=|lser=|rpar=|cpar=|ipk=|mfg="; then fail "asc: no LTspice parameters in the netlist"; else pass "asc: no LTspice parameters in the netlist"; fi
check "asc Rser imported"      "$bin" --import-asc "$work/rser.asc" "$work/rser.edn" ""
check "asc Rser: values"       cat "$work/rser.edn" ':value "10u" :at [144 16] :attrs {"vmax" "25" "irms" "1.12" "esr" "0.2" "esl" "2n" "rleak" "1Meg" "mfg" "Vishay"'
check "asc Ipk: rating"        cat "$work/rser.edn" '"imax" "12.5" "dcr" "1k"'
sed 's/Cpar=0 mfg/Cpar=1p RLshunt=10 mfg/' "$work/rser.asc" >"$work/rser2.asc"
check "asc Cpar: capacitor"    "$bin" --import-asc "$work/rser2.asc" "$work/rser2.edn" "C1: LTspice's Cpar=1p left out (spicy has no capacitance across a capacitor)"
check "asc RLshunt"            "$bin" --import-asc "$work/rser2.asc" "$work/rser2.edn" "C1: LTspice's RLshunt=10 left out"
# an import's notes are warnings for --check, not errors (LTspice's Cpar=1p left out)
check "check: import note a warning" "$bin" --text --check "$work/rser2.asc" "warning: C1: LTspice's Cpar=1p left out"
if "$bin" --text --check "$work/rser2.asc" 2>&1 | grep -q "^error:"; then fail "check: import note not an error"; else pass "check: import note not an error"; fi
if "$bin" --import-asc "$work/rser.asc" "$work/rser.edn" 2>&1 | grep -q "left out"; then fail "asc Cpar=0: no warning"; else pass "asc Cpar=0: no warning"; fi
printf '* LTspice netlist\nV1 out 0 5 Rser=1k\nR1 out 0 1k\nC1 out 0 1u Rser=10m Lser=1n\n.op\n.end\n' >"$work/rser.cir"
check "netlist Rser: source"   "$bin" --netlist "$work/rser.cir" "RV1_rser out n_v1_1 1k"
check "netlist Lser: capacitor" "$bin" --netlist "$work/rser.cir" "LC1_esl n_c1_1 n_c1_2 1n"
# a part whose name does not start with its kind's letter (LTspice's "Loadstep", a current source):
# the letter in front in a SPICE netlist ("Loadstep" was an inductor); for VACASK only a name that
# is one of its keywords ("load …" loads a device file); I(Loadstep) and I(Load) still found
cat >"$work/lname.asc" <<'EOF'
Version 4
SHEET 1 880 680
FLAG 0 16 out
FLAG 0 96 0
FLAG 80 16 out
FLAG 80 96 0
FLAG 160 0 out
FLAG 160 80 0
SYMBOL voltage 0 0 R0
SYMATTR InstName V1
SYMATTR Value 10
SYMATTR SpiceLine Rser=1k
SYMBOL res 64 0 R0
SYMATTR InstName Load
SYMATTR Value 1k
SYMBOL current 160 0 R0
SYMATTR InstName Loadstep
SYMATTR Value PWL(0 0 1m 0 1.001m 2m)
TEXT 0 300 Left 2 !.tran 2m\n.meas tran il FIND I(Loadstep) AT=1.5m\n.meas tran ir FIND I(Load) AT=1.5m
EOF
check "name: current source"   "$bin" --netlist "$work/lname.asc" "ILoadstep loadstep_p 0 PWL(0 0 1m 0 1.001m 2m)"
check "name: resistor"         "$bin" --netlist "$work/lname.asc" "RLoad out 0 1k"
check "name: vacask keyword"   "$bin" --netlist "$work/lname.asc" --sim vacask "rload (load_a 0) spicy_r r=1000"
check "name: vacask as named"  "$bin" --netlist "$work/lname.asc" --sim vacask "loadstep (loadstep_p 0) isource"
check "name: V1 unchanged"     "$bin" --netlist "$work/lname.asc" "V1 n_v1_1 0 10"
# LTspice's .tran … startup: no simulator has it (ngspice's ramptime needs a build option); the
# DC sources ramp up from 0 over 20 us as LTspice's, an .op still sees their value
cat >"$work/startup.cir" <<'EOF'
* startup
.param Vin=12
V1 in 0 {Vin}
R1 in a 1k
C1 a 0 10n
V2 b 0 DC 5 AC 1
R2 b 0 1k
V3 p 0 PULSE(1 3 50u 1n 1n 10u 20u)
R3 p 0 1k
V4 z 0 PULSE(0 1 50u 1n 1n 10u 20u)
R5 z 0 1k
I1 0 q 2m
R4 q 0 1k
.tran 100u startup
.meas tran in10 FIND V(in) AT=10u
.meas tran in30 FIND V(in) AT=30u
.meas tran q10 FIND V(q) AT=10u
.end
EOF
check "startup: source"        "$bin" --netlist "$work/startup.cir" "V1 in 0 DC {Vin} PWL(0 0 20u {Vin})"
check "startup: AC kept"       "$bin" --netlist "$work/startup.cir" "V2 b 0 DC 5 PWL(0 0 20u 5) AC 1"
check "startup: current"       "$bin" --netlist "$work/startup.cir" "I1 i1_p q DC 2m PWL(0 0 20u 2m)"
check "startup: .tran"         "$bin" --netlist "$work/startup.cir" ".tran 100n 100u"
check "startup: PULSE kept"    "$bin" --netlist "$work/startup.cir" "V3 p 0 PULSE(1 3 50u 1n 1n 10u 20u)"
check "startup: PULSE warning" "$bin" --netlist "$work/startup.cir" "V3: LTspice's startup would ramp it up from 0 too; spicy ramps DC sources only, so this one is 1 from t = 0"
if "$bin" --netlist "$work/startup.cir" 2>&1 | grep -q "V4:"; then fail "startup: no warning for a PULSE from 0"; else pass "startup: no warning for a PULSE from 0"; fi
check "startup: vacask"        "$bin" --netlist "$work/startup.cir" --sim vacask 'v1 (in 0) vsource dc=vin type="pwl" wave=[0, 0, 2e-05, vin]'
check "startup: vacask .tran"  "$bin" --netlist "$work/startup.cir" --sim vacask "analysis tran1 tran step=1e-07 stop=0.0001 maxstep=1e-07"
sed 's/^\.tran 100u startup$/.tran 100u startup uic/' "$work/startup.cir" >"$work/startup_uic.cir"
check "startup uic: .tran"     "$bin" --netlist "$work/startup_uic.cir" ".tran 100n 100u uic"
sed 's/^\.tran 100u startup$/.tran 100u/' "$work/startup.cir" >"$work/nostartup.cir"
check "no startup: as written" "$bin" --netlist "$work/nostartup.cir" "V1 in 0 {Vin}"
# "µ" after a number (LTspice writes "1µ"): "u", which Xyce reads (it stopped at "1µ") and VACASK
# in its parameters; 1k into 0.5µ + {Cx} = 1 uF is 63.2 % of 5 V (3.161 V) after 1 ms
cat >"$work/micro.cir" <<'EOF'
* micro
.param Vin=5 Cx=0.5µ
V1 a 0 PULSE(0 {Vin} 0 1n 1n 1 2)
R1 a b 1k
C1 b 0 0.5µ
C2 b 0 {Cx}
.tran 1u 1m
.meas tran vb FIND V(b) AT=1m
.end
EOF
# PSpice forms of vendor macromodels for Xyce: E/G TABLE without "=" and with a stray bracket
# (Microchip MCP6021), a resistor's "TC a b"; 0.5 V in, 0.5 mA into 1k (the clamp at 2 V is off)
cat >"$work/pstable.cir" <<'EOF'
* pspice tables
V1 a 0 0.5
X1 a b PST
.subckt PST in out
G1 0 out TABLE {V(in)} ((0,0)(1,1m)))
R2 out 0 1k TC 1m 1u
E1 cl 0 TABLE {V(in)}
+ ((-1,-1)(1,1)(2,2))
* a clamp, off: 1.5 V below its knee
GD1 out 0 TABLE {V(cl)-2} ((-1,-1n)(0,0)(1m,1000))
.ends
.tran 1u 10u
.meas tran vb FIND V(b) AT=10u
.end
EOF
check "xyce: PSpice TABLE"     "$bin" --netlist "$work/pstable.cir" --sim xyce "BG1 0 out I={0 + 0.001*spicy_ramp((V(in))-(0),0.1) + -0.001*spicy_ramp((V(in))-(1),0.1)}"
check "xyce: TABLE on 2 lines" "$bin" --netlist "$work/pstable.cir" --sim xyce "BE1 cl 0 V={-1 + 1*spicy_ramp((V(in))-(-1),0.2) + -1*spicy_ramp((V(in))-(2),0.1)}"
check "xyce: TABLE function"   "$bin" --netlist "$work/pstable.cir" --sim xyce ".func spicy_ramp(u,e)"
check "xyce: TABLE line search" "$bin" --netlist "$work/pstable.cir" --sim xyce ".options nonlin searchmethod=1"
check "xyce: resistor TC"      "$bin" --netlist "$work/pstable.cir" --sim xyce "R2 out 0 1k TC=1m,1u"
# the same on VACASK: each table a Verilog-A module (spicy_bs.va, embedded) of the same curve;
# the resistor's tc1 and tc2
check "vacask: PSpice TABLE"   "$bin" --netlist "$work/pstable.cir" --sim vacask "I(n0,n1) <+ 0 + 0.001*spicy_ramp(u - (0), 0.1) + -0.001*spicy_ramp(u - (1), 0.1);"
check "vacask: TABLE instance" "$bin" --netlist "$work/pstable.cir" --sim vacask "g1 (0 out in) spicy_bs_pst_g1"
check "vacask: TABLE embedded" "$bin" --netlist "$work/pstable.cir" --sim vacask 'embed "spicy_bs.va" <<<FILE'
check "vacask: resistor TC a b" "$bin" --netlist "$work/pstable.cir" --sim vacask "r2 (out 0) spicy_r r=1000 tc1=0.001 tc2=1e-06"
# POLY in SPICE's term order (1, x, y, x², xy, y²) and VALUE with a subcircuit parameter;
# X1 of an imported netlist (ref "1") as x1, its nodes n1_…
cat >"$work/polyval.cir" <<'EOF'
* POLY and VALUE
V1 a 0 0.5
V2 c 0 2
X1 a c o1 o2 PV k=3
.subckt PV x y o1 o2 params: k=1
* 1 + 2x + 0y + 0x^2 + 1xy + 0y^2 = 3 (a y^2 in place of xy would give 6)
E1 o1 0 POLY(2) x 0 y 0 1 2 0 0 1 0
R0 o1 0 1k
* k x y / 1k = 3 mA into 1k
G1 0 o2 VALUE={k*V(x)*V(y)/1k}
R1 o2 0 1k
.ends
.op
.end
EOF
# SPICE functions in Verilog-A: hypot (finite at 0, where the operating point starts), atan2,
# u, limit, log (natural), log10, ^ and pi: 5 V, 927.3 mV and 1+2+1+2+9 = 15 V
cat >"$work/vafn.cir" <<'EOF'
* functions
V1 a 0 3
V2 c 0 4
B1 h 0 V=hypot(V(a),V(c))
B2 t 0 V=atan2(V(c),V(a))
B3 s 0 V=u(V(a)-1)+limit(V(c),0,2)+log(exp(1))+log10(100)+V(a)^2+pi*0
R1 h 0 1k
R2 t 0 1k
R3 s 0 1k
.op
.end
EOF
check "vacask: POLY"           "$bin" --netlist "$work/polyval.cir" --sim vacask "V(n0,n1) <+ 1 + 2*V(n2,n1) + 1*V(n2,n1)*V(n3,n1);"
check "vacask: VALUE"          "$bin" --netlist "$work/polyval.cir" --sim vacask "I(n0,n1) <+ k*V(n2)*V(n3)/1000.0;"
check "vacask: VALUE parameter" "$bin" --netlist "$work/polyval.cir" --sim vacask "g1 (0 o2 x y) spicy_bs_pv_g1 k=k"
check "vacask: instance parameter" "$bin" --netlist "$work/polyval.cir" --sim vacask '(* type="instance" *) parameter real k = 0.0;'
check "vacask: X1 named x1"    "$bin" --netlist "$work/polyval.cir" --sim vacask "x1 (n1_x n1_y n1_o1 n1_o2) pv k=3.0"
# a TI-style macromodel (Windows line ends): indented elements (Xyce skips such lines), bracketed
# POLY control pairs, F and H POLY of source currents, PWR(), subcircuits named …+ and …-, .ALIAS
printf '%s\r\n' '* TI-style macromodel' '.SUBCKT TIP 1 2 5 6 7' '  VS 1 3 DC 0' '  R1 3 0 1k' '  VT 4 0 DC 0' '  R2 4 0 1' \
	'* 2 mA (twice I(VS)) into node 2: 2 V' '  FB 0 2 POLY (2) VS VT 0 2 0' '  R3 2 0 1k' \
	'* 0.5 V(1) + 0.5 V(2) = 1.5 V' '  EGND 5 0 POLY (2) (1,0) (2,0) 0 .5 .5' '  R4 5 0 1k' \
	'* 0.2 V + 1k I(VS) = 1.2 V' '  HX 6 0 POLY (1) VS 0.2 1k' '  R5 6 0 1k' \
	'* |-9|^0.5 = 3 times V(1), through BUF+ and BUF-: 3 V' '.PARAM G={PWR(-9,0.5)}' '  EG 8 0 1 0 {G}' '  XP 8 9 BUF+' '  XN 9 7 BUF-' '  R7 7 0 1k' '.ENDS' \
	'.SUBCKT BUF+ 1 2' 'E1 2 0 1 0 1' '.ENDS' '.SUBCKT BUF- 1 2' 'E1 2 0 1 0 1' '.ENDS' '' '.ALIAS TIPA TIP SUBCKT' >"$work/tip.mod"
cat >"$work/tip.cir" <<'EOF'
* TI-style model
.include tip.mod
V1 a 0 1
XU1 a b c d e TIPA
.op
.end
EOF
check "xyce: include inlined"  "$bin" --netlist "$work/tip.cir" --sim xyce "* from $work/tip.mod"
check "xyce: indented lines"   "$bin" --netlist "$work/tip.cir" --sim xyce "R1 3 0 1k"
check "xyce: POLY pairs"       "$bin" --netlist "$work/tip.cir" --sim xyce "EGND 5 0 POLY(2) 1 0 2 0 0 .5 .5"
check "xyce: PWR()"           "$bin" --netlist "$work/tip.cir" --sim xyce ".PARAM G={pow(abs(-9),0.5)}"
check "xyce: .ALIAS"           "$bin" --netlist "$work/tip.cir" --sim xyce "XTIPA 1 2 5 6 7 TIP"
check "ngspice: .ALIAS"        "$bin" --netlist "$work/tip.cir" ".subckt TIPA 1 2 5 6 7"
check "vacask: .ALIAS"         "$bin" --netlist "$work/tip.cir" --sim vacask "subckt tipa (1 2 5 6 7)"
check "vacask: F POLY"         "$bin" --netlist "$work/tip.cir" --sim vacask 'fb_1 (0 2) cccs ctlinst="vs" gain=2'
check "vacask: H POLY"         "$bin" --netlist "$work/tip.cir" --sim vacask 'hx_1 (hx_1 0) ccvs ctlinst="vs" gain=1000'
check "vacask: PWR()"          "$bin" --netlist "$work/tip.cir" --sim vacask "parameters g=pow(abs(-9.0),0.5)"
check "vacask: names with +"   "$bin" --netlist "$work/tip.cir" --sim vacask "subckt bufp (1 2)"
check "vacask: names with -"   "$bin" --netlist "$work/tip.cir" --sim vacask "subckt buf_ (1 2)"
check "µ value: xyce"          "$bin" --netlist "$work/micro.cir" --sim xyce "C1 b 0 0.5u"
check "µ .param: xyce"         "$bin" --netlist "$work/micro.cir" --sim xyce ".param Vin=5 Cx=0.5u"
check "µ .param: vacask"       "$bin" --netlist "$work/micro.cir" --sim vacask "parameters vin=5.0 cx=5e-07"
if "$bin" --netlist "$work/micro.cir" --sim xyce 2>&1 | grep -q "µ"; then fail "µ: none left for xyce"; else pass "µ: none left for xyce"; fi
# a parameter or expression as a source's value: VACASK's dc= (it stopped at "{Vin}"); names in
# lower case, as VACASK's are case-sensitive and SPICE's are not
cat >"$work/vin.cir" <<'EOF'
* vin
.param Vin=12
V1 a 0 {Vin}
R1 a 0 1k
V2 d 0 {Vin / 2} AC 1
R2 d 0 1k
I1 0 e {max(Vin, 20) * 1m}
R3 e 0 1k
.op
.end
EOF
check "vacask {Vin} source"    "$bin" --netlist "$work/vin.cir" --sim vacask "v1 (a 0) vsource dc=vin"
check "vacask {expr} AC"       "$bin" --netlist "$work/vin.cir" --sim vacask "v2 (d 0) vsource dc=vin / 2.0 mag=1"
check "vacask {expr} commas"   "$bin" --netlist "$work/vin.cir" --sim vacask "isource dc=max(vin, 20.0) * 0.001"
# LTspice's PULSE with expressions: "(1-D)" does not end the PULSE( … ), "FS" is .param Fs; on
# 0.6 us after 0, for 1.35 us, every 2 us
cat >"$work/pw.cir" <<'EOF'
* pw
.param D=0.3 Fs=500k dead_time=50n
V3 a 0 PULSE(0 5 {D/FS} 1n 1n {(1-D)/Fs-dead_time} {1/Fs})
R1 a 0 1k
.tran 10n 4u
.meas tran on FIND V(a) AT=1.2u
.meas tran off FIND V(a) AT=2.3u
.end
EOF
check "vacask PULSE expressions" "$bin" --netlist "$work/pw.cir" --sim vacask "delay=d/fs rise=1e-09 fall=1e-09 width=(1.0-d)/fs-dead_time period=1.0/fs"
# LTspice's ".param Duty 0.46" (no "="; every simulator stopped at it) and units after a number
# ("5V", "100KHz": VACASK stopped at "5v"); VACASK's numbers real, as SPICE's ("1/2" is 0.5, not
# VACASK's integer 0): v(a) = 0.46 * 5 = 2.3 V, v(b) = (1/2) / Fsw * 100k = 0.5 V
cat >"$work/pareq.cir" <<'EOF'
* pareq
.param Duty 0.46
.param Vgs 5V
.param Fsw=100KHz
.param Tsw 1/Fsw
.param Half  (1/2)
V1 a 0 {Duty*Vgs}
R1 a 0 1k
V2 b 0 {Half*Tsw*1e5}
R2 b 0 1k
.op
.end
EOF
check ".param without =: spice" "$bin" --netlist "$work/pareq.cir" ".param Duty=0.46"
check ".param expr without =" "$bin" --netlist "$work/pareq.cir" ".param Tsw={1/Fsw}"
check ".param without =: vacask" "$bin" --netlist "$work/pareq.cir" --sim vacask "parameters duty=0.46"
check "vacask units: 5V"       "$bin" --netlist "$work/pareq.cir" --sim vacask "parameters vgs=5.0"
check "vacask units: KHz"      "$bin" --netlist "$work/pareq.cir" --sim vacask "parameters fsw=100000.0"
check "vacask real division"   "$bin" --netlist "$work/pareq.cir" --sim vacask "parameters half=(1.0/2.0)"

# a simulator's program set like Simulate › Simulators… does: only that path changes
mkdir -p "$work/pcfg"
# Git Bash would turn /opt/... into C:/Program Files/Git/opt/... for the Windows binary
noconv=(MSYS_NO_PATHCONV=1 "MSYS2_ARG_CONV_EXCL=*")
echo '{:schematic {:grid-style :lines}} ; mine' >"$work/pcfg/settings.edn"
check "set program"          env "${noconv[@]}" SPICY_CONFIG_DIR="$work/pcfg" "$bin" --set-program vacask /opt/x/vacask "vacask runs /opt/x/vacask"
check "set program kept"     cat "$work/pcfg/settings.edn" "; mine"
check "set program config"   env SPICY_CONFIG_DIR="$work/pcfg" "$bin" --check-config "no problems"
env "${noconv[@]}" SPICY_CONFIG_DIR="$work/pcfg" "$bin" --set-program vacask /opt/y/vacask >/dev/null
check "set program again"    cat "$work/pcfg/settings.edn" '["/opt/y/vacask" "-qp" "{netlist}"]'
mkdir -p "$work/bcfg"
echo '{:ui {:layout :waves-sideways}}' >"$work/bcfg/settings.edn"
check "config bad keyword"   env SPICY_CONFIG_DIR="$work/bcfg" "$bin" --check-config ":ui :layout :waves-sideways is not one of :waves-top"

# SPICE netlist opened as a schematic
cat >"$work/buck.cir" <<'EOF'
* buck
V1 in 0 12
S1 in sw g 0 SWM
Vg g 0 PULSE(0 1 0 1n 1n 2.2u 5u)
D1 0 sw DM
L1 sw out 18u ic=0
C1 out 0 150u ic=0
R1 out 0 8.33
.model SWM SW(Ron=0.01 Roff=1e6 Vt=0.5 Vh=0)
.model DM D(Is=1e-9 Rs=0.01)
.tran 25n 200u 0 25n uic
.end
EOF
check "netlist as schematic" "$bin" --netlist "$work/buck.cir" "S1 in sw g 0 SWM"
check "netlist directives"   "$bin" --netlist "$work/buck.cir" ".model DM D(Is=1e-9 Rs=0.01)"
check "netlist not a model"  "$bin" --import-model "$work/buck.cir" "is a circuit"
# VACASK's devices have no ic=: capacitor ICs go into the transient analysis instead
if "$bin" --netlist "$work/buck.cir" --sim vacask 2>&1 | grep -v "^ *analysis" | grep -q "ic="; then fail "vacask device ic= dropped"; else pass "vacask device ic= dropped"; fi
check "vacask cap ic on tran" "$bin" --netlist "$work/buck.cir" --sim vacask 'icmode="uic" ic={"c1_a", 0}'
check "vacask switch option" "$bin" --netlist "$work/buck.cir" --sim vacask "nr_residualcheck=0"
check "vacask switching defaults" "$bin" --netlist "$work/buck.cir" --sim vacask 'tran_method="gear" tran_itl=50 tran_redofactor=10'
sed 's/^\.end$/.options method=trap itl4=80 savecurrents\n.end/' "$work/buck.cir" >"$work/buck_opts.cir"
check "vacask .options translated" "$bin" --netlist "$work/buck_opts.cir" --sim vacask 'tran_method="trap" tran_itl=80'
check "vacask .options unknown"    "$bin" --netlist "$work/buck_opts.cir" --sim vacask "no option like savecurrents"

# SPICE models: a subcircuit imported (symbol made) and used by a part, and a .model directive
cat >"$work/fet.lib" <<'EOF'
* test MOSFET
.SUBCKT TFET 10 20 30
* TERMINALS : D G S
M1 1 20 3 3 NM L=1u W=10u
RD 10 1 0.01
RS 30 3 0.01
DSD 3 10 DB
.MODEL NM NMOS(LEVEL=1 VTO=1 KP=50u)
.MODEL DB D(IS=1n)
.ENDS
EOF
cat >"$work/fet.edn" <<'EOF'
{:spicy-schematic 1
 :components [{:symbol "voltage" :ref "V1" :value "5" :at [0 0]}
              {:symbol "res" :ref "R1" :value "1k" :at [400 0]}
              {:symbol "TFET" :ref "M1" :value "TFET" :at [352 96]}
              {:symbol "res" :ref "R2" :value "1k" :at [600 0]}
              {:symbol "diode" :ref "D1" :value "MYD" :at [600 96]}]
 :flags [{:name "in" :at [0 16]} {:name "0" :at [0 96]} {:name "in" :at [416 16]} {:name "dd" :at [416 96]}
         {:name "dd" :at [400 96]} {:name "in" :at [352 176]} {:name "0" :at [400 192]}
         {:name "in" :at [616 16]} {:name "a" :at [616 96]} {:name "0" :at [616 160]}]
 :texts [{:at [0 320] :text ".op" :directive true} {:at [0 352] :text ".model MYD D(IS=1n N=2)" :directive true}]}
EOF
# the data folder is cfg/data on Linux, the config folder itself on macOS and Windows
check "import model"         "$bin" --import-model "$work/fet.lib" "symbol   TFET"
imported="$work/cfg/data/symbols/imported.edn"
[ -f "$imported" ] || imported="$work/cfg/symbols/imported.edn"
check "imported symbol"      cat "$imported" ':like "nmos"'
check "config after import"  "$bin" --check-config "no problems"
# a MOSFET with more terminals than D G S (a thermal node): a box with all its pins, not the 3-pin symbol
cat >"$work/fet4.lib" <<'EOF'
.SUBCKT TFET4 10 20 30 40
* TERMINALS : D G S TJ
M1 10 20 30 30 NM4
R1 40 0 1
.MODEL NM4 NMOS(LEVEL=1 VTO=1 KP=50u)
.ENDS
EOF
check "import 4-pin MOSFET"  "$bin" --import-model "$work/fet4.lib" "symbol   TFET4"
check "4-pin MOSFET symbol"  cat "$imported" '{:name "tj"'
# an op-amp of MOSFETs with numbered pins: a subcircuit, not a MOSFET; the user may make it an op-amp
cat >"$work/mosamp.lib" <<'EOF'
.SUBCKT MOSAMP 1 2 3 4 5
M1 6 1 7 4 NMA
M2 8 2 7 4 NMA
M3 6 6 3 3 PMA
M4 8 6 3 3 PMA
M5 5 8 3 3 PMA
I1 7 4 10u
I2 5 4 50u
.MODEL NMA NMOS(LEVEL=1 VTO=0.7 KP=50u)
.MODEL PMA PMOS(LEVEL=1 VTO=-0.7 KP=20u)
.ENDS
EOF
check "import MOSFET op-amp" "$bin" --import-model "$work/mosamp.lib" "symbol   MOSAMP"
check "MOSFET op-amp: kind"  "$bin" --model-info MOSAMP ':kind "Subcircuit"'
check "MOSFET op-amp: set"   "$bin" --model-info MOSAMP kind=Op-amp ':kind "Op-amp"'
check "MOSFET op-amp: back"  "$bin" --model-info MOSAMP --forget ':kind "Subcircuit"'
if grep -q '"TFET4" :like' "$imported"; then fail "no 3-pin symbol for 4 ports"; else pass "no 3-pin symbol for 4 ports"; fi
# vendor pin comments: "Pin order: Drain=10, Gate=50, Source=30" and "TERMINALS D G S" without a colon
cat >"$work/pinord.lib" <<'EOF'
**Pin order:  Drain=10, Gate=50, Source=30
.SUBCKT TFETPO 10 50 30
M1 10 50 30 30 NMPO
.MODEL NMPO NMOS(LEVEL=1 VTO=1 KP=50u)
.ENDS
.SUBCKT TFETNC 10 20 30
*     TERMINALS  D  G  S
M1 10 20 30 30 NMNC
.MODEL NMNC NMOS(LEVEL=1 VTO=1 KP=50u)
.ENDS
EOF
"$bin" --import-model "$work/pinord.lib" >/dev/null 2>&1
check "pin order comment"    cat "$imported" '{:name "TFETPO" :like "nmos"'
check "terminals, no colon"  cat "$imported" '{:name "TFETNC" :like "nmos"'
# transistor pins: a bare "*  C B E" comment, a Darlington with numbered ports and its model
# outside it (roles from the circuit), "*PIN_ORDER" over lines of "* 1=E1  6=C1", a dual with
# no pin comment (each port named by the transistor terminal it meets)
cat >"$work/bjts.lib" <<'EOF'
.MODEL QT1 NPN(IS=1e-14 BF=100)
.MODEL QT2 PNP(IS=1e-14 BF=100)
.SUBCKT TQBARE 1 2 3
*              C B E
Q1 1 2 3 QT1
.ENDS
.SUBCKT TQDARL 1 2 3
Q1 1 2 4 QT1
Q2 1 4 3 QT1 2
.ENDS
*PIN_ORDER
* 1=E1    6=C1
* 2=B1    5=B2
* 3=C2    4=E2
.SUBCKT TQPO 1 2 3 4 5 6
Q1 6 2 1 QT1
Q2 3 5 4 QT2
.ENDS
.SUBCKT TQDUAL 1 2 3 4 5 6
Q1 6 2 1 QT1
R1 3 7 0.01
Q2 7 5 4 QT2
.ENDS
EOF
"$bin" --import-model "$work/bjts.lib" >/dev/null 2>&1
check "bare C B E comment"   cat "$imported" '{:name "TQBARE" :like "npn"'
check "Darlington roles"     cat "$imported" '{:name "TQDARL" :like "npn"'
check "PIN_ORDER lines"      grep -A1 '{:name "TQPO"' "$imported" '{:name "e1" :at [-32 32]} {:name "b1" :at [-32 64]} {:name "c2"'
check "dual from circuit"    grep -A1 '{:name "TQDUAL"' "$imported" '{:name "e1" :at [-32 32]} {:name "b1" :at [-32 64]} {:name "c2"'
# a faulty vendor library: reported, imported only with --repair or --as-is, the file unchanged
cat >"$work/faulty.lib" <<'EOF'
*SRC=QF1;QF1;BJTs NPN; Si; 40V
.MODEL QF1 NPN (IS=1e-14 BF=100 NE 1.5 TR=1u
+ CJE=1p  +NR=1.1 TR=2n
; a comment line
+ VAF=50; old value 60
Inc. BJTs
.MODEL QF1 NPN (IS=1e-14 BF=100 NE 1.5 TR=1u
+ CJE=1p  +NR=1.1 TR=2n
; a comment line
+ VAF=50; old value 60
*SRC=QF2;QF2;BJTs PNP; Si; 40V
.MODEL QF2 NPN(IS=1e-14 BF=80)
.MODEL 5401 PNP(IS=1e-14)
.MODEL DZF D(IS=1n N=1.8 BV=100 CJO=74)
.ends
.SUBCKT XF 1 2 3
Q1 1 2 3 5401
D1 3 1 DMISSING
.MODEL QXX NPN(IS=1e-15)
EOF
cp "$work/faulty.lib" "$work/faulty.orig"
check "check-model repairs"  "$bin" --check-model "$work/faulty.lib" 'Repairs spicy can make'
out=$("$bin" --check-model "$work/faulty.lib" 2>&1)
for want in 'parameters without "="' '"+" in the middle of a line' 'parameters given twice' 'model cards with an unclosed "("' \
	'comment lines between a card' '";" comments inside model cards' 'text outside .model and .subckt' 'subcircuits with no .ENDS' \
	'.ENDS outside a subcircuit' 'model names that are numbers' 'cards given twice, unchanged' 'diodes with BV but no NBV' \
	'an NPN card; its description says PNP' 'D1 uses DMISSING' 'CJO=74'; do
	if grep -qF -- "$want" <<<"$out"; then pass "check-model: $want"; else fail "check-model: $want"; fi
done
"$bin" --check-model "$work/faulty.lib" >/dev/null 2>&1; [ $? = 1 ] && pass "check-model exit 1 on faults" || fail "check-model exit 1 on faults"
check "check-model clean"    "$bin" --check-model "$work/fet.lib" "no problems found"
# LTspice models: what a simulator here cannot run, or runs wrongly, listed (mfg= and type= are
# not: ngspice reads them in its LTspice mode, Xyce and VACASK leave them out)
cat >"$work/lt.lib" <<'EOF'
.model 1N4148X D(Is=2.52n Rs=.568 N=1.752 Iave=200m Vpk=75 mfg=OnSemi type=silicon)
.model IRF530X VDMOS(Rg=3 Vto=4 Kp=6 Cgs=600p mfg=Vishay Vds=100 Ron=160m Qg=26n)
.model IDEAL D(Ron=0.1 Roff=1Meg Vfwd=0.6)
.subckt LTB in out
B1 out 0 V=uplim(V(in),1,0.1)
B2 out 0 V=buf(V(in))
.ends
.subckt OWN in out
.func buf(x) {x}
B1 out 0 V=buf(V(in))
.ends
EOF
out=$("$bin" --check-model "$work/lt.lib" 2>&1)
for want in "line 2      IRF530X            VDMOS power MOSFETs (LTspice's): ngspice and VACASK run them, Xyce does not" \
	"line 3      IDEAL              Ron, Roff, Vfwd: Xyce and VACASK simulate a plain diode" \
	"line 5      LTB                B1 uses uplim(): not in Xyce (ngspice has it)" \
	"line 6      LTB                B2 uses buf(): not in ngspice and Xyce (neither ngspice nor Xyce has it)" \
	"To check yourself (4, not changed)"; do
	if grep -qF -- "$want" <<<"$out"; then pass "check-model lt: $want"; else fail "check-model lt: $want"; sed 's/^/     /' <<<"$out"; fi
done
# a .func of the subcircuit (and only there), mfg= and type=: nothing to say
if grep -qE "OWN|1N4148X" <<<"$out"; then fail "check-model lt: nothing about OWN or 1N4148X"; sed 's/^/     /' <<<"$out"; else pass "check-model lt: nothing about OWN or 1N4148X"; fi
# not LTspice's: a .func of the file, PSpice's TABLE source, if() (ngspice's PSpice mode and Xyce have it)
cat >"$work/ltown.lib" <<'EOF'
.func buf(x) {x}
.subckt OWN2 in out
B1 out 0 V=buf(V(in))
E1 out 0 TABLE {V(in)} = (0,0) (1,1)
B2 out 0 V=if(V(in)>0.5,1,0)
.ends
EOF
check "check-model lt: .func, TABLE, if()" "$bin" --check-model "$work/ltown.lib" "no problems found"
# the same before a run: ngspice in its LTspice mode for mfg=, the ideal diode and uplim(),
# with PSpice's too when the netlist has both; buf() stops ngspice and Xyce, uplim() and
# VDMOS stop Xyce; the ideal diode is a plain one on Xyce and VACASK
ltsch() { # file, directive text
	printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "res" :ref "R1" :value "1k" :at [0 0]}]' \
		' :flags [{:name "b" :at [16 16]} {:name "0" :at [16 96]}]' " :texts [{:at [0 200] :text \"$2\" :directive true}]}" >"$1"
}
ltsch "$work/ltmfg.edn" 'V1 a 0 2\nD1 a b 1N4148X\n.include lt.lib\n.op'
ltsch "$work/ltideal.edn" 'V1 a 0 2\nD1 a b IDEALX\n.model IDEALX D(Ron=1 Roff=1Meg Vfwd=0.5)\n.op'
ltsch "$work/ltup.edn" 'V1 a 0 2\nB1 b 0 V=uplim(V(a),1,0.1)\n.op'
ltsch "$work/ltboth.edn" 'V1 a 0 2\nD1 a b 1N4148X\n.include lt.lib\nB1 c 0 V={1+0*TEMP}\nR2 c 0 1k\n.op'
ltsch "$work/ltif.edn" 'V1 a 0 2\nB1 b 0 V=if(V(a)>0.5,0.25,0)\n.op'
ltsch "$work/ltbuf.edn" 'V1 a 0 2\nB1 b 0 V=buf(V(a))\n.op'
ltsch "$work/ltvd.edn" 'V1 a 0 2\nM1 b a 0 0 IRF530X\n.include lt.lib\n.op'
check "lt mode: mfg= in an .include" "$bin" --netlist "$work/ltmfg.edn" "* LTspice models (LTspice's mfg= model parameter): spicy runs ngspice -D ngbehavior=lta"
check "lt mode: ideal diode"  "$bin" --netlist "$work/ltideal.edn" "* LTspice models (LTspice ideal diodes): spicy runs ngspice -D ngbehavior=lta"
check "lt mode: uplim()"      "$bin" --netlist "$work/ltup.edn" "* LTspice models (LTspice's uplim()): spicy runs ngspice -D ngbehavior=lta"
check "lt and pspice modes"   "$bin" --netlist "$work/ltboth.edn" "* PSpice models (TEMP in expressions) and LTspice models (LTspice's mfg= model parameter): spicy runs ngspice -D ngbehavior=ltpsa"
check "pspice mode: if()"     "$bin" --netlist "$work/ltif.edn" "* PSpice models (if()): spicy runs ngspice -D ngbehavior=psa"
check "ngspice: buf()"        "$bin" --check "$work/ltbuf.edn" 'B1: buf() is an LTspice function ngspice does not have (neither ngspice nor Xyce has it). Correct: x>0.5 ? 1 : 0'
check "xyce: uplim()"         "$bin" --check "$work/ltup.edn" --sim xyce 'B1: uplim() is an LTspice function Xyce does not have (ngspice has it)'
ltsch "$work/ltsub.edn" 'V1 a 0 2\nX1 a b LTB\n.include lt.lib\n.op'
check "xyce: uplim() in a subcircuit" "$bin" --check "$work/ltsub.edn" --sim xyce 'B1 in subcircuit LTB: uplim()'
# what the circuit does not use is not run: LTB's buf(), IRF530X, IDEAL of lt.lib
check "xyce: unused parts of a library" "$bin" --check "$work/ltmfg.edn" --sim xyce ':ok true :errors [] :warnings []'
check "ngspice: unused parts of a library" "$bin" --check "$work/ltmfg.edn" ':ok true :errors [] :warnings []'
check "xyce: VDMOS"           "$bin" --check "$work/ltvd.edn" --sim xyce 'model IRF530X: VDMOS (an LTspice power MOSFET) is not a Xyce model. Correct: run it on ngspice or VACASK'
check "xyce: ideal diode"     "$bin" --check "$work/ltideal.edn" --sim xyce 'model IDEALX: an LTspice ideal diode (Ron, Roff, Vfwd): Xyce has no ideal diode and simulates a plain diode'
check "vacask: ideal diode"   "$bin" --check "$work/ltideal.edn" --sim vacask 'model IDEALX: an LTspice ideal diode (Ron, Roff, Vfwd): VACASK has no ideal diode and simulates a plain diode'
check "vacask: B source, LTspice function" "$bin" --check "$work/ltup.edn" --sim vacask 'the function uplim() has no Verilog-A form'
check "vacask: B source"      "$bin" --netlist "$work/ltif.edn" --sim vacask "V(n0,n1) <+ spicy_if(V(n2)>0.5,0.25,0.0);"
check "vacask: B source line" "$bin" --netlist "$work/ltif.edn" --sim vacask "b1 (b 0 a) spicy_bs_top_b1"
if "$bin" --check "$work/ltideal.edn" 2>&1 | grep -q "ideal diode"; then fail "ngspice: no ideal-diode warning"; else pass "ngspice: no ideal-diode warning"; fi
# VACASK: what a device does not have is left out (mfg=, LTspice's ratings), as ngspice leaves
# it out; VACASK stopped at it ("Parameter 'vds' not found")
ltsch "$work/ltvk.edn" 'V1 a 0 10\nV2 g 0 8\nM1 a g b IRFX\nQ1 a g e QX\nR2 e 0 1k\n.model IRFX VDMOS(Vto=4 Kp=6 mfg=Vishay Vds=100 Ron=160m Qg=26n)\n.model QX NPN(Is=1e-14 Bf=200 Vceo=40 Icrating=200m mfg=NXP)\n.op'
check "vacask: VDMOS ratings left out" "$bin" --netlist "$work/ltvk.edn" --sim vacask "// IRFX: mfg, vds, ron, qg left out (not parameters of VACASK's sp_vdmos)"
check "vacask: VDMOS kept"     "$bin" --netlist "$work/ltvk.edn" --sim vacask "model irfx sp_vdmos type=1 vto=4 kp=6"
# a MOSFET symbol (its body tied to the source: "{S} {S}") with a VDMOS model: three nodes, d g s.
# VACASK's fourth node is the thermal one, held at 0 V: the source shorted to ground, a
# singular matrix ("zero pivot @ node 'v1:flow(br)'"). A P-channel soft start.
cat >"$work/softstart.edn" <<'EOF'
{:spicy-schematic 1
 :components [{:symbol "pmos" :ref "M1" :value "IRF9540" :at [-96 16] :rot 270}
              {:symbol "res" :ref "R1" :value "200k" :at [-288 96]}
              {:symbol "res" :ref "R2" :value "150k" :at [-288 -32]}
              {:symbol "cap" :ref "C1" :value "100n" :at [-192 -16]}
              {:symbol "cap" :ref "C2" :value "10n" :at [64 -16]}
              {:symbol "voltage" :ref "V1" :value "24" :at [-464 16]}
              {:symbol "res" :ref "R3" :value "48" :at [144 32]}]
 :wires [[-112 224 -464 224] [-464 224 -464 112] [-464 32 -464 -32] [-464 -32 -96 -32]
         [0 -32 80 -32] [80 -32 80 -16] [-272 224 -272 192] [-272 112 -272 64]
         [-272 -16 -272 -32] [-272 80 -176 80] [-176 48 -176 80] [-176 -16 -176 -32]
         [-176 80 -80 80] [-80 80 -80 16] [-80 80 80 80] [80 48 80 80]
         [80 -32 192 -32] [160 -32 160 48] [160 128 160 224] [160 224 -112 224]]
 :flags [{:name "0" :at [-112 224]} {:name "out" :at [192 -32]}]
 :texts [{:at [320 80] :text ".tran 10m startup" :directive true}]}
EOF
check "VDMOS symbol: 3 nodes"         "$bin" --netlist "$work/softstart.edn" "M1 out N002 N001 IRF9540"
check "vacask VDMOS symbol: 3 nodes"  "$bin" --netlist "$work/softstart.edn" --sim vacask "m1 (m1_d m1_g m1_s) irf9540"
# a plain PMOS model keeps its four nodes (the body tied to the source)
sed 's/:value "IRF9540"/:value "PX"/; s/:text ".tran 10m startup"/:text ".model PX PMOS(Vto=-2 Kp=1)\\n.tran 10m"/' "$work/softstart.edn" >"$work/pmos4.edn"
check "MOSFET symbol: body node kept" "$bin" --netlist "$work/pmos4.edn" "M1 out N002 N001 N001 PX"
# a model of the other polarity than its symbol: the simulator goes by the model (IRF540, an
# N-channel MOSFET, on the P-channel symbol: its body diode carried the load, no soft start)
sed 's/:value "IRF9540"/:value "IRF540"/' "$work/softstart.edn" >"$work/nonpmos.edn"
check "polarity: N-MOSFET on pmos"   "$bin" --text --check "$work/nonpmos.edn" "error: M1: model IRF540 is an N-channel MOSFET, but the symbol is a P-channel MOSFET"
sed 's/{:symbol "pmos" :ref "M1" :value "IRF9540"/{:symbol "pnp" :ref "Q1" :value "2N3904"/' "$work/softstart.edn" >"$work/npnpnp.edn"
check "polarity: NPN on pnp"          "$bin" --text --check "$work/npnpnp.edn" "error: Q1: model 2N3904 is an NPN transistor, but the symbol is a PNP transistor"
if "$bin" --text --check "$work/softstart.edn" 2>&1 | grep -q "the symbol is"; then fail "polarity: P-MOSFET on pmos fits"; else pass "polarity: P-MOSFET on pmos fits"; fi
if "$bin" --run "$work/nonpmos.edn" >/dev/null 2>&1; then fail "polarity: run stops"; else pass "polarity: run stops"; fi
check "vacask: BJT ratings left out" "$bin" --netlist "$work/ltvk.edn" --sim vacask "// QX: vceo, icrating, mfg left out (not parameters of VACASK's sp_bjt)"
"$bin" --import-model "$work/faulty.lib" >/dev/null 2>&1; [ $? = 1 ] && pass "import stops on faults" || fail "import stops on faults"
check "import says how"      "$bin" --import-model "$work/faulty.lib" "import it again with --repair"
check "import --repair"      "$bin" --import-model "$work/faulty.lib" --repair "repaired"
models_dir=$(dirname "$(dirname "$imported")")/models
check "repaired copy header" cat "$models_dir/faulty.lib" "* Repaired by spicy when imported from faulty.lib"
check "repaired: = added"    cat "$models_dir/faulty.lib" "NE=1.5"
check "repaired: last TR"    grep -c "TR=1u" "$models_dir/faulty.lib" "0"
check "repaired: renamed"    cat "$models_dir/faulty.lib" "Q1 1 2 3 faulty__M5401"
check "repaired: NBV"        cat "$models_dir/faulty.lib" "NBV=1"
check "repaired: .ENDS"      grep -A1 "^D1 3 1 DMISSING" "$models_dir/faulty.lib" ".ENDS"
if cmp -s "$work/faulty.lib" "$work/faulty.orig"; then pass "original unchanged"; else fail "original unchanged"; fi
check "import --as-is"       "$bin" --import-model "$work/faulty.lib" --as-is "copied to"
check "as-is copy unchanged" cat "$models_dir/faulty.lib" "NE 1.5"
"$bin" --import-model "$work/faulty.lib" --repair --as-is >/dev/null 2>&1; [ $? = 2 ] && pass "repair and as-is: usage" || fail "repair and as-is: usage"
# a card with blank and comment lines between its "+" lines is read whole
printf '%s\n' '.MODEL QBL NPN' '+ IS=1e-14' '' '* note' '+ BF=321' >"$work/blank.lib"
"$bin" --import-model "$work/blank.lib" --as-is >/dev/null 2>&1
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "npn" :ref "Q1" :value "QBL" :at [0 0]}]' \
	' :texts [{:at [0 200] :text ".op" :directive true}]}' >"$work/qbl.edn"
check "card read past blank lines" "$bin" --netlist "$work/qbl.edn" "BF=321"
# Diodes' catalogue faults: a complementary pair under one name, "TERMINALS" without "*",
# ".nodeset node value", BOLTZ/ECHARGE, an encrypted subcircuit
cat >"$work/dio2.lib" <<'EOF'
*NMOS
.SUBCKT PAIR1 10 20 30
M1 10 20 30 30 NMOS
.MODEL NMOS NMOS VTO=1 KP=0.1
.ENDS
*PMOS
.SUBCKT PAIR1 10 20 30
M1 10 20 30 30 PMOS
.MODEL PMOS PMOS VTO=-1 KP=0.1
.ENDS
.SUBCKT TERMX 10 20 30
     TERMINALS  D  G  S
M1 10 20 30 30 NM2
.MODEL NM2 NMOS VTO=1 KP=0.1
.ENDS
.SUBCKT NSET A K
.nodeset R3_N 1
R1 A R3_N 1k
R2 R3_N K 1k
.ENDS
.SUBCKT VTP A K
.PARAM Vt={BOLTZ*300.15/ECHARGE}
R1 A K {1/Vt}
.ENDS
.SUBCKT ENC1 A K
* $CDNENCSTART
* 17f62b1fb318c25603aeb85644ae98a5d179ef807807791f6459efacb9d7ffc35a73a3724
* $CDNENCEND
.ENDS
EOF
out=$("$bin" --check-model "$work/dio2.lib" 2>&1)
for want in "now PAIR1_N" "now PAIR1_P" "TERMINALS  D  G  S" "made V(node)=value" "BOLTZ and ECHARGE" "encrypted for PSpice" "ENC1               subcircuits encrypted"; do
	if grep -qF -- "$want" <<<"$out"; then pass "check-model dio2: $want"; else fail "check-model dio2: $want"; sed 's/^/     /' <<<"$out"; fi
done
"$bin" --import-model "$work/dio2.lib" --repair >/dev/null 2>&1
check "repaired: pair N"     cat "$models_dir/dio2.lib" ".SUBCKT PAIR1_N 10 20 30"
check "repaired: pair P"     cat "$models_dir/dio2.lib" ".SUBCKT PAIR1_P 10 20 30"
check "repaired: TERMINALS"  cat "$models_dir/dio2.lib" "* TERMINALS  D  G  S"
check "repaired: .nodeset"   cat "$models_dir/dio2.lib" ".nodeset V(R3_N)=1"
check "repaired: BOLTZ"      cat "$models_dir/dio2.lib" ".PARAM Vt={1.380649e-23*300.15/1.602176634e-19}"
printf '%s\n' '* enc' 'V1 a 0 1' 'X1 a 0 ENC1' '.op' '.end' >"$work/enc.cir"
check "encrypted: stops"     "$bin" --netlist "$work/enc.cir" "subcircuit ENC1 is encrypted for PSpice"
check "encrypted: vacask"    "$bin" --netlist "$work/enc.cir" --sim vacask "subcircuit enc1 is encrypted for PSpice"
# netlist fixes for vendor subcircuits: tol= on a resistor (LTspice's), a node named TEMP, OrCAD's
# $N_ nodes (ngspice), pi in a .param (ngspice), a pin named SOURCE
cat >"$work/gd.cir" <<'EOF'
* gate driver
.subckt GD VCC IN SOURCE
R6 IN $N_0002 22.2 tol=1
R7 $N_0002 TEMP 1k pwr=0.25
.param w={2*pi}
E1 SOURCE 0 VALUE { V(TEMP)*w/(2*pi) }
R8 SOURCE 0 1k
R9 TEMP 0 1k
.ends
V1 vcc 0 5
V2 in 0 1
X1 vcc in src GD
.op
.end
EOF
for sim in ngspice xyce vacask; do
	if "$bin" --netlist "$work/gd.cir" --sim $sim 2>&1 | grep -qiE "tol=|pwr="; then fail "tol= pwr= left out: $sim"; else pass "tol= pwr= left out: $sim"; fi
done
check "TEMP node renamed"    "$bin" --netlist "$work/gd.cir" "E1 SOURCE 0 VALUE { V(TEMP_n)*w/(2*pi) }"
check "pi for ngspice"       "$bin" --netlist "$work/gd.cir" ".param pi=3.141592653589793"
check "\$ nodes for ngspice"  "$bin" --netlist "$work/gd.cir" "R6 IN _N_0002 22.2"
check "\$ nodes kept for xyce" "$bin" --netlist "$work/gd.cir" --sim xyce "R6 IN \$N_0002 22.2"
# more of Diodes' forms: a port named twice, PARAMS: without a space, a default that is the
# parameter itself, braces inside an expression, M= on a MOSFET, IC= and TC= on a capacitor,
# LTspice's ilimit on a switch, .nodeset in a subcircuit
cat >"$work/drv.cir" <<'EOF'
* driver
.subckt INNER A B PARAMS:TAMB={TAMB}
R1 A B {{TAMB}*1k}
.ends
.subckt DRV VCC NC NC OUT PARAMS: TAMB=27
.nodeset V(OUT)=1
X1 VCC OUT INNER PARAMS:
C1 OUT 0 1n IC=0 TC=0,0
M1 OUT VCC 0 0 NM M=2
S1 OUT 0 VCC 0 SWX
.model NM NMOS VTO=10 KP=1u
.model SWX SW(Ron=1 Roff=1G Vt=10 Vh=0.1 ilimit=1)
.ends
V1 vcc 0 1
X1 vcc a b out DRV
Ra a 0 1k
Rb b 0 1k
R9 out 0 27k
.op
.end
EOF
check "xyce: port named twice" "$bin" --netlist "$work/drv.cir" --sim xyce "VJOIN_NC__4 NC__4 NC 0"
check "xyce: self default"    "$bin" --netlist "$work/drv.cir" --sim xyce ".subckt INNER A B PARAMS: TAMB=0"
check "xyce: caller's value"  "$bin" --netlist "$work/drv.cir" --sim xyce "X1 VCC OUT INNER PARAMS: TAMB={TAMB}"
check "vacask: port named twice" "$bin" --netlist "$work/drv.cir" --sim vacask "vjoin_nc__3 (nc__3 nc) vsource dc=0"
check "vacask: self default"  "$bin" --netlist "$work/drv.cir" --sim vacask "parameters tamb=0"
check "vacask: caller's value" "$bin" --netlist "$work/drv.cir" --sim vacask "inner tamb=tamb"
check "vacask: inner braces"  "$bin" --netlist "$work/drv.cir" --sim vacask "r=((tamb)*1000.0)"
check "vacask: M= as \$mfactor" "$bin" --netlist "$work/drv.cir" --sim vacask "nm \$mfactor=2"
check "vacask: C TC, no IC"   "$bin" --netlist "$work/drv.cir" --sim vacask "c=1e-09 tc1=0 tc2=0"
check "vacask: ilimit left out" "$bin" --netlist "$work/drv.cir" --sim vacask "ilimit left out"
check "vacask: .nodeset left out" "$bin" --netlist "$work/drv.cir" --sim vacask "left out (VACASK has no .nodeset in a subcircuit)"
# VACASK reads digits without a point or exponent as a 32-bit integer (NFS=2.3968e11 written
# 239680000000 was -838168576): no integer of ten digits or more anywhere in its netlist
cat >"$work/big.cir" <<'EOF'
* big numbers in every place a netlist has one
.param RBIG=3000000000 HALF=1/2
.subckt SUB A B PARAMS: RX=5000000000
R1 A B {RX}
.ends
R1 a 0 3000000000
R2 a 0 {RBIG*2}
R4 a 0 RMOD 3000000000
R5 a 0 3000000000 RMOD
.model RMOD RES(TC1=0)
X2 a 0 SUB PARAMS: RX=3000000000
X3 a 0 SUB PARAMS:RX=3000000000
C1 a 0 3000000000p
V1 a 0 PULSE(0 1 0 1n 1n 3000000000 6000000000)
V2 b 0 PWL(0 0 1 3000000000)
V3 c 0 DC 3000000000 AC 1
I1 c 0 SIN(0 3000000000 3000000000)
X1 a 0 SUB RX=7000000000
E1 e 0 a 0 3000000000
G1 g 0 a 0 3000000000
H1 hh 0 V3 3000000000
F1 ff 0 V3 3000000000
T1 a 0 tt 0 Z0=3000000000 TD=3000000000
W1 ww 0 V3 WBIG
.model WBIG CSW(IT=3000000000 IH=3000000000 RON=1 ROFF=3000000000)
K1 L7 L8 1
L7 k7 0 3000000000
L8 k8 0 3000000000
B1 h 0 V=V(a)*3000000000+1/2
B2 h2 0 I=V(a)>3000000000 ? 3000000000 : 0
M1 a b 0 0 NM
.model NM NMOS(LEVEL=3 VTO=1 KP=1u NFS=2.3968e11 VMAX=3000000000)
D1 a 0 DX
.model DX D(IS=1e-14 BV=3000000000)
E2 p 0 POLY(1) a 0 0 3000000000
E3 t 0 TABLE {V(a)} = (0 0) (1 3000000000)
S1 a 0 b 0 SWX
.model SWX VSWITCH(Ron=1 Roff=3000000000 Von=3000000000 Voff=0)
.tran 1n 3000000000n
.end
EOF
big=$("$bin" --netlist "$work/big.cir" --sim vacask 2>&1)
if grep -qF "nfs=239680000000.0" <<<"$big"; then pass "vacask: big numbers as reals"; else fail "vacask: big numbers as reals"; fi
bigint='(^|[^A-Za-z0-9_.])[0-9]{10,}([^0-9.eE]|$)'
if sed 's/"[^"]*"//g' <<<"$big" | grep -qE "$bigint"; then
	fail "vacask: no integer past 32 bits"
	sed 's/"[^"]*"//g' <<<"$big" | grep -nE "$bigint" | sed 's/^/     /'
else pass "vacask: no integer past 32 bits"; fi
# a resistor with a .model RES, either order: that model with r=; no PARAMS: (VACASK has none)
check_text "vacask: R model value"   "r4 (r4_a 0) rmod r=3000000000.0" "$big"
check_text "vacask: R value model"   "r5 (r5_a 0) rmod r=3000000000.0" "$big"
check_text "vacask: X PARAMS: left out" "x2 (n2_a 0) sub rx=3000000000.0" "$big"
check_text "vacask: X PARAMS:x= left out" "x3 (n3_a 0) sub rx=3000000000.0" "$big"
if grep -qi "params:" <<<"$big"; then fail "vacask: no PARAMS: anywhere"; else pass "vacask: no PARAMS: anywhere"; fi
# a part whose value is a subcircuit with its parameters: as reals (TJ=100 an integer before)
printf '%s\n' '.subckt PSUB D G S PARAMS: TJ=25' 'R1 D S {1+TJ/200}' '.ends' >"$work/psub.lib"
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "pmos" :ref "M1" :value "PSUB TJ=100" :at [0 0]}]' \
	' :flags [{:name "d" :at [48 96]} {:name "g" :at [0 16]} {:name "0" :at [48 0]}]' \
	" :texts [{:at [0 200] :text \".include $work/psub.lib\nVD d 0 -5\nVG g 0 -2\n.op\" :directive true}]}" >"$work/psub.edn"
check "vacask: a subcircuit part's parameters as reals" "$bin" --netlist "$work/psub.edn" --sim vacask "m1 (m1_d m1_g m1_s) psub tj=100.0"
# ".MODEL D ( IS=…" under its *SRC= line: named as the part; "MODEL FORMAT" without "*"
printf '%s\n' '*SRC=SBRX;;Diodes;Si;' '.MODEL  D  ( IS=75.3u RS=20.1m )' '.SUBCKT MFX 10 20 30' 'MODEL FORMAT  SPICE3' 'M1 10 20 30 30 NMX' '.MODEL NMX NMOS VTO=1' '.ENDS' >"$work/noname.lib"
check "check-model: no name"  "$bin" --check-model "$work/noname.lib" "SBRX               was .MODEL D"
check "check-model: MODEL FORMAT" "$bin" --check-model "$work/noname.lib" "MODEL FORMAT  SPICE3"
# a number with two exponents (repaired), VJ of a fitting tool's zero, a PSpice digital model,
# SIMetrix's lncosh, a second complementary pair under a used name (checked or renamed)
cat >"$work/dio3.lib" <<'EOF'
.SUBCKT RTC A B
R1 A B Rm 1k
.MODEL Rm RES (TC1=1.42E-3e-3 TC2=-1.5E-6)
.ENDS
.MODEL DZERO D (IS=1n VJ=4.441E-016)
.MODEL UG UGATE (TPLHTY=1n)
.SUBCKT SXOP A B
B1 A B V=lncosh(V(A))
.ENDS
*NMOS
.SUBCKT PR2 10 20 30
M1 10 20 30 30 NA
.MODEL NA NMOS VTO=1
.ENDS
*PMOS
.SUBCKT PR2 10 20 30
M1 10 20 30 30 PA
.MODEL PA PMOS VTO=-1
.ENDS
*NMOS
.SUBCKT PR2 10 20 30
M1 10 20 30 30 NA
.MODEL NA NMOS VTO=1.1
.ENDS
*PMOS
.SUBCKT PR2 10 20 30
M1 10 20 30 30 PA
.MODEL PA PMOS VTO=-1.1
.ENDS
EOF
out=$("$bin" --check-model "$work/dio3.lib" 2>&1)
for want in "TC1=1.42E-3e-3" "DZERO              VJ=4.441E-016" "UG                 UGATE" "SXOP               lncosh()" "now PR2_2_N" "now PR2_2_P"; do
	if grep -qF -- "$want" <<<"$out"; then pass "check-model dio3: $want"; else fail "check-model dio3: $want"; sed 's/^/     /' <<<"$out"; fi
done
"$bin" --import-model "$work/dio3.lib" --repair >/dev/null 2>&1
check "repaired: one exponent" cat "$models_dir/dio3.lib" "(TC1=1.42E-3 TC2=-1.5E-6)"
if "$bin" --import-model "$work/dio2.lib" --repair 2>&1 | grep -q "^symbol *ENC1"; then fail "no tile for an encrypted part"; else pass "no tile for an encrypted part"; fi
check "ngspice: C TC split"  "$bin" --netlist "$work/drv.cir" "C1 OUT 0 1n IC=0 tc1=0 tc2=0"
printf '%s\n' '* p' 'V1 a 0 DC 0 PULSE 0 1 0 1n 1n 5n 10n' 'R1 a 0 1k' '.tran 20n' '.end' >"$work/pulse.cir"
check "vacask: PULSE without brackets" "$bin" --netlist "$work/pulse.cir" --sim vacask 'type="pulse" val0=0 val1=1'
# TI's library forms: a byte-order mark; ";" after an X line's subcircuit; an X line split
# over "+" lines; "PARAMS: PARAMS:"; "PARAMS: T = 20N"; .PARAM without "="; a .PARAM outside
# the subcircuits; ports "+" and "-"; "$" in a name; a blank line inside a card; an encrypted
# block; DELAY() of a digital U device; a Latin-1 non-breaking space; ".IC V(n) v"
printf '\xef\xbb\xbf* TI-style test library\n' >"$work/ti3.lib"
cat >>"$work/ti3.lib" <<'EOF'
.SUBCKT TIA IN OUT
X1 IN OUT
+ TDEL PARAMS: PARAMS:  T=5
XB IN OUT TDEL ; one of the delays
XC IN OUT TDEL PARAMS: T = 20N
R1 IN OUT {RG1}
.ENDS
.PARAM RG1={1k*K1} K1=2
.SUBCKT TDEL A B PARAMS: T=1
.PARAM  pw   {T*2}
.PARAM tt={IF(T<1,1,T)}
R_R1 A B {pw} TC=60U,0
R_R2 A B {tt * 2}
.ENDS
.SUBCKT T-DASH A B
.PARAM r=1k
R1 A B {r}
.ENDS
.SUBCKT SWT A B C
S1 A B C 0 SMOD
.MODEL SMOD VSWITCH (RON=0.2)
E_TAB_TABLE2 N1 0 TABLE {V(C)} 0 0 1 {RG1}
R2 N1 0 1k
E2 N2 0 VALUE = {TABLE (V(C), 0,0, 1,1)}
R3 N2 0 1k
R4 1P5 0 1k
R4B 1P5 C 1k
C4 1P5 0 1n
.IC V(1P5) 0
M1 A B 0 0 MN L=1u W=10u
.MODEL MN NMOS LEVEL=7 VERSION=3.3 VTH0=1
.ENDS
.SUBCKT OPP + - OUT
d6 + OUT DX
VH4$TP_CCVS OUT 64 0
R64 64 0 1
E5 N5 0 VALUE {I(VH4$TP_CCVS)*2}
R5 N5 0 1k
.MODEL DX D (IS=1e-14)
.MODEL PNP8 PNP

+ BF=100
.ENDS
.SUBCKT ENC1 A B
$CDNENCSTART_ADV2
17f62b1fb318c25603aeb85644ae98a5
$CDNENCFINISH_ADV2
.ENDS
.SUBCKT DIG A B
U1 PINDLY(1,0,0) $G_DPWR $G_DGND
+ A B
+ IO_STD
+ BOOLEAN:
+   Q0 = { CASE(A, DELAY(1NS,1NS,1NS), DELAY(1NS,1NS,1NS)) }
.ENDS
EOF
printf '.SUBCKT LAT A B\nR_LAT1\xa0A B 1k\n.ENDS\n' >>"$work/ti3.lib"
out=$("$bin" --check-model "$work/ti3.lib" 2>&1)
for want in '"PARAMS:" twice' '.PARAM lines without "="' 'blank lines between' 'non-ASCII characters' '.IC V(1P5) 0' 'ENC1               subcircuits encrypted'; do
	if grep -qF -- "$want" <<<"$out"; then pass "check-model ti3: $want"; else fail "check-model ti3: $want"; sed 's/^/     /' <<<"$out"; fi
done
for not in 'defined nowhere' 'text outside' 'delay()' '17f62b1f'; do
	if grep -qF -- "$not" <<<"$out"; then fail "check-model ti3: no $not"; sed 's/^/     /' <<<"$out"; else pass "check-model ti3: no $not"; fi
done
printf '<Encrypted Library>\x01\x02\x03' >"$work/enc.lib"
check "encrypted library" "$bin" --check-model "$work/enc.lib" 'is an encrypted library ("<Encrypted Library>")'
printf '<Encrypted Library>\n\r\xc1\x8f\x91 x\x99 R1 a b\n\x05\xd6 X2 c d e\n' >"$work/enc2.lib"
check "encrypted library as a netlist" "$bin" --netlist "$work/enc2.lib" 'is an encrypted library'
if "$bin" --netlist "$work/enc2.lib" 2>&1 | grep -q "kept as a netlist line"; then fail "encrypted library not read as lines"; else pass "encrypted library not read as lines"; fi
printf '* a\r\r.MODEL DCR D (IS=1n)\r\r' >"$work/crlf.lib"
check "lines ended by CR alone" "$bin" --import-model "$work/crlf.lib" "model    DCR"
"$bin" --import-model "$work/ti3.lib" --repair >/dev/null 2>&1
printf '%s\n' '* t' 'V1 a 0 DC=1' 'X1 a b TIA' 'X2 a 0 T-DASH' 'X3 a b c SWT' 'X4 a b c OPP' 'Rc c 0 1k' 'Rb b 0 1k' '.op' '.end' >"$work/ti3.cir"
check "ngspice: R TC split"          "$bin" --netlist "$work/ti3.cir" "R_R1 A B {pw} tc1=60U tc2=0"
check "ngspice: subckt name with -"  "$bin" --netlist "$work/ti3.cir" "X2 n2_a n2_b T_DASH"
check "ngspice: VSWITCH VON VOFF"    "$bin" --netlist "$work/ti3.cir" "(RON=0.2 von=1 voff=0)"
check "ngspice: TABLE of a param"    "$bin" --netlist "$work/ti3.cir" "BE_TAB_TABLE2 N1 0 V = pwl(V(C), 0, 0, 1, {RG1})"
check "ngspice: TABLE ( closed"      "$bin" --netlist "$work/ti3.cir" "{TABLE(V(C), 0,0, 1,1)}"
check "global .PARAM in subckt"      "$bin" --netlist "$work/ti3.cir" ".PARAM RG1={1k*K1}"
check "\$ in a name kept"            "$bin" --netlist "$work/ti3.cir" 'VH4$TP_CCVS OUT 64 0'
check ".IC V(n)=v"                   "$bin" --netlist "$work/ti3.cir" ".IC V(1P5)=0"
check "xyce: DC= split"              "$bin" --netlist "$work/ti3.cir" --sim xyce "V1 a 0 DC 1"
check "xyce: TABLE of a param"       "$bin" --netlist "$work/ti3.cir" --sim xyce "TABLE {V(C)} = (0,0) (1,{RG1})"
check "ngspice: BSIM3 level 7 as 8"  "$bin" --netlist "$work/ti3.cir" ".MODEL MN NMOS LEVEL=8"
check "xyce: BSIM3 level 7 as 9"     "$bin" --netlist "$work/ti3.cir" --sim xyce ".MODEL MN NMOS LEVEL=9"
check "vacask: DC= split"            "$bin" --netlist "$work/ti3.cir" --sim vacask "v1 (a 0) vsource dc=1"
check "vacask: if() as ?:"           "$bin" --netlist "$work/ti3.cir" --sim vacask "parameters tt=((t<1.0) ? (1.0) : (t))"
check "vacask: spaces in braces"     "$bin" --netlist "$work/ti3.cir" --sim vacask "r=tt*2.0"
check "vacask: node led by a digit"  "$bin" --netlist "$work/ti3.cir" --sim vacask "r4 (n_1p5 0)"
check "vacask: .ic in a subckt"      "$bin" --netlist "$work/ti3.cir" --sim vacask "left out (VACASK has no .ic in a subcircuit)"
check "vacask: BSIM3 level 7"        "$bin" --netlist "$work/ti3.cir" --sim vacask "model mn sp_bsim3v3 type=1 vth0=1"
check "vacask: I(V) through a CCVS"  "$bin" --netlist "$work/ti3.cir" --sim vacask 'ccvs ctlinst="vh4_tp_ccvs" gain=1.0'
check "vacask: TABLE() in VALUE"     "$bin" --netlist "$work/ti3.cir" --sim vacask "spicy_ramp((V(n2)) - (0.0), 0.1)"
# a transistor's area in braces (TI's VCA824: "NPN8 {x1}"), ngspice reads only "area={x1}";
# ".PARAM ptrc1 7e-3 ; comment" (CSD87381P); a Latin-1 byte in a comment, in a netlist for Xyce
printf '%s\n' '.SUBCKT QAREA C E' '.PARAM  ptrc1  7e-3    ; temp coef' 'Q1 C C E NPN8 {x1}' 'D1 C E DM {x1}' 'D2 C E DM 2' 'R1 C E {1k*ptrc1}' '.PARAM x1=0.5' '.model NPN8 npn is=1e-15' '.model DM D is=1e-15' '.ENDS' >"$work/qarea.lib"
printf '* \xb0C\n' >>"$work/qarea.lib"
"$bin" --import-model "$work/qarea.lib" --repair >/dev/null 2>&1
printf '%s\n' '* q' 'V1 a 0 1' 'X1 a 0 QAREA' 'E1 b 0 TABLE {V(a)} = (0,0) (1,1)' 'R1 b 0 1k' '.op' '.end' >"$work/qarea.cir"
check "ngspice: braced BJT area"     "$bin" --netlist "$work/qarea.cir" "Q1 C C E NPN8 area={x1}"
check "ngspice: braced diode area"   "$bin" --netlist "$work/qarea.cir" "D1 C E DM area={x1}"
check "ngspice: diode area number"   "$bin" --netlist "$work/qarea.cir" "D2 C E DM area=2"
check ".PARAM without = and a ;"     "$bin" --netlist "$work/qarea.cir" ".PARAM ptrc1=7e-3 ; temp coef"
check "xyce: netlist with Latin-1"   "$bin" --netlist "$work/qarea.cir" --sim xyce ".options nonlin searchmethod=1"
# the building blocks of a file's parts named after the file: TI's files use D_D1,
# AND2_BASIC_GEN … for other circuits each. The part keeps its name; a model a subcircuit
# defines itself stays; a .model and a .subckt of one name (LMG3410R070) get two names; a
# subcircuit called over a "+" line and with PARAMS:
cat >"$work/blk-1.lib" <<'EOF'
.SUBCKT PARTA IN OUT
X1 IN OUT
+ HELP PARAMS: K=2
XD IN 0 D_D1
D2 OUT 0 D_D1
D3 IN 0 DOWN
.MODEL DOWN D IS=1e-14
.ENDS PARTA
.SUBCKT HELP A B PARAMS: K=1
R1 A B {K*1k}
D1 A B D_D1 2
.ENDS HELP
.SUBCKT D_D1 A K
D1 A K DLOCAL
.MODEL DLOCAL D IS=1e-15
.ENDS
.MODEL D_D1 D IS=1e-16
.MODEL DOWN D IS=1e-12
.MODEL DFREE D IS=1e-13
EOF
out=$("$bin" --import-model "$work/blk-1.lib" 2>&1)
check_text "building blocks: count" 'named 3 subcircuit(s) and model(s) used inside its parts after the file ("blk_1__<name>")' "$out"
check_text "building blocks: the part a symbol" "symbol   PARTA" "$out"
check_text "building blocks: a free model kept" "model    DFREE" "$out"
blk=$(cat "$SPICY_CONFIG_DIR/data/models/blk-1.lib" 2>/dev/null)
check_text "building blocks: subckt renamed" ".SUBCKT blk_1__HELP A B PARAMS: K=1" "$blk"
check_text "building blocks: .ENDS renamed" ".ENDS PARTA" "$blk"
check_text "building blocks: call over +" "+ blk_1__HELP PARAMS: K=2" "$blk"
check_text "building blocks: subckt of a model's name" "XD IN 0 blk_1__D_D1" "$blk"
check_text "building blocks: model of a subckt's name" "D2 OUT 0 blk_1__m_D_D1" "$blk"
check_text "building blocks: model card" ".MODEL blk_1__m_D_D1 D IS=1e-16" "$blk"
check_text "building blocks: the part's own model" "D3 IN 0 DOWN" "$blk"
check_text "building blocks: unused model kept" ".MODEL DFREE D IS=1e-13" "$blk"
check_text "building blocks: model in a subckt kept" "D1 A K DLOCAL" "$blk"
# JFETs: their own symbols, for pins named G S D and for numbered pins (from the J line)
printf '.SUBCKT TJF1 G S D\nJ1 D G S TJM\n.ENDS\n.SUBCKT TJP2 1 2 3\nJ1 1 2 3 TJP\n.ENDS\n.model TJM NJF(VTO=-2 BETA=1m)\n.model TJP PJF(VTO=-2 BETA=1m)\n' >"$work/tjf.lib"
"$bin" --import-model "$work/tjf.lib" >/dev/null 2>&1
check "JFET subcircuit: the N-JFET symbol" "$bin" --list symbols ':name "TJF1" :description "TJF1 – JFET subcircuit (tjf)" :category "Imported" :prefix "J"'
check "JFET numbered pins: the P-JFET symbol" "$bin" --list symbols ':name "TJP2" :description "TJP2 – JFET subcircuit (tjf)" :category "Imported" :prefix "J"'
# a box an earlier import made for a JFET (before spicy had the symbol) gives way to it
printf '.SUBCKT TJBOX G S D\nJ1 D G S TJBM\n.ENDS\n.model TJBM NJF(VTO=-2 BETA=1m)\n' >"$work/tjbox.lib"
box=' {:name "TJBOX" :desc "TJBOX – JFET subcircuit (tjbox)" :category "Imported" :prefix "X" :editor :text :value "TJBOX"\n  :pins [{:name "g" :at [-32 32]} {:name "s" :at [-32 64]} {:name "d" :at [128 32]} ]\n  :spice "X{ref} {g} {s} {d} {value}"\n  :vacask {:line "{ref} ({g} {s} {d}) {value}"}\n  :ref-at [104 116] :value-at [104 136]\n  :graphics [[:rect 0 0 96 96 :body] [:line -32 32 0 32] [:text 4 26 "G" :size 9] [:line -32 64 0 64] [:text 4 58 "S" :size 9] [:line 96 32 128 32] [:text 83 26 "D" :size 9]]}\n'
imp="$SPICY_CONFIG_DIR/data/symbols/imported.edn"
awk -v box="$box" 'BEGIN{gsub(/\\n/, "\n", box)} !done && /^\[/ {print; printf "%s", box; done=1; next} {print}' "$imp" >"$imp.new" && mv "$imp.new" "$imp"
"$bin" --import-model "$work/tjbox.lib" >/dev/null 2>&1
check "JFET: an old box gives way" "$bin" --list symbols ':name "TJBOX" :description "TJBOX – JFET subcircuit (tjbox)" :category "Imported" :prefix "J"'
# :ui :toolbar items that do not exist: named by the config check
mkdir -p "$work/tbcfg"
printf '{:ui {:toolbar [:open :bogus "nosuchpart" {:action "no/such" :label "X"} "res"]}}\n' >"$work/tbcfg/settings.edn"
out=$(SPICY_CONFIG_DIR="$work/tbcfg" "$bin" --check-config 2>&1)
check_text "toolbar: unknown button" "no button :bogus" "$out"
check_text "toolbar: unknown symbol" 'no symbol "nosuchpart"' "$out"
check_text "toolbar: unknown action" 'no action "no/such"' "$out"
if grep -q '"res"' <<<"$out"; then fail "toolbar: a known symbol is fine"; else pass "toolbar: a known symbol is fine"; fi
# several files in one import: each checked on its own, the symbols written once; a file
# that cannot be imported named and left out
printf '.SUBCKT MFA1 A B\nR1 A B 1k\n.ENDS\n' >"$work/mf-a.lib"
printf '.SUBCKT MFB1 A B PARAMS: CDS=1p\nC1 A B {CDS}\n.ENDS\n.SUBCKT MFB2 A B\nX1 A B MFB1 PARAMS: CDS=2p\n.ENDS\n' >"$work/mf-b.lib"
printf 'circuit\nV1 1 0 1\nR1 1 0 1k\n.op\n.end\n' >"$work/mf-c.cir"
out=$("$bin" --import-model "$work/mf-a.lib" "$work/mf-b.lib" "$work/mf-c.cir" 2>&1); rc=$?
check_text "import many: count" "2 file(s) imported (2 symbol(s)), 1 not" "$out"
check_text "import many: a file left out" "mf-c.cir: a circuit, not a model library" "$out"
[ $rc = 1 ] && pass "import many: exit 1 when one is not" || fail "import many: exit 1 when one is not"
check "import many: symbols written" "$bin" --list symbols ':name "MFB2"'
# a parameter named like a subcircuit (REF35's CDS={CDS}): not taken for a call of it
printf '.SUBCKT CDS A B\n* $CDNENCSTART\n.ENDS\n' >"$work/mf-cds.lib"
"$bin" --import-model "$work/mf-cds.lib" --as-is >/dev/null 2>&1
printf 'pcall\nV1 1 0 1\nX1 1 0 MFB2\n.op\n.end\n' >"$work/mf-use.cir"
out=$("$bin" --netlist "$work/mf-use.cir" 2>&1)
check_text "import many: building block renamed" "X1 A B mf_b__MFB1 PARAMS: CDS=2p" "$out"
if grep -qi "subckt cds" <<<"$out"; then fail "parameter name not a subcircuit"; sed 's/^/     /' <<<"$out"; else pass "parameter name not a subcircuit"; fi
# the indexes: written, read the next time, and read anew when a file changes
[ -f "$SPICY_CONFIG_DIR/state/model-index.txt" ] && pass "model index written" || fail "model index written"
[ -f "$SPICY_CONFIG_DIR/state/symbol-index.txt" ] && pass "symbol index written" || fail "symbol index written"
check "symbol from the index: its pins" "$bin" --list symbols ':name "MFA1"'
printf '.SUBCKT MFA2 A B\nR1 A B 2k\n.ENDS\n' >"$work/mf-a.lib"
"$bin" --import-model "$work/mf-a.lib" >/dev/null 2>&1
check "model index: a changed file read again" "$bin" --list models 'MFA2'
# a dual transistor whose PIN_ORDER names two pins C1 and two C2: a pin each
cat >"$work/dual.lib" <<'EOF'
*PIN_ORDER
* 1=E2    8=C2
* 2=B2    7=C2
* 3=E1    6=C1
* 4=B1    5=C1
.SUBCKT DUAL8 1 2 3 4 5 6 7 8
Q1 11 4 3 NM
Q2 12 2 1 NM
RP1 11 5 0.001
RP2 11 6 0.001
RP3 12 7 0.001
RP4 12 8 0.001
.MODEL NM NPN BF=100
.ENDS
EOF
"$bin" --import-model "$work/dual.lib" >/dev/null 2>&1
printf '%s\n' '* dual' 'V1 a 0 1' 'R1 a b 10k' 'X1 0 b 0 b c1 c1b c2 c2b DUAL8' 'R2 c1 0 1k' 'R3 c1b 0 1k' 'R4 c2 0 1k' 'R5 c2b 0 1k' '.op' '.end' >"$work/dual.cir"
# a diode parameter VACASK's diode does not have (ngspice's IBVL, a vendor's typo): left out
printf '%s\n' '.MODEL DPX D(IS=1n N=1.02 BV=63 IBV=0.2m IBVL=1u NBVL=3 VCJO=3p TRS1=4m)' >"$work/dpx.lib"
"$bin" --import-model "$work/dpx.lib" --as-is >/dev/null 2>&1
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "diode" :ref "D1" :value "DPX" :at [0 0]}]' \
	' :flags [{:name "a" :at [16 0]} {:name "0" :at [16 64]}]' \
	' :texts [{:at [0 200] :text ".op" :directive true}]}' >"$work/dpx.edn"
check "vacask: diode params left out" "$bin" --netlist "$work/dpx.edn" --sim vacask "DPX: ibvl, nbvl, vcjo left out"
check "vacask: alias kept"   "$bin" --netlist "$work/dpx.edn" --sim vacask "trs1=0.004"
# diode libraries (Diodes Inc's Zener, TVS and switching tables): a label line that reads as an
# element still leaves a library; ".SUBCKET", "µ", a non-breaking space, ").ENDS", a model after
# its .ENDS under a shared name, a copy's name, a misspelt model name
printf '%s\n' '*SRC=DZA;DI_DZA;Diodes;Zener; 5.10V  0.300W' \
	".SUBCKT DI_DZA $(printf '\xc2\xa0')1 2" '*  Terminals A C' 'D1 1 2 DF' 'DZ 3 1 DR' 'VZ 2 3 4.2' \
	'.MODEL DF D ( IS=4n RS=30 N=1.1 CJO=20p )' '.MODEL DR D ( IS=1f RS=60 N=3 ).ENDS' \
	'*SRC=DZAT;DI_DZAT;Diodes;Zener; 5.10V  0.300W' '.SUBCKT DI_DZA 1 2' 'D1 1 2 DF' 'DZ 3 1 DR' 'VZ 2 3 4.3' \
	'.MODEL DF D ( IS=4n RS=30 N=1.1 CJO=20p )' '.MODEL DR D ( IS=1f RS=60 N=3 )' '.ENDS' \
	'.SUBCKT TVA 1 2' 'D1 1 2 ZDiode' '.ENDS TVA' '.MODEL ZDiode d IS=1e-13 BV=31 IBV=1m' \
	'.SUBCKT TVB 1 2' 'D1 1 2 ZDiode' '.ENDS TVB' '.MODEL ZDiode d IS=1e-13 BV=25 IBV=1m' \
	'.SUBCKET TVC 1 2' 'D1 1 2 TVCX' 'R1 1 2 1G' '' '.model TVCQ D(IS=1p BV=29 IBV=5m)' '' \
	'Switching Diode - one element of device' '.MODEL DSW D ( IS=1n BV=250 IBV=100µ N=1 )' \
	'.SUBCKT DLK 7 1' 'L1 7 2 2n' 'D1 2 1 DSW' 'RL 1 2 5MEG' '.ENDS' >"$work/zen.lib"
out=$("$bin" --check-model "$work/zen.lib" 2>&1)
for want in '".SUBCKET" made ".SUBCKT"' 'non-ASCII characters' '.ENDS on the same line as a card' \
	"models after their subcircuit's .ENDS" 'DI_DZA             now DI_DZAT' 'D1: TVCX made TVCQ'; do
	if grep -qF -- "$want" <<<"$out"; then pass "zen.lib: $want"; else fail "zen.lib: $want"; sed 's/^/     /' <<<"$out" | head -40; fi
done
check "zen.lib: a library, not a circuit" "$bin" --import-model "$work/zen.lib" --repair "repaired"
zen="$models_dir/zen.lib"
check "repaired: µ"          cat "$zen" "IBV=100u"
check "repaired: own line"   grep -c "^\.ENDS$" "$zen" "4"
check "repaired: ZDiode in"  grep -B1 "^\.ENDS TVA" "$zen" "BV=31"

# a ";" comment line inside a subcircuit (it once crashed the import)
printf '.subckt SEMI a b\n; a comment\nR1 a b 1k\n.ends\n' > "$work/semi.lib"
check "import: ; comment line" "$bin" --import-model "$work/semi.lib" --as-is "symbol   SEMI"
# a numeric model name is renamed where an M line names its model (the 5th field), not in
# its bulk node, which has the same number here
printf '.SUBCKT NF 1 2 3\nM1 1 2 3 5 5\nR1 5 3 1\n.ENDS\n.MODEL 5 NMOS(VTO=1)\n' > "$work/numfet.lib"
"$bin" --import-model "$work/numfet.lib" --repair >/dev/null 2>&1
check "repaired: M line model" grep "^M1" "$models_dir/numfet.lib" "M1 1 2 3 5 numfet__M5"
# ports written as parameters ("D=10 G=20 S=30", Diodes' MOSFET table): the numbers are the
# ports, the names the terminals; a real parameter (used in the body) is left as it is
printf '.SUBCKT PAF D=10 G=20 S=30\nM1 10 20 30 30 NM\n.MODEL NM NMOS(VTO=1)\n.ENDS\n' > "$work/paf.lib"
check "check: ports as parameters" "$bin" --check-model "$work/paf.lib" 'ports are written "D=10 G=20 S=30"'
"$bin" --import-model "$work/paf.lib" --repair >/dev/null 2>&1
check "repaired: ports"        grep -A1 "^\.SUBCKT PAF" "$models_dir/paf.lib" "* TERMINALS: D G S"
check "repaired: port line"    grep "^\.SUBCKT PAF" "$models_dir/paf.lib" ".SUBCKT PAF 10 20 30"
check "ports as parameters: symbol" grep -A1 '{:name "PAF"' "$imported" ':like "nmos"'
printf '.SUBCKT PRR a b R=10\nR1 a b {R}\n.ENDS\n' > "$work/prr.lib"
check "real parameter kept"    "$bin" --check-model "$work/prr.lib" "no problems found"
# what is right is left as it is: "+" in an element's name (TI), parentheses in an expression
printf '.SUBCKT CLMP a b c\nGVO+ a b VALUE = {IF(V(c)>0,1,0)}\nD1 a b DVN\n.MODEL DVN D KF={PWR(10,0.5)/1E11} IS=1E-16\n.ENDS\n' > "$work/clmp.lib"
check "expressions not repaired" "$bin" --check-model "$work/clmp.lib" "no problems found"
# a dot in a file's name is not its extension: two files, two copies
printf '.SUBCKT SKA a k\nD1 a k DS\n.MODEL DS D(IS=1n)\n.ENDS\n' > "$work/Sk (Less than .5A).spice.txt"
printf '.SUBCKT SKB a k\nD1 a k DS\n.MODEL DS D(IS=2n)\n.ENDS\n' > "$work/Sk (.5A and Above).spice.txt"
check "import name with a dot" "$bin" --import-model "$work/Sk (Less than .5A).spice.txt" "Sk (Less than .5A).lib"
"$bin" --import-model "$work/Sk (.5A and Above).spice.txt" >/dev/null 2>&1
check "dotted names: two copies" cat "$models_dir/Sk (Less than .5A).lib" ".SUBCKT SKA"
check "dotted names: other copy" cat "$models_dir/Sk (.5A and Above).lib" ".SUBCKT SKB"
check "repaired: own model"  cat "$zen" "D1 1 2 TVCQ"
symf="$imported"
check "zener: A C pins"      grep -A1 '{:name "DI_DZA"' "$symf" ':like "diode"'
check "TVS: pins from circuit" grep '{:name "DLK"' "$symf" ':like "diode"'
# an imported model takes the place of the built-in one of the same name
printf '%s\n' '.model 2N3904 NPN(IS=1e-14 BF=123)' >"$work/my3904.lib"
"$bin" --import-model "$work/my3904.lib" >/dev/null 2>&1
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "npn" :ref "Q1" :value "2N3904" :at [0 0]}]' \
	' :texts [{:at [0 200] :text ".op" :directive true}]}' >"$work/q3904.edn"
check "imported beats built-in" "$bin" --netlist "$work/q3904.edn" "BF=123"
# VACASK: SPICE element lines in a directive, a resistor model (TC1/TC2) and a PSpice VSWITCH
# (VON < VOFF: on at low voltages) in a subcircuit, PSpice-only parameters left out
cat >"$work/vsub.lib" <<'EOF'
.SUBCKT VSUBX A B C
  RA A B RM 10
  S1 B C C 0 SMX
  D1 C 0 DX
.MODEL RM RES (TC1=1e-3 TC2=1E-6)
.MODEL SMX VSWITCH RON=.001 ROFF=100 VON=-0.5 VOFF=0.5
.MODEL DX D(IS=1n T_ABS=25 TIKF=1e-3)
.ENDS
EOF
"$bin" --import-model "$work/vsub.lib" >/dev/null 2>&1
printf '%s\n' '{:spicy-schematic 1 :components []' \
	' :texts [{:at [0 200] :text "V1 a 0 PULSE(0 1 0 1n 1n 1u 2u)\nX1 a b c VSUBX\n.tran 10n 4u" :directive true}]}' >"$work/vsub.edn"
check "vacask directive source" "$bin" --netlist "$work/vsub.edn" --sim vacask 'v1 (a 0) vsource type="pulse"'
check "vacask directive subckt" "$bin" --netlist "$work/vsub.edn" --sim vacask "x1 (a b c) vsubx"
check "vacask RES model"     "$bin" --netlist "$work/vsub.edn" --sim vacask "model rm sp_resistor tc1=0.001"
check "vacask resistor with model" "$bin" --netlist "$work/vsub.edn" --sim vacask "ra (a b) rm r=10"
check "vacask VSWITCH"       "$bin" --netlist "$work/vsub.edn" --sim vacask "model smx spicy_vsw ron=0.001 roff=100 vt=0 vh=0.5 sense=-1"
check "vacask S element"     "$bin" --netlist "$work/vsub.edn" --sim vacask "s1 (b c c 0) smx"
if "$bin" --netlist "$work/vsub.edn" --sim vacask 2>&1 | grep -qi "t_abs\|tikf"; then fail "vacask PSpice-only parameters left out"; else pass "vacask PSpice-only parameters left out"; fi
# Xyce: library cards without their indent (Xyce misreads an indented subcircuit line)
if "$bin" --netlist "$work/vsub.edn" --sim xyce 2>&1 | grep -q "^RA A B RM 10"; then pass "cards without indent"; else fail "cards without indent"; fi
# an op-amp model: a triangle, and its building blocks (called only inside it) get no symbol
cat > "$work/amp.lib" <<'EOF'
.subckt AMPX IN+ IN- VCC VEE OUT
XG IN+ IN- MID 0 GAINX
E1 OUT 0 MID 0 1
Rs VCC VEE 100k
.ends AMPX
.subckt GAINX A B Y COM
E1 Y COM A B 1e5
.ends GAINX
EOF
check "import op-amp"        "$bin" --import-model "$work/amp.lib" "symbol   AMPX"
check "op-amp symbol"        cat "$imported" ':spice "X{ref} {In+} {In-} {V+} {V-} {Out} {value}"'
if grep -q '"GAINX"' "$imported"; then fail "no symbol for a building block"; else pass "no symbol for a building block"; fi
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "AMPX" :ref "U1" :value "AMPX" :at [0 0]}]' \
	' :texts [{:at [0 200] :text ".op" :directive true}]}' >"$work/ampx.edn"
check "building block in netlist" "$bin" --netlist "$work/ampx.edn" ".subckt amp__GAINX"
check "subckt instance"      "$bin" --netlist "$work/fet.edn" "XM1 m1_d m1_g m1_s TFET"
check "subckt card"          "$bin" --netlist "$work/fet.edn" ".SUBCKT TFET"
check ".model directive"     "$bin" --netlist "$work/fet.edn" ".model MYD D(IS=1n N=2)"
check "vacask subckt"        "$bin" --netlist "$work/fet.edn" --sim vacask "subckt tfet (10 20 30)"
check "vacask instance"      "$bin" --netlist "$work/fet.edn" --sim vacask "m1 (m1_d m1_g m1_s) tfet"
# sharing: the copies saved in the schematic let a spicy without the imported model run it
check "embed"                "$bin" --embed "$work/fet.edn" "symbol   TFET"
mkdir -p "$work/other"
cp "$work/fet.edn" "$work/other/"
check "shared file netlist"  env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --netlist "$work/other/fet.edn" ".SUBCKT TFET"
check "shared file instance" env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --netlist "$work/other/fet.edn" "XM1 m1_d m1_g m1_s TFET"
# someone with another TFET still gets the copy saved in the file, also after saving it
sed 's/KP=50u/KP=999u/' "$work/fet.lib" >"$work/other/fet.lib"
env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --import-model "$work/other/fet.lib" >/dev/null 2>&1
check "embedded copy wins"   env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --netlist "$work/other/fet.edn" "KP=50u"
env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --embed "$work/other/fet.edn" >/dev/null 2>&1
if grep -q 'KP=999u' "$work/other/fet.edn"; then fail "copy kept on save"; else pass "copy kept on save"; fi
check "copy kept, netlist"   env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --netlist "$work/other/fet.edn" "KP=50u"
# ... and is told it differs, and can choose the library's version
check "embed: differs"       env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --embed "$work/other/fet.edn" "differs  tfet: the library here has another version"
check "embed --update"       env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --embed "$work/other/fet.edn" --update "updated  tfet (the library's version)"
check "updated copy, netlist" env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --netlist "$work/other/fet.edn" "KP=999u"
if env SPICY_CONFIG_DIR="$work/othercfg" "$bin" --embed "$work/other/fet.edn" 2>&1 | grep -q "differs"; then fail "updated: no longer differs"; else pass "updated: no longer differs"; fi
check "embed: unknown option" "$bin" --embed "$work/fet.edn" --updat "unknown option --updat"
# spicy's own models are saved too
cp "$work/rc_lowpass.edn" "$work/rc_shared.edn"
check "built-in model embedded" "$bin" --embed "$work/rc_shared.edn" "(from spicy built-in)"
# ... but a copy of one of spicy's own models gives way to this spicy's (a fix to it reaches
# files saved before), and saving refreshes it
cp "$work/uozout.edn" "$work/oldbuiltin.edn"
sed -i '$ s/}$//' "$work/oldbuiltin.edn"
cat >>"$work/oldbuiltin.edn" <<'EOS'
 :embedded [{:name "uopamp2" :from "spicy built-in" :text ".subckt uopamp2 inp inn vp vn out params: Avol=1Meg GBW=10Meg Slew=10Meg\nR1 out 0 1m\n.ends uopamp2"}]}
EOS
if "$bin" --netlist "$work/oldbuiltin.edn" 2>&1 | grep -q "R1 out 0 1m"; then fail "old built-in copy not used"; else pass "old built-in copy not used"; fi
"$bin" --embed "$work/oldbuiltin.edn" >/dev/null 2>&1
if grep -q "R1 out 0 1m" "$work/oldbuiltin.edn"; then fail "old built-in copy refreshed"; else pass "old built-in copy refreshed"; fi
# the model catalog: kinds and ratings from a vendor's *SRC line, the file's name, the model
check "models: built-in kind" "$bin" --list models Zener '{:name "1N4733" :kind "Zener" :symbol "zener" :V 5.1 :P 1'
cat >"$work/Vendor_Schottky.lib" <<'EOF'
*SRC=B5819W;DI_B5819W;Diodes;Si;  40.0V  1.00A  10.0ns   Vendor Schottky rectifier
.MODEL DI_B5819W D(IS=31u RS=0.05 BV=40)
.MODEL PLAIN1 D(IS=1n BV=30)
EOF
"$bin" --import-model "$work/Vendor_Schottky.lib" >/dev/null 2>&1
check "models: vendor ratings" "$bin" --list models Schottky '{:name "DI_B5819W" :kind "Schottky" :symbol "schottky" :V 40 :I 1 :T 1e-08 :description "Vendor Schottky rectifier"'
check "models: kind from file name" "$bin" --list models Schottky '{:name "PLAIN1" :kind "Schottky" :symbol "schottky" :V 30'
check "models: unknown kind" "$bin" --list models Diod "kinds are Rectifier"
# what the file does not state, given by the user (kept beside the libraries)
check "model-info: set"      "$bin" --model-info plain1 I=2A "desc=My Schottky" ':I 2 :description "My Schottky" :file "Vendor_Schottky.lib" :yours ["I" "desc"]'
check "model-info: listed"   "$bin" --list models Schottky ':name "PLAIN1" :kind "Schottky" :symbol "schottky" :V 30 :I 2'
if grep -rq "My Schottky" "$models_dir"; then fail "model-info: model file unchanged"; else pass "model-info: model file unchanged"; fi
check "model-info: same as file" "$bin" --model-info DI_B5819W "V=40 V" ':V 40 :I 1 :T 1e-08 :description "Vendor Schottky rectifier" :file "Vendor_Schottky.lib"}'
check "model-info: another device" "$bin" --model-info plain1 kind=NPN "can be Rectifier, Switching, Schottky"
check "a .model stays a diode" "$bin" --model-info plain1 kind=Op-amp "can be Rectifier"
check "model-info: no such rating" "$bin" --model-info plain1 R=1 "has no R rating"
check "model-info: forget"   "$bin" --model-info plain1 --forget '{:name "PLAIN1" :kind "Schottky" :symbol "schottky" :V 30 :file "Vendor_Schottky.lib"}'

# datasheets: a part's own (a file from the schematic's folder, or a link), else its model's;
# --open hands it to the program SPICY_OPEN_WITH names (here one that notes what it was given)
mkdir -p "$work/dsp/docs"
cp "$root/examples/rc_lowpass.edn" "$work/dsp/"
printf '%%PDF-1.4\n' >"$work/dsp/docs/1n4148.pdf"
dsp="$work/dsp/rc_lowpass.edn"
check "datasheet: none"        "$bin" --datasheet "$dsp" D1 "D1 has no datasheet"
"$bin" --datasheet "$dsp" D1 >/dev/null 2>&1; [ $? = 1 ] && pass "datasheet: none exits 1" || fail "datasheet: none exits 1"
check "datasheet: no part"     "$bin" --datasheet "$dsp" D9 "no part D9"
check "datasheet: bad option"  "$bin" --datasheet "$dsp" D1 --nope "unknown option --nope"
"$bin" --set "$dsp" D1.datasheet=docs/1n4148.pdf >/dev/null
# the path as the system writes it: on Windows with "\" (spicy hands it to Explorer and PDF
# viewers), in EDN each "\" written "\\"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
ds_path=$(native "$work/dsp/docs/1n4148.pdf")
ds_edn=${ds_path//\\/\\\\}
check "datasheet: the part's"  "$bin" --datasheet "$dsp" D1 ":from \"part\" :path \"$ds_edn\" :exists true"
check "datasheet: from any folder" sh -c "cd / && '$bin' --datasheet '$dsp' D1" ":path \"$ds_edn\""
for sim in ngspice xyce vacask; do
	if [ "$("$bin" --netlist "$dsp" --sim $sim | tail -n +2)" = "$("$bin" --netlist "$root/examples/rc_lowpass.edn" --sim $sim | tail -n +2)" ]; then pass "datasheet: $sim netlist unchanged"; else fail "datasheet: $sim netlist unchanged"; fi
done
check "datasheet: the model's" sh -c "'$bin' --model-info 1N4148 datasheet=https://example.com/1n4148.pdf >/dev/null && '$bin' --set '$dsp' D1.datasheet= >/dev/null && '$bin' --datasheet '$dsp' D1" ':from "model" :link "https://example.com/1n4148.pdf"'
check "datasheet: listed"      "$bin" --list models Switching ':datasheet "https://example.com/1n4148.pdf"'
# the program that notes what it was given: a .cmd on Windows (it runs no shell script)
if command -v cygpath >/dev/null 2>&1; then
	openwith="$work/openwith.cmd"
	printf '@>>"%s" echo %%~1\r\n' "$(native "$work/opened.txt")" >"$openwith"
else
	openwith="$work/openwith.sh"
	printf '#!/bin/sh\necho "$1" >>"%s/opened.txt"\n' "$work" >"$openwith"
	chmod +x "$openwith"
fi
SPICY_OPEN_WITH="$openwith" "$bin" --datasheet "$dsp" D1 --open >/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$work/opened.txt" ] && break; sleep 0.1; done
tr -d '\r' <"$work/opened.txt" 2>/dev/null | grep -qx "https://example.com/1n4148.pdf" && pass "datasheet: --open" || fail "datasheet: --open (got $(cat "$work/opened.txt" 2>/dev/null))"
"$bin" --set "$dsp" D1.datasheet=docs/gone.pdf >/dev/null
check "datasheet: --open a missing file" env SPICY_OPEN_WITH="$openwith" "$bin" --datasheet "$dsp" D1 --open "datasheet not found: $(native "$work/dsp/docs/gone.pdf")"
"$bin" --model-info 1N4148 --forget >/dev/null
# a part's SPICE model (Show SPICE model): as the netlist takes it, then what it uses, in turn
check "spice model: built-in"  "$bin" --spice-model "$root/examples/rc_lowpass.edn" D1 ".model 1N4148 D(IS=2.52n"
check "spice model: symbol's"  "$bin" --spice-model "$root/examples/opamp_inverting.edn" U1 "defined by the symbol opamp"
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "opamp" :ref "U1" :value "MYAMP" :at [0 0]} {:symbol "diode" :ref "D2" :value "NOPE" :at [0 96]}]' \
	' :texts [{:at [0 200] :text ".subckt MYAMP inp inn out\nD1 inp inn MYD\nX1 inp out MYBUF\n.ends\n.subckt MYBUF a b\nD9 a b 1N4148\n.ends\n.model MYD D(IS=1n)" :directive true}]}' >"$work/sm.edn"
want=$(printf '%s\n' '* MYAMP, from a directive in this schematic' '.subckt MYAMP inp inn out' 'D1 inp inn MYD' 'X1 inp out MYBUF' '.ends' '' \
	'* used by it: MYD, from a directive in this schematic' '.model MYD D(IS=1n)' '' \
	'* used by it: MYBUF, from a directive in this schematic' '.subckt MYBUF a b' 'D9 a b 1N4148' '.ends' '' \
	"* used by it: 1N4148, from spicy's built-in models")
got=$("$bin" --spice-model "$work/sm.edn" U1 2>&1 | head -15)
[ "$got" = "$want" ] && pass "spice model: and what it uses" || { fail "spice model: and what it uses"; diff <(echo "$want") <(echo "$got") | sed 's/^/     /'; }
check "spice model: not found" "$bin" --spice-model "$work/sm.edn" D2 "D2: model NOPE not found"
"$bin" --spice-model "$work/sm.edn" D2 >/dev/null 2>&1; [ $? = 1 ] && pass "spice model: not found exits 1" || fail "spice model: not found exits 1"
check "spice model: no model"  "$bin" --spice-model "$root/examples/rc_lowpass.edn" R1 "R1 (Resistor) has no model"
check "spice model: no part"   "$bin" --spice-model "$root/examples/rc_lowpass.edn" Q9 "no part Q9"
check "spice model: bad option" "$bin" --spice-model "$root/examples/rc_lowpass.edn" D1 --nope "unknown option --nope"
sed 's/"MYD"/"MYDX"/' "$work/fet.edn" >"$work/typo.edn"
check "missing model"        "$bin" --netlist "$work/typo.edn" "D1: model MYDX not found"
printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "res" :ref "R1" :value "1k" :at [0 0]}]' \
	' :flags [{:name "0" :at [16 16]} {:name "0" :at [16 96]}]' \
	' :texts [{:at [0 200] :text ".op\n.include nowhere.lib" :directive true}]}' >"$work/inc.edn"
check "missing include"      "$bin" --netlist "$work/inc.edn" "file not found"
# .options is not an analysis (it starts with ".op")
sed 's/:text ".tran 20u"/:text ".options reltol=1e-4"/' "$work/rc_lowpass.edn" >"$work/opts.edn"
check "options, no analysis" "$bin" --netlist "$work/opts.edn" "no analysis"

# a .step run whose second (last) value no simulator takes
sed 's/:value "1k" :at \[288 0\]/:value "{rv}" :at [288 0]/; s/:text ".tran 20u"/:text ".tran 20u\\n.param rv=1k\\n.step param rv list 1k 1k*"/' "$work/rc_lowpass.edn" >"$work/badstep.edn"

if command -v ngspice >/dev/null 2>&1; then
	check "ngspice dual transistor run" "$bin" --text --run "$work/dual.cir" "  v(c1b)"
	check "ngspice driver run"   "$bin" --text --run "$work/drv.cir" "  v(out)"
	check "ngspice braced area run" "$bin" --text --run "$work/qarea.cir" "  v(b)"
	check "ngspice TI forms run" "$bin" --text --run "$work/ti3.cir" "  v(c)                         206.9 mV"
	check "ngspice gate driver run" "$bin" --text --run "$work/gd.cir" "  v(src)                       494.5 mV"
	check "ngspice TI-style F POLY run" "$bin" --text --run "$work/tip.cir" "  v(b)                         2 V"
	check "ngspice TI-style .ALIAS run" "$bin" --text --run "$work/tip.cir" "  v(e)                         3 V"
	# V(dd) = 2 V by hand: 5 V through 1k into an NMOS in triode (kp·W/L = 0.5 mA/V², vgs = 5 V)
	check "ngspice subckt"     "$bin" --text --run "$work/fet.edn" "v(dd)                        2 V"
	check "ngspice subckt I"   "$bin" --text --run "$work/fet.edn" "i(vsns_m1_d)"
	check "ngspice .model"     "$bin" --text --run "$work/fet.edn" "v(a)"
	# .meas on a .dc sweep that goes down, of a source written in the directive; a PMOS's
	# drain current is the current into the drain (ngspice's own @m1[id] has the other sign)
	printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "pmos" :ref "M1" :value "PMT" :at [0 0]}]' \
		' :flags [{:name "d" :at [48 96]} {:name "g" :at [0 16]} {:name "0" :at [48 0]}]' \
		' :texts [{:at [0 300] :text "Vd d 0 -1\nVg g 0 0\n.model PMT PMOS(LEVEL=1 VTO=-1 KP=1m)\n.dc Vg 0 -5 -0.1\n.meas dc idm FIND Id(M1) AT=-5\n.meas dc ivd FIND I(Vd) AT=-5" :directive true}]}' >"$work/pdc.edn"
	check "meas dc, sweep down" "$bin" --text --run "$work/pdc.edn" "measure ivd = 3.5 mA at -5 V"
	check "pmos Id into drain" "$bin" --text --run "$work/pdc.edn" "measure idm = -3.5 mA"
	# a failed run must not show the raw file of another schematic in the same folder
	sed 's/:value "1k" :at \[400 0\]/:value "1k bad=(" :at [400 0]/' "$work/fet.edn" >"$work/bad.edn"
	check "failed run, no stale" "$bin" --text --run "$work/bad.edn" "without results"
	check "ngspice transient"  "$bin" --text --run "$work/rc_lowpass.edn" "Transient Analysis"
	# a schematic's run files in a folder named after it, none beside it
	if [ -f "$work/rc_lowpass/rc_lowpass.raw" ] && [ -f "$work/rc_lowpass/rc_lowpass.net" ] && [ -z "$(ls "$work"/rc_lowpass.raw "$work"/rc_lowpass.net 2>/dev/null)" ]; then pass "run files in their folder"; else fail "run files in their folder"; fi
	# a .step run whose last value fails says so
	check "step without results" "$bin" --text --run "$work/badstep.edn" "[rv=1k*]: no results"
	# a diode's forward voltage at -40 and 125 °C (the .temp 85 replaced by each run's own)
	check "temp: one value"     "$bin" --text --run "$work/dtemp.edn" "measure vd = 456.6 mV"
	check "step temp: cold"     "$bin" --text --run "$work/dtstep.edn" "measure vd = 744.6 mV at 1 V  (DC transfer characteristic [temp=-40])"
	check "step temp: hot"      "$bin" --text --run "$work/dtstep.edn" "measure vd = 456.6 mV at 1 V  (DC transfer characteristic [temp=125])"
	check "temp list: a step"   "$bin" --text --run "$work/dtlist.edn" "[temp=125]"
	check "ngspice netlist run" "$bin" --text --run "$work/buck.cir" "v(out)"
	check "ngspice ac"         "$bin" --text --run "$work/rc_ac.edn" "AC Analysis"
	# .fra: one transient per frequency, the loop gain and its margins (an .ac of the loop,
	# uopamp2 in examples/fra_loop.edn: crossover 340.4 kHz, 11.5°; FRA 339.5 kHz, 11.2°)
	check "fra run"            "$bin" --text --run "$work/fra_loop.edn" "measure FRA: crossover 339"
	check "fra phase margin"   "$bin" --text --run "$work/fra_loop.edn" "phase margin 11."
	check "fra plot"           "$bin" --text --run "$work/fra_loop.edn" "loop_gain"
	if [ -f "$work/fra_loop/fra/fra_loop.fra1.raw" ] && [ -z "$(ls "$work"/fra_loop.fra1.* "$work"/fra_loop/fra_loop.fra1.* 2>/dev/null)" ]; then pass "fra files in their folder"; else fail "fra files in their folder"; fi
	check "ngspice opamp"      "$bin" --text --run "$work/opamp_inverting.edn" "v(out)"
	check "uopamp2 clips"      "$bin" --text --run "$work/uopamp_op.edn" "  v(out1)                      -4.491 V"
	check "uopamp1 linear"     "$bin" --text --run "$work/uopamp_op.edn" "  v(out2)                      -6 V"
	check "uopamp noise"       "$bin" --text --run "$work/uonoise.edn" "  v(onoise_total)              3.184 µV"
	check "ngspice F"            "$bin" --text --run "$work/ccsrc.edn" "  v(o)                         2 V"
	check "ngspice H"            "$bin" --text --run "$work/ccsrc.edn" "  v(o2)                        1 V"
	check "ngspice W off"        "$bin" --text --run "$work/ccsrc.edn" "  v(s1)                        4.995 V"
	check "ngspice W on"         "$bin" --text --run "$work/ccsrc.edn" "  v(s2)                        4.995 mV"
	check "ngspice T delay"      "$bin" --text --run "$work/tline.edn" "measure vb0 = 0 V at 800 ps"
	check "ngspice T after"      "$bin" --text --run "$work/tline.edn" "measure vb1 = 500 mV at 1.5 ns"
	check "ngspice M bulk 0 V"   "$bin" --text --run "$work/mos4.edn" "  v(d1)                        4.5 V"
	check "ngspice M bulk -2 V"  "$bin" --text --run "$work/mos4.edn" "  v(d2)                        4.831 V"
	check "ngspice K"            "$bin" --text --run "$work/coupling.edn" "measure vs = 997.9 mV at 10 kHz"
	check "ngspice ferrite at 100 MHz" "$bin" --text --run "$work/ferrite.edn" "measure z100 = 604.9 V at 100 MHz"
	check "ngspice monte carlo" "$bin" --text --run "$work/monte_carlo.edn" "measure trise over 50 runs: mean 2.19"
	if [ -f "$work/monte_carlo/mc/monte_carlo.mc1.raw" ] && [ ! -e "$work/monte_carlo/step" ] && [ -z "$(ls "$work"/monte_carlo.mc1.* "$work"/monte_carlo/monte_carlo.mc1.* 2>/dev/null)" ]; then pass "monte carlo files in their folder"; else fail "monte carlo files in their folder"; fi
	check "ngspice wc corner 0" "$bin" --text --run "$work/wc.edn" "measure i1 = 1.111 mA at 1 V  (DC transfer characteristic [run=0])"
	check "ngspice wc corner 1" "$bin" --text --run "$work/wc.edn" "measure i1 = 909.1 µA at 1 V  (DC transfer characteristic [run=1])"
	check "ngspice wc corner 2" "$bin" --text --run "$work/wc.edn" "measure i2 = 909.1 µA at 1 V  (DC transfer characteristic [run=2])"
	check "ngspice wc nominal" "$bin" --text --run "$work/wc.edn" "measure i1 = 1 mA at 1 V  (DC transfer characteristic [run=-1])"
	check "ngspice I(I1) in .ac" "$bin" --text --run "$work/ferrite.edn" "measure ii1 = 1 A at 100 MHz"
	check "ngspice I(FB1) in .ac" "$bin" --text --run "$work/ferrite.edn" "measure ifb1 = 1 A at 100 MHz"
	check "ngspice ferrite peak"   "$bin" --text --run "$work/ferrite.edn" "measure zpk = 800.1 V"
	check "ngspice ferrite DC"     "$bin" --text --run "$work/ferrite.edn" "measure zdc = 150.2 mV at 1 kHz"
	check "ngspice ferrite R="     "$bin" --text --run "$work/ferrite.edn" "measure zpkb = 1.5 kV at"
	check "uopamp2 zout"       "$bin" --text --run "$work/uozout.edn" "measure z = 27.1 dB at 1 kHz"
	# the same with 5 mA DC out of it (the supply that gives it does not load the output)
	sed 's/:value "0 AC 1"/:value "-5m AC 1"/' "$work/uozout.edn" >"$work/uozout_dc.edn"
	check "uopamp2 zout sourcing" "$bin" --text --run "$work/uozout_dc.edn" "measure z = 27.1 dB at 1 kHz"
	check "uopamp3 crossover"  "$bin" --text --run "$work/uop3.edn" "measure g = 0.01 dB at 8.66 MHz"
	check "uopamp3 phase margin" "$bin" --text --run "$work/uop3.edn" "measure ph = -120 ° at 8.66 MHz"
	check "uopamp2 dc gain"    "$bin" --text --run "$work/uop2ac.edn" "measure g = 117 dB at 10 Hz"
	check "meas negative dB"   "$bin" --text --run "$work/rc_meas.edn" "measure g = -3.028 dB"
	check "meas negative phase" "$bin" --text --run "$work/rc_meas.edn" "measure ph = -45.11 °"
	check "ngspice switch"     "$bin" --text --run "$work/switch.edn" "i(@s1[i])"
	# PSpice models (VSWITCH, TEMP): ngspice runs in its PSpice compatibility mode. 1 V through
	# the switch (1 ohm on) into 1k: v(b) = 999 mV, from an .include'd file and from an imported model
	cat >"$work/psw.lib" <<'EOF'
.subckt PSWX IN OUT CTRL
S1 IN OUT CTRL 0 SMODX
.model SMODX VSWITCH(Ron={1+0*TEMP} Roff=1e9 Von=1 Voff=0)
.ends PSWX
EOF
	sed 's/PSWX/PSWY/g; s/SMODX/SMODY/' "$work/psw.lib" >"$work/pswy.lib"
	"$bin" --import-model "$work/pswy.lib" >/dev/null 2>&1
	for which in "X1 a b c PSWX\n.include psw.lib" "X1 a b c PSWY"; do
		printf '%s\n' '{:spicy-schematic 1 :components [{:symbol "res" :ref "R1" :value "1k" :at [0 0]}]' \
			' :flags [{:name "b" :at [16 16]} {:name "0" :at [16 96]}]' \
			" :texts [{:at [0 200] :text \"V1 a 0 1\nVc c 0 2\n$which\n.op\" :directive true}]}" >"$work/psw.edn"
		name=$(echo "$which" | cut -c10-13)
		check "pspice mode ($name)"    "$bin" --netlist "$work/psw.edn" "ngbehavior=psa"
		check "pspice model run ($name)" "$bin" --text --run "$work/psw.edn" "999 mV"
	done
	# LTspice models in ngspice's LTspice mode. The ideal diode: 2 V less Vfwd = 0.5 V through
	# Ron = 1 ohm into 1k is 1.499 V (a plain diode gave 1.34 V); mfg= stopped ngspice
	check "lt ideal diode run"   "$bin" --text --run "$work/ltideal.edn" "v(b)                         1.499 V"
	check "lt mfg= run"          "$bin" --text --run "$work/ltmfg.edn" "Operating Point"
	check "lt uplim() run"       "$bin" --text --run "$work/ltup.edn" "v(b)                         1 V"
	check "ltpsa run"            "$bin" --text --run "$work/ltboth.edn" "v(c)                         1 V"
	check "pspice if() run"      "$bin" --text --run "$work/ltif.edn" "v(b)                         250 mV"
	# LTspice's Rser= etc.: 5 V through 1k into (1k || 8040 + 1k) || 1 MOhm: 3.267 V, 1.729 V
	check "asc Rser run"         "$bin" --text --run "$work/rser.asc" "v(out)                       3.267 V"
	check "asc Rser run (mid)"   "$bin" --text --run "$work/rser.asc" "v(mid)                       1.729 V"
	check "µ run"                "$bin" --text --run "$work/micro.cir" "measure vb = 3.161 V"
	check ".param without = run"  "$bin" --text --run "$work/pareq.cir" "v(a)                         2.3 V"
	check ".param without = run (b)" "$bin" --text --run "$work/pareq.cir" "v(b)                         500 mV"
	# I(Loadstep): ngspice's i(@iloadstep[current]) (a current source's current was not found)
	check "name: current run"    "$bin" --text --run "$work/lname.asc" "measure il = 2 mA"
	check "name: resistor run"   "$bin" --text --run "$work/lname.asc" "measure ir = 4 mA"
	# startup: 12 V ramped over 20 us is 6 V at 10 us; 2 mA into 1k is 1 V at 10 us
	check "startup run"          "$bin" --text --run "$work/startup.cir" "measure in10 = 6 V"
	check "startup run (30 us)"  "$bin" --text --run "$work/startup.cir" "measure in30 = 12 V"
	check "startup run (current)" "$bin" --text --run "$work/startup.cir" "measure q10 = 1 V"
	check "no pspice mode"     "$bin" --netlist "$work/switch.edn" "* spicy"
	if "$bin" --netlist "$work/switch.edn" 2>&1 | grep -q ngbehavior; then fail "plain netlist without pspice mode"; else pass "plain netlist without pspice mode"; fi
	"$bin" --text --run "$work/opamp_inverting.edn" --csv "$work/o.csv" >/dev/null 2>&1
	gain=$(awk -F, 'NR>1 { if ($4 > m) m = $4 } END { printf "%.2f", m / 0.1 }' "$work/o.csv")
	if [ "$gain" = "10.00" ] || [ "$gain" = "9.99" ]; then pass "opamp gain $gain"; else fail "opamp gain $gain (want 10)"; fi
else
	echo "skip ngspice runs (ngspice is not on the PATH)"
fi
if command -v Xyce >/dev/null 2>&1; then
	check "xyce device current" "$bin" --text --run "$work/rc_lowpass.edn" --sim xyce "I(R1)"
	check "xyce step currents" "$bin" --text --run "$work/step.edn" --sim xyce "I(R1)"
	check "xyce asc Rser run"   "$bin" --text --run "$work/rser.asc" --sim xyce "  OUT                          3.267 V"
	check "xyce µ run"          "$bin" --text --run "$work/micro.cir" --sim xyce "measure vb = 3.161 V"
	check "xyce driver run"      "$bin" --text --run "$work/drv.cir" --sim xyce "  OUT"
	check "xyce TI forms run"    "$bin" --text --run "$work/ti3.cir" --sim xyce "  C                            206.9 mV"
	check "xyce TI-style F POLY run" "$bin" --text --run "$work/tip.cir" --sim xyce "  B                            2 V"
	check "xyce TI-style E POLY run" "$bin" --text --run "$work/tip.cir" --sim xyce "  C                            1.5 V"
	check "xyce TI-style H POLY run" "$bin" --text --run "$work/tip.cir" --sim xyce "  D                            1.2 V"
	check "xyce TI-style PWR run" "$bin" --text --run "$work/tip.cir" --sim xyce "  E                            3 V"
	check "xyce PSpice TABLE run" "$bin" --text --run "$work/pstable.cir" --sim xyce "measure vb = 500 mV"
	check "xyce PSpice TABLE, 2 lines" "$bin" --text --run "$work/pstable.cir" --sim xyce "  V(X1:CL)                     500 mV"
	check "xyce .param without = run" "$bin" --text --run "$work/pareq.cir" --sim xyce "  A                            2.3 V"
	check "xyce name run"       "$bin" --text --run "$work/lname.asc" --sim xyce "measure il = 2 mA"
	check "xyce startup run"    "$bin" --text --run "$work/startup.cir" --sim xyce "measure in10 = 6 V"
	check "xyce F"            "$bin" --text --run "$work/ccsrc.edn" --sim xyce "  O                            2 V"
	check "xyce H"            "$bin" --text --run "$work/ccsrc.edn" --sim xyce "  O2                           1 V"
	check "xyce W off"        "$bin" --text --run "$work/ccsrc.edn" --sim xyce "  S1                           4.995 V"
	check "xyce W on"         "$bin" --text --run "$work/ccsrc.edn" --sim xyce "  S2                           4.995 mV"
	check "xyce T delay"      "$bin" --text --run "$work/tline.edn" --sim xyce "measure vb0 = 0 V at 800 ps"
	check "xyce T after"      "$bin" --text --run "$work/tline.edn" --sim xyce "measure vb1 = 500 mV at 1.5 ns"
	check "xyce M bulk 0 V"   "$bin" --text --run "$work/mos4.edn" --sim xyce "  D1                           4.5 V"
	check "xyce M bulk -2 V"  "$bin" --text --run "$work/mos4.edn" --sim xyce "  D2                           4.831 V"
	check "xyce K"            "$bin" --text --run "$work/coupling.edn" --sim xyce "measure vs = 997.9 mV at 10 kHz"
	check "xyce ferrite at 100 MHz" "$bin" --text --run "$work/ferrite.edn" --sim xyce "measure z100 = 604.9 V at 100 MHz"
	check "xyce monte carlo" "$bin" --text --run "$work/monte_carlo.edn" --sim xyce "measure trise over 50 runs: mean 2.19"
	check "xyce wc corner 0" "$bin" --text --run "$work/wc.edn" --sim xyce "measure i1 = 1.111 mA at 1 V  (DC transfer characteristic [run=0])"
	check "xyce wc corner 1" "$bin" --text --run "$work/wc.edn" --sim xyce "measure i1 = 909.1 µA at 1 V  (DC transfer characteristic [run=1])"
	check "xyce wc corner 2" "$bin" --text --run "$work/wc.edn" --sim xyce "measure i2 = 909.1 µA at 1 V  (DC transfer characteristic [run=2])"
	check "xyce wc nominal" "$bin" --text --run "$work/wc.edn" --sim xyce "measure i1 = 1 mA at 1 V  (DC transfer characteristic [run=-1])"
	check "xyce I(I1) in .ac" "$bin" --text --run "$work/ferrite.edn" --sim xyce "measure ii1 = 1 A at 100 MHz"
	check "xyce I(FB1) in .ac" "$bin" --text --run "$work/ferrite.edn" --sim xyce "measure ifb1 = 1 A at 100 MHz"
	check "xyce ferrite peak"   "$bin" --text --run "$work/ferrite.edn" --sim xyce "measure zpk = 800.1 V"
	check "xyce ferrite DC"     "$bin" --text --run "$work/ferrite.edn" --sim xyce "measure zdc = 150.2 mV at 1 kHz"
	check "xyce ferrite R="     "$bin" --text --run "$work/ferrite.edn" --sim xyce "measure zpkb = 1.5 kV at"
	check "xyce uopamp2 clips"  "$bin" --text --run "$work/uopamp_op.edn" --sim xyce "  OUT1                         -4.491 V"
	check "xyce uopamp noise"   "$bin" --text --run "$work/uonoise.edn" --sim xyce "  v(onoise_total)              3.184 µV"
	check "xyce uopamp3 phase margin" "$bin" --text --run "$work/uop3.edn" --sim xyce "measure ph = -120 ° at 8.66 MHz"
else
	echo "skip Xyce runs (Xyce is not on the PATH)"
fi
if command -v vacask >/dev/null 2>&1; then
	# a step that fails must not show the results of the step before (the same file names)
	if "$bin" --text --run "$work/badstep.edn" --sim vacask 2>&1 | grep -qF '[rv=1k*]" ('; then fail "vacask failed step, no stale"; else pass "vacask failed step, no stale"; fi
	check "vacask step without results" "$bin" --text --run "$work/badstep.edn" --sim vacask "[rv=1k*]: no results"
	# as ngspice: the source follower's v(b) = 4.081 V, the emitter follower's v(e) = 7.294 V
	check "vacask VDMOS run"     "$bin" --text --run "$work/ltvk.edn" --sim vacask "  b                            4.081 V"
	# as ngspice: the soft start ends at 23.92 V
	check "vacask VDMOS symbol run" "$bin" --text --run "$work/softstart.edn" --sim vacask "  out                          23.92 V"
	check "vacask BJT run"       "$bin" --text --run "$work/ltvk.edn" --sim vacask "  e                            7.294 V"
	check "vacask asc Rser run"  "$bin" --text --run "$work/rser.asc" --sim vacask "  out                          3.267 V"
	check "vacask µ run"         "$bin" --text --run "$work/micro.cir" --sim vacask "measure vb = 3.161 V"
	check "vacask PSpice TABLE run" "$bin" --text --run "$work/pstable.cir" --sim vacask "measure vb = 500 mV"
	check "vacask TABLE, 2 lines run" "$bin" --text --run "$work/pstable.cir" --sim vacask "  x1:cl                        500 mV"
	check "vacask POLY run"      "$bin" --text --run "$work/polyval.cir" --sim vacask "  o1                           3 V"
	check "vacask VALUE run"     "$bin" --text --run "$work/polyval.cir" --sim vacask "  o2                           3 V"
	check "vacask B source run"  "$bin" --text --run "$work/ltif.edn" --sim vacask "  b                            250 mV"
	check "vacask driver run"    "$bin" --text --run "$work/drv.cir" --sim vacask "  out"
	check "vacask TI-style F POLY run" "$bin" --text --run "$work/tip.cir" --sim vacask "  b                            2 V"
	check "vacask TI-style E POLY run" "$bin" --text --run "$work/tip.cir" --sim vacask "  c                            1.5 V"
	check "vacask TI-style H POLY run" "$bin" --text --run "$work/tip.cir" --sim vacask "  d                            1.2 V"
	check "vacask TI-style PWR run" "$bin" --text --run "$work/tip.cir" --sim vacask "  e                            3 V"
	check "vacask hypot run"     "$bin" --text --run "$work/vafn.cir" --sim vacask "  h                            5 V"
	check "vacask atan2 run"     "$bin" --text --run "$work/vafn.cir" --sim vacask "  t                            927.3 mV"
	check "vacask functions run" "$bin" --text --run "$work/vafn.cir" --sim vacask "  s                            15 V"
	check "vacask {Vin} run"     "$bin" --text --run "$work/vin.cir" --sim vacask "  a                            12 V"
	check "vacask {expr} run"    "$bin" --text --run "$work/vin.cir" --sim vacask "  e                            20 V"
	check "vacask PULSE expr on"  "$bin" --text --run "$work/pw.cir" --sim vacask "measure on = 5 V"
	check "vacask PULSE expr off" "$bin" --text --run "$work/pw.cir" --sim vacask "measure off = 0 V"
	check "vacask .param without = run" "$bin" --text --run "$work/pareq.cir" --sim vacask "  a                            2.3 V"
	check "vacask real division run" "$bin" --text --run "$work/pareq.cir" --sim vacask "  b                            500 mV"
	check "vacask name run"      "$bin" --text --run "$work/lname.asc" --sim vacask "measure ir = 4 mA"
	check "vacask name run (I)"  "$bin" --text --run "$work/lname.asc" --sim vacask "measure il = 2 mA"
	check "vacask startup run"   "$bin" --text --run "$work/startup.cir" --sim vacask "measure in10 = 6 V"
	check "vacask startup run (current)" "$bin" --text --run "$work/startup.cir" --sim vacask "measure q10 = 1 V"
	check "vacask uopamp2 clips" "$bin" --text --run "$work/uopamp_op.edn" --sim vacask "  out1                         -4.491 V"
	check "vacask uopamp1 linear" "$bin" --text --run "$work/uopamp_op.edn" --sim vacask "  out2                         -6 V"
	check "vacask uopamp noise" "$bin" --text --run "$work/uonoise.edn" --sim vacask "  v(onoise_total)              3.184 µV"
	check "vacask F"            "$bin" --text --run "$work/ccsrc.edn" --sim vacask "  o                            2 V"
	check "vacask H"            "$bin" --text --run "$work/ccsrc.edn" --sim vacask "  o2                           1 V"
	check "vacask W off"        "$bin" --text --run "$work/ccsrc.edn" --sim vacask "  s1                           4.995 V"
	check "vacask W on"         "$bin" --text --run "$work/ccsrc.edn" --sim vacask "  s2                           4.995 mV"
	check "vacask T delay"      "$bin" --text --run "$work/tline.edn" --sim vacask "measure vb0 = 0 V at 800 ps"
	check "vacask T after"      "$bin" --text --run "$work/tline.edn" --sim vacask "measure vb1 = 500 mV at 1.5 ns"
	check "vacask M bulk 0 V"   "$bin" --text --run "$work/mos4.edn" --sim vacask "  d1                           4.5 V"
	check "vacask M bulk -2 V"  "$bin" --text --run "$work/mos4.edn" --sim vacask "  d2                           4.831 V"
	check "vacask K"            "$bin" --text --run "$work/coupling.edn" --sim vacask "measure vs = 997.9 mV at 10 kHz"
	check "vacask ferrite at 100 MHz" "$bin" --text --run "$work/ferrite.edn" --sim vacask "measure z100 = 604.9 V at 100 MHz"
	check "vacask monte carlo" "$bin" --text --run "$work/monte_carlo.edn" --sim vacask "measure trise over 50 runs: mean 2.19"
	if [ -f "$work/monte_carlo/vacask/mc/monte_carlo.mc1.sim" ]; then pass "vacask monte carlo in its folder"; else fail "vacask monte carlo in its folder"; fi
	check "vacask wc corner 0" "$bin" --text --run "$work/wc.edn" --sim vacask "measure i1 = 1.111 mA at 1 V  (DC transfer characteristic [run=0])"
	check "vacask wc corner 1" "$bin" --text --run "$work/wc.edn" --sim vacask "measure i1 = 909.1 µA at 1 V  (DC transfer characteristic [run=1])"
	check "vacask wc corner 2" "$bin" --text --run "$work/wc.edn" --sim vacask "measure i2 = 909.1 µA at 1 V  (DC transfer characteristic [run=2])"
	check "vacask wc nominal" "$bin" --text --run "$work/wc.edn" --sim vacask "measure i1 = 1 mA at 1 V  (DC transfer characteristic [run=-1])"
	check "vacask I(I1) in .ac" "$bin" --text --run "$work/ferrite.edn" --sim vacask "measure ii1 = 1 A at 100 MHz"
	check "vacask I(FB1) in .ac" "$bin" --text --run "$work/ferrite.edn" --sim vacask "measure ifb1 = 1 A at 100 MHz"
	check "vacask ferrite peak"   "$bin" --text --run "$work/ferrite.edn" --sim vacask "measure zpk = 800.1 V"
	check "vacask ferrite DC"     "$bin" --text --run "$work/ferrite.edn" --sim vacask "measure zdc = 150.2 mV at 1 kHz"
	check "vacask ferrite R="     "$bin" --text --run "$work/ferrite.edn" --sim vacask "measure zpkb = 1.5 kV at"
	check "vacask uopamp2 zout" "$bin" --text --run "$work/uozout.edn" --sim vacask "measure z = 27.1 dB at 1 kHz"
	check "vacask +v net results" "$bin" --text --run "$work/uozout.edn" --sim vacask "  +v                           0 V"
	check "vacask uopamp3 phase margin" "$bin" --text --run "$work/uop3.edn" --sim vacask "measure ph = -120 ° at 8.66 MHz"
	check "vacask uopamp2 dc gain" "$bin" --text --run "$work/uop2ac.edn" --sim vacask "measure g = 117 dB at 10 Hz"
	check "vacask real parameters" "$bin" --netlist "$work/uop2ac.edn" --sim vacask "parameters avol=1000000.0 gbw=10000000.0"
else
	echo "skip VACASK runs (vacask is not on the PATH)"
fi

# editing without the GUI (scripts, AI agents): build an RC filter from nothing
e="$work/agent.edn"
check "new"            "$bin" --new "$e" ":created true"
check "add part"       "$bin" --add "$e" voltage V1 --value "SIN(0 1 1k)" --at 0,0 ':added "V1"'
check "add rotated"    "$bin" --add "$e" resistor R1 --value 1k --at 160,-64 --rot 1 ':rot 1'
check "add auto ref"   "$bin" --add "$e" capacitor --value 1u --at 320,0 ':added "C1"'
check "connect"        "$bin" --connect "$e" V1.P R1.1 ':connected ["V1.P" "R1.1"]'
check "connect net"    "$bin" --connect "$e" R1.2 C1.1 --net out ':net "out"'
check "ground on pin"  "$bin" --add "$e" ground --to V1.2 ':added "ground"'
"$bin" --add "$e" ground --to C1.2 >/dev/null 2>&1
check "directive"      "$bin" --add "$e" directive ".tran 10u 3m" ':added ".tran 10u 3m"'
check "check ok"       "$bin" --check "$e" ':ok true'
check "get pin net"    "$bin" --get "$e" C1 ':net "out"'
check "set value"      "$bin" --set "$e" R1.value=2k ':changed ["R1.value=2k"]'
check "get value"      "$bin" --get "$e" R1 ':value "2k"'
check "json"           "$bin" --get "$e" R1 --json '"value": "2k"'
check "do rotate"      "$bin" --do "$e" edit/rotate C1 ':action "edit/rotate"'
check "unknown part"   "$bin" --set "$e" R9.value=1 ':kind :not-found'
"$bin" --set "$e" R9.value=1 >/dev/null 2>&1; [ $? = 1 ] && pass "exit 1 on a missing part" || fail "exit 1 on a missing part"
"$bin" --get /nonexistent.edn >/dev/null 2>&1; [ $? = 3 ] && pass "exit 3 on a missing file" || fail "exit 3 on a missing file"
"$bin" --set >/dev/null 2>&1; [ $? = 2 ] && pass "exit 2 on bad usage" || fail "exit 2 on bad usage"
check "gui-only action" "$bin" --do "$e" file/open ':kind :gui-only'
check "remove"         "$bin" --remove "$e" R1 ':removed ["R1"]'
check "check finds open pins" "$bin" --check "$e" 'is not connected'
check "list symbols"   "$bin" --list symbols ':name "res"'
check "list actions"   "$bin" --list actions ':headless true'

# A device's model from its datasheet sheet (a MOSFET's): the fit, the library, its import with
# symbols and, with the simulators there, the same model run on each
mf="$work/demofet.datasheet.edn"
check "datasheet fit: curves"   "$bin" --datasheet-model "$mf" "Output characteristic (VGS 10 V, Tj 25 °C): 0.0 % RMS"
check "datasheet fit: diode"    "$bin" --datasheet-model "$mf" "Body diode forward (Tj 125 °C): 0.0 % RMS"
# what the sheet does not give is left out of the model, and said: no Qrr or trr, no RthJC
check "datasheet fit: left out" "$bin" --datasheet-model "$mf" "reverse recovery (no Qrr or trr)"
check "datasheet lib: subckt"   cat "$work/DEMOFET.lib" ".subckt DEMOFET D G S params: TJ=25"
grep -q "DEMOFET_TH" "$work/DEMOFET.lib" && fail "datasheet lib: no self-heating without RthJC" || pass "datasheet lib: no self-heating without RthJC"
grep -q "TT=0)" "$work/DEMOFET.lib" && ! grep -q "^Brr " "$work/DEMOFET.lib" && pass "datasheet lib: no recovery without Qrr" || fail "datasheet lib: no recovery without Qrr"
# with the datasheet's RthJC: the self-heating subcircuit
mth="$work/demofet_th.datasheet.edn"
sed 's/^ :values \[/ :values [{:kind :rthjc :typ 1.2}\n          /' "$mf" > "$mth"
check "datasheet lib: self-heating" "$bin" --datasheet-model "$mth" -o "$work/DEMOFET_th.lib" "model written to"
check "datasheet lib: _TH"      cat "$work/DEMOFET_th.lib" ".subckt DEMOFET_TH D G S TJ TC"
# a part of the _TH symbol (its own X line, not a part whose value is a subcircuit): sense
# sources at its pins too, so that its current can be probed on ngspice and Xyce
mkdir -p "$work/thprobe"
"$bin" --datasheet-model "$mth" -o "$work/thprobe/DEMOFET.lib" --import >/dev/null 2>&1
cat > "$work/thprobe.edn" <<'EOF'
{:spicy-schematic 1
 :components [{:symbol "DEMOFET_TH" :ref "M1" :value "DEMOFET_TH" :at [0 0]}]
 :flags [{:name "d" :at [48 96]} {:name "g" :at [0 16]} {:name "0" :at [48 0]} {:name "tj" :at [112 32]} {:name "0" :at [112 64]}]
 :texts [{:at [0 200] :text ".op" :directive true}]}
EOF
check "_TH part: sense source"  "$bin" --netlist "$work/thprobe.edn" --sim ngspice "vsns_m1_d 0 m1_d 0"
check "_TH part: through it"    "$bin" --netlist "$work/thprobe.edn" --sim ngspice "XM1 m1_d m1_g m1_s m1_tj m1_tc DEMOFET_TH"
# made again without what self-heating needs: the library's import takes the _TH symbol out
# too (a part of it would find no subcircuit)
mkdir -p "$work/remake"
"$bin" --datasheet-model "$mth" -o "$work/remake/DEMOFET.lib" --import >/dev/null 2>&1
grep -q ':name "DEMOFET_TH"' "$imported" && pass "datasheet import: _TH symbol" || fail "datasheet import: _TH symbol"
"$bin" --datasheet-model "$mf" -o "$work/remake/DEMOFET.lib" --import >/dev/null 2>&1
if grep -q ':name "DEMOFET_TH"' "$imported"; then fail "datasheet re-import: _TH symbol gone"; else pass "datasheet re-import: _TH symbol gone"; fi
grep -q ':name "DEMOFET"' "$imported" && pass "datasheet re-import: its symbol kept" || fail "datasheet re-import: its symbol kept"
check "datasheet sheet: device" cat "$mf" ":device :mosfet"
check "datasheet sheet: model kept" cat "$mf" ":model {:vto 3."
check "datasheet -o"            "$bin" --datasheet-model "$mf" -o "$work/fet2.lib" "model written to $work/fet2.lib"
check "datasheet import"        "$bin" --datasheet-model "$mth" --import "symbol   DEMOFET_TH"
check "datasheet symbol"        "$bin" --list symbols ':name "DEMOFET_TH"'
check "datasheet not a sheet"   "$bin" --datasheet-model "$work/rc_lowpass.edn" "not a spicy datasheet file"
printf '{:spicy-datasheet 1 :device :triode :name "X"}' > "$work/triode.datasheet.edn"
check "datasheet unknown device" "$bin" --datasheet-model "$work/triode.datasheet.edn" "unknown :device triode (:mosfet)"
# no channel data (threshold and on state): no model, nothing made up
printf '{:spicy-datasheet 1 :device :mosfet :name "X" :polarity :n :values [{:kind :rg :value 2}] :curves []}' > "$work/nochan.datasheet.edn"
check "datasheet: no channel data" "$bin" --datasheet-model "$work/nochan.datasheet.edn" "The channel needs the datasheet's threshold"
"$bin" --datasheet-model "$work/nochan.datasheet.edn" >/dev/null 2>&1; [ $? = 1 ] && pass "datasheet: no channel data exits 1" || fail "datasheet: no channel data exits 1"
# a sheet of the first format ({:spicy-mosfet 1 :channel :p}) reads as a MOSFET's, P-channel
sed -e 's/:spicy-datasheet 1/:spicy-mosfet 1/' -e '/^ :device /d' -e 's/^ :polarity :n/ :channel :p/' "$mf" > "$work/oldfet.edn"
check "datasheet: first format" "$bin" --datasheet-model "$work/oldfet.edn" -o "$work/oldfet.lib" "model written to"
check "datasheet: first format P" cat "$work/oldfet.edn" ":polarity :p"
if command -v ngspice >/dev/null 2>&1; then
	out=$("$bin" --datasheet-model "$mth" --check 2>&1); code=$?
	if [ $code = 0 ] && grep -q "^ngspice  self-heating Tj" <<<"$out"; then pass "datasheet model on the simulators"; else
		fail "datasheet model on the simulators"
		sed 's/^/     /' <<<"$out" | tail -20
	fi
fi

# PDF export: the schematic, the waveforms of a .step run, the simulator; and the parts that
# cannot be included, with why
check "pdf: in the results folder" "$bin" --do "$work/step.edn" file/export-pdf --no-run "$work/step/step.pdf"
if [ -f "$work/step/step.pdf" ]; then pass "pdf: written in the results folder"; else fail "pdf: written in the results folder"; fi
check "pdf: unknown part"        "$bin" --do "$work/step.edn" file/export-pdf "$work/x.pdf" --parts nonsense 'no part \"nonsense\"'
check "pdf: not run"             "$bin" --do "$work/step.edn" file/export-pdf "$work/norun.pdf" --no-run "waveforms: no results yet"
if [ "$(head -c 5 "$work/norun.pdf" 2>/dev/null)" = "%PDF-" ]; then pass "pdf: a PDF file"; else fail "pdf: a PDF file"; fi
printf '{:spicy-schematic 1}\n' >"$work/pdf_empty.edn"
check "pdf: an empty schematic"  "$bin" --do "$work/pdf_empty.edn" file/export-pdf "$work/empty.pdf" "waveforms: the simulation failed: no analysis"
if command -v ngspice >/dev/null 2>&1; then
	check "pdf: no traces"       "$bin" --do "$work/opamp_inverting.edn" file/export-pdf "$work/notrace.pdf" "waveforms: no traces in the waveform viewer"
	check "pdf: --trace"         "$bin" --do "$work/opamp_inverting.edn" file/export-pdf "$work/trace.pdf" --parts schematic,waveforms --trace "V(out)" ":skipped []"
	check "pdf: step run"        "$bin" --do "$work/step.edn" file/export-pdf "$work/step.pdf" --parts schematic,waveforms,simulation,parts,netlist --letter ":skipped []"
	if command -v pdftotext >/dev/null 2>&1; then
		txt=$(pdftotext "$work/step.pdf" - 2>&1)
		check_text "pdf: the runs in the legend"  "R=2.2k" "$txt"
		check_text "pdf: the analysis"            "Transient Analysis [R=1k]" "$txt"
		check_text "pdf: the simulator's version" "ngspice-" "$txt"
		check_text "pdf: the part list"           "Capacitor" "$txt"
		check_text "pdf: the netlist"             ".step param R list 1k 2.2k 4.7k" "$txt"
		# the parts that could not be included: listed in the PDF when named with --parts
		if grep -q "Not included" <<<"$(pdftotext "$work/norun.pdf" - 2>&1)"; then fail "pdf: no list of skipped parts"; else pass "pdf: no list of skipped parts"; fi
		"$bin" --do "$work/step.edn" file/export-pdf "$work/named.pdf" --no-run --parts waveforms,simulation >/dev/null 2>&1
		check_text "pdf: skipped parts listed when named" "waveforms: no results yet" "$(pdftotext "$work/named.pdf" - 2>&1)"
	fi
	if command -v pdfinfo >/dev/null 2>&1; then
		check_text "pdf: letter, landscape drawings" "792 x 612" "$(pdfinfo "$work/step.pdf" 2>&1)"
	fi
	if command -v qpdf >/dev/null 2>&1; then
		if qpdf --check "$work/step.pdf" >/dev/null 2>&1; then pass "pdf: qpdf finds no errors"; else fail "pdf: qpdf finds no errors"; qpdf --check "$work/step.pdf" 2>&1 | head -5; fi
	fi
fi

if [ "$fails" -gt 0 ]; then
	echo "$fails command-line test(s) failed"
	exit 1
fi
echo "all command-line tests passed"
