# Vspice reference guide

This guide describes what Vspice adds to SPICE and how it behaves on each supported simulator:
ngspice, Xyce and VACASK. It is a reference: look things up here. For step-by-step recipes see
the [how-to guides](vspice_howto.md); for an introduction see the [README](../README.md).

Contents

1. [Overview](#1-overview)
2. [Directives](#2-directives):
   [`.plot`](#21-plot), [`.meas`](#22-meas), [`.step`](#23-step),
   [Monte Carlo and worst case](#24-monte-carlo-and-worst-case), [`.noise`](#25-noise),
   [`.fra`](#26-fra-and-the-fra-part)
3. [Trace expressions](#3-trace-expressions):
   [vectors](#31-vectors-and-probes), [operators](#32-operators), [functions](#33-functions),
   [units](#34-units)
4. [Results](#4-results):
   [run folders](#41-run-folders), [noise](#42-noise-results),
   [integrated noise](#43-integrated-noise), [FRA](#44-fra-results),
   [the waveform window](#45-the-waveform-window), [results files](#46-results-files),
   [PDF export](#47-pdf-export)
5. [Parts](#5-parts):
   [values and names](#51-part-values-and-names), [universal op-amps](#52-universal-op-amps),
   [ferrite bead](#53-ferrite-bead), [controlled sources and lines](#54-current-controlled-parts-transmission-line-coupling-4-pin-mosfets),
   [digital parts](#55-digital-parts), [Verilog-A devices](#56-verilog-a-devices),
   [Lua blocks](#57-lua-blocks)
6. [Models](#6-models):
   [importing](#61-importing-models), [PSpice and LTspice](#62-pspice-and-ltspice-compatibility),
   [LTspice instance parameters](#63-ltspice-instance-parameters),
   [models from datasheets](#64-models-from-datasheets),
   [copies in the schematic](#65-copies-in-the-schematic)
7. [Simulator support](#7-simulator-support)
8. [Command line](#8-command-line)

---

## 1 Overview

Vspice reads the SPICE directives of a schematic: the text items whose *directive* flag is set.
Most go to the simulator unchanged. Four are Vspice's own and never reach the simulator:

| Directive | Purpose | How Vspice does it |
|---|---|---|
| `.plot` | Show traces after every run | In the waveform viewer |
| `.meas` | Measure results | From the saved data |
| `.step` | Sweep a parameter or the temperature | One simulator run per value |
| `.fra` | Loop gain of a feedback loop | One transient run per frequency |

Vspice does these itself because the simulators' own versions differ or are missing, and one
schematic should give the same results on all three. `.noise` is a simulator analysis, which
Vspice translates for each simulator so that the results have the same names everywhere.

Before a run, Vspice checks its own directives, the trace expressions, the analyses it
translates, and the model features the circuit uses. A line with an error stops the run, and
the message gives the correct form. Other directives go to the simulator, which reports its own
errors.

---

## 2 Directives

### 2.1 `.plot`

```
.plot EXPR [, EXPR …]
```

Shows traces in the waveform viewer after every run. Each `EXPR` is a
[trace expression](#3-trace-expressions); commas inside parentheses, as in `V(a,b)`, do not
separate them.

Each analysis of a run shows the `.plot` traces it can evaluate: a transient can show `V(out)`
but not `onoise_spectrum`. **Tab** moves between the analyses. An expression that no analysis
of the run can evaluate is a warning. The command line does not use `.plot`.

Checked before the run: the syntax, and that every net in `V(…)` and every part in `I(…)` and
`Ic(…)` exists in the schematic. Hierarchical names (`x1.out`) and raw vectors (`i(@r1[i])`)
are left to the run.

```
.plot V(in), V(out)
.plot V(out) > 0.5
.plot db(V(out)), ph(V(out))
.plot onoise_spectrum
```

A message names the problem and gives a correct form:

```
.plot "V(outt)": no net "outt" in the schematic. Nets here: N001, out. Correct: V(out)
```

### 2.2 `.meas`

```
.meas tran|ac|dc NAME MAX|MIN|AVG|RMS|PP|INTEG EXPR [FROM=x] [TO=x]
.meas tran|ac|dc NAME FIND EXPR AT=x
.meas tran|ac|dc NAME TRIG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
                      TARG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
```

Measures the results of a run. Vspice computes the measurements from the saved data instead of
using the simulator's `.meas`, so the same lines give the same results on every simulator. The
results appear in the status bar, the simulator log, the viewer's **Measurements** table and the
command line's output.

- `x` is the analysis's first vector: time for `tran`, frequency for `ac`, the sweep for `dc`.
- `MAX`, `MIN`, `AVG`, `RMS`, `PP` (peak to peak) and `INTEG` (integral) are taken over the
  expression, between `FROM` and `TO` when given.
- `FIND … AT=x` interpolates linearly between the two nearest points. An `x` outside the run is
  an error.
- `TRIG … TARG` gives the x from the trigger's crossing of its `VAL` to the target's. `RISE=n`,
  `FALL=n` or `CROSS=n` picks the n-th rising, falling or any crossing; without one, the first.
  The target is searched after the trigger.
- A complex value is measured by its magnitude. Use `db()` or `ph()` for another quantity.

```
.meas tran vmax MAX V(out)
.meas tran vavg AVG V(out) FROM=5u TO=10u
.meas tran v2us FIND V(out) AT=2u
.meas tran tdelay TRIG V(in) VAL=0.5 RISE=1 TARG V(out) VAL=0.5 RISE=1
```

Not supported: the `WHEN` and `DERIV` forms of the simulators' `.meas`. `ac` and `dc`
measurements are implemented but less tested than `tran`.

### 2.3 `.step`

```
.step param NAME list V1 V2 V3 …
.step param NAME START STOP INCREMENT
.step dec|oct param NAME START STOP POINTS
.step temp list T1 T2 T3 …
.step temp START STOP INCREMENT
.temp T
.temp T1 T2 T3 …
```

Runs the simulator once per value. Vspice writes each run's netlist with the value set where the
netlist defines the parameter (`.param NAME=…` for ngspice and Xyce, `parameters` for VACASK),
or adds the definition when there is none. The same line therefore works on all three
simulators.

- `dec` and `oct` (LTspice's forms) give `POINTS` values per decade or octave.
- `START STOP INCREMENT` includes `STOP` when the values reach it, and gives at most 500 values.
  A `list` has no limit.
- `temp` steps the temperature in °C. Each run's netlist sets it as the simulator reads it, and
  it replaces any `.temp` of the schematic.
- `.temp T` sets the temperature of a run without `.step`. A `.temp` with several values (as
  PSpice and HSPICE read it) is a `.step temp list`.
- A schematic has at most one `.step`.
- Only parameters and the temperature are stepped, not devices, models or tables.

**Display.** The runs are one entry in the analysis list ("Transient Analysis (50 runs)"), drawn
in one plot: the first run on top in the trace's colour, the others under it in colours of their
own. When a pane holds several traces that vary, each trace's runs are shades of its colour, from
dark to light in the order of the step's values, so the runs stay with their trace.

- **Legend.** One entry per trace (*Id(M2)*), then the step's values
  once for every trace (*vgs 3 3.5 4 4.5 5*). Click a value to hide or show its runs in every
  trace. Past 16 runs the legend counts them instead.
- **Focus.** Click a trace's entry, or one of its curves, to put it in focus: the other stepped
  traces fade, and its runs are named at the right of the plot (*vgs=4*). Click the entry again
  for all of them. A pane with one stepped trace always has the names.
- **Runs.** The run under the mouse is drawn thick, and the read-out names it
  (*Id(M2) · vgs=4 = 730 mA*). A marker (**M**, a double-click) and a cursor (**1**, **2**) go
  on the run under the mouse, or on the one clicked last, and say which run they are on.
- **Cursor read-out.** A table of every run at the cursor: the step's values across, the pane's
  stepped traces down.
- ***Split by trace*** (above the plots, or in the Waveforms menu, for a pane of two or more
  stepped traces) puts each trace in a pane of its own, with its runs named.

`:waveform :step-runs :separate` in `settings.edn` makes each run an entry of its own. Each
`.meas` gives a row per run.

```
.param R=1k
.step param R list 1k 2.2k 4.7k
.step temp list -40 25 85 125
```

### 2.4 Monte Carlo and worst case

In part values and directives, as in LTspice:

| Function | Value |
|---|---|
| `mc(x, y)` | `x·(1 + y·u)`, `u` uniform in −1 … 1: `x` within ±`y` |
| `flat(x)` | Uniform in −`x` … `x` |
| `gauss(x)` | Normal, mean 0, σ = `x` |
| `wc(x, y)` | `x·(1 − y)` or `x·(1 + y)`: a worst case, chosen by the run number |

A Monte Carlo analysis is a `.step` with these functions in the values; the stepped parameter
need not be used anywhere:

```
R1 … {mc(1k, tol)}
.param tol=0.05
.step param run 1 100 1
```

Vspice draws the numbers itself and writes them into each run's netlist. That is why the runs are
the same on every simulator, and the same each time:

- Each place a function is written draws its own number, so two resistors of `{mc(1k,0.01)}`
  differ. A `.param` with a function gives every part that uses it the same number (matched
  parts).
- The numbers follow from the run's `.step` value: a run repeats with the same numbers, and
  `run 101 200 1` draws different ones from `run 1 100 1`.
- `wc`: the k-th `wc()` in the schematic is `x·(1 + y)` when bit k of the run number is set,
  else `x·(1 − y)`. Runs 0 to 2^N − 1 cover every corner of N parts; run −1, or no `.step`, is
  the nominal value.
- Without `.step` the functions are drawn once.
- ngspice's three-argument `gauss()` and a model's `mc=` are left as they are.

Every run's traces are drawn (§2.3). Each `.meas` also gets a **Monte Carlo** row over all
runs:

```
trise over 50 runs: mean 2.192 µs, σ 92.8 ns (4.23 %), min 1.999 µs, max 2.39 µs
```

### 2.5 `.noise`

```
.noise V(OUT) SOURCE dec|oct|lin POINTS FSTART FSTOP
```

A noise analysis. `SOURCE` is the input source that input-referred noise relates to. The
results are spectral densities in V/√Hz with the same names on every simulator (§4.2); show them
with `.plot onoise_spectrum`. For `lin`, Vspice converts the count for VACASK (which counts
intervals) so that all three sweep the same frequencies.

Per simulator:

- **Xyce** runs only `.noise` from a netlist that has it: other analyses in the same schematic
  are not run, and Vspice warns. Keep noise in a schematic of its own, or use ngspice or VACASK.
- **Reference node:** `V(out,ref)` works on ngspice only. Xyce rejects it, and Vspice's VACASK
  translation takes a single node; both are errors before the run.
- With a current source as `SOURCE`, the input-referred values are in A/√Hz, though they are
  labelled V/√Hz.

### 2.6 `.fra` and the FRA part

```
.fra FSTART FSTOP [options]
.fra dec|oct|lin POINTS FSTART FSTOP [options]

options: amp=VALUE settle=TIME cycles=N dtmax=TIME uic startup
```

Measures the loop gain of a feedback loop in the time domain, as a bench frequency response
analyser does. It is meant for switching power supplies, which an `.ac` analysis cannot
linearise, but works on any loop.

Place an **FRA injection** part (*Sources*) in series in the loop: **OUT** to the side the loop
drives, **FB** to the side that feeds back. Without `.fra` it is a 0 V source, a wire.

Vspice runs one transient per frequency, in parallel, and leaves the schematic's other analyses
out (with a warning). In each run the part injects a sine of `amp` from `settle` on. Vspice skips
2 periods, then fits the sine over `cycles` periods on both sides of the part: a Hann-weighted
least-squares fit of a sine plus a slow drift, which rejects switching ripple and an operating
point still creeping. With `x = V(OUT)` and `y = V(FB)`:

```
loop_gain = −x / y
```

| Option | Default | Meaning |
|---|---|---|
| `amp=` | 10m | Amplitude of the injected sine (V) |
| `settle=` | The stop time of the schematic's `.tran`, else 0 | When the injection starts: when the circuit has reached steady state |
| `cycles=` | 5 | Periods measured per frequency |
| `dtmax=` | None | Longest time step; Vspice always limits it to 1/50 of the period |
| `uic`, `startup` | Off | As for `.tran` |

`FSTART FSTOP` alone gives 10 points per decade.

**Differences from LTspice.** LTspice keeps the settings on its FRA device and runs one long
transient. In Vspice everything is on the `.fra` line, the part has no settings, and the
frequencies run in parallel. `settle=` defaults to the existing `.tran`'s stop time, so a
schematic that already shows its start-up needs only the `.fra` line. Vspice computes the
crossover and margins itself (§4.4) and warns when the circuit is not in steady state.

**Choosing `amp`.** The injection must be small next to the loop's signals but large next to the
simulator's resolution. A simulator places a comparator's switching edge only to within a time
step, so the duty-cycle modulation of a small injection can be lost. If a switching converter's
curve is ragged, or flat where it should fall, raise `amp=` (50m–200m) or lower `dtmax=`.

**Steady state.** A frequency that drifts or rings by more than 20 % of the injection while it is
measured is named in a warning. Raise `settle=` if the circuit has not finished starting up, or
`cycles=` if a low phase margin makes the loop ring for long.

A schematic has at most one `.fra` and one FRA part, and `.fra` cannot run with `.step`. On a
linear loop `.fra` matches an `.ac` loop gain to about 0.1 dB and 0.1° (`examples/fra_loop.edn`).

---

## 3 Trace expressions

Trace expressions are used in `.plot`, `.meas`, the waveform viewer and `--trace`.

### 3.1 Vectors and probes

| Form | Meaning |
|---|---|
| `V(NODE)` | Voltage of a net, relative to ground |
| `V(A,B)` | Voltage of net A relative to net B |
| `I(PART)` | Current through a part |
| `Ic(PART)` | A transistor's collector current, or the current of a named pin |
| `time`, `frequency` | The analysis's x axis |
| `pi` | π |
| `1.5k`, `10m`, `1Meg` | Numbers with an engineering suffix |
| `1kohm`, `1us`, `1nF` | Numbers with a unit (§3.4) |
| a vector's name | Any vector of the result, such as `onoise_spectrum` |

### 3.2 Operators

| Operator | Meaning |
|---|---|
| `+` `-` `*` `/` `^` | Arithmetic; unary `-` too |
| `<` `>` `<=` `>=` `==` `!=` | 1 where the comparison holds, else 0, per point |

Comparisons give a number per point, so they work in arithmetic:
`(V(out) == 1) + (V(out) <= 1) * 10` is 10, 11 and 0 where `V(out)` is 0, 1 and 2. They compare
the real part: on AC results compare `mag(V(out))` or `db(V(out))`.

### 3.3 Functions

| Function | Result |
|---|---|
| `abs(x)`, `mag(x)` | Magnitude |
| `sqrt`, `exp`, `ln` (= `log`), `log10` | Square root, exponential, logarithms |
| `db(x)` | 20·log₁₀ of the magnitude |
| `ph(x)`, `phase(x)` | Phase in degrees |
| `re(x)`, `im(x)` (= `real`, `imag`) | Real and imaginary parts |
| `sin`, `cos`, `tan`, `atan` | Trigonometric functions |
| `d(x)` | Derivative along the x axis |
| `int(x)` | Running integral along the x axis |
| `min(a, b)`, `max(a, b)` | Per-point minimum or maximum |
| `if(cond, a, b)` | Per point: `a` where `cond` is nonzero, else `b` |

In `min`, `max` and `if`, a one-point argument applies to every point. The number of arguments
is checked before the run. An error found while evaluating, after the run, is a warning in the
viewer and in `--trace`'s output.

```
if(V(out) > 0.5, V(out), 0)     V(out) only while it is above 0.5 V
```

### 3.4 Units

Every result has a unit, worked out from the expression:

| Expression | Unit |
|---|---|
| `V(out) * I(R1)` | W |
| `V(in,out) / I(R1)` | Ω |
| `int(I(C1))` | C |
| `d(V(out))` (transient) | V/s |
| `d(db(V(out)))` (AC) | dB/Hz |
| `sqrt(onoise_spectrum^2)` | V/√Hz |
| `V(out) + 1`, `max(V(out), 0.5)` | V |
| `V(out) + I(R1)`, `V(out) > 0.5`, `ln(V(out))` | none |

- `*` and `/` combine units, and `^` and `sqrt` take powers. A result is written as a named unit
  when there is one: Ω, S, F, H, W, C, J, Hz.
- `+`, `-`, `min`, `max` and `if` keep the unit their operands share; a plain number takes the
  other operand's unit. Different units give none.
- `d()` divides by the x axis's unit and `int()` multiplies by it.
- dB and ° stay with a plain number and are written over another unit (dB/Hz); otherwise they are
  dropped.

A plain number has no unit, so `I(R1) * 1k` is in A. Write the unit after the scale factor to
give it one: `I(R1) * 1kohm` is in V. As in SPICE, the scale factor comes first, so:

- `1F` is 1 femto, no unit. Farads need a factor: `1nF`, `100uF`.
- `1MHz` is a millihertz. Write `1megHz`.
- Ω is written `ohm`, since Ω cannot be typed in an expression.

---

## 4 Results

### 4.1 Run folders

Each schematic's run files go in a folder named after it, beside it (`:simulation :output-dir`
can move the folders). The runs of `.fra`, Monte Carlo and `.step` get folders of their own
inside, and VACASK writes into `vacask/`:

```
test.edn
test/
  test.net  test.raw  test.log      one run
  fra/      test.fra1.net …         .fra: a run per frequency
  mc/       test.mc1.net …          Monte Carlo: a run per .step value
  step/     test.step1.net …        .step: a run per value
  vacask/   test.sim  tran1.raw  fra/  mc/  step/
            step/test.step1.sim  step/test.step1/tran1.raw …
```

VACASK names its raw files after the analyses (`tran1.raw`), so each run of several keeps them in
a folder of its own, beside its netlist.

*Simulate › Load last results* reads the last run back from this folder instead of running
again, and says so if the circuit or simulator has changed since.
`:simulation :load-last-results true` does it whenever a schematic opens.

**Big results.** Only the signals you plot, and those the `.meas` use, are read from a raw file,
when first needed, so a run that saved every node of a large circuit can still be viewed.
Signals that need more memory than is free are not loaded, and a message says how much they
need.

Files Vspice writes carry a line `generated by vspice … – https://github.com/MohamoudAli12/Vspice`
as a comment: netlists (with the version), schematics, datasheet sheets and model files it
writes or copies. A PDF has it in its properties. CSV files have none, since CSV has no comments.

### 4.2 Noise results

| Vector | Unit | Meaning |
|---|---|---|
| `frequency` | Hz | Frequency points |
| `onoise_spectrum` | V/√Hz | Output noise density at `OUT` |
| `inoise_spectrum` | V/√Hz | Input-referred noise density |

The names, units and plot name (*Noise Spectral Density Curves*) are the same on all three
simulators. Xyce and VACASK give power densities, of which Vspice takes the square root. VACASK
gives no input-referred spectrum, so Vspice computes it as the output spectrum over the gain.

### 4.3 Integrated noise

```
v(onoise_total) = sqrt( ∫ onoise_spectrum² df )
v(inoise_total) = sqrt( ∫ inoise_spectrum² df )
```

ngspice gives its own totals; for Xyce and VACASK Vspice integrates the spectrum (trapezoidal
rule). The integral uses the sweep's points only, so a coarse sweep gives a less accurate total,
on ngspice too: use a fine sweep (`dec 50` or more) when the totals matter. The totals are in
the viewer's **Values** table.

### 4.4 FRA results

A `.fra` run has one plot, *Frequency Response Analysis*, shown as a Bode plot:

| Vector | Meaning |
|---|---|
| `frequency` | The injected frequencies |
| `loop_gain` | `−V(OUT)/V(FB)`, complex |
| `v(<OUT net>)`, `v(<FB net>)` | The phasors of the two sides |

Vspice also gives three measurements:

| Name | Value |
|---|---|
| `fc` | Crossover: where \|loop_gain\| falls through 0 dB |
| `pm` | Phase margin: 180° + ∠loop_gain at `fc`, the phase unwrapped |
| `gm` | Gain margin: −\|loop_gain\| in dB where the phase first passes −180° above `fc` ("unlimited" if never) |

Each frequency's transient stays in the `fra/` folder, not in the viewer.

### 4.5 The waveform window

**Tabs.** The waveforms start with one tab, *Plot 1*, as a schematic does. *Waveforms › New
waveform tab* (**Ctrl+T**, the + after the tabs, or *New waveform tab* in a pane's right-click
menu) adds one; when the waveforms are not open yet, it opens them with their one tab. Each tab
shows the same run with its own panes, traces, zoom, cursors and analysis (the transient in one,
the AC in another). Probes and *+ Trace* plot into the tab that is shown. A tab's × or a middle
click closes it, after asking when it has traces; closing the last one leaves an empty *Plot 1*,
as closing the last schematic leaves an empty one.

**Panes.** *+ Pane* (**Ctrl+P**) adds a pane. The × at the top right of the pane under the mouse
deletes it (it shows when there are two or more). So do *Delete pane* in the pane's right-click
menu and *Waveforms › Delete plot pane* for the selected pane. Each asks first when the pane has
traces. The tabs and panes are saved with the schematic.

*Waveforms › In their own window* (**Ctrl+Shift+W**, or *Pop out* above the plots) moves a schematic's waveforms into a
window that is a separate process (`vspice --waves --link`). A crash there leaves the schematic
running: it says so, keeps the traces, and does not draw them itself straight away, in case the
same data would crash it too. If the schematic's process ends instead, the window stays open as
a viewer of results files.

Probing in the schematic adds traces to the window, each run sends it the new results, and
closing it (or *Dock*) puts the waveforms back. The traces and panes are saved with the
schematic. `:waveform :pop-out-full-screen true` opens the window full screen.

### 4.6 Results files

`vspice --waves FILE …`, *File › Open results…* (**Ctrl+Shift+O**), or dropping a file on a
Vspice window opens results in a viewer, one tab per file:

| File | What is read |
|---|---|
| `.raw` | Raw files of ngspice, Xyce, VACASK, and LTspice saved as ASCII |
| `.csv` `.tsv` `.txt` | A table of numbers: one column per signal, the first the sweep |

A table's separator is the first of tab, semicolon, comma or space that its first row has; with
semicolons, a comma is a decimal point. A first row that is not all numbers names the columns.
Lines starting with `#` or `;` are skipped, and an empty cell is a gap. The sweep's name gives
the analysis: `time` a transient, `freq…` (or a complex column) an AC analysis, anything else a
DC sweep. Complex cells are read as LTspice exports them (`(-3dB,-45°)` or `(re,im)`) and as
Vspice's own CSV exports write them (`mag(X)`/`ph(X)` columns, or dB and `ph(X)`).

A file opens with nothing plotted: pick signals from *Signals…* (again to remove), or type an
expression with *+ Trace*. **F5** reads the file again and keeps the traces.

### 4.7 PDF export

*File › Export PDF…* writes the schematic and its results. A part that cannot go in now is
greyed, with the reason:

| Part | What it shows | Greyed when |
|---|---|---|
| Schematic | The drawing, fitted to the page | Never |
| Waveforms | The panes as the viewer shows them | No run, a failed run, or no traces |
| Simulation | The simulator, its version and program, the run, the directives and analyses, warnings | Never |
| Every simulator | Each configured simulator's version and program, or "not found" | Never |
| Measurements | The `.meas` results | No `.meas` results |
| Values | The operating point and other one-point results | None in the run |
| Part list | Name, value and kind of each part | No parts |
| Netlist | The netlist for the chosen simulator | Never |
| Simulator output | The simulator's log | No run yet |

Pages are A4 or Letter, landscape, white or in the theme's colours. The PDF goes into the
schematic's run folder by default (`test/test.pdf`). If the schematic changed after the run, the
waveform page says so. The text uses the PDF standard fonts, so Ω is written Ohm and √ rt.

---

## 5 Parts

The parts picker (**F2**) lists every part, and `vspice --list models [kind]` every model with its
ratings. With `:parts-sidebar true` under `:ui` in settings.edn (it is off by default), a parts
sidebar on the left of the window lists them too: a section per category
(click its head to fold it), the same search and tabs as the picker, and the part under the
mouse drawn at the bottom. Click a part to place it. The ‹ button (or *View › Parts sidebar*,
**Ctrl+Shift+P**) folds the sidebar to a thin rail with a badge per category; click a badge to
open the sidebar at that category. This section covers the parts whose behaviour is Vspice's own.

### 5.1 Part values and names

**Values.** A value that is a name followed by parameters (`ferrite R=1k`, `uopamp2 GBW=5Meg`,
`MYAMP PARAMS: gain=2`) shows only the name on the schematic, unless the part's
*Show the parameters on the schematic* is ticked. The netlist always has them. Any other value
(`1k`, `PULSE(0 1 1u)`, `V=V(a)*2`) is shown whole.

**Names.** SPICE takes an element's kind from the first letter of its name; LTspice does not. A
part whose name does not start with its kind's letter gets that letter in front in a SPICE
netlist (a current source `Loadstep` is `ILoadstep`). VACASK names are free, so there only a name
that is one of its keywords gets the letter. `I(Loadstep)` finds the part either way.

### 5.2 Universal op-amps

`uopamp1`, `uopamp2` and `uopamp3` (*Amplifiers*) have LTspice's universal op-amp parameters.
They are subcircuits of linear elements and diodes only, so they run on all three simulators.
Pins: In+, In−, V+, V−, Out. The value is the level and the parameters that differ from the
defaults: `uopamp2 GBW=1Meg Slew=1Meg rail=0.05`.

| Parameter | Default | Meaning | Levels |
|---|---|---|---|
| `Avol` | 1Meg | Open-loop gain (V/V) | 1, 2 |
| `GBW` | 10Meg | Gain-bandwidth product (Hz); a pole at `GBW/Avol` | 1, 2 |
| `Slew` | 10Meg | Slew rate (V/s) | 2, 3 |
| `ilimit` | 25m | Output current limit (A), drawn from V+ or V− | 2, 3 |
| `rail` | 0 | How close the output gets to V+ and V− (V) | 2, 3 |
| `phimargin` | 45 | A follower's phase margin (°, 0–90): sets the second pole | 3 |
| `Rout` | 22.64 | Output resistance (Ω), as LTspice's level 2 | 2, 3 |
| `Vos` | 0 | Input offset (V), in series with In+ | all |
| `Rin` | 500Meg | Resistance between the inputs (Ω) | all |
| `en`, `in` | 0 | Input noise voltage (V/√Hz) and current (A/√Hz) | all |
| `enk`, `ink` | 0 | Their 1/f corners (Hz): `en·√(1+enk/f)` | all |

- **Level 1** is linear, with an ideal output; its supply pins have only 1 GΩ to ground.
- **Level 2** clamps the output between `V− + rail` and `V+ − rail`, limits its input stage to
  give the slew rate, and limits the output current to ±`ilimit`.
- **Level 3** is level 2 with a second pole at `GBW·sin(phimargin)·tan(phimargin)`, so a follower
  crosses 0 dB at `GBW·sin(phimargin)` with exactly `phimargin` of margin.

The noise is exact at 27 °C and grows with √T. Its 1/f part is within 0.3 dB of 1/f from 0.05 Hz
to 200 kHz. An imported LTspice `UniversalOpAmp2` becomes the matching level with its
parameters; LTspice's `level.3b` and `level.4` import as level 3 without what they add, with a
warning.

### 5.3 Ferrite bead

`ferrite` (*Passive*): `Rdc` in series with `L`, `R` and `C` in parallel, on all three
simulators. Pins A and B. The value is `ferrite` and the parameters that differ:
`ferrite R=1.5k`.

| Parameter | Default | What it is |
|---|---|---|
| `Rdc` | 0.15 | DC resistance (Ω) |
| `L` | 1.1u | Inductance (H): the impedance well below the peak is 2π·f·L |
| `R` | 800 | The impedance at the peak (Ω), where it is resistive |
| `C` | 0.58p | Capacitance (F): the peak is at 1/(2π·√(L·C)) |

To match a datasheet's impedance curve: `Rdc` from its DC resistance, `R` from the peak,
`L = Z/(2π·f)` at a frequency well below the peak, and `C = 1/((2π·f_peak)²·L)`. The model is
linear: a real bead's impedance falls with DC current, and this one's does not.

### 5.4 Current-controlled parts, transmission line, coupling, 4-pin MOSFETs

| Part | Element | Value | Pins |
|---|---|---|---|
| `f` | F, current-controlled current source | Gain (A/A) | P, N; CP, CN |
| `h` | H, current-controlled voltage source | Gain (V/A) | P, N; CP, CN |
| `csw` | W, current-controlled switch | A `CSW` model | P, N; CP, CN |
| `tline` | T, lossless transmission line | `Z0=50 TD=1n` (or `F=`, `NL=`) | P1, N1; P2, N2 |
| `coupling` | K, inductor coupling | `L1 L2 0.99`: inductors, then k | none |
| `nmos4`, `pmos4` | M, MOSFET with its bulk | A model, as `nmos` | D, G, S, B |

- **F, H, W.** In SPICE these name a voltage source whose current controls them. Vspice's parts
  have their own control: the current into CP and out of CN, through a 0 V source between them.
  Wire CP and CN in series with the branch to sense, as an ammeter. On a netlist import, F, H
  and W lines stay as written.
- **W's model.** `.model CSW CSW(IT=1m IH=0 RON=1 ROFF=1Meg)` switches on above IT+IH and off
  below IT−IH.
- **T** limits the time step to a fraction of TD.
- **K** has no pins: place it anywhere. It couples each pair of the inductors it names. A K line
  in a directive works the same.
- **nmos4, pmos4** bring the bulk out on B, for the body effect. A VDMOS has no bulk.

### 5.5 Digital parts

Gates, latches and flip-flops (*Digital*) built from behavioural sources, as LTspice's are, so
they run on all three simulators and share nets with analog parts. The value is the name and the
parameters that differ: `and2 vhigh=3.3 td=2n`.

| Part | What it is | Pins |
|---|---|---|
| `inv`, `buf` | Inverter, buffer | A; Y |
| `and2`, `nand2`, `or2`, `nor2`, `xor2`, `xnor2` | Two-input gates | A, B; Y |
| `dff` | D flip-flop: Q takes D on CLK's rising edge | D, CLK, S, R; Q, QN |
| `jkff` | JK flip-flop: J sets, K resets, both toggle | J, K, CLK, S, R; Q, QN |
| `tff` | T flip-flop: toggles on the rising edge while T is high | T, CLK, S, R; Q, QN |
| `dlatch` | D latch: Q follows D while EN is high | D, EN; Q, QN |
| `srlatch` | SR latch: S wins when both are high | S, R; Q, QN |

| Parameter | Default | What it is |
|---|---|---|
| `vhigh` | 5 | Output high level (V) |
| `vlow` | 0 | Output low level (V) |
| `td` | 10n | Propagation delay (s, above 0) |

- Inputs are high above the middle of `vhigh` and `vlow`, and draw no current; an open input
  reads low.
- Outputs are ideal sources that change `td` after their inputs. A pulse shorter than `td` does
  not get through.
- S and R act at once, whatever the clock does. They and QN may be left open.
- Latches and flip-flops start reset and ignore their inputs until `td`. Otherwise a stored bit
  would have two operating points, and each simulator could pick either.

Inside, a logic value is a voltage from 0 to 1 and each gate is a smooth function exact at 0 and
1 (AND is a·b), which helps convergence. A flip-flop is two latches whose thresholds are 10 %
apart, so they are never open at once, even on a slow edge.

### 5.6 Verilog-A devices

A Verilog-A device is a module of a `.va` file. VACASK compiles it with OpenVAF when it loads it,
so these parts run on VACASK only; on ngspice and Xyce each is an error that names VACASK. The
parts picker has a tab for them.

Vspice's own (`models/veriloga`):

| Part | What it is | Pins | Parameters (defaults) |
|---|---|---|---|
| `va_opamp` | Op-amp: one pole, slew rate, swing to the supplies | In+, In-, Out, V+, V- | `avol` 1e5, `gbw` 1Meg, `sr` 1Meg, `vos` 0, `rin` 1e12, `rout` 50, `vsat` 0.1, `iq` 1m |
| `va_ntc` | NTC thermistor warmed by its own power | A, B | `r25` 10k, `beta` 3950, `rth` 500, `cth` 20m |
| `va_memristor` | Memristor: HP's linear drift, Joglekar's window | P, N | `ron` 100, `roff` 16k, `rinit` 11k, `d` 10n, `uv` 1e-14, `pw` 1 |
| `va_solar_cell` | Solar cell or panel | P, N | `isc` 8, `g` 1000, `is` 1n, `nd` 1.3, `ns` 60, `rs` 0.3, `rsh` 300 |

From [VA-Models](https://github.com/dwarning/VA-Models), with their authors' licenses (the
IGBT and the photo devices GPL 2 or later, the Angelov FETs MIT; each file's header says so):

| Part | What it is | Pins | Parameters (defaults) |
|---|---|---|---|
| `va_igbt` | IGBT, Hefner's model: tail current, avalanche | C, G, E | `vt` 4.7, `kp` 0.38, `tau` 7.1u, `area` 1e-5 (m²), `wb` 90u, `agd` 5e-6 |
| `va_angelov` | HEMT (GaAs), Angelov's model, self-heating | D, G, S | `ipk0` 0.05, `vpks` -0.2, `p1` 0.8, `lambda` 1m, `selft` 0, `rth` 1m, `cth` 100u |
| `va_angelov_gan` | GaN HEMT, Angelov's model: trapping, self-heating | D, G, S, T, RF | as `va_angelov`; `cth` 1u. T: the temperature rise (V = K), with `selft=1` |
| `va_photodiode` | Photodiode | A, K, Light | `responsivity` 0.5 (A/W), `lambda` 900 (nm), `is` 0.34p, `n` 1.35, `cj0` 60p, `bv` 60, `rsh` 500Meg |
| `va_phototransistor` | NPN phototransistor: Gummel-Poon, spectral response | C, B, E, Light, Wavelength | `bf` 100, `is` 1e-10, `vaf` 100, `responsivity` 1.5 (A/W), `p0`…`p4` the response's polynomial |

A Light pin's voltage is the optical power in watts; the phototransistor's Wavelength pin's
the wavelength in nm. VACASK gets `nr_residualcheck=0` and `tran_itl=50` for Verilog-A
devices, as SPICE does: the IGBT's internal state is charge, mobility and carrier density, not
voltages, and settles in more iterations at a hard edge.

The value is the module and the parameters that differ: `va_opamp gbw=10Meg sr=5Meg`.

- **Importing** (*File › Import › Verilog-A device…*, or `vspice --import-model file.va`) copies
  the file into your models folder with the files it `` `include``s, so the copy stands alone,
  and makes a symbol for each module.
- **Parameters** are read with their descriptions and units, through macros. A parameter marked
  `(*type="instance"*)` goes on the part's line; any other is a model parameter, and parts that
  set the same ones share a model line. A name the module lacks is an error that lists the ones
  it has.
- **The netlist** embeds the file, so it stands alone. VACASK compiles it again only when it
  changes. VACASK reads module and parameter names in lower case.

### 5.7 Lua blocks

A Lua block is a part whose behaviour is Lua code, like QSPICE's C++ blocks. It runs on ngspice
and VACASK through Vspice's OSDI plugin, which is built into Vspice and written to its state
folder for the simulator to load, on Linux, macOS and Windows. The plugin is OSDI 0.5, which
ngspice loads from version 44 on: with an older ngspice a run with Lua blocks stops and says so.
On Xyce a Lua part is an error.

**The code.** A block's file declares a table named `block` and the functions the simulator
calls:

```lua
block = {
  inputs  = { {"inp", "double"}, {"en", "bool"} },
  outputs = { {"out", "double"} },
  params  = { gain = 2, on = true },
}

function setup(state, params) end              -- optional: once, before the run
function main(t, input, output, state, params)  -- at every time point tried
  output.out = input.en and params.gain * input.inp or 0
end
function max_step(t, state, params) end        -- optional: the longest next step (s)
```

| Item | Rule |
|---|---|
| Pins | Voltages to ground, at most 16 inputs and 16 outputs. Names are letters, digits and `_`. A pin may be written `"name"` alone, a double |
| `"double"` | The voltage |
| `"int"` | Input: the voltage rounded. Output: the number as volts |
| `"bool"` | Input: true above 0.5 V. Output: 1 V or 0 V |
| Outputs | Driven through 1 mΩ, and keep their value until `main` sets them again |
| `params` | At most 16, numbers or `true`/`false`. A part sets them in its value: `amp gain=3` |
| `state` | Kept between time points. When the simulator rejects a time point, `state` goes back to what it was at the last accepted one |
| `print` | Writes to the simulator's log |
| `vspice` | `vspice.dir` and `vspice.lib`: the schematic's folder and your models folder |

`main` computes from the inputs of the simulator's last iterate, so a block is not part of an
algebraic loop's derivative, as QSPICE's blocks are not either.

**Checking.** Vspice checks a block when it is imported, made or saved, and before every run,
with the same sandbox the simulator uses; an error names the line. *Show Lua code* on the part's
menu shows the code, and *Edit Lua…* in its editor opens the file.

**The symbol and the code stay in step.** Saving a Lua block's symbol in the symbol editor
changes its `block` table: new pins are added as doubles, renamed pins are renamed with their
uses in `main` (`input.old` → `input.new`), deleted pins are removed, and a pin whose *Role* changes
moves between `inputs` and `outputs` with its type. While `main` still uses a deleted or moved
pin, Save refuses and names the line.

**The sandbox.** A block may come inside a schematic someone sends you, so by default it runs
in a sandbox:

- available: Lua's base, `math`, `string`, `table` and `utf8`; of `os` only the clock
  (`clock`, `time`, `date`, `difftime`); of `io` only reading (`io.open` for `"r"`, `io.lines`);
  `require` of a module;
- files and modules only from the schematic's copies, the schematic's folder and your models
  folder, in that order, with symbolic links followed and nothing outside them;
  `require "a.b"` reads `a/b.lua`;
- not available: programs, `debug`, `package`, code loading (`load`, `dofile`, `string.dump`),
  `collectgarbage`, coroutines, precompiled code;
- limits: 64 MiB of memory, 10 million instructions per call of `main` or `max_step`, and 100
  million for loading the file and `setup`. An endless loop stops with an error.

A static check refuses the unavailable calls with their line (`line 4: os.execute is not
available in a Lua block`) before the code runs.

**Full access.** `:simulation :lua-full-access true` in `settings.edn` gives all of Lua to your
own blocks: those in your models folder, made or imported there. The memory and instruction
limits stay. Vspice decides which code is yours by its text, recorded in its state folder; a
netlist cannot ask for full access, and a block inside a schematic you open stays sandboxed
unless the same code is in your models folder. Relative paths still look in the three folders
first; a new file goes beside the schematic.

**Files and modules.** A module is a `.lua` file without a `block` table. Importing one
(*File › Import › Lua block…* or `vspice --import-model interp.lua`) copies it into your models
folder, where blocks `require` it (`require "interp"`), and checks again the blocks there that
use it; it gets no symbol. The modules a block `require`s and the files it reads with `io.lines` or
`io.open` are copied into the schematic when it is saved (§6.5), when their names are plain
strings in the code. Files the block writes are not copied. A file over 4 MiB, or not text, is
not copied.

---

## 6 Models

### 6.1 Importing models

*File › Import › SPICE model…* (or *Multiple SPICE models…*, or
`vspice --import-model a.lib b.lib … [--repair | --as-is]`) copies a model file into your models
folder and makes a symbol for each part in it. Your file is never changed.

- **Names.** The parts keep their names. The building blocks a file's parts use get the file's
  name in front (`TPS62480_TRANS__AND2_BASIC_GEN`): vendors reuse block names across many files,
  and Vspice finds a subcircuit by its name in all of them.
- **A name in two libraries.** A part named like one of Vspice's own models, or like a part of
  another library (Diodes' subcircuit BSS84 beside the built-in PMOS BSS84), never takes its
  place; the import lists such names. Both are in *Choose model…* (the *File* column says
  which is which), and a part keeps the library it was picked from (`:lib` in the schematic;
  placing an imported part's symbol picks its file). A part whose value is typed by hand, or
  that names no library, gets the model its name finds: the schematic's directives, then
  Vspice's own models, then the libraries in `:model-libraries`, then the imported ones. When
  two libraries' models of one name run in one netlist, the picked one is written with its
  file's name in front (`Diodes_MOSFETs__BSS84`). A part whose library is gone, with no copy in
  the schematic, stops the run with an error; another model of the name never stands in.
- **Which subcircuits are parts.** Only parts get a symbol. When the file is one part's (named
  after the file, or its `* Part:` line), its leftover blocks, test benches and test-board parts
  get none. A file of many parts keeps them all.
- **Pins.** A symbol's pins match the subcircuit's ports. An op-amp or comparator gets the
  triangle, also with numbered ports: the roles come from a `* CONNECTIONS:` comment, else
  PSpice's order, and only when the circuit confirms them. A JFET subcircuit gets the JFET
  symbol.
- **Faults.** Some vendor files have faults that one simulator lets through and another stops
  at. Vspice lists them; with `--repair` (or *repair* in the window) it fixes them in its copy.
  `vspice --check-model <file>` shows what it would do. An encrypted subcircuit, which only PSpice
  reads, gets no symbol, and a netlist that uses one stops with an error.
- **Kinds and ratings.** Models are sorted by kind (Zener, N-MOSFET, Op-amp …) with their
  ratings, from the vendor's `*SRC=` lines and the model's values. `vspice --model-info` adds what
  a file does not state, in `model-info.edn`; the file stays as it is.

Vspice keeps an index of the libraries and symbols in its state folder, so a large library starts
as fast as a small one; a file that changed is read again.

### 6.2 PSpice and LTspice compatibility

Vendor models are written for PSpice or LTspice. Vspice writes each simulator a form it reads,
and stops before the run at what a simulator cannot run, instead of letting it give a wrong
result. Only what the circuit uses is checked.

**ngspice's compatibility mode** is chosen for the whole netlist when it needs one, and the
netlist's second line says so. A simulator command in `settings.edn` that sets `ngbehavior`
itself is left alone.

| The netlist has | Mode |
|---|---|
| PSpice: `VSWITCH`/`ISWITCH`, `TEMP` in expressions, `VALUE`/`TABLE`/`LAPLACE`/`FREQ` sources, `if()`, `int()` | `psa` |
| LTspice: `mfg=` or a text `type=`, an ideal diode, `uplim()`, `dnlim()` and their `_tanh` forms | `lta` |
| Both | `ltpsa` |

**What each simulator runs:**

| Model feature | ngspice | Xyce | VACASK |
|---|---|---|---|
| `mfg=`, `type=`, ratings (`Vpk`, `Ron` …) | Yes | Yes (ignored) | Yes (left out) |
| LTspice ideal diode `D(Ron= Roff= Vfwd= …)` | Yes | A plain diode: wrong result (warning) | A plain diode: wrong result (warning) |
| `VDMOS` | Yes | No (error) | Yes |
| PSpice `POLY`, `TABLE`, `VALUE` sources | Yes | Yes | Yes (as Verilog-A) |
| B sources (`V=…`, `I=…`) | Yes | Yes | Yes (as Verilog-A); `I(…)` only of a voltage source or inductor |
| `uplim()`, `dnlim()` and `_tanh` forms | Yes | No (error) | No (error) |
| `absdelay()`, `delay()`, `idt()` | No (error) | No (error) | Yes |
| `sdt()` | No (error) | Yes | Yes |
| `idtmod()`, `rand()`, `random()`, `white()` | No (error) | No (error) | No (error) |

Where there is a simple equivalent, the error gives it. `vspice --check-model` lists a library's
ideal diodes, VDMOS models and LTspice functions under "To check yourself".

**VACASK and behavioural sources.** VACASK has no behavioural sources, so Vspice writes each one
as a Verilog-A module embedded in the netlist. VACASK compiles it on the first run and keeps the
result until the netlist changes.

**Sharp tables.** PSpice `TABLE` sources used as near-ideal clamps (in many op-amp
macromodels) are written for Xyce and VACASK with rounded corners, as ngspice rounds them,
because Newton's method does not converge on a sharp corner.

**`.save`** is written in each simulator's form, so `.save V(out) I(L1)` keeps a raw file small
everywhere. With a `.save` list, `.options savecurrents` is left out for ngspice, since it saves
every current regardless.

### 6.3 LTspice instance parameters

An LTspice part's extras (its `SpiceLine`: `10u Rser=5m Lser=1n`) are read by no other
simulator. An imported `.asc` file or netlist gives them to the part's non-ideal values, which
Vspice writes as elements around the part:

| LTspice | Capacitor | Inductor | Voltage source | Resistor |
|---|---|---|---|---|
| `Rser` | ESR | DC resistance | Internal resistance | |
| `Lser` | ESL | | | |
| `Rpar` | Leakage | Core loss | | |
| `Cpar` | Left out (warning) | Winding capacitance | Left out (warning) | |
| `V`, `Ipk`, `pwr` | Voltage rating | Current rating | | Power rating, `tol` its tolerance |
| `mfg`, `pn`, `type` | Kept with the part, not simulated | | | |

LTspice puts a capacitor's `Rpar` across the whole part; Vspice's leakage is across the
capacitance alone. A parameter of 0 is left out. An LTspice symbol Vspice has no equivalent for
is kept as a placeholder that names it.

### 6.4 Models from datasheets

*File › Model from datasheet…* (or `vspice --datasheet-model`) fits a device's model to its
datasheet's values and curves, kept in a `.datasheet.edn` sheet and edited in its own tab. The
device so far is the power MOSFET. Its library has two subcircuits that run unchanged on all
three simulators:

```
.subckt NAME D G S params: TJ=25          at a fixed junction temperature
.subckt NAME_TH D G S TJ TC               self-heating: V(TJ) is the junction (°C),
                                          joined to the case TC by a Foster network
```

**The model.** A level-3 MOSFET core with gate, drain and source resistances outside it. The
threshold, KP and RD/RS follow TJ. Cgd is the oxide capacitance in series with a junction
capacitance, so Crss falls at high VDS; Cds is a junction capacitance. The body diode has
reverse recovery, and breaks down at V(BR)DSS. In `NAME_TH` the power V(D,S)·I(D) flows into TJ.

**The sheet.** One entry per value with its conditions, one per curve with its points and, when
read from a picture, the picture and its axis calibration. After a fit the model is saved in it
too.

```clojure
{:vspice-datasheet 1 :device :mosfet
 :name "DEMOFET" :polarity :n :datasheet "demofet.pdf"
 :values [{:kind :vth :min 2.0 :typ 3.0 :max 4.0 :id 250e-6}
          {:kind :rdson :typ 11.5e-3 :max 14e-3 :vgs 10 :id 50}]
 :curves [{:kind :transfer :vds 5 :tj 25 :points [[3.25 0.82] [4.0 9.1] …]
           :image {:file "transfer.png" :x [75 0 540 40] :y [263 1e-9 48 5e-9]
                   :xlog false :ylog true :set [0 1 2 3]}}]}
```

- Values: `:vth :rdson :gfs :bvdss :idss :rg :ciss :coss :crss :qg :qgs :qgd :vsd :trr :qrr
  :rthjc`, with conditions `:vgs :vds :id :tj :vdd :didt`, and the datasheet's `:min`, `:typ`
  and `:max`.
- Curves: `:transfer`, `:output`, `:rdson-id`, `:rdson-vgs`, `:rdson-tj`, `:vth-tj`,
  `:ciss :coss :crss`, `:diode`, `:bv-tj`, `:gate-charge`, `:zth`. `:normalized true` marks a
  curve given as a ratio. Curves with the same `:graph` share one picture.
- An image's `:x` and `:y` are two known points per axis, `[pixel value pixel value]`.
- A P-channel part's numbers are typed as the datasheet writes them and taken by magnitude.

**The fit.** Least squares on the relative error, in groups: the DC curves and values, the
capacitances, the diode, the thermal impedance. The fit is to the typical values and the
curves. A min or max only bounds the model, unless nothing else shows that quantity; so type the
datasheet's table as it is, since a max typed as typical pulls the model away from the curves.
Where a curve is steep, its error is measured along x, not y. What the datasheet does not give
keeps a typical value, marked *assumed* in the report.

**The check** (*Check on simulators*, `--check`) runs the model on each installed simulator and
compares with Vspice's own evaluation of the same equations.

Kept in the sheet but not fitted: Qg, Qgs, Qgd, IDSS and the gate-charge curve, since the
capacitances set the gate charge. Trr and Qrr set the transit time only. Not modelled: leakage
below threshold beyond NFS, avalanche energy, and quasi-saturation.

### 6.5 Copies in the schematic

With `:schematic :embed-models true` (the default), saving a schematic stores copies in it:

- the models and subcircuits its parts and directives use, and what those use in turn;
- its symbols that are not built in;
- its Lua blocks, and the modules and data files they name (§5.7).

**The copy comes first.** When the schematic is simulated, its copies are used before your
library and folders. A schematic therefore gives the same result on every computer, and an
update to your library does not silently change an old design. A copy of one of Vspice's own
models is the exception: it is used only where Vspice lacks the model, so fixes to Vspice's models
reach old files.

**Taking your library's version.** Opening a schematic says which copies differ from your
library. *File › Update models from the library* (all of them), *Use the library's version* in a
part's editor (that one), or `vspice --embed file.edn --update` switches to your versions, with
what they use. The next save stores them.

---

## 7 Simulator support

| Feature | ngspice | Xyce | VACASK |
|---|---|---|---|
| `.plot`, `.meas`, `.step`, `.fra` | Yes | Yes | Yes |
| `.noise` | Yes | Yes, but no other analysis in the same run | Yes |
| `.noise` output `V(out,ref)` | Yes | No | No |
| Integrated noise | Simulator's own | Computed by vspice | Computed by vspice |
| `.step` and `.fra` runs in parallel | Yes | Yes | No: one after another |
| `.dc` of two sources | Yes | Yes | Yes |
| `.nodeset`, `.ic`, `IC=` with `uic` | Yes | Yes | Yes |
| `SFFM` sources, `.func` | Yes | Yes | Yes |
| Verilog-A devices | No | No | Yes |
| Lua blocks | Yes | No | Yes |

**Parameters and numbers.** LTspice's `.param Duty 0.46` (no `=`) is written `.param Duty=0.46`,
and `1µ` as `1u`. For VACASK, whose names are case-sensitive, parameter names are written in
lower case, and numbers are written as reals without units, because VACASK's `1/2` is integer
division and it stops at `5V`.

**Functions** mean different things on different simulators: `log` is ln on one and log₁₀ on
another, and `^` is XOR on Xyce. Vspice keeps PSpice's and LTspice's meaning and writes each
simulator a form with that meaning, in `.param` lines, values and B sources:

| Function | Meaning |
|---|---|
| `x^y`, `x**y` | x to the y |
| `-x^2` | −(x²) |
| `log(x)` | ln x |
| `pwr(x,y)` | \|x\|^y |
| `pwrs(x,y)`, `stp(x)`, `uramp(x)` | sgn(x)·\|x\|^y; x > 0; max(x, 0) |
| `limit(x,a,b)` | x held within a and b |
| `u(x)` | 1 above 0, 0.5 at 0, 0 below |
| `buf(x)`, `inv(x)` | x > 0.5 as 1 or 0, and the opposite |
| `hypot(x,y)`, `round(x)` | √(x²+y²); halves away from 0 |
| `atan2(y,x)` | The angle of (x, y), −π…π |
| `fmod(x,y)` | Remainder with x's sign |
| `nint(x)` | Nearest integer, halves to even |
| `sqrt(x)` | 0 below 0 |
| `sgn(0)` | 0 |
| `if(c,a,b)`, `ternary_fcn(c,a,b)` | c ? a : b |
| `table(x, x1,y1, …)` | Piecewise linear, held at the ends |
| `int(x)`, `ceil(x)` | Towards 0; up |

**Analyses.** An `.ac`, `.noise` or `.dc` line missing what every simulator needs is an error
before the run, the same on each, since each would handle it differently. `.ac` and `.noise` need
`dec`, `oct` or `lin`, at least 1 point, a start frequency above 0 (0 allowed for `lin`) and a
stop no lower than the start. `.dc` needs a source, start, stop and step, or a simulator's longer
form.

**Initial conditions in subcircuits.** VACASK has none inside a subcircuit, so Vspice writes
each instance's `.ic` and `IC=` values on the analysis, by the node's path, with the
subcircuit's parameters worked out for that instance. A device's `IC=` wins over an `.ic` on the
same node, as in SPICE.

**`.tran … startup`.** LTspice ramps the sources up over 20 µs; no simulator here can. Vspice
takes `startup` off the line and gives each DC source a 20 µs ramp, so the transient starts as
in LTspice while `.op` and `.ac` still see the DC value. Time-varying sources stay as written,
with a warning when they are not 0 at t = 0.

**Why results can differ slightly.** Xyce's physical constants differ from ngspice's and
VACASK's in the fifth digit, and internal nodes make results differ by up to about 3e-4 at the
default tolerances; tighter `.options reltol` makes them agree.

---

## 8 Command line

```
vspice [file.edn | file.asc …]              open schematics in the window (.asc: LTspice, imported)
vspice --waves [file.raw | file.csv …]      the waveform viewer by itself (§4.6)

Simulating
vspice --netlist <file> [--sim <id>]        print the netlist (id: ngspice, xyce, vacask, …)
vspice --run <file> [--sim <id>] [--csv out.csv] [--points] [--edn | --json | --text]
vspice --run <file> --trace 'EXPR' [--trace 'EXPR' …]
vspice --check <file>                       problems that stop a run
vspice --do <file> sim/load-results         the last run's results, as --run lists them
vspice --do <file> file/export-pdf [out.pdf] [--sim <id>] [--parts PART,…] [--trace 'EXPR' …]
      [--no-run | --last-results] [--theme] [--letter]

Models and parts
vspice --import-model <file> … [--repair | --as-is]
                                           add model files (SPICE, Verilog-A, Lua)
vspice --check-model <file>                 a model file's faults and what --repair would do
vspice --import-asc <in.asc> <out.edn>      convert an LTspice schematic
vspice --list models [kind]                 the models by kind, with their ratings
vspice --list symbols|actions|simulators
vspice --model-info <model> [field=value …] [--forget]
                                           give a model what its file does not state
                                           (fields: kind V I P R T F desc datasheet)
vspice --datasheet-model <name.datasheet.edn> [-o out.lib] [--import] [--check]
vspice --spice-model <file.edn> <REF> [--sim <id>]
                                           the SPICE model a part uses, and what that uses
vspice --datasheet <file.edn> <REF> [--open]
                                           where a part's datasheet is (its own, else its model's)
vspice --embed <file.edn> [--update]        store copies of what the schematic uses (§6.5)

Editing a schematic (-o out.edn writes a copy instead of changing the file)
vspice --new <file.edn> [--sim <id>] [--force]
vspice --get <file> [REF]                   parts, pins and their nets, wires, labels, directives
vspice --set <file> REF.FIELD=VALUE …       FIELD: value ref at=x,y rot=0..3 mirror=true|false,
                                           show-params, datasheet, lib (the library file of
                                           the value's model, §6.1), or a symbol's attribute;
                                           simulator=<id> for the schematic
vspice --add <file> <symbol> [REF] [--value V] [--lib FILE] [--at x,y] [--rot N] [--mirror]
vspice --add <file> ground|label [NAME] (--at x,y | --to REF.PIN)
vspice --add <file> directive|comment "<text>" [--at x,y]
vspice --add <file> wire x1,y1 x2,y2
vspice --remove <file> REF|wire:N|label:N|directive:N|comment:N …
vspice --connect <file> REF.PIN REF.PIN … [--net NAME]
vspice --do <file> <action> [REF …]         a menu action: edit/rotate edit/mirror edit/delete
                                           view/netlist sim/run file/export-netlist <out> …

Setup
vspice --set-program <simulator> <path>     the program a simulator runs (saved in settings.edn)
vspice --paths                              where settings, symbols, models and logs live
vspice --check-config                       problems in the settings, theme, shortcut and symbol files
vspice --diagnostics                        versions, paths and environment, for bug reports
vspice --version | --help
```

**Output.** Queries and `--run` write EDN by default, JSON with `--json` and readable text with
`--text`. `--run` gives the `.meas` results and the plots of the run. Without `--points`, each
real vector gives its last value and range and each complex vector its last magnitude and phase;
`--points` adds every value (EDN and JSON only). `--trace` gives an expression's range and last
value. `--csv` writes the last analysis with traces to a CSV file, without one-point results.

**PDF export** writes the PDF of §4.7, by default into the run folder, with the traces saved with
the schematic, its `.plot` traces and each `--trace`. `--parts` takes `schematic waveforms
simulation simulators measurements values parts netlist log` (default
`schematic,waveforms,simulation,measurements,values`); parts that cannot go in are listed at the
end. `--no-run` exports without running, `--last-results` uses the last run's results,
`--theme` the theme's colours and `--letter` US Letter paper.

**Pins and coordinates.** A pin is `REF.NAME` or `REF.N` (1 is the first). Coordinates are in
schematic units, on a grid of 16.

**Exit codes.** 0 ok; 1 problems found or the run failed; 2 usage; 3 a file error; 4 the
simulator is missing.

**Logging.** `--log-level debug|info|warning|error|fatal` (default info, or `VSPICE_LOG`), `-v`
(debug), `-q` (warning), `--log-file <path|none>` (or `VSPICE_LOG_FILE`).

**Environment.** `VSPICE_CONFIG_DIR` (the config folder), `VSPICE_SCALE` (the UI scale),
`VSPICE_EDITOR` (the program that opens settings files and Lua code).
