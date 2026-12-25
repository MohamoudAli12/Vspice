# For the test scripts (cli_test.sh, converter_test.sh, gui_smoke.sh); check_range needs their pass
# and fail.

# flat FILE [TEXT]: a file Vspice wrote, as one line (its lines are broken at 120 columns); with a
# text, from it on
flat() {
	if [ $# -gt 1 ]; then tr -s ' \n' ' ' <"$1" | grep -o -- "$2.*" | cut -c1-600; else tr -s ' \n' ' ' <"$1"; fi
}

# check_range NAME MEASURE LOW HIGH command…: the command's "measure MEASURE = <number> V" (or
# mV, µV, nV) lies between LOW and HIGH volts
check_range() {
	local name=$1 m=$2 lo=$3 hi=$4 out got
	shift 4
	out=$("$@" 2>&1)
	got=$(sed -n "s/^measure $m = \([^ ]* [^ ]*\).*/\1/p" <<<"$out" | head -1)
	if awk -v g="$got" -v lo="$lo" -v hi="$hi" 'BEGIN {
		n = split(g, a, " "); s = 0
		if (a[2] == "V") s = 1; else if (a[2] == "mV") s = 1e-3
		else if (a[2] == "µV") s = 1e-6; else if (a[2] == "nV") s = 1e-9
		exit !(n == 2 && s > 0 && a[1] * s >= lo && a[1] * s <= hi) }'; then pass "$name ($got)"; else
		fail "$name (wanted $m in $lo … $hi V, got \"$got\")"
		sed 's/^/     /' <<<"$out" | head -20
	fi
}
