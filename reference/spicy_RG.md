# spicy Reference Guide

This guide describes the SPICE directives and trace expressions that spicy adds to the simulator
netlist, and how they behave on each supported simulator: ngspice, Xyce and VACASK. It is written
in the style of the Xyce Reference Guide (`reference/Xyce_RG.pdf`).

Contents

1. Overview
2. Directives
   - 2.1 `.plot`
   - 2.2 `.meas`
   - 2.3 `.step`
   - 2.4 Monte Carlo and worst case
   - 2.5 `.noise`
   - 2.6 `.fra` and the FRA part
3. Trace expressions
   - 3.1 Vectors and probes
   - 3.2 Arithmetic and comparison operators
   - 3.3 Functions
   - 3.4 Units
4. Results
   - 4.1 Noise results
   - 4.2 Integrated noise
   - 4.3 FRA results
   - 4.4 PDF export
   - 4.5 The waveform window and results files
5. Command line
6. Simulator support
   - 6.1 PSpice and LTspice models
   - 6.2 Universal op-amps
   - 6.3 Models from datasheets
   - 6.4 Ferrite bead
   - 6.5 Current-controlled parts, transmission line, coupling, 4-pin MOSFETs
   - 6.6 Digital parts
   - 6.7 Verilog-A devices
7. Examples

---

## 1 Overview

spicy reads the SPICE directives of a schematic (the text items whose *directive* flag is set).
Most directives are passed to the simulator unchanged. Four are handled by spicy itself and are
kept out of the simulator's netlist:

| Directive | Purpose | Handled by |
|---|---|---|
| `.plot` | Show traces after every run | spicy, in the waveform viewer |
| `.meas` | Measure results | spicy, from the saved data |
| `.step` | Sweep a parameter | spicy, one simulator run per value |
| `.fra` | Loop gain of a feedback loop | spicy, one transient run per frequency |

`.noise` is a simulator analysis. spicy translates it for each simulator and gives the same result
names on all three (section 4.1).

spicy checks `.plot`, `.meas`, `.step` and `.fra` before the simulation starts, and for VACASK it also
checks the analyses it translates. A line with an error is reported with the correct form, and
the simulation does not run. Other directives are passed to the simulator, which reports its own
errors.

---

## 2 Directives

### 2.1 `.plot`

**Syntax**

```
.plot EXPR [, EXPR …]
```

**Description**

`.plot` asks for traces to be shown in the waveform viewer after every run. The line is not sent to
the simulator. Each `EXPR` is a trace expression (section 3). Expressions are separated by commas;
commas inside parentheses, as in `V(a,b)`, do not separate them.

Each analysis of a run shows the `.plot` traces it can evaluate, in the viewer's analysis list. For
example, a transient analysis can show `V(out)` but not `onoise_spectrum`. **Tab** moves between
the analyses, and the `.plot` traces of each are shown in the one selected.

If an expression cannot be evaluated in any analysis of the run, the viewer reports it as a
warning. The command line does not use `.plot`.

**Checks before the run**

- The expression must have valid syntax (section 3).
- Every net in `V(...)` and every part in `I(...)` and `Ic(...)` must exist in the schematic.
  Names with a hierarchy (`x1.out`), a bus or a raw vector (`i(@r1[i])`) are checked by the run.

**Examples**

```
.plot V(in), V(out)
.plot V(out) > 0.5
.plot db(V(out)), ph(V(out))
.plot onoise_spectrum
```

**Messages**

Each message names the problem and gives a correct form, for example:

```
.plot "V(outt)": no net "outt" in the schematic. Nets here: N001, out. Correct: V(out)
.plot "V(out": the "(" after "V" is never closed. Correct: V(out)
```

---

### 2.2 `.meas`

**Syntax**

```
.meas tran NAME MAX|MIN|AVG|RMS|PP|INTEG EXPR [FROM=x] [TO=x]
.meas tran NAME FIND EXPR AT=x
.meas tran NAME TRIG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
                     TARG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
```

**Description**

`.meas` measures the results of a run. The results are printed in the status bar, the simulator
log and the command line, and listed in the viewer's **Measurements** table.

spicy computes the measurements from the saved data rather than with the simulator's own `.meas`,
so the same lines give the same results on every simulator. The first word after `.meas` names the
analysis: `tran`, `ac` or `dc`.

- `NAME` is the name of the result, shown in the table and the messages. spicy does not check that
  names are unique.
- `MAX`, `MIN`, `AVG`, `RMS`, `PP` (peak to peak) and `INTEG` (integral) are taken over the
  expression. `FROM=x` and `TO=x` limit the range; without them the whole run is used.
- `FIND EXPR AT=x` gives the value of the expression at `x`, interpolated linearly between the two
  nearest points. `x` outside the run is an error.
- `TRIG` and `TARG` give the time from the trigger's crossing to the target's crossing. The crossing
  is at level `VAL=`. `RISE=n`, `FALL=n` or `CROSS=n` select the n-th rising edge, falling edge or
  crossing of either direction. With none given, the first crossing is used. The target is searched
  after the trigger.

`x` is the first vector of the analysis: time for `tran`, frequency for `ac`, the sweep for `dc`.

A complex result (for example `V(out)` in an AC analysis) is measured by its magnitude. Use `db()`
or `ph()` in `EXPR` to measure another quantity.

**Examples**

```
.meas tran vmax MAX V(out)
.meas tran vavg AVG V(out) FROM=5u TO=10u
.meas tran v2us FIND V(out) AT=2u
.meas tran tdelay TRIG V(in) VAL=0.5 RISE=1 TARG V(out) VAL=0.5 RISE=1
```

**Notes**

- Only `tran` is tested. `ac` and `dc` measurements are implemented but not verified.
- The `WHEN` and `DERIV` options of the simulator's own `.meas` are not supported.

---

### 2.3 `.step`

**Syntax**

```
.step param NAME list V1 V2 V3 …
.step param NAME START STOP INCREMENT
.step dec param NAME START STOP POINTS
.step oct param NAME START STOP POINTS
.step temp list T1 T2 T3 …
.step temp START STOP INCREMENT
.temp T
.temp T1 T2 T3 …
```

**Description**

