// Vspice
// Copyright (C) 2026 Mohamoud Ali
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

package vspice

import "core:math"
import "core:strconv"
import "core:strings"

// Noise results of Xyce and VACASK, shown as ngspice shows them: onoise_spectrum and
// inoise_spectrum in V/√Hz (the input's in A/√Hz for a current source), so one .plot line works on
// every simulator.
//   Xyce writes its noise analysis to a text file beside the netlist (<netlist>_noise.dat), with
//   V²/Hz power densities: the square root gives V/√Hz.
//   VACASK writes its noise analysis as a raw file whose onoise and n(…) are V²/Hz: the same.

NOISE_PLOT :: "Noise Spectral Density Curves"

// ngspice's name for the total noise referred to a current source.
NOISE_TOTAL_CURRENT :: "i(inoise_total)"

// The noise file of an Xyce run: frequency, Re and Im of the output, then the output and input
// noise power densities after a ZONE line.
xyce_noise_read :: proc(path: string) -> (p: Plot, err: string) {
	text, ok := read_text(path, context.temp_allocator)
	if !ok do return {}, tcat("cannot read ", path)
	freq := make([dynamic]f64)
	onoise := make([dynamic]f64)
	inoise := make([dynamic]f64)
	in_data := false
	for l in split_lines(text) {
		t := strings.trim_space(l)
		if strings.has_prefix(t, "ZONE") {
			in_data = true
			continue
		}
		if !in_data do continue
		f := strings.fields(t, context.temp_allocator)
		if len(f) < 5 do continue
		x, ok1 := strconv.parse_f64(f[0])
		on, ok2 := strconv.parse_f64(f[3])
		in_, ok3 := strconv.parse_f64(f[4])
		if !ok1 || !ok2 || !ok3 do continue
		append(&freq, x)
		append(&onoise, math.sqrt(max(on, 0)))
		append(&inoise, math.sqrt(max(in_, 0)))
	}
	if len(freq) == 0 do return {}, tcat("no noise data in ", path)
	p.name = strings.clone(NOISE_PLOT)
	p.file = strings.clone(path)
	p.npoints = len(freq)
	append(&p.vecs, Vec{name = strings.clone("frequency"), unit = strings.clone("Hz"), re = freq[:]})
	append(&p.vecs, Vec{name = strings.clone("onoise_spectrum"), re = onoise[:]}) // (their units: noise_units)
	append(&p.vecs, Vec{name = strings.clone("inoise_spectrum"), re = inoise[:]})
	return p, ""
}

// VACASK's noise densities are power densities (V²/Hz): onoise and the per-instance n(…)
// become the square root, in V/√Hz, and onoise is named onoise_spectrum as in ngspice.
// VACASK has no input-referred spectrum: it is the output spectrum over the power gain
// (its gain vector, |H|²), as the VACASK docs give: inoise = onoise / sqrt(gain).
vacask_noise_density :: proc(p: ^Plot) {
	if plot_kind(p) != "noise" do return
	// the same name on every simulator: VACASK calls it "Small-Signal Noise Analysis"
	delete(p.name)
	p.name = strings.clone(NOISE_PLOT)
	gain: []f64
	for v in p.vecs do if v.name == "gain" do gain = v.re
	for &v in p.vecs {
		if v.name != "onoise" && !strings.has_prefix(v.name, "n(") do continue
		for &x in v.re do x = math.sqrt(max(x, 0))
		if v.name == "onoise" {
			delete(v.name)
			v.name = strings.clone("onoise_spectrum")
		}
		delete(v.unit)
		v.unit = strings.clone("V/√Hz")
	}
	onoise: []f64
	for v in p.vecs do if v.name == "onoise_spectrum" do onoise = v.re
	if len(gain) == 0 || len(gain) != len(onoise) do return
	in_ := make([]f64, len(onoise))
	for i in 0 ..< len(onoise) do if gain[i] > 0 do in_[i] = onoise[i] / math.sqrt(gain[i])
	append(&p.vecs, Vec{name = strings.clone("inoise_spectrum"), re = in_})
}

