# Shared helpers for the scripts in tools/ that build a library or program from its
# source release (build_ngspice.sh, build_raylib.sh). Source it, don't run it:
#   . "$(dirname "$0")/lib.sh"
# Works on Linux, macOS and the BSDs (which have no sha256sum or nproc).

# The SHA-256 of a file, in hex.
sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
	else openssl dgst -sha256 -r "$1" | cut -d' ' -f1; fi
}

# The number of processors, for make -j.
cpu_count() {
	getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2
}

# GNU make: gmake where make is another one (the BSDs).
gnu_make() {
	if command -v gmake >/dev/null 2>&1; then echo gmake; else echo make; fi
}

# fetch URL SHA256 FILE: downloads URL to FILE and stops the script unless its SHA-256
# is the one given.
fetch() {
	curl -fsSL -o "$3" "$1"
	local got
	got=$(sha256_of "$3")
	if [ "$got" != "$2" ]; then
		echo "$(basename "$0"): $1 has SHA-256 $got, expected $2" >&2
		exit 1
	fi
}