`.step` runs the simulator once for each value of a parameter. The analysis list has one entry for
all the runs ("Transient Analysis (50 runs)"), and the viewer draws a trace in every run in one
plot: the first run on top in the trace's colour, the others thinner under it, each in a colour of
its own. When several traces in a pane differ from run to run, each run is a shade of its
trace's colour instead, so the runs stay with their trace; a trace the same in every run (the
input source's voltage) does not count. The legend names each run after the trace, in the run's
colour and in the order of the values ("━ R=1k ━ R=2.2k ━ R=4.7k"); a trace with more than 16 runs
(a Monte Carlo's) is counted instead ("V(out) (50 runs)"). A cursor on such a trace reads every run
at its x, each line in the run's colour ("Cursor 1  V(out) [R=1k]: 3.3µs 963.1mV", then "R=2.2k:
776.82mV" …). With
`:step-runs :separate` in the `:waveform` section of `settings.edn`, each run is an entry of its
own in the list ("Transient Analysis [R=2k]"), showing that run only. The measurement table gives a `.meas` for each run,
labelled by value. spicy runs the steps itself, so the same line works on all three simulators. Each run
gets its own netlist, with the value set where the netlist defines the parameter:

- `.param NAME=value` (ngspice and Xyce), or `NAME=value` in `parameters` (VACASK), is changed in
  place.
- If the netlist does not define the parameter, spicy adds `.param NAME=value` before `.end`
  (ngspice and Xyce), or `parameters NAME=value` before the `control` block (VACASK).

`.step dec` and `.step oct` (LTspice's) step from START to STOP with POINTS values per decade or
per octave: `.step dec param RL 100 10k 2` runs 100, 316.228, 1000, 3162.28 and 10000.

`.step temp` steps the temperature, in °C, in the list and START STOP INCREMENT forms; the runs
are labelled `temp=-40`, `temp=25` … Each run's netlist is built at its temperature, as the option each
simulator reads: `.options temp=` (ngspice), `.options device temp=` (Xyce; Xyce has no `.temp`),
`options temp=` (VACASK). The run's temperature replaces any `.temp` of the schematic.

`.temp T` sets the temperature of a run without `.step`, the same option on every simulator. A
`.temp` of several temperatures (as PSpice and HSPICE read it) is a `.step temp list` of them.

`START STOP INCREMENT` includes `STOP` when the values reach it, and gives at most 500 values. A
`list` has no limit. A schematic has at most one `.step` line (a `.temp` of several temperatures
counts as one).

**Examples**

```
.param R=1k
.step param R list 1k 2.2k 4.7k
.step param C 1n 10n 1n
.step temp list -40 25 85 125
.step temp -40 125 15
.temp 85
```

**Notes**

- Parameters and the temperature are stepped. Device, model and data-table sweeps are not
  supported, although Xyce and VACASK can run them natively.
- Each value is a separate run, so a sweep of `n` values runs the simulator `n` times.

---

### 2.4 Monte Carlo and worst case

**Syntax**, in part values and directives, as in LTspice:

| Function | Value |
|---|---|
| `mc(x, y)` | `x·(1 + y·u)`, `u` uniform in −1 … 1: `x` within ±`y` (a tolerance) |
| `flat(x)` | uniform in −`x` … `x` |
| `gauss(x)` | normal, mean 0, σ = `x` |
| `wc(x, y)` | `x·(1 − y)` or `x·(1 + y)`: the worst cases, by the run number |

**Description**

A Monte Carlo analysis is a `.step` with these functions in the values; the stepped parameter
need not be used anywhere:

```
R1 … {mc(1k, tol)}
C1 … {mc(1n, tol)}
.param tol=0.05
.step param run 1 100 1
```

spicy draws the numbers and writes them into each run's netlist, so the same schematic runs on all
three simulators, with the same numbers on each. A function whose arguments are numbers becomes a
number (`R1 out in {1041.7}`); one with a parameter in them becomes an expression with the drawn
number in it (`{((1k)*(1+(tol)*(-0.98)))}`). A function outside braces gets braces.

- Each place a function is written draws its own number: `R1 {mc(1k,0.01)}` and
  `R2 {mc(1k,0.01)}` differ. A `.param` with a function gives every part that uses it the same
  number (matched parts).
- The numbers follow from the run's `.step` value, not from the time: a run repeats with the same
  numbers, and `.step param run 101 200 1` draws others than `1 100 1`.
- `wc`: the k-th `wc()` in the schematic (parts in order, then directives) is `x·(1 + y)` when bit
  k of the run number is set, else `x·(1 − y)`. The run number is the `.step` value. Runs 0 to
  2^N − 1 go through every corner of N parts; run −1, and a run without `.step`, is the nominal
  `x`: `.step param run -1 3 1` for two parts.
- Without `.step` the functions are drawn once (`--netlist` shows that netlist).
- The netlists, raw files and logs of each run go in the `mc/` folder of the schematic's run
  folder, named `<name>.mc1` … (section 4). A `.step` without these functions writes them to
  `step/`.
- ngspice's `gauss(nom, rvar, sigma)` (three arguments) and a model's `mc=` parameter are left as
  they are.

**Results**

Every run's traces are drawn (section 2.3). Each `.meas` gives one row per run and, first, a
**Monte Carlo** row over all runs: the mean, the standard deviation σ (also as a percentage of the
mean), the minimum and the maximum:

```
trise over 50 runs: mean 2.192 µs, σ 92.8 ns (4.23 %), min 1.999 µs, max 2.39 µs
```

See `examples/monte_carlo.edn`.

---

### 2.5 `.noise`

**Syntax**

```
.noise V(OUT) SOURCE dec|oct|lin POINTS FSTART FSTOP
```

**Description**

`.noise` runs a noise analysis. `OUT` is the output node, `SOURCE` is the input source to which
input-referred noise is related, and `POINTS` is the number of points per decade (`dec`), per
octave (`oct`) or in total (`lin`). `FSTART` and `FSTOP` give the frequency range.

For `lin`, VACASK counts intervals rather than points (`points=N` gives N+1 frequencies), so spicy
passes `POINTS - 1` to VACASK and all three simulators sweep the same frequencies. `dec`, `oct`
and `lin` have been tested on all three. With `oct 10` from 10 Hz to 1 MHz, which is not
a whole number of octaves, VACASK ends exactly at `FSTOP`, while ngspice and Xyce stop at the last
whole step before it, so VACASK gives one more point (168 against 167).

Results are noise spectral densities in V/√Hz, named the same on every simulator (section 4.1).
Show them with `.plot onoise_spectrum` or `.plot inoise_spectrum`.

**Examples**

```
.noise V(out) V1 dec 10 10 1Meg
.plot onoise_spectrum
```

**Notes**

- Xyce runs only its `.noise` analysis for a schematic. If the schematic also has `.tran`, `.ac`,
  `.dc` or `.op`, those are not run on Xyce, and spicy warns about it. Use ngspice or VACASK to run
  them together, or keep the noise analysis in its own schematic (as `examples/noise.edn` does).
- Xyce 7.10 rejects `V(out,ref)`, although its Reference Guide documents the form: it fails with
  `Netlist error: Cannot convert '' to integer for expression PTS_PER_SUMMARY`, with any reference
  node. spicy refuses the form for Xyce before the run, with `Xyce does not accept a reference node
  in the output`. Use `V(out)` on Xyce, or run `V(out,ref)` on ngspice.
- On VACASK, spicy translates one output node, `V(out)`, and refuses `V(out,ref)`. VACASK itself
  accepts a node pair, but spicy does not translate it yet.
- Input-referred noise is labelled V/√Hz and its total V. That holds for a voltage source as
  `SOURCE`; with a current source the values are in A/√Hz and A, but spicy still labels them V.

---

### 2.6 `.fra` and the FRA part

**Syntax**

```
.fra FSTART FSTOP [options]
.fra dec|oct|lin POINTS FSTART FSTOP [options]

options: amp=VALUE settle=TIME cycles=N dtmax=TIME uic startup
```

**Description**

`.fra` measures the loop gain of a feedback loop in the time domain, as a frequency response
analyser does on the bench. It is meant for switching power supplies, which an `.ac` analysis
cannot linearise, but it works on any loop.

Place an **FRA injection** part (*Sources*) in series in the loop. Connect its **OUT** pin to the
side the loop drives (a converter's output) and its **FB** pin to the side that feeds back (the
top of the feedback divider). Without `.fra`, the part is a 0 V source, so it acts as a wire.

spicy runs one transient for each frequency. All other analyses in the schematic are left out,
with a warning, and the runs go in parallel, one per processor core. In each run, the FRA part
injects a sine of amplitude `amp`, starting at `settle`. spicy skips the first 2 periods, then
fits the sine over the next `cycles` periods on both sides of the part. The fit is a Hann-weighted
least-squares fit of the sine plus a slow quadratic drift, so it rejects switching ripple and an
operating point that is still creeping. Writing `x = V(OUT)` and `y = V(FB)` (so that
`y − x` is the injection), the loop gain is

```
loop_gain = −x / y
```

`FSTART FSTOP` alone gives 10 points per decade. `dec`, `oct` and `lin` work as in `.ac`.

| Option | Default | Meaning |
|---|---|---|
| `amp=` | 10m | Amplitude of the injected sine, in V |
| `settle=` | The stop time of the schematic's `.tran`, else 0 | When the injection starts: the time the circuit needs to reach steady state |
| `cycles=` | 5 | Periods measured at each frequency |
| `dtmax=` | None | Longest time step. spicy always limits the step to 1/50 of the injected period |
| `uic`, `startup` | Off | As for `.tran` (`startup` ramps the sources up over 20 µs, as in LTspice) |

Results are described in section 4.3.

**Examples**

```
.fra 100 100k
.fra dec 20 100 100k amp=20m settle=3m
.tran 3m                      ; settle= defaults to this stop time
```

**Differences from LTspice**

- LTspice keeps the frequencies, amplitude and delay on its FRA device and runs a single long
  transient. In spicy everything is on the one `.fra` line, and the FRA part has no settings.
  Each frequency is a separate run, so the runs go in parallel.
- `settle=` defaults to the stop time of the `.tran` the schematic already has. A schematic that
  shows the start-up with `.tran 3m` only needs a `.fra` line added.
- spicy computes the crossover and the margins itself. It also warns when the circuit is not in
  steady state while it is measured.

**Notes**

- Choose an injection that is small next to the signals of the loop but large next to the
  simulator's resolution. The simulator places a comparator's switching edge only to within a
  time step, so the duty-cycle modulation of a small injection can be lost. If the curve of a
  switching converter is ragged, or flat where it should fall, raise `amp=` (to 50m–200m, say) or
  lower `dtmax=`. In a test buck at 100 kHz with an ideal comparator, `amp=10m` gave a flat loop
  gain, while `amp=200m` matched the averaged model to within about 1 dB.
- If a frequency is not in steady state (the circuit drifts, or the loop still rings, by more
  than 20% of the injection while it is measured), spicy names it in a warning. Raise `settle=`
  if the circuit has not finished starting up, or raise `cycles=` if the phase margin is low and
  the loop rings for a long time.
- A schematic has at most one `.fra` line and one FRA part. `.fra` cannot run together with
  `.step`.
- The netlists, raw files and logs of each frequency go in the `fra/` folder of the schematic's
  run folder (section 4). `--netlist` prints the first frequency's netlist.
- On a linear loop, `.fra` gives the same result as an `.ac` loop gain within about 0.1 dB and
  0.1° (`examples/fra_loop.edn`, with ngspice, Xyce and VACASK).

---

## 3 Trace expressions

Trace expressions are used in `.plot`, in `.meas`, in the waveform viewer and with `--trace`.

### 3.1 Vectors and probes

| Form | Meaning |
|---|---|
| `V(NODE)` | Voltage of a net, relative to ground |
| `V(A,B)` | Voltage of net A relative to net B |
| `I(PART)` | Current through a part (for example `I(R1)`) |
| `Ic(PART)` | Collector current of a transistor, or the current of a named pin of a part |
| `time`, `frequency` | The x axis of the analysis |
| `pi` | The constant π |
| `1.5k`, `10m`, `4.7u`, `1Meg` | Numbers with an engineering suffix |
| `1kohm`, `1us`, `1nF`, `2.5mA` | Numbers with a unit (section 3.4) |
| vector name | Any vector of the result, for example `onoise_spectrum` |

### 3.2 Arithmetic and comparison operators

| Operator | Meaning |
|---|---|
| `+` `-` `*` `/` `^` | Arithmetic. Unary `-` is allowed. |
| `<` `>` `<=` `>=` | Comparison. Gives 1 where the comparison holds, otherwise 0. |
| `==` `!=` | Equality and inequality, the same form of result. |

Comparisons give one value per point, so they can be used in arithmetic:
`(V(out) == 1) + (V(out) <= 1) * 10` gives 10, 11 and 0 where `V(out)` is 0, 1 and 2.

Comparisons use the real part of each value. On AC results, compare `mag(V(out))` or
`db(V(out))` instead of `V(out)`.

### 3.3 Functions

| Function | Result |
|---|---|
| `abs(x)`, `mag(x)` | Magnitude |
| `sqrt(x)`, `exp(x)`, `ln(x)`, `log10(x)` | Square root, exponential, natural and base-10 logarithm. `log(x)` is the same as `ln(x)`. |
| `db(x)` | 20·log₁₀ of the magnitude, in dB |
| `ph(x)`, `phase(x)` | Phase in degrees |
| `re(x)`, `im(x)` | Real and imaginary parts, also named `real(x)` and `imag(x)` |
| `sin(x)`, `cos(x)`, `tan(x)`, `atan(x)` | Trigonometric functions |
| `d(x)` | Derivative with respect to the x axis |
| `int(x)` | Running integral with respect to the x axis |
| `min(a, b)`, `max(a, b)` | Per point minimum or maximum. A one-point argument applies to all points. |
| `if(cond, a, b)` | Per point: `a` where `cond` is nonzero, otherwise `b`. A one-point argument applies to all points. On AC results, a complex `cond` counts as nonzero when either part is. |

`if` takes three arguments, `min` and `max` two, and every other function one. The number of
arguments is checked before the run. Examples:

```
if(V(out) > 0.5, V(out), 0)     shows V(out) only while it is above 0.5 V
if(V(out) > 0.5, 1, 0)          a 1/0 flag per point
```

Errors found before the run show a correct form, for example
`.plot "if(V(out), 1)": if() takes 3 arguments, not 2. Correct: if(V(out) > 0.5, 1, 0)`.
Errors found while evaluating, after the run, are shown as warnings in the viewer, and in the
`--trace` output on the command line.

### 3.4 Units

Every result has a unit, worked out from the expression:

| Expression | Unit |
|---|---|
| `V(out) * I(R1)` | W |
| `V(in,out) / I(R1)` | Ω |
| `I(R1) / V(out)` | S |
| `int(I(C1))` | C |
| `d(V(out))` in a transient analysis | V/s |
| `d(db(V(out)))` in an AC analysis | dB/Hz |
| `V(out)^2` | V² |
| `sqrt(onoise_spectrum^2)` | V/√Hz |
| `V(out) + 1`, `max(V(out), 0.5)`, `if(c, V(out), 0)` | V |
| `V(out) + I(R1)` | none: the units differ |
| `V(out) > 0.5`, `ln(V(out))`, `sin(V(out))` | none |
| `db(V(out))`, `ph(V(out))` | dB, ° |

- `*` and `/` combine units, and `^` and `sqrt` take powers of them. Units are kept as powers of V,
  A and s, so a result is written as the named unit when there is one: Ω, S, F, H, W, C, J, Hz.
- `+`, `-`, `min`, `max` and `if` keep the unit their operands share. A plain number takes the unit
  of the other operand, so `V(out) + 1` is in V. Operands in different units give no unit.
- `d()` divides by the unit of the x axis (s, Hz, or the sweep), and `int()` multiplies by it.
- dB and ° are outside this algebra. They are kept with a plain number, and written out over
  another unit, as in dB/Hz; otherwise they are dropped.

**Numbers with a unit**

A plain number has no unit, so `I(R1) * 1k` is in A. To give a number a unit, write the unit after
the SPICE scale factor: `I(R1) * 1kohm` is in V, and `d(V(out)) * 1us` is in V.

| Unit | Write |
|---|---|
| V, A, s | `1V`, `2.5mA`, `1us` |
| Ω | `1kohm` (the letter Ω cannot be typed in an expression) |
| F, H | `1nF`, `10uH` |
| Hz | `1Hz`, `1megHz` |
| W, C, J | `1mW`, `1nC`, `1J` |

SPICE reads the scale factor before the unit, and the expression does the same:

- `1F` is 1 femto with no unit, because `F` is the femto scale factor. A number in farads needs a
  scale factor before the `F`: `1nF`, `100uF`.
- `1MHz` is one milli hertz. Write `1megHz` for a megahertz.
- Letters that name no unit, as in `1kx`, give a plain number.

---

## 4 Results

Each schematic's run files go in a folder of its own, named after it: `test.edn` writes into
`test/`, beside the schematic (`:output-dir` in `settings.edn` can put the folders in the state
folder or a folder you choose). The runs of a `.fra`, a Monte Carlo and a `.step` go in folders of
their own inside it. VACASK writes into a `vacask/` folder inside it, with its own `fra/`, `mc/`
and `step/`:

```
test.edn
test/
  test.net  test.raw  test.log  test.out      one run
  fra/      test.fra1.net  test.fra1.raw …    .fra, a run per frequency
  mc/       test.mc1.net   test.mc1.raw …     Monte Carlo, a run per .step value
  step/     test.step1.net test.step1.raw …   .step, a run per value
  vacask/   test.sim  tran1.raw  fra/  mc/  step/
```

The files spicy writes carry a comment line with a link to spicy:
`* generated by spicy <version> – https://github.com/MohamoudAli12/spicy`. It is the second line
of a netlist (after the title, `//` for VACASK) and the second of a schematic or a datasheet file
(`;;`). A model library from a datasheet has it too, and so does a model copied into the library
by an import (`* generated by spicy from <file> – …`, above the vendor's text; importing a copy
again keeps one line). Only netlists give the version. A PDF has it in its properties (Creator),
not on the page. CSV exports have none: CSV has no comments.

### 4.1 Noise results

All three simulators give the same vector names for a noise analysis:

| Vector | Unit | Meaning |
|---|---|---|
| `frequency` | Hz | Frequency points |
| `onoise_spectrum` | V/√Hz | Output noise spectral density at `OUT` |
| `inoise_spectrum` | V/√Hz | Input-referred noise spectral density |

The plot is named **Noise Spectral Density Curves** on all three.

Simulators give their densities in different forms. Xyce writes power densities (V²/Hz) to a file
beside the netlist, `<netlist>_noise.dat`. VACASK writes power densities in its raw file. spicy
takes the square root of each, so the values are in V/√Hz. VACASK has no input-referred spectrum;
spicy computes it as the output spectrum divided by the square root of the gain (`|H|²`).

### 4.2 Integrated noise

The integrated noise is the RMS noise voltage over the frequency band. It is the square root of
the integral of the squared spectral density over the sweep (trapezoidal rule):

```
v(onoise_total) = sqrt( ∫ onoise_spectrum² df )
v(inoise_total) = sqrt( ∫ inoise_spectrum² df )
```

ngspice writes its own integrated noise. For Xyce and VACASK spicy computes it from the spectrum,
and the plot is named **Integrated Noise** on all three.

The result depends on the number of points the simulator writes. The integral is evaluated on the
sweep points only, so a coarse sweep gives a less accurate total. ngspice's own totals also change
with the sweep. For the RC example (`examples/noise.edn`, 1 kΩ and 1 nF, 10 Hz to 1 MHz):

| Sweep | Output total: ngspice / Xyce, VACASK | Input total: ngspice / Xyce, VACASK |
|---|---|---|
| `dec 5` | 1.921 µV / 1.957 µV | 4.872 µV / 4.071 µV |
| `dec 50` | 1.931 µV / 1.931 µV | 4.145 µV / 4.071 µV |
| `dec 1001` | 1.931 µV / 1.931 µV | 4.075 µV / 4.071 µV |

Use a fine sweep when the totals matter. The input noise of this circuit is flat at 4.071 nV/√Hz,
so 4.071 µV is its exact total over the band.

Integrated values are listed in the viewer's **Values** table, with one row per one-point result.

---

### 4.3 FRA results

A `.fra` run has one plot, *Frequency Response Analysis*. It shows like an AC result, as a Bode
plot. Its vectors are:

| Vector | Meaning |
|---|---|
| `frequency` | The injected frequencies |
| `loop_gain` | The loop gain `−V(OUT)/V(FB)`, complex |
| `v(<OUT net>)`, `v(<FB net>)` | The phasors of the two sides |

The viewer shows `loop_gain` after the run. spicy also measures three values and shows them in
the measurement table, the status bar, the log and the command-line output:

| Name | Value |
|---|---|
| `fc` | Crossover: where \|loop_gain\| falls through 0 dB, interpolated in log frequency |
| `pm` | Phase margin: 180° + ∠loop_gain at `fc`. The phase is unwrapped along the frequencies |
| `gm` | Gain margin: −\|loop_gain\| in dB where the phase passes −180°, at the first such frequency above `fc` ("unlimited" if it never does) |

The transients of each frequency are not kept in the viewer. Their raw files stay in the
run folder's `fra/` folder.

---

### 4.4 PDF export

*File › Export PDF…* writes a PDF of the schematic and its results. Its dialog lists the parts it
can hold. A part that cannot go in now is greyed, with the reason under it:

| Part | What it shows | Greyed when |
|---|---|---|
| Schematic | the drawing, fitted to a landscape page | never (an empty one says so) |
| Waveforms | the panes, traces, legends, markers and cursors as the viewer shows them, under the analysis and the simulator's version | not run yet, still running, the run failed, only one-point results, no traces in the viewer |
| Simulation | the simulator, its version (the program asked with `-v`), its program, the run's summary and time, the number of `.step`, Monte Carlo or `.fra` runs, the directives, the analyses with their points, the warnings | never (before a run: the simulator that would run it) |
| Every simulator | each simulator of `settings.edn`: its version and program, or "not found" | never |
| Measurements | the `.meas` results | no `.meas` results |
| Values | the operating point and other one-point results | none in the run |
| Part list | name, value and kind of each part | no parts |
| Netlist | the netlist for the chosen simulator | never |
| Simulator output | the simulator's log | no run yet |

Every page is the same: A4 or Letter on its side, a white page with a light theme's colours or
the theme's own (the text pages in its text, muted and error colours on its background). The
choices are remembered. *Save to* is the schematic's results folder (§4, `test/`
for `test.edn`: beside the run's files, not in VACASK's `vacask/`), named after it (`test.pdf`).
Type another path, or pick one with *Browse…*: a relative path is from the schematic's folder,
a folder gets the schematic's name in it, and `.pdf` is added when missing. The path stays for
the schematic until it is closed. When the schematic was changed after the run, the
waveform page says that the waveforms are of the circuit before the change, and so does the
Simulation part. The text is in the PDF's standard fonts (Helvetica, Courier), so a few signs are
written out: Ω as Ohm, √ as rt (nV/rtHz).

### 4.5 The waveform window and results files

*View › Waveforms in their own window* (**Ctrl+Shift+W**, *Pop out* above the plots) moves a
schematic's waveforms into a window of their own. That window is a separate process, the same
program started as `spicy --waves --link`. A crash there (a raw file it cannot cope with, a bug in
the plotting) leaves the schematic's process running. The schematic shows a message, keeps the
traces, and does not draw the waveforms in its own window straight away, in case what crashed
the viewer would crash it too. *View › Waveforms in their own window* starts a new viewer;
*View › Waveforms* shows them in the main window. If the schematic's process ends instead, the
viewer stays open with its waveforms, as a viewer of results files.

The schematic sends its viewer what it needs on the viewer's standard input:

- when the window opens: the schematic, its traces and its simulator;
- after each run, or *Simulate › Load last results*: the schematic again. The viewer reads the
  run's results from the run folder (§4) as *Load last results* does, and works out the `.meas`
  and `.plot` directives itself;
- each probe click: the trace (a click with Ctrl: a new pane).

The viewer sends its traces and panes back when they change. They are saved in the schematic's
file, and they are what the main window shows when the waveforms come back. Closing the window
(or its *Dock* button, or *View › Back into the schematic's window*) puts the waveforms back into
the main window. While a run is going, the window shows its results when the run ends, not as
they are written. The waveform pane inside the main window draws them as it always has. Both
processes save spicy's state file (`prefs.edn`): each writes only the entries it has changed, so
the window's place (`:wave-window`) and the schematic's tabs never overwrite each other.
`:waveform :pop-out-full-screen true` in `settings.edn` opens the window full screen.

**Results files.** `spicy --waves FILE …`, *File › Open results…* (**Ctrl+Shift+O**), or a file
dropped on a window of spicy opens results files in a viewer of their own, a tab each. Opening one
from the schematic's window starts that viewer; in the viewer, the file gets a tab there.

| File | What is read |
|---|---|
| `.raw` | the plots of a raw file: ngspice, Xyce, VACASK, LTspice saved as ASCII; binary or ASCII. Noise spectra get their units and the integrated noise, as after a run |
| `.csv` `.tsv` `.txt` | a table of numbers: a column per signal, the first the sweep |

A table's cells are separated by tabs, semicolons, commas or spaces, whichever its first row
has, in that order; with semicolons a comma is a decimal point (`1,5;2,3`). A first row that is
not all numbers names the columns; without one they are `x`, `col2`, `col3` … Blank lines and
lines starting with `#` or `;` are skipped, and an empty cell is a gap in the trace. The
sweep's name says the analysis: `time` a transient, `freq…` (or any complex column) an AC
analysis, anything else a DC sweep. Complex values are read in three forms:

- LTspice's *Export data as text* of an AC analysis: `(-3.0103dB,-45°)`, or `(0.5,-0.5)` (real,
  imaginary);
- spicy's *Export CSV* of all vectors (no traces shown): `mag(X)` and `ph(X)`, a magnitude and a
  phase in degrees;
- the viewer's *Export CSV* of an AC trace: `X` (dB) and `ph(X)`.

Numbers may have engineering suffixes (`2.2k`, `0.25m`). A file opens with nothing plotted. The
*Signals…* list above the plot, beside the analysis, holds the analysis's signals: picking one
plots it, in the selected pane, and picking it again takes it away. A dot marks those plotted.
*+ Trace* takes an expression of them (§3), such as `V(out)/V(in)` or `db(V(out))`. **F5** (or
*File › Reload*) reads the file again. The traces stay, as they do when a schematic runs again
(`:waveform :keep-traces`).

## 5 Command line

```
spicy --waves [file.raw | file.csv …]      the waveform viewer by itself (§4.5)
spicy --run <file> [--sim <id>] [--csv out.csv] [--points] [--edn | --json | --text]
spicy --run <file> --trace 'EXPR' [--trace 'EXPR' …]
spicy --do <file> file/export-pdf [out.pdf] [--sim <id>] [--parts PART,…] [--trace 'EXPR' …]
      [--no-run] [--theme] [--letter]
```

- `--sim <id>` selects the simulator (`ngspice`, `xyce` or `vacask`).
- Output is EDN by default. `--json` gives JSON, and `--text` gives readable text.
- `--csv out.csv` writes the last analysis with traces to a CSV file. One-point results (operating
  point, integrated noise) are skipped.
- `--trace EXPR` gives the range and last value of a trace expression. It may be repeated.
- `--points` adds every value of every vector to the EDN or JSON output. Without it, each real
  vector gives its last value and its range, and each complex vector its last magnitude and
  phase. `--text` ignores it.

`--run` gives the `.meas` results and the plots of the run, so these work without the viewer.

`file/export-pdf` writes the PDF of §4.4 (without `out.pdf`: into the results folder) as the GUI
does after opening the file and running it:
the traces are those saved with the schematic, its `.plot` directives' and each `--trace`.
`--no-run` exports without running. `--parts` names the parts (`schematic waveforms simulation
simulators measurements values parts netlist log`; by default `schematic,waveforms,simulation,
measurements,values`); those it names that cannot go in are listed at the end of the PDF. The
output gives the file, the simulator, the run's summary and the parts left out with why
(`:skipped`). `--theme` uses the theme's colours, `--letter` US Letter paper.

---

## 6 Simulator support

| Feature | ngspice | Xyce | VACASK |
|---|---|---|---|
| `.plot` | Yes | Yes | Yes |
| `.meas` (`tran`) | Yes | Yes | Yes |
| `.step` (parameter values) | Yes | Yes | Yes |
| `.noise` (`onoise_spectrum`, `inoise_spectrum`) | Yes | Yes | Yes |
| Integrated noise | Simulator's own | Computed by spicy | Computed by spicy |
| `.noise` alongside other analyses | Yes | No: Xyce runs only `.noise` | Yes |
| `.noise` output node | `V(out)` or `V(out,ref)` | `V(out)` only (Xyce 7.10 rejects `V(out,ref)`) | `V(out)` only (spicy's translation) |
| `.noise` `lin` sweep | Yes | Yes | Yes (spicy converts the count) |
| `.fra` (loop gain, margins) | Yes | Yes | Yes |
| Runs of `.step` / `.fra` in parallel | Yes | Yes | No: one after the other (VACASK writes each analysis's raw file under the same name) |
| `.dc` of two sources | Yes | Yes | Yes (two nested sweeps, the second source outer) |
| `.nodeset` | Yes, but a bistable circuit can still end at its metastable point | Yes | Yes (`nodeset=` on each analysis that solves an operating point; not with `uic`) |
| `.ic`, a capacitor's `IC=`, an inductor's `IC=` with `uic` | Yes | Yes | Yes (the analysis's `ic` list; an inductor's as its branch current; inside subcircuits too, below) |
| `SFFM` sources | Yes | Yes | Yes (a behavioural source of its formula) |
| `.func` | Yes | Yes | Yes (its body in place of each call: in `.param` lines, B sources and subcircuit lines) |

Parameters and numbers. LTspice's `.param Duty 0.46` (no `=`; ngspice, Xyce and VACASK stop at
it) is written `.param Duty=0.46`, and `.param Tsw 1/Fsw` as `.param Tsw={1/Fsw}`. `1µ` (as
LTspice writes it) is `1u` for every simulator: Xyce stops at `µ`. For VACASK, whose names are
case-sensitive where SPICE's are not, parameter names and expressions are lower case (`{D/FS}`
uses `.param Fs=500k`); the numbers of its parameters and expressions are real (VACASK's `1/2`
is integer division, 0; SPICE's is 0.5) and without units (`5V` is `5.0`, `100KHz` is
`100000.0`: VACASK stops at `5v`).

Functions. The same function name means different things on different simulators, and each lacks
some of the others' (found by running each on the three). spicy keeps PSpice's and LTspice's
meaning (ngspice's where it has the function) and writes, for each simulator, a form it reads with
that meaning, in `.param` lines, part values and B sources:

| Function | Meaning | What spicy writes |
|---|---|---|
| `x^y` | x to the y | `x**y` for Xyce (its `^` is a boolean XOR) and VACASK |
| `-x^2`, `-x**2` | −(x²) | `-(x**2)` for VACASK (its minus binds tighter: `-2**2` is 4 there) |
| `log(x)` | ln x | `ln(x)` for Xyce (its `LOG` is log10) |
| `pwr(x,y)` | \|x\|^y | `pow(abs(x),y)` for each (ngspice's keeps the sign of x) |
| `pwrs(x,y)`, `stp(x)`, `uramp(x)` | sgn(x)\|x\|^y, x > 0, max(x,0) | `?:` for ngspice and VACASK |
| `limit(x,a,b)` | x within a and b | `max(min(…))` for each (ngspice gives 0 without a word) |
| `u(x)` | 1 above 0, 0.5 at 0, 0 below | `?:` for each (not in Xyce) |
| `buf(x)`, `inv(x)` | x > 0.5 as 1 or 0, and the opposite | `?:` for each (in none) |
| `hypot(x,y)`, `round(x)` | √(x²+y²); halves away from 0 | `sqrt(…)`, `floor(…)` for ngspice and Xyce |
| `atan2(y,x)` | the angle of (x,y), −π…π | `atan` and `?:` for ngspice (none) and VACASK's parameters (whose `atan2` gives atan(y/x), and NaN at (0,0)) |
| `fmod(x,y)` | remainder with x's sign | `floor` for ngspice (none) and in VACASK's Verilog-A |
| `nint(x)` | nearest integer, halves to the even one | `floor` and `fmod` for Xyce and VACASK (theirs go away from 0) |
| `sqrt(x)` | 0 below 0 | `sqrt(max(x,0))` for ngspice (which stops there) |
| `sgn(0)` | 0 | `?:` for VACASK (its parameters give 1) |
| `if(c,a,b)`, `ternary_fcn(c,a,b)` | c ? a : b | `?:` for VACASK; `ternary_fcn` also for Xyce; a ternary in a Xyce B source in braces |
| `table(x, x1,y1, …)` | piecewise linear, held at the ends | `?:` for ngspice (or `pwl()` if a point is a parameter) and VACASK |
| `int(x)`, `ceil(x)` | towards 0; up | for VACASK's Verilog-A (OpenVAF cannot compile `ceil`) |

Xyce's physical constants (k/q) differ from ngspice's and VACASK's in the 5th digit: a diode's
current at 0.65 V differs by 0.07 %. Internal nodes (a transistor's RB, RC, RE, a JFET's RS) make
ngspice's and VACASK's results differ by up to 3e-4 at the default `reltol`; with `.options
reltol=1e-7 vntol=1e-10 abstol=1e-15` (passed to VACASK as its `options`) they agree.

Analyses. An `.ac`, `.noise` or `.dc` line that is missing what every simulator needs is an
error before the run, the same on each. Each simulator handles such a line differently: ngspice
runs `.ac dec 1 100Meg` (no stop frequency) and gives a few meaningless points, while Xyce
refuses it. `.ac` and `.noise` need `dec`, `oct` or `lin`, the points (at least 1), a start
frequency above 0 (0 is allowed for `lin`) and a stop frequency no lower than the start. A value
in braces or a parameter's name is left to the simulator. `.dc` needs a source, start, stop and
step, or one of the simulators' longer forms (`LIST`, two sources).

Part values. A value that is a name followed by parameters (`ferrite R=1k`, `uopamp2 GBW=5Meg`,
`MYAMP PARAMS: gain=2`, `NMOS W=10u L=1u`) is written on the schematic as the name alone. To show
the parameters too, tick *Show the parameters on the schematic* in the part's dialog; the
choice is saved with the part (`:show-params true`) and can be set from the command line
(`--set file.edn FB1.show-params=true`). The netlist always has the parameters. Values of any
other form are written whole: `1k`, `PULSE(0 1 1u)`, `V=V(a)*2`, a transformer's
`Lp=1m Ls=1m k=0.999`.

Part names. SPICE takes an element's kind from the first letter of its name; LTspice lets a part
have any name. A part whose name does not start with its kind's letter gets it in front in a
SPICE netlist, as LTspice does: a current source `Loadstep` is `ILoadstep` (as written it would
be an inductor). For VACASK, whose names are free, only a name that is one of its keywords gets
the letter: a resistor `Load` is `rload` (`load …` at the start of a line loads a device file).
`I(Loadstep)` and `I(Load)` in plots, probes and `.meas` find them either way.

VACASK has no initial condition inside a subcircuit, but its analysis takes a node by its path
(`"x1:ss_cap"`). spicy writes there, for each instance, the `.ic` lines and the capacitors' and
inductors' `IC=` of its subcircuit and of the instances inside it, with the subcircuit's
parameters worked out for that instance: TI's LMR50410 with `PARAMS: MODE=1` (its steady-state
start) has `IC={VREF*MODE}` and `.IC V(VCOMP)={MODE}`, which VACASK gets as `"x1:ss_cap",
((1.0)*(1.0))` and `"x1:vcomp", ((1.0))`. PSpice's `.IC V(n) v` (no `=`) is read too. A node
gets one value: a device's `IC=` before an `.ic`, as SPICE gives it precedence (VACASK stops at
two: "Conflicting forces for node"). The value also goes to the nodes of the same net that 0 V
sense sources tie it to (`p` and `x1_a` around the source that measures `I(X1)`): with `uic`
VACASK starts every node not in the list at 0, and the net would start at two voltages. A value
using a name that is no parameter of the subcircuit is left out, with a warning. `IC=0` is left
to `uic`, which starts from 0 anyway.

LTspice's `.tran … startup` ramps the independent sources up from zero over the first 20 µs.
No simulator here has it: ngspice's `.option ramptime` needs a build option (`XSPICE_EXP`) its
usual builds lack, and is ignored without it; Xyce's `NOOP` and VACASK's `icmode="uic"` start
from zero with the sources at full value. spicy takes `startup` off the `.tran` line and writes
each source of the schematic with a DC value as `DC v PWL(0 0 20u v)`: the transient ramps up as
LTspice's, and an `.op` or `.ac` still sees `v`. Sources that change with time (`PULSE`, `SIN`,
`PWL` …) stay as written, with a warning when they are not 0 at t = 0; LTspice ramps those too.
Sources in subcircuits are not ramped, as in LTspice.