// The units of a noise plot's spectra, which no simulator writes: V/√Hz, and A/√Hz for the noise
// referred to an input that is a current source.
noise_units :: proc(p: ^Plot, input_current: bool) {
	for &v in p.vecs do if v.name == "onoise_spectrum" || v.name == "inoise_spectrum" {
		set_str(&v.unit, "A/√Hz" if input_current && v.name == "inoise_spectrum" else "V/√Hz")
	}
}

// Of each .noise of a schematic, in order: whether its input is a current source.
noise_inputs_current :: proc(s: ^Schematic, sim: ^Simulator_Def) -> []bool {
	out := make([dynamic]bool, context.temp_allocator)
	for args in card_lines(s, sim, ".noise") {
		// V(out) or V(out,ref), then the source
		f := strings.fields(args[strings.index_byte(args, ')') + 1:], context.temp_allocator)
		kind: u8
		if len(f) > 0 do _, kind = vacask_part(s, f[0])
		append(&out, kind == 'i')
	}
	return out[:]
}

// The integrated noise of a noise analysis: the spectrum squared, integrated over the sweep
// (noise_band_rms), and the square root: the RMS noise voltage over the band. Named and laid
// out as ngspice's "Integrated Noise" plot, so the three simulators show the same thing.
noise_totals :: proc(p: ^Plot) -> (t: Plot, ok: bool) {
	f, on, in_: []f64
	in_name, in_unit := "v(inoise_total)", "V"
	for v in p.vecs {
		switch v.name {
		case "frequency": f = v.re
		case "onoise_spectrum": on = v.re
		case "inoise_spectrum":
			in_ = v.re
			if v.unit == "A/√Hz" do in_name, in_unit = NOISE_TOTAL_CURRENT, "A"
		}
	}
	if len(f) < 2 || len(on) != len(f) || len(in_) != len(f) do return {}, false
	t.name = strings.clone("Integrated Noise")
	t.npoints = 1
	// the values live on the heap: a slice literal would die with this procedure
	out := make([]f64, 1)
	out[0] = noise_band_rms(f, on)
	append(&t.vecs, Vec{name = strings.clone("v(onoise_total)"), unit = strings.clone("V"), re = out})
	inn := make([]f64, 1)
	inn[0] = noise_band_rms(f, in_)
	append(&t.vecs, Vec{name = strings.clone(in_name), unit = strings.clone(in_unit), re = inn})
	return t, true
}

// Between two points the density is taken as a power of the frequency, S = S0·(f/f0)^a, a straight
// line on the logarithmic axes a noise sweep has (exact for white and 1/f noise; straight lines
// on linear axes give a 1/f noise 0.4 % too much at 10 points per decade).
@(private = "file")
noise_band_rms :: proc(f, s: []f64) -> f64 {
	sum := 0.0
	for i in 0 ..< len(f) - 1 {
		f0, f1, s0, s1 := f[i], f[i + 1], s[i] * s[i], s[i + 1] * s[i + 1]
		if f1 < f0 do f0, f1, s0, s1 = f1, f0, s1, s0
		if f0 <= 0 || f1 == f0 || s0 <= 0 || s1 <= 0 {
			sum += 0.5 * (s0 + s1) * (f1 - f0)
			continue
		}
		// ∫ S df = S0·f0·(r^(a+1) − 1)/(a + 1), r = f1/f0; S0·f0·ln r for a = −1
		l := math.ln(f1 / f0)
		e := math.ln(s1 / s0) + l // (a + 1)·ln r
		// (e^x − 1)/x, written so that it stays exact near 0
		sum += s0 * f0 * l * (math.exp(e / 2) * math.sinh(e / 2) / (e / 2) if abs(e) > 1e-12 else 1)
	}
	return math.sqrt(sum)
}
