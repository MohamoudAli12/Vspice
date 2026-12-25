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

// ---------------------------------------------------------------------------
// FFT of transient waveforms (ported from zapped, src/fft.odin). A simulator's time
// steps are not evenly spaced, so the window is first resampled by linear interpolation
// onto an even grid of N = 2^k points.

// In-place iterative radix-2 FFT (len must be a power of two).
fft_inplace :: proc(re, im: []f64) {
	n := len(re)
	if n < 2 do return
	// bit reversal
	j := 0
	for i in 1 ..< n {
		bit := n >> 1
		for j & bit != 0 {j ~= bit; bit >>= 1}
		j |= bit
		if i < j {
			re[i], re[j] = re[j], re[i]
			im[i], im[j] = im[j], im[i]
		}
	}
	for size := 2; size <= n; size <<= 1 {
		ang := -2 * math.PI / f64(size)
		wr, wi := math.cos(ang), math.sin(ang)
		for start := 0; start < n; start += size {
			cr, ci := 1.0, 0.0
			for k in 0 ..< size / 2 {
				a, b := start + k, start + k + size / 2
				tr := re[b] * cr - im[b] * ci
				ti := re[b] * ci + im[b] * cr
				re[b], im[b] = re[a] - tr, im[a] - ti
				re[a] += tr
				im[a] += ti
				cr, ci = cr * wr - ci * wi, cr * wi + ci * wr
			}
		}
	}
}

// Window functions. The amplitudes are corrected for each window's coherent gain, so a sine
// on a bin reads its true amplitude in any of them. Hann is a good default; flat-top reads
// amplitudes between bins most accurately; rectangular has no leakage when the window
// holds a whole number of periods.
FFT_WINDOWS := [?]string{"hann", "hamming", "blackman", "flat-top", "rectangular"}
FFT_WINDOW_NAMES := [?]string{"Hann", "Hamming", "Blackman", "Flat-top", "Rectangular"}

// Index into FFT_WINDOWS of a window name, or -1.
fft_window_index :: proc(name: string) -> int {
	for w, i in FFT_WINDOWS do if w == name do return i
	return -1
}

// Window value at x = k / n (periodic form).
@(private = "file")
window_at :: proc(window: int, x: f64) -> f64 {
	c :: proc(k, x: f64) -> f64 {return math.cos(2 * math.PI * k * x)}
	switch FFT_WINDOWS[clamp(window, 0, len(FFT_WINDOWS) - 1)] {
	case "hann": return 0.5 - 0.5 * c(1, x)
	case "hamming": return 0.54 - 0.46 * c(1, x)
	case "blackman": return 0.42 - 0.5 * c(1, x) + 0.08 * c(2, x)
	case "flat-top":
		return 0.21557895 - 0.41663158 * c(1, x) + 0.277263158 * c(2, x) - 0.083578947 * c(3, x) + 0.006947368 * c(4, x)
	}
	return 1
}

Spectrum :: struct {
	f:     []f64, // bin frequencies [Hz], 0 … f_max
	amp:   []f64, // peak amplitude of each sine component (DC: the mean)
	df:    f64, // bin spacing = 1 / window length
	f_max: f64, // highest frequency returned
	n:     int, // FFT length
}

// value at time x (linear interpolation); i is a starting guess that is moved forward,
// since the resampling walks through t in order
@(private = "file")
sample_from :: proc(t, y: []f64, x: f64, i: ^int) -> f64 {
	n := len(t)
	for i^ < n && t[i^] < x do i^ += 1
	k := i^
	if k <= 0 do return y[0]
	if k >= n do return y[n - 1]
	a := (x - t[k - 1]) / max(t[k] - t[k - 1], 1e-300)
	return y[k - 1] + a * (y[k] - y[k - 1])
}

// Single-sided amplitude spectrum of y(t) over [t0, t1] with a window from FFT_WINDOWS
// (corrected for its coherent gain). The FFT has at least 4 points per simulated point,
// at most max_n (a power of two, ≥ 1024). The results are allocated with allocator.
spectrum_of :: proc(
	t, y: []f64, t0, t1: f64, window: int, max_n := 1 << 18, allocator := context.allocator,
) -> (sp: Spectrum, ok: bool) {
	if len(t) < 4 || len(y) < len(t) || t1 <= t0 do return
	i0 := max(lower_bound(t, t0), 0)
	i1 := min(lower_bound(t, t1), len(t))
	cnt := i1 - i0
	if cnt < 4 do return
	// at least 4 grid points per simulated point on average, power of two
	n := 1024
	for n < 4 * cnt && n < max_n do n <<= 1
	// a waveform of more points than that: what is above the spectrum's band would be folded into
	// it as false peaks. So it is sampled at its own rate and filtered down to 2n points, of whose
	// spectrum the n/2 lowest bins, which nothing is folded into, are kept.
	m := n
	for m < 2 * cnt && m < FFT_MAX_SAMPLES do m <<= 1
	re := resample_even(t, y, t0, t1, m)
	for len(re) > 2 * n do re = decimate_half(re)
	m = len(re)
	im := make([]f64, m, context.temp_allocator)
	T := t1 - t0
	wsum := 0.0
	for k in 0 ..< m {
		w := window_at(window, f64(k) / f64(m))
		re[k] *= w
		wsum += w
	}
	fft_inplace(re, im)
	nb := n / 2
	sp.f = make([]f64, nb, allocator)
	sp.amp = make([]f64, nb, allocator)
	for k in 0 ..< nb {
		sp.f[k] = f64(k) / T
		m := math.sqrt(re[k] * re[k] + im[k] * im[k]) / wsum
		sp.amp[k] = m if k == 0 else 2 * m
	}
	sp.df = 1 / T
	sp.f_max = sp.f[nb - 1]
	sp.n = n
	return sp, true
}