### 6.1 PSpice and LTspice models

An imported library's parts keep their names. The subcircuits and models its parts are built
from get the file's name in front (`TPS62480_TRANS__AND2_BASIC_GEN`): TI's files use the
same names for other circuits (`D_D1` in 670 files, in 135 versions), and spicy finds a
subcircuit by its name in all the libraries. A building block is a subcircuit or `.model` at
the file's top level that a subcircuit of the file uses. A model a subcircuit defines inside
itself stays as it is, and a `.model` with a subcircuit of the same name gets `<file>__m_`. The
copy's first line says how many were renamed.

Only the parts get a symbol. Besides the building blocks, a vendor's file can hold blocks
nothing in it uses any more: TI's `OPA858.lib` has `HPA_COMP_IDEAL`, called only from lines
now commented out, and `TPS40345_TRANS.lib` has a `COMPARATOR` nothing calls. spicy looks for
the file's own part: the subcircuit named as the file, or as its `* Part:` line when the file
name is a part number (`lm5041_trans.lib`, `* Part: LM5041`, holds `LM5041_TRAN`), else one
whose name starts with that name (`UCC28C42_START` and `UCC28C42_STEADY`), built from the
file's subcircuits (or encrypted). If it finds one, the file is that part's. Its other
subcircuits that nothing calls get no symbol: leftover blocks, the vendor's test benches
(`TMUX7219TESTBENCH_RON` calls `TMUX7219` once for each case, and `TMUX7219` keeps its name),
and the parts of the vendor's test board (`BSZ110N08NS5` in `TPS12100-Q1_TRANS.lib`). A
variant named after the part, with its pins, stays a part (`JFE150_STRONG`,
`LM25069-1_RESTART`). A file of many parts (`Operational Amplifiers.lib`, with a `* Part:`
line for each; `Comparators.lib`; Diodes' tables) has no such part and keeps them all.

**File › Import › Multiple SPICE models…** in the window, or `spicy --import-model a.lib b.lib
… [--repair | --as-is]`, imports many files in one go. In the window you pick the files in the
list (a click picks or puts back, Shift a range, Select all or Ctrl+A every model file of the
folder) and say what to do with faults spicy can repair: repair the copies, import as they
are, or leave those files out (the command line leaves them out unless `--repair` or
`--as-is` is given). Each file is checked as when it is imported alone; a file that cannot be
imported (a circuit, an encrypted or binary file) is named and left out with the reason. The
symbols are written to `symbols/imported.edn` once at the end (1,510 files in about 6 s); the
window shows the progress, and Stop keeps what was imported so far. The command's exit code
is 1 when a file was left out.

File › Import also has **SPICE model…** (one file), **LTspice schematic (.asc)…** and **SPICE
netlist (.cir .net …)…** (opened as a schematic, as File › Open does).

A large library starts as fast as a small one. spicy keeps two indexes in its state folder
(`model-index.txt`, `symbol-index.txt`; under `SPICY_CONFIG_DIR/state` when that is set): the
names, ports, pins and catalog values of each library's models, and the name, description,
category and pins of each symbol, with each file's size and time. Starting, it reads those,
and a model's cards or a symbol's drawing when one is first used. A file whose size or time
changed is read in full and the index written again; the first start after an import does
that (about 1.5 s for 1,500 libraries), later ones take about 0.1 s.

Vendor models are written for PSpice or LTspice. spicy runs ngspice in its compatibility mode
for the whole netlist when the netlist (or a file it `.include`s) needs one, and says so in the
netlist's second line (`* LTspice models (…): spicy runs ngspice -D ngbehavior=lta`):

| The netlist has | ngspice mode |
|---|---|
| PSpice: `VSWITCH` / `ISWITCH` models, `TEMP` in expressions, `VALUE` / `TABLE` / `LAPLACE` / `FREQ` sources, `if()`, `int()` | `psa` |
| LTspice: `mfg=` or a text `type=` in a model, an ideal diode, `uplim()`, `dnlim()`, `uplim_tanh()`, `dnlim_tanh()` | `lta` |
| Both | `ltpsa` |

A simulator command in `settings.edn` that sets `ngbehavior` itself is left as it is.

What each simulator runs (ngspice 47, Xyce 7.10, VACASK 0.3.4):

| Model feature | ngspice | Xyce | VACASK |
|---|---|---|---|
| `mfg=`, `type=`, ratings (`Iave`, `Vpk`, `Vds`, `Ron`, `Qg`, `Vceo`, `Icrating` …) | Yes (`lta`) | Yes (ignored) | Yes (left out, as any parameter a VACASK device does not have) |
| LTspice ideal diode: `D(Ron= Roff= Vfwd= …)` | Yes (`lta`: ngspice's `sidiode`) | No: a plain diode, a wrong result (warning) | No: a plain diode, a wrong result (warning) |
| `VDMOS` | Yes | No (error before the run) | Yes |
| PSpice `POLY`, `TABLE`, `VALUE` E/G sources | Yes (`psa`) | Yes (a `TABLE` as a B source with rounded corners, below) | Yes (Verilog-A, below) |
| B sources (`V=…`, `I=…`) | Yes | Yes | Yes (Verilog-A, below); a current `I(…)` only of a voltage source or an inductor |
| `uplim()`, `dnlim()`, `uplim_tanh()`, `dnlim_tanh()` | Yes (`lta`) | No (error) | No (error) |
| `absdelay()`, `delay()`, `idt()` | No (error) | No (error) | Yes (Verilog-A's `absdelay`, `idt`) |
| `sdt()` | No (error) | Yes | Yes (Verilog-A's `idt`) |
| `idtmod()`, `rand()`, `random()`, `white()` | No (error) | No (error) | No (error) |
| `if()`, `int()` | Yes (`psa`) | Yes | Yes |
| `buf()`, `inv()`, `hypot()`, `round()`, `u()`, `table()`, `atan2()`, `fmod()` | Yes | Yes | Yes (written as the Functions table above says) |

The errors and warnings come before the run, and only for what the circuit uses: a library's
other subcircuits and models are not checked, as no simulator reads them. A function defined by a
`.func` (in the subcircuit, or outside every subcircuit) is the `.func`'s. Where there is a simple
equivalent the error gives it: `if(c,a,b)` is `c ? a : b`.

Vendor op-amp macromodels (Microchip's MCP6001 and MCP6021, for example) are built from PSpice
`TABLE` sources used as near-ideal clamps: 1 nS on one side of a corner, 1 MS on the other.
ngspice rounds the corners of its tables; spicy writes the tables for Xyce and VACASK as the same
rounded curve (each corner rounded over a tenth of the shorter segment beside it), as Newton does
not converge on a sharp one. A table written without its `=` (`TABLE {V(1,2)} ((-1,0)(1,1))`),
with stray brackets, or a resistor's `TC 1m 1u` without its `=` are read as PSpice reads them.
For Xyce, a netlist with such tables also gets `.options nonlin searchmethod=1` (a line search
for the operating point), unless it sets `.options nonlin` itself.

TI's macromodels add more PSpice forms, which spicy writes for each simulator:

- Control pairs in brackets, `EGND 99 0 POLY (2) (3,0) (4,0) 0 .5 .5` and `ECMR 84 99 (2,99) 1`:
  as plain nodes, for Xyce and VACASK.
- Element lines indented with spaces: Xyce skips such a line without a word (the op-amp is gone
  and the run "works"), so spicy writes them without the indent.
- `.ALIAS TLV2432A TLV2432 SUBCKT`: a subcircuit of the new name calling the other one (ngspice
  stops at `.ALIAS`, Xyce does not read it); VACASK and the parts picker know the name too.
- `PWR(x,y)`, which is \|x\|^y: as `pow(abs(x),y)` for each simulator (Xyce's `PWR` is x^y, no
  number for a negative x; ngspice's keeps the sign of x, and is x^y in its PSpice mode).
- `POLY(n)` sources with products for Xyce, which lists the coefficients of every ordered product
  (x₁x₂ and x₂x₁; its reference guide §2.2.5) where SPICE lists each product once: in Xyce's
  order, the second of a pair 0.
- F and H sources with a `POLY` of the currents of voltage sources: on VACASK, which has only
  linear current-controlled sources, one per current, in parallel (F) or in series (H); a POLY
  with products of currents is an error there.
- A parameter with a name Xyce keeps for its own variables (`TIME`, `FREQ`, `HERTZ`, `VT`,
  `TEMP`, `TEMPER`, `GMIN`; TI's LMR50410 has `.PARAM freq=700k`, and Xyce stops: "Parameter
  name FREQ is a reserved variable name"): for Xyce, renamed with a `_` after it (`freq_`) where
  it is defined, where it is used (its subcircuit, or everywhere for one outside them) and in
  the X lines that set it. Elsewhere `TIME`, `TEMP` … are Xyce's own; a node of that name keeps
  it.
- Logic gates written as `IF()` sources that jump from 0 to 1 (TI's power converters:
  `E_ABMGATE YINT 0 VALUE {IF(V(A) > 0.5, 1, 0)}`): Xyce cannot step over such a jump and stops
  with "time step too small". For Xyce, a netlist with an `IF()` source gets
  `.options device smoothbsrc=1` (a 1 ns RC after each behavioural source, Xyce's own answer to
  it) and `.options timeint method=gear` (the trapezoidal rule still fails at them), unless it
  sets them itself. The LMR50410 buck then runs on Xyce, within 1 % of ngspice's result.
  VACASK, for the same reason, gets `tran_method="gear"` and `tran_redofactor=0` (Gear's method;
  a step is not rejected for its local error, which is never small at a jump; the step still
  follows that error, and the maximum step), unless the netlist sets them.
- Nested `IF()`s (`IF(V(clk) > 0.5, IF(V(d) > 0.5, 5, -5), 0)`, TI's flip-flops) on VACASK:
  OpenVAF gives an analog function one set of variables for all its calls, so a call in an
  argument of a call of the same function overwrote that call's condition (the flip-flop set
  itself with the clock low, and the LMR50410 never started). spicy gives each level of nesting
  its own copy of the function (`spicy_if`, `spicy_if_2` …).

`.save V(out) V(a,b) I(L1)` (only these signals in the results: a small raw file) is written
for each simulator. For ngspice its currents are written as ngspice names them (`I(R1)` as
`@r1[i]`, `I(D1)` as `@d1[id]`, `Ic(Q1)` as `@q1[ic]`, `I(L1)` as `@l1[i]`, `I(V1)` as `i(v1)`, a
subcircuit's current as its sense source's), only for elements the netlist has (ngspice saves an
`@x[i]` of none as a column of zeros); a current it has none of is left out with a warning. The
settings' `.options savecurrents` is left out then: it saves every device's current, the list or
not (the LMR50410 buck: 796 signals, 1.7 GB, instead of 3 signals, 9 MB). For Xyce as the signals of its `.print … format=raw`
line (Xyce's `.SAVE` is something else: it stops with "Unrecognized field in .SAVE line"); for
VACASK as `save v(out) v(a) v(b) i(l1)`. `.save all` saves everything; ngspice's own forms
(`@m1[id]`) are left out for the others, with a warning.

For Xyce, and for ngspice when a file has `.ALIAS`, spicy writes the `.include`'d files into the
netlist (between `* from <file>` comments), so that these changes reach them; the files on disk
stay as they are.

VACASK has no behavioural sources: spicy writes each `POLY`, `TABLE` or `VALUE` source and each
B source as a Verilog-A module of its own, embedded in the netlist (`spicy_bs.va`), with the
nodes it reads as its terminals and the parameters it reads as instance parameters. VACASK
compiles it with OpenVAF on the first run (under a second) and keeps the result
(`spicy_bs.osdi` in the run folder) until the file changes.

`spicy --check-model <file>` and the import report list the ideal diodes, VDMOS models and
LTspice functions of a library under "To check yourself".

Diodes Inc.'s catalogue file (all its parts in one file) has faults that `--repair` fixes in the
copy it imports:

- A complementary MOSFET pair written as two subcircuits of one name (`*NMOS .SUBCKT DMC4040SSD`,
  then `*PMOS .SUBCKT DMC4040SSD`): `DMC4040SSD_N` and `DMC4040SSD_P`, as Diodes names its
  other pairs.
- `TERMINALS  D  G  S` without its `*` (a transmission line to SPICE): a comment.
- `.nodeset R3_N 1`: `.nodeset V(R3_N)=1`.
- `BOLTZ` and `ECHARGE`, which no simulator here defines: their values.
- `MODEL FORMAT  SPICE3` without its `*`: a comment.
- A card with no name, `.MODEL D ( IS=… )` (a model named `D`, which other parts then pick up):
  named as the part on its `*SRC=` line.
- A number with two exponents, `TC1=1.42E-3e-3`: the first, as ngspice reads it (Xyce and VACASK
  stop at it).
- A second, different pair under a name already used: `<name>_2_N` and `<name>_2_P`.

and it lists the subcircuits encrypted for PSpice (`$CDNENCSTART`). No other simulator can read
them: to ngspice, Xyce and VACASK they are empty, so the part would "work" with no current, and
a netlist with one stops with an error that names it. They get no symbol, nor do helpers named
`$…`. It also lists, to check yourself, PSpice digital models (`UGATE`, `UIO` …, which no
simulator here runs), forms only SIMetrix reads (`lncosh()`, `GAUSS()` of one value) and junction
potentials below 1 mV (`VJ=4.441E-016`, a fitting tool's zero).

For each simulator, spicy also writes subcircuits without LTspice's ratings on resistors,
capacitors and inductors (`tol=`, `pwr=`), with a node named `TEMP` as `TEMP_n` (in PSpice's
mode ngspice reads `V(TEMP)` as the temperature) and, for ngspice, OrCAD's `$N_0002` nodes as
`_N_0002` (ngspice drops a node that starts with `$` in a subcircuit), a `.param pi` when a
parameter uses `pi` (ngspice's parameters have none) and `TC=a,b` on a capacitor or inductor as
`tc1=a tc2=b` (ngspice reads no other form). A dual transistor whose pin list names two
pins `C1` gets a pin for each.

Xyce and VACASK stop at more of PSpice's forms, which spicy writes for them:

- A port named twice on a `.subckt` line (`… COM NC NC VS …`): the second its own node, joined
  to the first by a 0 V source.
- A default that is the parameter itself, `PARAMS: TAMB={TAMB}` (PSpice takes the caller's
  value): the default 0, and the X lines that call it pass the caller's `TAMB`.
- `PARAMS:VDD=1` without a space: `PARAMS: VDD=1`.
- For VACASK: `PULSE 0 1 0 1n …` without brackets read as `PULSE(…)`; braces inside an
  expression (`{{T}*1e9}`) as parentheses; after a diode's or a transistor's model, inside
  a subcircuit or in a placed part's value (`DA 3 M=2`), the area number as `area=`, `M=` as
  `$mfactor` and `OFF` left out; a diode model's `AREA`, `PJ`, `LM`, `LP`, `WM`, `WP` as
  `model_area` … (VACASK's plain names are the instance's) and its `LEVEL` kept; `TC=a,b` on a
  capacitor or inductor as `tc1`, `tc2`; `IC=` on one, and `.nodeset`, in a subcircuit left out;
  switch parameters its switch lacks (LTspice's `ilimit`) left out, with a comment; a text
  parameter (BSIM4's `VERSION`) left out; a LEVEL=1 MOSFET with `CGSO`, `CGDO` or `CGBO` and
  no `TOX` given `tox=1` (VACASK's MOS1 drops the overlap capacitances without TOX; ngspice's
  reads TOX for nothing else when KP is given and NSUB and KF are not; otherwise a comment says
  they are lost).

A capacitor's `IC=` acts at the operating point in Xyce (as in PSpice), not in ngspice or
VACASK: a vendor model with one can show a different operating point in Xyce.

TI's PSpice library has more forms that `--repair` fixes in the copy:

- `.PARAM ptrc1 5.77e-3` without `=` (ngspice and Xyce stop): `ptrc1=5.77e-3`.
- `PARAMS: PARAMS:  T=5` on an X line: one.
- A blank line between a `.model` line and its `+` lines (ngspice ends the card there, without
  its parameters): removed.
- `.IC V(Qint) {VSS}` without `=` (Xyce stops): `V(Qint)={VSS}`.
- A Latin-1 non-breaking space (byte A0) in a line: a space. A byte-order mark: removed.
- A file whose lines end in CR alone: read as lines (also without `--repair`).

The check reads an X line with its `+` lines and without its `;` comment, `PARAMS: T = 20N`,
elements on ports named `+` and `-` and names with `$` (`VH4$TP_CCVS`); an encrypted block's
lines count once, as the encrypted subcircuit, and `DELAY()` in a digital U device is PSpice's
own. An encrypted library (`<Encrypted Library>`) is refused, as is any other binary file. A `.PARAM` outside the subcircuits (TI's `UCC2893`) goes into each
subcircuit that uses it.

At netlist time, for ngspice: `TC=a,b` on a resistor as `tc1`, `tc2` too; a subcircuit whose
name has `-`, `/`, `.` or `+` renamed with `_` (with a `.param` inside, ngspice cannot find it);
`VON=1 VOFF=0` added to a VSWITCH without them (PSpice's defaults; ngspice stops); a `TABLE` with
a parameter among its points as a B source `pwl()`; `TABLE (…)` in an expression as `TABLE(…)`;
a transistor's area in braces, `Q1 C B E NPN8 {x1}`, and a diode's in a subcircuit, `DX 1`, as
`area=` (ngspice reads it as part of the model's name); BSIM3 as LEVEL=7 (PSpice) as 8 (in
PSpice's mode ngspice makes 7 a model it cannot find).
For Xyce: `DC=5` on a source as `DC 5`; a `TABLE` with a parameter as Xyce's own
`TABLE {x} = (x1,y1) …`; BSIM3 as LEVEL=7 (PSpice) or 8 as 9. For VACASK: `DC=5`; `IF(a,b,c)`
in a parameter as `((a) ? (b) : (c))`; spaces inside braces on an element line; a node whose
name starts with a digit (`1P125VREF`) as `n_1p125vref`; `.ic` in a subcircuit left out with a
warning; LEVEL=7 as BSIM3 (its parameters checked, as for BSIM4); `I(VSENSE)` in an expression
through a CCVS onto a node of its own; `TABLE()` and `PWR()` in an expression.
A simulator's errors show with their reasons: Xyce's "Netlist error, line 37: Invalid DC value",
ngspice's "Error in netlist line no. 77: Undefined parameter [rlineov]".

LTspice's instance parameters of a part (its `SpiceLine`: `10u Rser=5m Lser=1n`) are read by no
other simulator. An imported `.asc` file or SPICE netlist gives them to the part's non-ideal
values (in the part's dialog), which spicy writes as elements around the part:

| LTspice | Capacitor | Inductor | Voltage source | Resistor |
|---|---|---|---|---|
| `Rser` | ESR | DC resistance | Internal resistance | |
| `Lser` | ESL | | | |
| `Rpar` | Leakage resistance | Core loss resistance | | |
| `Cpar` | left out (warning) | Winding capacitance | left out (warning) | |
| `RLshunt` | left out (warning) | | | |
| `V`, `Ipk`, `pwr` | Voltage rating | Current rating (`Ipk`) | | Power rating (`pwr`), `tol` its tolerance |
| `mfg`, `pn`, `type`, `Irms` | kept with the part, not simulated | | | |

LTspice puts a capacitor's `Rpar` across the whole part; spicy's leakage resistance is across the
capacitance alone, a difference of `Rser`/`Rpar`. A parameter set to 0 is left out (ideal).

### 6.2 Universal op-amps

The parts `uopamp1`, `uopamp2` and `uopamp3` (Amplifiers) are op-amp models with LTspice's universal
op-amp parameters, as subcircuits of `models/standard.lib`. They use resistors, capacitors,
diodes and linear controlled sources only, so they run on ngspice, Xyce and VACASK alike. The
pins are In+, In−, V+, V− and Out, placed as on LTspice's `UniversalOpAmp2`. A part's value is
its level and the parameters that differ from the defaults: `uopamp2 GBW=1Meg Slew=1Meg rail=0.05`.
The schematic writes `uopamp2` alone (see Part values, section 6).

| Parameter | Default | Meaning | Level |
|---|---|---|---|
| `Avol` | 1Meg | Open-loop gain (V/V) | 1, 2 |
| `GBW` | 10Meg | Gain-bandwidth product (Hz): one pole at `GBW/Avol` | 1, 2 |
| `Slew` | 10Meg | Slew rate (V/s; 10Meg = 10 V/µs) | 2, 3 |
| `ilimit` | 25m | Output current limit (A), drawn from V+ (sourcing) or V− (sinking) | 2, 3 |
| `rail` | 0 | How close the output gets to V+ and V− (V) | 2, 3 |
| `phimargin` | 45 | Phase margin of a voltage follower (degrees, 0 to 90): sets the second pole | 3 |
| `Rout` | 22.64 | Output resistance (Ω), as LTspice's level.2 has with its defaults (27.1 dB in a 1 A AC test) | 2, 3 |
| `Vos` | 0 | Input offset voltage (V), in series with In+ | 1, 2, 3 |
| `Rin` | 500Meg | Resistance between In+ and In− (Ω) | 1, 2, 3 |
| `en`, `in` | 0 | Input noise voltage (V/√Hz) and current at each input (A/√Hz), white | 1, 2, 3 |
| `enk`, `ink` | 0 | Their 1/f corner frequencies (Hz): `en·√(1+enk/f)` | 1, 2, 3 |

Level 1 is linear: its supply pins only have 1 GΩ to ground (unconnected pins do not float), and
its output is ideal. Level 2 clamps the output between `V− + rail` and `V+ − rail` (to about
1 mV), limits its input stage's current to give the slew rate, and limits the output current to
±`ilimit`, with `Rout` below the limit. Level 3 is level 2 with a second pole after the output
swing's clamp, at `GBW·sin(phimargin)·tan(phimargin)`. `GBW` stays the gain-bandwidth product of
the first pole (its asymptote), and a voltage follower crosses 0 dB at `GBW·sin(phimargin)` with
exactly `phimargin` of phase margin: 45 gives 7.07 MHz at 10 MHz `GBW`, 60 gives 8.66 MHz.

The noise is the thermal noise of resistors, scaled: it is exact at 27 °C and grows with the
square root of the temperature. The 1/f part is nine RC-filtered sources, one per decade from
10 mHz to 1 MHz: within 0.3 dB of 1/f from 0.05 Hz to 200 kHz.

An imported LTspice `UniversalOpAmp2` or `UniversalOpAmp` becomes `uopamp1`, `uopamp2` or
`uopamp3` for `SpiceModel level.1`, `level.2` (and none) or `level.3a`, with the parameters of
its `Value2`, `SpiceLine` and `SpiceLine2`. LTspice's `level.3b` (a delay) and `level.4` (input
capacitance, output resistance) import as level 3 without what they add, with a warning.

### 6.3 Models from datasheets

*Place › Model from datasheet…* (or `spicy --datasheet-model`) fits a device's model to its
datasheet's values and curves, kept in a `.datasheet.edn` sheet, in the datasheet model editor
(a tab of its own, as the symbol editor's). The device is chosen in the editor's bar while the
sheet is empty; it sets the values and curves offered, the polarity (N- or P-channel) and the
model. The device so far is the power MOSFET: its library has two subcircuits that run
unchanged on ngspice, Xyce and VACASK:

```
.subckt NAME D G S params: TJ=25          the part at a fixed junction temperature
.subckt NAME_TH D G S TJ TC               self-heating: V(TJ) is the junction temperature (°C),
                                          TC the case, joined by a Foster RC network
```

**The model.** A level-3 MOSFET core (VTO, KP, THETA, ETA, VMAX, NFS) with the gate, drain and
source resistances outside it; the threshold, KP (∝ T^−BEX) and RD/RS (TC1, TC2) follow TJ. Cgs is
fixed; Cgd is the oxide capacitance in series with a gate–drain junction capacitance (low Crss at
high VDS); Cds is a junction capacitance. The body diode has IS, N, RS, CJO, TT (reverse
recovery) and its breakdown is V(BR)DSS with a temperature coefficient. In `NAME_TH` the power
V(D,S)·I(D) flows into TJ, and the temperature terms read V(TJ).

**The sheet.** One map per value with its conditions, one per curve with its points and, when it
was read from a picture, the picture's file and axis calibration. After a fit the model is saved
in it too. A sheet of the first format (`{:spicy-mosfet 1 :channel :n …}`) still opens, as a
MOSFET's; it is saved in this one.

```clojure
{:spicy-datasheet 1 :device :mosfet
 :name "DEMOFET" :polarity :n :datasheet "demofet.pdf"
 :values [{:kind :vth :min 2.0 :typ 3.0 :max 4.0 :id 250e-6}
          {:kind :rdson :typ 11.5e-3 :max 14e-3 :vgs 10 :id 50}]
 :curves [{:kind :transfer :vds 5 :tj 25 :points [[3.25 0.82] [4.0 9.1] …]
           :image {:file "transfer.png" :x [75 0 540 40] :y [263 1e-9 48 5e-9]
                   :xlog false :ylog true :set [0 1 2 3]}}]}
```

Values: `:vth :rdson :gfs :bvdss :idss :rg :ciss :coss :crss :qg :qgs :qgd :vsd :trr :qrr
:rthjc`; conditions `:vgs :vds :id :tj :vdd :didt`. Each row has the datasheet's columns
`:min`, `:typ` and `:max`, the ones it gives (the editor's three fields; `:value` of the first
sheets is `:typ`). The fit is to the typical values and the curves; a min or max only bounds
the model (by magnitude), as long as the sheet shows that quantity otherwise too (a typical
value of it, or a curve that shows it: RDS(on) the output and RDS(on) curves, VGS(th) the
transfer, output and RDS(on)–VGS curves, …). Otherwise the middle of min and max, or the one
of them given, is fitted to. Enter the datasheet's table as it is: a max typed as the typical
pulls the model away from the typical curves. Curves: `:transfer` (ID–VGS), `:output`
(ID–VDS at a VGS), `:rdson-id`, `:rdson-vgs`, `:rdson-tj` and `:vth-tj` (`:normalized true` for
the ratio to 25 °C), `:ciss :coss :crss` (against VDS), `:diode` (IS–VSD), `:bv-tj`,
`:gate-charge` and `:zth` (ZthJC against the pulse time: a single pulse, or one line per duty
cycle with `:duty 0.5`, … from one picture; `:normalized true` for r(t) = Zth/RthJC, which then
needs the `:rthjc` value for its scale – RθJA where the datasheet gives only that, its TC pin
then the ambient). The fit takes each duty-cycle line as the Foster network's peak in a
steady pulse train of period tp/D. An image's `:x` and `:y` are
`[pixel value pixel value]`, two known points on each axis; they are also the limits within
which points are clicked. Curves with the same `:graph` number are the lines of one graph: they
share its picture and axes, and differ in their conditions (`:vgs` on the output
characteristic) or kind (`:ciss :coss :crss`). With *Add points by: Tracing*, a click on a
line in the picture follows it, column by column, to the axes' limits: across the grid and
past a crossing, ending where lines run together (the output characteristics near the
origin), where the line can no longer be told from its neighbours; tracing a part again
redoes it. The editor joins a curve's points with a smooth
curve (monotone, no overshoot), or with straight lines for `:join :straight` (straight on log
axes too), to compare them with the picture's line; the fit is to the points themselves, so
a few clicks where the line bends are enough (the model's equations fill in between them, more
closely than a curve through the clicks would). A point's error is its ratio to the model (the
difference over its value for the Vth, breakdown and RDS(on) against Tj and the gate charge),
with a floor below which points count as 0: on a picture's linear axis a hundredth of the
curve's top (a line traced along the axis reads a pixel's worth), else a ten-thousandth. A
point is taken as read to a hundredth of the picture's span on each axis (typed, a thousandth
of the points'): where the curve is steep (RDS(on) against VGS near the threshold, a knee) its
error is how far along x the model misses it, not the many times larger y (the
effective-variance method, with the smaller of the model's and the data's slope). A P-channel part's values, points and test
conditions are taken by magnitude (VGS −10 V is typed as the datasheet writes it).

**The fit.** Least squares on the relative error, in groups: the DC curves and values (the
core, the resistances and their temperature terms), the capacitances, the diode, the thermal
impedance. What the datasheet does not give keeps a typical value, named in the report as
*assumed*. The report gives each curve's RMS error and each value beside the model's.

**The check** (*Check on simulators*, `--check`) runs the library on each installed simulator
— transfer at 25 °C and hot, output, body diode, Ciss/Coss/Crss, the self-heating TJ — and
compares each with spicy's own evaluation of the same equations. On `examples/demofet.datasheet.edn`
all agree within 1 % (the diode) and 0.1 % (the rest).

```sh
spicy --datasheet-model examples/demofet.datasheet.edn --import --check
```

Kept in the sheet but not fitted: Qg, Qgs, Qgd and IDSS, and the gate-charge curve (the
capacitances set the gate charge). Trr and Qrr set TT only. Not modelled: leakage below
threshold beyond NFS, avalanche energy, and the drift region's quasi-saturation.

---

### 6.4 Ferrite bead

The part `ferrite` (Passive) is a ferrite bead, a subcircuit of `models/standard.lib` that runs
on ngspice, Xyce and VACASK. Its pins are A and B. It is the usual equivalent circuit of a bead:
`Rdc` in series with `L`, `R` and `C` in parallel. A part's value is `ferrite` followed by the
parameters that differ from the defaults, as in `ferrite R=1.5k`. The part dialog shows all
four: a change goes into the value, and a field emptied goes back to the default and out of the
value. The schematic writes `ferrite` alone (see Part values, section 6).

| Parameter | Default | What it is |
|---|---|---|
| `Rdc` | 0.15 | DC resistance (Ω) |
| `L`   | 1.1u | inductance (H): the impedance well below the peak is 2π·f·L |
| `R`   | 800  | the impedance at its peak (Ω), where it is all resistive |
| `C`   | 0.58p | capacitance (F): the peak is at 1/(2π·√(L·C)); above it the impedance falls |

The defaults give 600 Ω at 100 MHz, a peak of 800 Ω at 200 MHz and 0.15 Ω at DC. To match a
datasheet's impedance curve:

1. Set `Rdc` to the datasheet's DC resistance.
2. Set `R` to the curve's peak.
3. Set `L` from a frequency well below the peak: `L = Z / (2π·f)`.
4. Set `C = 1 / ((2π·f_peak)²·L)`.

The model is linear. A real bead's impedance falls with DC current through it (its rated
current), and this model does not include that.

### 6.5 Current-controlled parts, transmission line, coupling, 4-pin MOSFETs

These parts run on ngspice, Xyce and VACASK.

| Part | Element | Value | Pins |
|---|---|---|---|
| `f` | F, current-controlled current source | the gain (A/A) | P, N; CP, CN |
| `h` | H, current-controlled voltage source | the gain (V/A, Ω) | P, N; CP, CN |
| `csw` | W, current-controlled switch | a `CSW` model | P, N; CP, CN |
| `tline` | T, lossless transmission line | `Z0=50 TD=1n` (or `F=` and `NL=`) | P1, N1 (port 1); P2, N2 (port 2) |
| `coupling` | K, inductor coupling | `L1 L2 0.99`: the inductors' names, then k | none |
| `nmos4`, `pmos4` | M, MOSFET with its bulk | a model, as `nmos` | D, G, S, B |

**F, H and W.** In SPICE these elements name a voltage source whose current controls them. Each
spicy part has its own control instead: the current that flows into CP and out of CN, through a
0 V source between them (`V<name>_c`). Put CP and CN in series with the branch to sense, the way
an ammeter is wired. On a netlist import, F, H and W lines stay as netlist lines and run as
written.

**W's model.** `.model CSW CSW(IT=1m IH=0 RON=1 ROFF=1Meg)` (the default) switches on when the
current passes IT+IH and off below IT−IH. Xyce runs it as its ISWITCH, which goes over smoothly
in a band 0.1 % of IT wide. VACASK runs it as spicy's switch, with the current read as a voltage
(1 V per A) and the same band.

**T.** VACASK runs it with its `tline_ideal` device. A transmission line limits the time step to
a fraction of TD.

**K.** The part has no pins; place it anywhere. It couples each pair of the inductors it names
by k (VACASK's `mutual` couples two, so spicy writes one per pair). A K line in a directive
works the same way. A netlist import draws coupled inductors as a transformer when it can.

**4-pin MOSFETs.** `nmos` and `pmos` tie the bulk to the source. `nmos4` and `pmos4` bring it out
on pin B, for the body effect (GAMMA) and the bulk diodes to another node. On a netlist import, a
MOSFET whose bulk is not its source gets one of these. A VDMOS has no bulk, so these parts do
not offer it.

### 6.6 Digital parts

The Digital group has logic gates, latches and flip-flops. They are subcircuits of
`models/standard.lib` built from behavioural sources, as LTspice's digital parts are, so they
run on ngspice, Xyce and VACASK and mix freely with analog parts on the same nets. A part's value
is its name followed by the parameters that differ from the defaults, as in
`and2 vhigh=3.3 td=2n`.

| Part | What it is | Pins |
|---|---|---|
| `inv`, `buf` | inverter, buffer | A; Y |
| `and2`, `nand2`, `or2`, `nor2`, `xor2`, `xnor2` | two-input gates | A, B; Y |
| `dff` | D flip-flop: Q takes D on CLK's rising edge | D, CLK, S, R; Q, QN |
| `jkff` | JK flip-flop: on the rising edge J alone sets, K alone resets, both toggle, neither holds | J, K, CLK, S, R; Q, QN |
| `tff` | T flip-flop: toggles on the rising edge while T is high | T, CLK, S, R; Q, QN |
| `dlatch` | D latch: Q follows D while EN is high, then holds | D, EN; Q, QN |
| `srlatch` | SR latch: S sets, R resets, S wins when both are high | S, R; Q, QN |

| Parameter | Default | What it is |
|---|---|---|
| `vhigh` | 5 | the output's high level (V) |
| `vlow`  | 0 | the output's low level (V) |
| `td`    | 10n | the propagation delay (s, above 0) |

- **Inputs** are high above the middle of `vhigh` and `vlow`. They draw no current (1 GΩ to ground,
  so an input left open reads low).
- **Outputs** are ideal voltage sources. An output changes `td` after its inputs, with a sharp
  edge. A pulse shorter than `td` does not get through.
- **S and R** set and reset a flip-flop at once, whatever the clock does. Both are optional: left
  open they are inactive, with no warning. QN may be left open too.
- **Start-up.** Latches and flip-flops start reset (Q low) and take no input until `td`. Without
  this, a stored bit would have two operating points, and each simulator could start in either.

Inside, a logic value is a voltage from 0 to 1. Each part is a multilinear function of its
inputs' values: for example, AND is a·b and XOR is a + b − 2·a·b. These are exact at 0 and 1 and
smooth in between, which helps the simulators converge. A flip-flop is a master latch, open
while CLK is low, followed by a slave latch, open while it is high. Their thresholds lie 10 % of
the swing apart, so the two latches are never open at once, even on a slow clock edge.

### 6.7 Verilog-A devices

A Verilog-A device is a module of a `.va` file. VACASK compiles it with OpenVAF when it loads
it, so these parts run on VACASK only; on ngspice and Xyce each is an error naming it. The parts
picker shows them on a tab of their own, *Verilog-A (VACASK)*, beside *Built-in* and *Imported*.

spicy's own (`models/veriloga`):

| Part | What it is | Pins | Parameters (defaults) |
|---|---|---|---|
| `va_opamp` | op-amp: one pole, slew rate, output swing to the supplies | In+, In-, Out, V+, V- | `avol` 1e5, `gbw` 1Meg, `sr` 1Meg (V/s), `vos` 0, `rin` 1e12, `rout` 50, `vsat` 0.1 (V from either supply), `iq` 1m |
| `va_ntc` | NTC thermistor, warmed by its own power | A, B | `r25` 10k, `beta` 3950, `rth` 500 (K/W), `cth` 20m (J/K) |
| `va_memristor` | memristor: HP's linear ion drift, Joglekar's window | P, N | `ron` 100, `roff` 16k, `rinit` 11k, `d` 10n, `uv` 1e-14, `pw` 1 |
| `va_solar_cell` | solar cell or panel: one diode, photocurrent by irradiance | P, N | `isc` 8, `g` 1000 (W/m²), `is` 1n, `nd` 1.3, `ns` 60 (cells), `rs` 0.3, `rsh` 300 |

A part's value is its module and the parameters that differ from the defaults, as for a
subcircuit: `va_opamp gbw=10Meg sr=5Meg`. Numbers take SPICE's suffixes (`10Meg`, `5m`).

**Importing.** *Import Verilog-A…* on the picker's Verilog-A tab, *File › Import › Verilog-A
device*, or `spicy --import-model file.va` copies the file into the data folder's `models/` and
makes a symbol for each module (a box with its ports as pins, or the op-amp triangle when they
are an op-amp's), on the Verilog-A tab under Imported. The files it `` `include``s, other than
OpenVAF's own `disciplines.vams` and `constants.vams`, are looked for beside it and copied into
the copy, so the copy stands alone. A module named as one of spicy's symbols (`opamp`) gets the
symbol `<name>_va`; its parts' value is still the module.

**Parameters.** spicy reads each module's parameters, with their descriptions and units, through
`` `define``, `` `ifdef`` and parameter macros (CMC models declare theirs so). The part's editor
has a field for each; hover over its name for what it is. A parameter marked
`(*type="instance"*)` goes on the part's own line; any other is a model parameter, and the
parts that set the same ones share a model line (`model vbic_4t_et_cf_m1 vbic_4t_et_cf is=1e-16`).
A name the module does not have is an error that lists the ones it has.

**The netlist.** The module's file is loaded and embedded in the netlist (`load "va_ntc.va"`,
`embed "va_ntc.va" <<<FILE … >>>FILE`), so the netlist stands alone. VACASK compiles a file
once and again only when it changes. A schematic that is saved with its models embedded keeps a
copy of the file too. VACASK reads module and parameter names in lower case.

## 7 Examples

`examples/` has one example per feature, each showing every form the feature takes. Comments in
the schematics explain each line. All of them run on ngspice, Xyce and VACASK.

| Example | Shows |
|---|---|
| `plot.edn` | `.plot`: one trace, several on one line, `V(a,b)`, currents, expressions |
| `expressions.edn` | Comparisons, `if()`, `min`, `max`, `abs`, `sqrt`, `d()` and `int()` |
| `meas.edn` | Every `.meas` form: `MAX`, `MIN`, `AVG`, `RMS`, `PP`, `INTEG` with and without `FROM`/`TO`, `FIND`, and `TRIG`/`TARG` with `RISE`, `FALL` and `CROSS` |
| `step.edn` | `.step param` with a list; the start/stop/increment form is in a comment |
| `monte_carlo.edn` | Monte Carlo: an RC low-pass with ±5 % parts (`mc`), 50 runs, the rise time's mean and σ |
| `noise.edn` | `.noise` with both spectra; `oct`, `lin` and `V(out,ref)` are in comments |
| `fra_loop.edn` | `.fra` on an op-amp regulator with a second pole: crossover 1.7 MHz, 43° of phase margin |
| `digital_counter.edn` | A 3-bit ripple counter of T flip-flops counting 0 to 7, and an AND gate decoding 3 and 7 |
| `uopamp.edn` | The universal op-amps on ±5 V: level 2 (0.5 V/µs, `rail=0.5`) slew-limited and clipping at ±4.5 V, level 1 linear |
| `demofet.datasheet.edn` | A MOSFET's datasheet sheet (a made-up 40 V part): values, transfer, output, diode and capacitance curves for *Model from datasheet* |

The transient examples use an RC low-pass of 1 kΩ and 1 nF (time constant 1 µs) driven by a 1 V
pulse, so the measurements can be checked by hand: the 10–90% rise time is ln 9 × 1 µs = 2.197 µs,
and the 0.5 V delay is ln 2 × 1 µs = 693 ns.

```sh
spicy examples/meas.edn
spicy --run examples/noise.edn --sim xyce --trace 'onoise_spectrum'
```