// The most points a waveform is sampled at before it is filtered down (256 MB).
@(private = "file")
FFT_MAX_SAMPLES :: 1 << 25

// Every second point of an even, periodic waveform (len a power of two), after a low-pass filter:
// flat up to 1/8 of its sampling rate, -70 dB from 3/8 on (a half-band filter: its even taps are 0),
// so that nothing above folds into the lower half of the result's band. In g's own memory.
@(private = "file")
decimate_half :: proc(g: []f64) -> []f64 {
	TAPS :: 6 // on each side: 1, 3 … 11 points away
	h: [TAPS]f64
	sum := 0.0
	for &c, k in h {
		d := f64(2 * k + 1)
		c = math.sin(math.PI * d / 2) / (math.PI * d) * window_at(2, 0.5 + d / 24) // Blackman
		sum += 2 * c
	}
	for &c in h do c *= 0.5 / sum
	n, mask := len(g) / 2, len(g) - 1
	out := make([]f64, n, context.temp_allocator)
	for &o, i in out {
		at := 2 * i
		o = 0.5 * g[at]
		for c, k in h do o += c * (g[(at + 2 * k + 1) & mask] + g[(at - 2 * k - 1) & mask])
	}
	return out
}

// y(t) on an even, periodic grid of n points over [t0, t1): t0, t0 + T/n … t1 - T/n, by linear
// interpolation (a simulator's time steps are not evenly spaced).
resample_even :: proc(t, y: []f64, t0, t1: f64, n: int, allocator := context.temp_allocator) -> []f64 {
	out := make([]f64, n, allocator)
	dt := (t1 - t0) / f64(n)
	at := max(lower_bound(t, t0) - 1, 0)
	for k in 0 ..< n do out[k] = sample_from(t, y, t0 + f64(k) * dt, &at)
	return out
}

// A harmonic of a periodic waveform: y = Σ mag·sin(2π·k·f0·t + phase) (phase in degrees, of a sine,
// as SPICE's Fourier analysis gives it); the 0th is the mean, its phase 0.
Harmonic :: struct {
	freq, mag, phase: f64,
}

// The harmonics 0 … nharm of y(t) over [t0, t1], a whole number of periods of f0: their sine
// and cosine parts over an even grid of the window (a DFT at each harmonic's frequency only).
harmonics_of :: proc(
	t, y: []f64, t0, t1, f0: f64, nharm: int, allocator := context.temp_allocator,
) -> (h: []Harmonic, ok: bool) {
	if len(t) < 2 || len(y) < len(t) || t1 <= t0 || f0 <= 0 || nharm < 1 do return
	i0 := max(lower_bound(t, t0), 0)
	i1 := min(lower_bound(t, t1), len(t))
	// at least 4 grid points per simulated point and 32 per period of the highest harmonic
	periods := (t1 - t0) * f0
	// bounded, as is the grid times the harmonics (the work): a long run keeps at least 16 points
	// per period of the highest harmonic (fewer fold what is above it onto it), else there is no
	// result
	cap := min(f64(1 << 24), 2e8 / f64(nharm))
	n := int(min(max(f64(4 * (i1 - i0)), math.ceil(32 * f64(nharm) * periods), 1024), cap))
	if f64(n) < 16 * f64(nharm) * periods do return
	g := resample_even(t, y, t0, t1, n)
	h = make([]Harmonic, nharm + 1, allocator)
	mean := 0.0
	for v in g do mean += v
	h[0] = {0, mean / f64(n), 0}
	for k in 1 ..= nharm {
		s, c := 0.0, 0.0
		// the phase against the run's time 0, not the window's start
		w := 2 * math.PI * f64(k) * f0
		dt := (t1 - t0) / f64(n)
		// the sine and cosine turned on by one step each point (a few times faster than
		// computed anew), and computed anew now and then, so that no error builds up
		rs, rc := math.sincos(w * dt)
		sa, ca: f64
		for v, i in g {
			if i % 256 == 0 do sa, ca = math.sincos(w * (t0 + f64(i) * dt))
			s += v * sa
			c += v * ca
			sa, ca = sa * rc + ca * rs, ca * rc - sa * rs
		}
		s, c = 2 * s / f64(n), 2 * c / f64(n)
		h[k] = {f64(k) * f0, math.sqrt(s * s + c * c), math.atan2(c, s) * 180 / math.PI}
	}
	return h, true
}

// Total harmonic distortion of harmonics_of's result: the harmonics above the fundamental
// against it, as a ratio (0.01 is 1 %).
harmonic_thd :: proc(h: []Harmonic) -> f64 {
	if len(h) < 2 || h[1].mag == 0 do return 0
	sq := 0.0
	for k in 2 ..< len(h) do sq += h[k].mag * h[k].mag
	return math.sqrt(sq) / h[1].mag
}
