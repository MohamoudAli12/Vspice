# Vspice reference guide

This guide describes what Vspice adds to SPICE and how it behaves on each supported simulator:
ngspice, Xyce and VACASK. It is a reference: look things up here. For step-by-step recipes see
the [how-to guides](vspice_howto.md); for an introduction see the [README](../README.md).

Contents

1. [Overview](#1-overview)
2. [Directives](#2-directives):
   [`.plot`](#21-plot), [`.meas`](#22-meas) and [`.four`](#four), [`.step`](#23-step),
   [Monte Carlo and worst case](#24-monte-carlo-and-worst-case), [`.noise`](#25-noise),
   [`.fra`](#26-fra-and-the-fra-part)
3. [Trace expressions](#3-trace-expressions):
   [vectors](#31-vectors-and-probes), [operators](#32-operators), [functions](#33-functions),
   [units](#34-units)
4. [Results](#4-results):
   [run folders](#41-run-folders), [noise](#42-noise-results),
   [integrated noise](#43-integrated-noise), [FRA](#44-fra-results),
   [the waveform window](#45-the-waveform-window), [results files](#46-results-files),
   [PDF export](#47-pdf-export), [operating point](#48-operating-point)
5. [Parts](#5-parts):
   [values and names](#51-part-values-and-names), [universal op-amps](#52-universal-op-amps),
   [ferrite bead](#53-ferrite-bead),
   [controlled sources and lines](#54-current-controlled-parts-transmission-line-coupling-4-pin-mosfets),
   [digital parts](#55-digital-parts), [Verilog-A devices](#56-verilog-a-devices),
   [Lua blocks](#57-lua-blocks), [non-ideal values](#58-non-ideal-values),
   [schematics as blocks](#59-schematics-as-blocks)
6. [Models](#6-models):
   [importing](#61-importing-models), [PSpice and LTspice](#62-pspice-and-ltspice-compatibility),
   [LTspice instance parameters](#63-ltspice-instance-parameters),
   [models from datasheets](#64-models-from-datasheets),
   [copies in the schematic](#65-copies-in-the-schematic)
7. [Simulator support](#7-simulator-support)
8. [Command line](#8-command-line):
   [MCP server](#81-mcp-server)

---

## 1 Overview

Vspice reads the SPICE directives of a schematic: the text items whose *directive* flag is set.
Most go to the simulator unchanged. Five are Vspice's own, and give the same results on every
simulator:

| Directive | Purpose |
|---|---|
| `.plot` | Show traces after every run |
| `.meas` | Measure results |
| `.four` | Harmonics and THD of a transient |
| `.step` | Sweep a parameter or the temperature |
| `.fra` | Loop gain of a feedback loop |

Vspice checks these, the trace expressions and the analyses before a run. A line with an error
stops the run, and the message gives the correct form.

To write a directive, press `.` on the schematic and type it where the mouse is: **Enter**
places it, **Shift+Enter** starts another line, **Esc** cancels. Double-click a directive to
edit it in place; emptied, it is deleted. *Place › SPICE directive…* writes one in a dialog.
While you type a directive or a part's value, the syntax of the card (`.tran`, `.ac`, `.dc`,
`.noise`, `.meas`, `.step`, `.param` …) or source function (`PULSE(`, `SIN(`, `EXP(`, `PWL(`,
`SFFM(`, `AM(`, with or without the brackets) at the cursor is shown under it, with the
parameter you are at lit and described. PWL's time–value pairs are numbered as you type them
(`T3 V3`), and its options `R=` and `TD=` are described too.

Schematics, datasheet sheets, symbols and the other EDN files Vspice saves have lines of at
most 120 characters. A map's keys are on lines of their own with their values in one column.
Parts, flags, wires and a curve's points are tables with their columns aligned. Comments and
blank lines are kept. Strings and comments are never split, so a long line of a note, a
directive or a model can make its line longer. Vspice reads any layout and saves in this one.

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
but not `onoise_spectrum`. **Tab** moves between the analyses. A trace added by hand that the
shown analysis does not have says which analysis has it. An expression that no analysis of the
run can evaluate is a warning. The command line does not use `.plot`.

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
.meas tran NAME FREQ EXPR [FROM=x] [TO=x]
.meas tran|ac|dc NAME FIND|DERIV EXPR AT=x
.meas tran|ac|dc NAME FIND|DERIV EXPR WHEN EXPR=v [RISE=n|FALL=n|CROSS=n] [TD=x] [FROM=x] [TO=x]
.meas tran|ac|dc NAME WHEN EXPR=v [RISE=n|FALL=n|CROSS=n] [TD=x] [FROM=x] [TO=x]
.meas tran|ac|dc NAME TRIG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
                      TARG EXPR VAL=v [RISE=n|FALL=n|CROSS=n]
.meas tran|ac|dc NAME PARAM='EXPR'
```

Measures the results of a run. The results appear in the status bar, the viewer's
**Measurements** table (the button next to the analysis) and the command line's output.

- `x` is the analysis's first vector: time for `tran`, frequency for `ac`, the sweep for `dc`.
- `MAX`, `MIN`, `AVG`, `RMS`, `PP` (peak to peak) and `INTEG` (integral) are taken over the
  expression, between `FROM` and `TO` when given.
- `FREQ` gives a transient waveform's frequency between `FROM` and `TO` (or over the whole run):
  the number of cycles between its first and last rising crossings of the level halfway
  between its minimum and maximum there, divided by the time between them. It needs at least
  two cycles. A short window shows the frequency at one moment, such as an FM carrier at an
  audio peak.
- `FIND … AT=x` interpolates linearly between the two nearest points. An `x` outside the run is
  an error.
- `TRIG … TARG` gives the x from the trigger's crossing of its `VAL` to the target's. `RISE=n`,
  `FALL=n` or `CROSS=n` picks the n-th rising, falling or any crossing; without one, the first.
  `LAST` in place of `n` picks the last one. Both are counted from the start of the run, so the
  period after the third rising edge is `RISE=3` to `RISE=4`; a target before the trigger gives a
  negative time.
- `WHEN EXPR=v` gives the x where the expression crosses `v`, picked the same way. The value can
  be another expression: `WHEN V(a)=V(b)`. `TD=x` skips the crossings before `x`; `FROM` and `TO`
  limit the search.
- `FIND … WHEN` gives the expression's value where the condition is met; `DERIV` gives its
  slope (at `AT=x`, or where the condition is met).
- `PARAM='EXPR'` computes a result from the measurements above it, by their names:
  `PARAM='vmax/vmin'`. In a `.step` run each run's own results are used.
- A complex value is measured by its magnitude. Use `db()` or `ph()` for another quantity.

```
.meas tran vmax MAX V(out)
.meas tran vavg AVG V(out) FROM=5u TO=10u
.meas tran v2us FIND V(out) AT=2u
.meas tran fosc FREQ V(out) FROM=1m TO=2m
.meas tran tdelay TRIG V(in) VAL=0.5 RISE=1 TARG V(out) VAL=0.5 RISE=1
.meas tran t50 WHEN V(out)=2.5 RISE=1
.meas tran vlast FIND V(in) WHEN V(out)=2.5 FALL=LAST
.meas tran slew DERIV V(out) AT=1u
.meas tran ratio PARAM='vmax/vavg'
```

### `.four`

```
.four FREQ [NHARMONICS] [NPERIODS] EXPR [EXPR …]
.fourier FREQ …
```

Fourier analysis of a transient: the harmonics of `FREQ` and the total harmonic distortion of
each expression, over the last `NPERIODS` periods of the run (1 by default; `-1`: every whole
period the run has). `NHARMONICS` is the number of harmonics (9 by
default, 1000 at most). The outputs are separated by spaces or commas, and any trace expression works:
`V(out)`, `I(R1)`, `V(a,b)`.

- The THD is the square root of the sum of the squares of harmonics 2 and up, over the
  fundamental, in percent. An output with no signal at `FREQ` (a constant one) is an error.
- The results are in the waveform viewer's **Measurements** table, with the `.meas` results:
  for each output a row with its THD and fundamental, a row with its DC value, and a row per
  harmonic (magnitude, phase, and percentage of the fundamental). The command line's `--run`
  gives the THD line.
- Phases are of a sine, against the run's time 0.
- Run the transient long enough to settle, then for the periods measured: a run shorter
  than them is an error that says how long it must be. On Xyce, a `.tran` without a step
  ceiling gets its step as one, so that the points are as close as on the other simulators.
- In a `.step` run each run gets its own rows; a Monte Carlo run also gives the THD's spread.

```
.tran 1u 10m
.four 1k V(out)
.four 50 20 5 V(out), I(R1)
```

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

Runs the simulator once per value.

- `dec` and `oct` give `POINTS` values per decade or octave.
- `START STOP INCREMENT` gives at most 500 values. A `list` has no limit.
- `temp` steps the temperature in °C, replacing any `.temp`.
- `.temp T` sets the temperature without `.step`. A `.temp` with several values is a
  `.step temp list`.
- A schematic has at most one `.step`, and it steps parameters and the temperature only.

**Display.** All runs are one entry in the analysis list, drawn in one plot. Each trace's runs
are shades of its colour.

- **Legend.** One entry per trace, then the step's values. Click a value to hide or show its
  runs.
- **Focus.** Click a trace or its legend entry to highlight it and label its runs.
- **Hover.** The run under the mouse is highlighted and named in the readout. Markers and
  cursors attach to it.
- **Cursor readout.** A table of every run's value at the cursor.
- **Split by trace.** Puts each stepped trace in a pane of its own.

`:waveform :step-runs :separate` in `settings.edn` makes each run an entry of its own. Each
`.meas` gives a row per run.

A `.dc` of two sources is shown the same way: `.dc VD 0 5 0.1 VG 1 4 1` gives a curve for each
value of `VG`, labelled `VG=1` … `VG=4`, and each `.meas` a row per curve. With a `.step` too, a
curve's label has both values: `R=1k VG=2`. `--csv` writes all the curves of the `.dc`, one after
the other.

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

The runs are the same on every simulator and every time:

- Each place a function is written draws its own number, so two resistors of `{mc(1k,0.01)}`
  differ. A `.param` with a function gives every part that uses it the same number.
- A run repeats with the same numbers; `run 101 200 1` draws different ones from `run 1 100 1`.
- `wc`: runs 0 to 2^N − 1 cover every corner of N parts; run −1, or no `.step`, is the nominal
  value.

Each `.meas` also gets a **Monte Carlo** row over all runs:

```
trise over 50 runs: mean 2.185 µs, σ 93.92 ns (4.3 %), min 2.004 µs, max 2.393 µs
```

### 2.5 `.noise`

```
.noise V(OUT) SOURCE dec|oct|lin POINTS FSTART FSTOP
```

A noise analysis. `SOURCE` is the input source that input-referred noise relates to. The
results are spectral densities in V/√Hz with the same names on every simulator (§4.2); show them
with `.plot onoise_spectrum`.

- **Xyce** runs no other analysis in a schematic with `.noise`. Keep noise in a schematic of its
  own, or use ngspice or VACASK.
- `V(out,ref)` works on ngspice only.
- With a current source as `SOURCE`, the input-referred values are in A/√Hz.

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

Vspice runs one transient per frequency; the schematic's other analyses are not run. The part
injects a sine of `amp` from `settle` on, and Vspice measures it over `cycles` periods on both
sides of the part:

```
loop_gain = −V(OUT) / V(FB)
```

| Option | Default | Meaning |
|---|---|---|
| `amp=` | 10m | Amplitude of the injected sine (V) |
| `settle=` | The stop time of the schematic's `.tran`, else 0 | When the injection starts: when the circuit has reached steady state |
| `cycles=` | 5 | Periods measured per frequency |
| `dtmax=` | 1/50 of the period | Longest time step |
| `uic`, `startup` | Off | As for `.tran` |

`FSTART FSTOP` alone gives 10 points per decade.

**Choosing `amp`.** If a switching converter's curve is ragged, or flat where it should fall,
raise `amp=` (50m–200m) or lower `dtmax=`.

**Steady state.** A frequency that is not in steady state while it is measured is named in a
warning. Raise `settle=`, or `cycles=` if the loop rings for long.

A schematic has at most one `.fra` and one FRA part, and `.fra` cannot run with `.step`. See
`examples/fra_loop.edn`.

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
| `vdb(n)`, `vp(n)`, `vm(n)`, `vr(n)`, `vi(n)` | `db`, `ph`, `mag`, `re` and `im` of `V(n)`; `V(a,b)` too: `vdb(a,b)` |

In `min`, `max` and `if`, a one-point argument applies to every point. The number of arguments
is checked before the run. An error found while evaluating, after the run, is a warning in the
viewer and in `--trace`'s output.

A number divided by 0 is infinite, with its sign. `0/0` has no value: the point is not drawn, and
`.meas` leaves it out. An expression can be nested up to 200 deep.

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
moves the folders):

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

*Simulate › Load last results* reads the last run back instead of running again, and says so if
the circuit or simulator has changed since. `:simulation :load-last-results true` does it
whenever a schematic opens.

Only the signals you plot or measure are loaded, so large results can still be viewed.

### 4.2 Noise results

| Vector | Unit | Meaning |
|---|---|---|
| `frequency` | Hz | Frequency points |
| `onoise_spectrum` | V/√Hz | Output noise density at `OUT` |
| `inoise_spectrum` | V/√Hz, or A/√Hz for a current source | Input-referred noise density |

The names, units and plot name (*Noise Spectral Density Curves*) are the same on all three
simulators.

### 4.3 Integrated noise

```
v(onoise_total) = sqrt( ∫ onoise_spectrum² df )
v(inoise_total) = sqrt( ∫ inoise_spectrum² df )
```

With a current source as the input, the second is `i(inoise_total)`, in A. The totals are in the
viewer's **Values** table (the button next to the analysis). Use a fine sweep (`dec 50` or more)
when they matter.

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

**Tabs.** *Waveforms › New waveform* (**Ctrl+T**, or the + after the tabs) adds a tab. Each
tab shows the same run with its own panes, traces, zoom, cursors and analysis. Probes and
*+ Trace* plot into the tab that is shown. A tab's × or a middle click closes it.

**Panes.** *+ Pane* (**Ctrl+P**) adds a pane; the × at a pane's top right deletes it. Tabs and
panes are saved with the schematic.

**Own window.** *Pop out* above the plots (**Ctrl+Shift+W**) moves the waveforms into a window
of their own. Probing and runs update it, and closing it (or *Dock*) puts the waveforms back.
Results files you opened in that window come along, each as a tab beside the schematic's waveforms.
`:waveform :pop-out-full-screen true` opens it full screen. `:ui :waves-window :own-window` opens
the window by itself when a run has something to show; once you dock it, that schematic's
waveforms stay docked until Vspice is restarted.

### 4.6 Results files

`vspice --waves FILE …`, *File › Open results…* (**Ctrl+Shift+O**), or dropping a file on a
Vspice window opens results in a viewer, one tab per file:

| File | What is read |
|---|---|
| `.raw` | Raw files of ngspice, Xyce, VACASK, and LTspice saved as ASCII |
| `.csv` `.tsv` `.txt` | A table of numbers: one column per signal, the first the sweep |

A table's columns may be separated by tabs, semicolons, commas or spaces, and a header row names
them. A first column named `time` is a transient, `freq…` an AC analysis, anything else a DC
sweep. LTspice's complex exports are read.

Pick signals from *Signals…*, or type an expression with *+ Trace*. **F5** reads the file again
and keeps the traces.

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
schematic's run folder by default (`test/test.pdf`).

### 4.8 Operating point

After a `.op` run, the results are written on the schematic:

| Value | Where |
|---|---|
| Voltage of a net | At its net labels, or on its wires when it has none |
| Current of a part with two pins | Beside the part |
| Current of a part with more pins | At each pin that carries one |

An arrow shows which way a current flows, and the number beside it is its size. A current below
1 pA is written as `0 A`. The values go away when the circuit is changed, and come back with the
next run or an undo. *View › Operating point* hides and shows them; a `.step` run shows its last
value. They are in the PDF too.

The waveform view's **Values** button lists the same values as a table, in place of the plots:
`V(out)`, `I(R1)`, `Ic(Q1)`. There a current has the sign it has as a trace: positive into the
part's first pin, or into the pin named. An expression added with *+ Trace*, such as
`V(out)*I(R1)`, becomes a row of the table.

---

## 5 Parts

The parts picker (**F2**) lists every part, and `vspice --list models [kind]` every model with its
ratings. `:ui :parts-sidebar true` in `settings.edn` adds a parts sidebar on the left of the
window; *View › Parts sidebar* (**Ctrl+Shift+P**) folds it. This section covers the parts whose
behaviour is Vspice's own.

### 5.1 Part values and names

**Values.** A value that is a name followed by parameters (`ferrite R=1k`, `uopamp2 GBW=5Meg`,
`MYAMP PARAMS: gain=2`) shows only the name on the schematic, unless the part's
*Show the parameters on the schematic* is ticked. The netlist always has them. Any other value
(`1k`, `PULSE(0 1 1u)`, `V=V(a)*2`) is shown whole.

**Names.** A part may have any name (a current source `Loadstep`), and `I(Loadstep)` finds it.

### 5.2 Universal op-amps

`uopamp1`, `uopamp2` and `uopamp3` (*Amplifiers*) have LTspice's universal op-amp parameters,
and run on all three simulators. Pins: In+, In−, V+, V−, Out. The value is the
level and the parameters that differ from the defaults: `uopamp2 GBW=1Meg Slew=1Meg rail=0.05`.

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

An imported LTspice `UniversalOpAmp2` becomes the matching level with its parameters; its
`level.3b` and `level.4` import as level 3, with a warning.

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
| `lcoupled` | Two coupled inductors | `Lp=10u Ls=10u k=0.99` | P1, P2; S1, S2 |
| `coupling` | K, coupling of inductors placed on their own | `L1 L2 0.99`: inductors, then k | none |
| `nmos4`, `pmos4` | M, MOSFET with its bulk | A model, as `nmos` | D, G, S, B |

- **F, H, W** are controlled by the current into CP and out of CN: wire CP and CN in series with
  the branch to sense, as an ammeter.
- **W's model.** `.model CSW CSW(IT=1m IH=0 RON=1 ROFF=1Meg)` switches on above IT+IH and off
  below IT−IH.
- **T** limits the time step to a fraction of TD.
- **K** has no pins: place it anywhere. It couples each pair of the inductors it names. A K line
  in a directive works the same. The coupled ends are each inductor's top pin; tick *Show the
  phase dot* in an inductor's dialog to mark it.
- **Phase.** In the coupled inductors' and the 2-winding transformer's dialog, *Out of phase*
  reverses the second winding: its dot moves to the other end. In phase, two coupled inductors
  in a pair of lines make a common-mode choke (they block current flowing the same way in both
  lines); out of phase, a differential-mode choke.
- **nmos4, pmos4** bring the bulk out on B, for the body effect. A VDMOS has no bulk.

### 5.5 Digital parts

Gates, latches and flip-flops (*Digital*) that run on all three simulators and share nets with
analog parts. The value is the name and the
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
- Latches and flip-flops start reset and ignore their inputs until `td`.

### 5.6 Verilog-A devices

A Verilog-A device is a module of a `.va` file. These parts run on VACASK only. The parts picker
has a tab for them.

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
the wavelength in nm.

The value is the module and the parameters that differ: `va_opamp gbw=10Meg sr=5Meg`.

- **Importing** (*File › Import › Verilog-A device…*, or `vspice --import-model file.va`) copies
  the file and the files it includes into your models folder, and makes a symbol for each module.
- **Parameters** are read with their descriptions and units. A name the module lacks is an error
  that lists the ones it has.

### 5.7 Lua blocks

A Lua block is a part whose behaviour is Lua code, like QSPICE's C++ blocks. It runs on ngspice
44 or later and VACASK, on Linux, macOS and Windows; not on Xyce.

Vspice's own blocks are on the parts picker's *Lua blocks* tab. Inputs are voltages to ground,
outputs ideal voltage sources. Set the parameters in the value: `lua_pwm freq=200k dead=50n`.

| Part | What it is | Pins (in → out) | Parameters (defaults) |
|---|---|---|---|
| `lua_pwm` | PWM generator: high- and low-side outputs with dead time. `duty` is 0 to 1 V for 0 to 100 %, read at the start of each period | duty → hi, lo | `freq` 100k, `dead` 0, `tr` 10n, `vhigh` 5, `vlow` 0, `dmin` 0, `dmax` 1 |
| `lua_pid` | Discrete PID controller on `ref - fb`, sampled at `fs` and held; output limits with anti-windup | ref, fb → out | `fs` 100k, `kp` 1, `ki` 0 (1/s), `kd` 0 (s), `umin` 0, `umax` 1, `u0` 0, `tr` 10n |
| `lua_adc` | ADC with sample-and-hold: `code` 0 to 2^bits − 1, `vq` the voltage it stands for. `fs` 0: no sampling | vin → code, vq | `bits` 8, `vmin` 0, `vmax` 1, `fs` 1Meg, `tr` 10n |
| `lua_dac` | DAC: `vout = vmin + code·(vmax − vmin)/2^bits`. `fs` above 0: a zero-order hold | code → vout | `bits` 8, `vmin` 0, `vmax` 1, `fs` 0, `tr` 10n |
| `lua_rms` | RMS and average of `vin` over each window, held until the next | vin → rms, avg | `window` 1m |
| `lua_comparator` | Comparator with hysteresis and delay. Leading-edge blanking: low for `tblank` after each rising edge of `blank` (tie it to ground when unused) | inp, inn, blank → out | `hyst` 0, `td` 0, `tr` 10n, `tblank` 0, `vhigh` 1, `vlow` 0 |

`tr` is how long an output takes to change; the blocks make the simulator land on their edges
and samples.

To change one of these blocks, click *Edit Lua…* in its part's dialog: Vspice writes a copy
to your models folder under its own name (`lua_pwm_copy`), opens it in your editor, and the
part uses the copy (with the parameters it had). The built-in block stays as it is.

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
| Outputs | Keep their value until `main` sets them again |
| `params` | At most 16, numbers or `true`/`false`. A part sets them in its value: `amp gain=3` |
| `state` | Kept between time points. When the simulator rejects a time point, `state` goes back to what it was at the last accepted one |
| `print` | Writes to the simulator's log |
| `vspice` | `vspice.dir` and `vspice.lib`: the schematic's folder and your models folder |

**Checking.** A block is checked when it is imported, made or saved, and before every run; an
error names the line. *Show Lua code* on the part's menu shows the code, and *Edit Lua…* in its
editor opens the file.

**The symbol and the code stay in step.** Saving a Lua block's symbol updates its `block` table:
new pins are added, renamed pins are renamed in `main` too, and deleted pins are removed. While
`main` still uses a deleted pin, Save refuses and names the line.

**The sandbox.** By default a block runs in a sandbox:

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

An unavailable call is an error that names its line.

**Full access.** `:simulation :lua-full-access true` in `settings.edn` gives all of Lua to your
own blocks: those in your models folder. The memory and instruction limits stay. A block inside
a schematic someone sends you stays sandboxed.

**Files and modules.** A module is a `.lua` file without a `block` table. Importing one
(*File › Import › Lua block…* or `vspice --import-model interp.lua`) copies it into your models
folder, where blocks `require` it (`require "interp"`). The modules a block `require`s and the
text files it reads are saved in the schematic (§6.5), up to 4 MiB each.

### 5.8 Non-ideal values

A part's dialog has a *Non-ideal behaviour* section. An empty field (or 0) is ideal. The values
work on all three simulators, and `I(ref)` is the current at the part's pins. On the command
line and over MCP they are the part's attributes: `T1.isat=0.5`.

| Part | Simulated | Ratings, checked after a run |
|---|---|---|
| Resistor | `lser`, `cpar`, `tc` (ppm/°C from 27 °C) | `pmax` |
| Capacitor | `esr`, `esl`, `rleak`, `vhalf` | `vmax` |
| Inductor | `dcr`, `cpar`, `rpar` (core loss), `isat`, `lsat` | `imax` |
| Transformers, coupled inductors | `rp`, `rs`, `rt` (windings), `rcore`, `cp`, `cs`, `ct`, `cps`, `isat`, `lsat` | `imax` (primary) |
| Voltage sources (V, E, H, B) | `rser` | `imax` |
| Current sources (I, G, F, B) | `rpar` | `vmax` |
| Switches | `lser`, `cpar` | `vmax`, `imax` |
| Transmission line | `rend1`, `rend2` (half of the conductor's resistance at each end) | |
| Diodes | `rser`, `lser` | `vmax`, `imax`, `pmax` |
| Bipolar transistors | `lc`, `lb`, `le` | `vmax`, `imax`, `pmax` |
| MOSFETs, JFETs | `rg`, `ld`, `lg`, `ls` | `vmax`, `vgmax`, `imax`, `pmax` |
| IGBTs | `rg`, `lc`, `lg`, `le` | `vmax`, `vgmax`, `imax`, `pmax` |

`tol` (R, C, L) is a note, not simulated.

- **Saturation.** `isat` is the current at which the inductance is down about 30 %; for a
  transformer, the magnetizing current in the primary. `lsat` is what is left when fully
  saturated, in % (default 5). The inductances and `k` must then be plain numbers, with one `k`
  for all windings. There is no hysteresis: core loss is `rpar` or `rcore`.
- **DC bias of ceramic capacitors.** `vhalf` is the voltage at which the capacitance has halved:
  C(V) = C/(1 + (V/vhalf)²). Read it from the datasheet's DC bias curve.
- **Semiconductors.** These are the package's leads and limits, around the model. A
  manufacturer's subcircuit often has the leads inside it already.
- Op-amps, digital parts, Verilog-A devices and Lua blocks have parameters in their value
  (§5.2, §5.5 to §5.7).

### 5.9 Schematics as blocks

A schematic can be a part of other schematics: a block, with a symbol of its own. Blocks can hold
blocks, and they work on all three simulators.

**Ports.** A net label whose *Port* is *Input*, *Output* or *In/out* is a pin of the symbol. Set it
when you place the label (**N**), or double-click a label. The nets of a block's other labels stay
inside it. Ground is the same net everywhere.

**The symbol.** *Symbols › Create symbol from schematic…* opens the symbol editor on a box
with a pin for each port: inputs on the left, outputs on the right. Change the drawing as you like
and save it; the block is then in the parts picker, under *Schematics*. For a key of its own, set
`:file/create-symbol` in `shortcuts.edn`.

When you save a schematic whose ports no longer match its symbol, Vspice asks whether to update the
symbol. *Update* adds a pin for each new port, removes the pins of old ones, and leaves the rest of
your drawing and the other pins where they are. A renamed port is an old one and a new one. After
*Not now*, a run of a circuit with the block stops at a port without a pin, and warns of a pin
without a port.

**Parameters.** A `.param` that is a plain number in the block's schematic is a parameter of the
block. Its default is used unless the part's value, or the part's dialog, sets another:
`lowpass_stage Cf=41.6n`. A value may use the parameters of the schematic it is in: `rcb rf={r}`.

**Directives.** A block keeps its `.model`, `.param`, `.func`, `.ic`, `.nodeset`, `.global`,
`.include`, `.lib` and element lines. Its analyses, `.meas` lines, `.options` and `.temp` are for
running it on its own, and other schematics leave them out.

**Random values.** Each block with `mc()`, `gauss()` and the like (§2.4) draws its own numbers.

**Inside a block.** Right-click it and choose *Open its schematic*. It opens as that block, say X1 of
your circuit, which its tab and the bar above it name:

- A value with a parameter shows what it is in this block: `{Rf} = 2 k`.
- **Run** runs the circuit the block is in, and the waveforms are that circuit's. Click a wire or a
  part to plot it: `V(X1.mid)`, `I(X1.R1)`. After an `.op`, the voltages and currents are on the
  schematic.
- *Back* returns to the circuit, and *By itself* shows the schematic with its own values and runs.
- An edit changes the schematic's file, and so every block made from it.

You can type these names too, also for blocks in blocks: `V(x1.x2.mid)`, `Ic(x1.Q1)`. For keys, set
`:symbol/open-schematic` and `:view/parent-schematic` in `shortcuts.edn`.

**Files.** The symbol names the schematic's file. A file of that name beside the schematic that uses
it comes first, so a project's folder can be copied or moved whole. Changes to a block's schematic
reach every schematic that uses it at the next run, unsaved ones too while it is open. Saving a
schematic stores copies of its blocks in it (§6.5), used when their files are missing. Two blocks
of one circuit cannot be files with the same name.

On VACASK, an `.ic` in a block needs a plain number: one that uses a parameter is left out, with a
warning.

Example: `examples/lowpass_4th_order.edn`, two of `examples/lowpass_stage.edn`.

---

## 6 Models

Vspice has models of about 1,900 real parts built in: MOSFETs, silicon, Schottky and Zener
diodes, bipolar transistors and JFETs from Toshiba, ROHM, Vishay, Alpha & Omega, onsemi,
Wolfspeed and others. Pick one with *Choose model…* in a part's editor, or type its name as the
part's value (`2N7002`, `BAT54`, `C3M0032120D`).

- Each is fitted to its datasheet's values and curves, as the models of §6.4 are, and runs on
  ngspice, Xyce and VACASK. The first lines of a model say how many it was fitted to and how
  close it is.
- They are at a junction temperature of 25 °C. For another, give the part the parameter `TJ`, in
  °C: `X1 d g s 2N7002 TJ=100`.
- They are subcircuits. A netlist line of your own that uses one as a plain device
  (`Q1 c b e 2N3904`, `M1 d g s b 2N7002`) works too: Vspice writes it as a subcircuit call.
- A name typed by hand gets the built-in model before one you imported. For yours, pick it in
  *Choose model…*, which lists both.

### 6.1 Importing models

*File › Import › SPICE model…* (or *Multiple SPICE models…*, or
`vspice --import-model a.lib b.lib … [--repair | --as-is]`) copies a model file into your models
folder and makes a symbol for each part in it. Your file is never changed.

- **A name in two libraries.** A part keeps the library it was picked from; *Choose model…* lists
  every model of the name, with its file. A part whose value is typed by hand gets the model its
  name finds: the schematic's directives, then Vspice's own models, then the libraries in
  `:model-libraries`, then the imported ones.
- **Which subcircuits are parts.** Only a file's parts get symbols and are listed in *Choose
  model…*, not its building blocks, leftover models or test benches. A chip with a diode or
  transistor inside is not offered for a diode or transistor. Vspice works this out from the
  file. When it is not certain, importing one file asks you to tick the parts; importing several
  lists the files to check at the end. *File › Import › Parts of model files…* shows those files
  at any time. In *Choose model…*, right-click a model for *Not a part*, or *Show hidden models…*
  to bring one back. A schematic that has its own copy of a hidden model still works.
  `vspice --model-parts` does the same: `vspice --model-parts mixed.lib GAIN1` makes `GAIN1` the
  file's only part. Your choice is kept in `model-info.edn` when the file is imported again.
- **What a part uses inside is its own.** Several chips can go in one schematic even when their
  files use the same names inside: in the netlist, those names start with the file's
  (`LMR50410X_TRANS__D_D1`). Nothing outside a file finds them by name. This holds for imported
  files, `:model-libraries` and `.include` files that share names. Two `.include` files with
  different parts of the same name are an error.
- **Pins.** A symbol's pins match the subcircuit's ports. An op-amp or comparator gets the
  triangle, and a JFET subcircuit the JFET symbol.
- **Faults.** Vspice lists faults in vendor files; with `--repair` (or *repair* in the window) it
  fixes them in its copy. `vspice --check-model <file>` shows what it would do. Encrypted
  subcircuits are not supported.
- **Kinds and ratings.** Models are sorted by kind (Zener, N-MOSFET, Op-amp …) with their
  ratings. `vspice --model-info` adds what a file does not state.

### 6.2 PSpice and LTspice compatibility

Vendor models written for PSpice or LTspice run on every simulator, except for the features
below. A feature a simulator cannot run stops the run before it starts.

ngspice's compatibility mode is set automatically; a simulator command in `settings.edn` that
sets `ngbehavior` itself is left alone.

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
features to check yourself.

**`.save V(out) I(L1)`** keeps the results small on every simulator.

### 6.3 LTspice instance parameters

An LTspice part's extras (`10u Rser=5m Lser=1n`) become the part's non-ideal values when an
`.asc` file or netlist is imported, and run on every simulator:

| LTspice | Capacitor | Inductor | Voltage source | Resistor |
|---|---|---|---|---|
| `Rser` | ESR | DC resistance | Internal resistance | |
| `Lser` | ESL | | | |
| `Rpar` | Leakage | Core loss | | |
| `Cpar` | Left out (warning) | Winding capacitance | Left out (warning) | |
| `V`, `Ipk`, `pwr` | Voltage rating | Current rating | | Power rating, `tol` its tolerance |
| `mfg`, `pn`, `type` | Kept with the part, not simulated | | | |

An LTspice symbol Vspice has no equivalent for is kept as a placeholder that names it.

### 6.4 Models from datasheets

*File › Model from datasheet…* (or `vspice --datasheet-model`) fits a device's model to its
datasheet's values and curves, kept in a `.datasheet.edn` sheet and edited in its own tab. The
devices are the power MOSFET, the diode, the bipolar transistor and the JFET. A library has two
subcircuits that run unchanged on all three simulators:

```
.subckt NAME D G S params: TJ=25          at a fixed junction temperature
                                          (a diode: A K, a BJT: C B E)
.subckt NAME_TH D G S TJ TC               self-heating: V(TJ) is the junction (°C),
                                          joined to the case TC by a Foster network
.subckt NAME_TH D G S TJ TA               the same, joined to the ambient TA
```

`NAME_TH` is written when the sheet has RthJC, RthJA or the thermal impedance. Its last pin
depends on which the datasheet gives:

| Datasheet gives | Last pin | Connect it to |
|---|---|---|
| RthJC (or RthJL, to the lead) | `TC` | the case temperature, or a heat sink's thermal network |
| RthJA only | `TA` | the ambient temperature; the datasheet's board is in the model |
| both | `TC` | as RthJC; the report gives the resistance from `TC` to the ambient that makes RthJA |

A thermal impedance graph is relative to the one the sheet gives. With both or none of them, set
*Junction to: Case / Ambient* at the graph; when it is to the ambient, the model ends at `TA`.

**Temperatures on the schematic.** Place a **Temperature** part (*Sources*) on `TA` or `TC` and
type the temperature in °C: `25`, `-40`, a parameter `{tamb}` for `.step`, or a waveform such as
`PWL(0 25 1 85)`. It needs no ground. It sets the net it is on only; `.temp` sets the temperature
of the other parts. `TJ` can be left open: it then has a label of its own, named after the part
(`TJ_Q1`), and is plotted as `V(TJ_Q1)`. The voltages of thermal nets are shown in °C on the
schematic, in the tables and in the waveforms.

**The MOSFET's model.** The channel is one behavioral source with gate, drain and source
resistances outside it:

```
S    = XN·kT/q
Vov  = 2S·ln(1 + exp((VGS - VTO(TJ) + DIBL·VDS)/2S))     the gate's drive
Vsat = VC·(√(1 + 2·Vov/VC) - 1)                          VC: velocity saturation
Ve   = VDS/(1 + (VDS/Vsat)^KNEE)^(1/KNEE)
ID   = KP(TJ)·(Vov - Ve/2)·Ve/((1 + THETA·Vov)·(1 + Ve/VC))
```

It goes smoothly from subthreshold to the on state and to saturation. The threshold, KP and RD/RS
follow TJ. Cgd is one charge function of VDG, so Crss and the gate charge come from the same
Cgd; Cgs grows when the channel forms, so Ciss and the gate charge fit together; Cds is a
junction capacitance. The leakage is a resistance set by IDSS. The body diode has reverse
recovery, and breaks down at V(BR)DSS.

**The diode's model.** A p-n diode with its series resistance, high-level injection (IKF),
junction capacitance, reverse recovery and breakdown at V(BR). Its reverse current is the
datasheet's IR with its rise with VR and TJ, apart from the forward characteristic's IS.

**The BJT's model.** A Gummel-Poon transistor:

```
IC  = (IF - IR)/qb - IR/BR
IB  = IF/BF + ILE + IR/BR                                ILE: the gain's fall at small currents
qb  = (1 + (1 + 4·(IF + IR)/IK)^NK)/(2·(1 + VCB/VAF))    its fall at large ones, the Early effect
IK  = IKF·(1 + VCB/0.7 V)^PKF
```

with RB, RC and RE outside it. The gain, the base-emitter voltage and the saturation voltage
follow TJ. Cob and Cib are junction capacitances; the base's stored charge comes from fT and the
storage time. The collector breaks down at V(BR)CBO, and at V(BR)CEO with the base open. ICBO is a
resistance.

**The JFET's model.** The MOSFET's channel with VTO below zero (VGS(off)), and the gate's two
junctions: their capacitances Cgs and Cgd, the leakage IGSS, the breakdown V(BR)GSS and the gate's
forward conduction.

In `NAME_TH` the device's power flows into TJ: V(D,S)·I(D), V(A,K)·I(A), or V(C,E)·I(C) +
V(B,E)·I(B). Leakages rise with TJ by an activation energy, from the datasheet's values at two
temperatures.

**The sheet.** One entry per value with its conditions, one per curve with its points and, when
read from a picture, the picture and its axis calibration. After a fit the model is saved in it
too. The pictures are in the file itself, so a sheet copied to another computer opens there with
all its graphs. A sheet that only gives its pictures' paths gets them when it is opened in the
editor, where the files are found, and saved.

```clojure
{:vspice-datasheet 1 :device :mosfet
 :name "DEMOFET" :polarity :n :datasheet "demofet.pdf"
 :values [{:kind :vth :min 2.0 :typ 3.0 :max 4.0 :id 250e-6}
          {:kind :rdson :typ 11.5e-3 :max 14e-3 :vgs 10 :id 50}]
 :curves [{:kind :transfer :vds 5 :tj 25 :points [[3.25 0.82] [4.0 9.1] …]
           :image {:file "transfer.png" :x [75 0 540 40] :y [263 1e-9 48 5e-9]
                   :xlog false :ylog true :set [0 1 2 3]}}]
 :pictures [{:file "transfer.png" :data "iVBORw0KGgo…"}]}
```

- A MOSFET's values: `:vth :rdson :gfs :bvdss :idss :rg :ciss :coss :crss :qg :qgs :qgd :vsd
  :trr :qrr :rthjc :rthja`, with conditions `:vgs :vds :id :tj :vdd :didt`.
- A diode's values: `:vf :ir :vbr :cj :trr :qrr :rthjc :rthja`, with conditions `:if :vr :ir
  :tj :didt :irr`. Its recovery is given as tested: at a `:didt`, or switched from `:if` to `:ir`
  (trr until `:irr`).
- A BJT's values: `:hfe :vcesat :vbesat :vbe :bvceo :bvcbo :bvebo :icbo :ft :cob :cib :ts :rthjc
  :rthja`, with conditions `:ic :ib :ib2 :ie :vce :vcb :veb :tj`. `:ts` is the storage time, the base
  switched from `:ib` to `:ib2`.
- A JFET's values: `:vgsoff :idss :rdson :gfs :gos :igss :bvgss :vgsf :ciss :crss :rthjc :rthja`,
  with conditions `:vgs :vds :id :ig :tj`.
- Each value has the datasheet's `:min`, `:typ` and `:max`.
- A MOSFET's curves: `:transfer`, `:output`, `:rdson-id`, `:rdson-vgs`, `:rdson-tj`, `:vth-tj`,
  `:ciss :coss :crss`, `:diode`, `:bv-tj`, `:gate-charge`, `:zth`.
- A diode's curves: `:forward` (IF against VF), `:reverse` (IR against VR), `:cj` (capacitance
  against VR), `:zth`.
- A BJT's curves: `:hfe-ic`, `:vcesat-ic` and `:vbesat-ic` (at a forced gain `:ic-ib`), `:vbe-ic`,
  `:transfer` (IC against VBE), `:output` (at an `:ib`), `:vcesat-ib` (VCE against IB at an `:ic`),
  `:cob`, `:cib`, `:ft-ic`, `:zth`.
- A JFET's curves: `:transfer`, `:output`, `:rdson-id`, `:rdson-vgs`, `:rdson-tj`, `:gfs-id`,
  `:gfs-vgs`, `:ciss`, `:crss` (against VGS), `:cgs`, `:cgd` (against the reverse voltage), `:zth`.
- `:normalized true` marks a curve given as a ratio. Curves with the same `:graph` share one
  picture. `:to :ambient` marks a `:zth` to the ambient, where the sheet has both RthJC and
  RthJA or neither.
- An image's `:x` and `:y` are two known points per axis, `[pixel value pixel value]`. Its
  `:file` is the name of one of the `:pictures`, or a picture's path (from the sheet's folder, or
  absolute).
- `:pictures` has each picture once: the PNG, JPG or BMP file, unchanged, in base64, in lines of
  100 characters.
- A P-channel or PNP part's numbers, and a JFET's VGS, are typed as the datasheet writes them and taken by magnitude.

**The fit.** Least squares on the relative error, in groups. A MOSFET's: the DC curves and
values, the body diode, the capacitances with the gate charge, the recovery, the thermal
impedance. A diode's: the forward characteristic, the reverse current, the capacitance, the
recovery, the thermal impedance. A BJT's: the DC curves and values, the breakdown, the
capacitances, the stored charge. A JFET's: the DC curves and values, the gate. The fit is to the typical values and the
curves. A min or max only bounds the model, unless nothing else shows that quantity; so type the
datasheet's table as it is, since a max typed as typical pulls the model away from the curves.
A max that the datasheet's own typical curve exceeds does not pull the
model off that curve. Where a curve is steep, its error is measured along x, not y. What the datasheet does not give
is left out of the model, and listed in the report. A MOSFET needs its threshold and on state, a
diode its forward voltage, a BJT its hFE and a base-emitter voltage, a JFET its VGS(off) and IDSS;
the rest is optional. A breakdown voltage given only by its min is
raised where the leakage given there needs it.

**What the report says about the datasheet.** A datasheet's graphs and table often differ. The
report lists:

- a resistance the output characteristics or the RDS(on)-VGS graph have on top of the table's
  RDS(on) (the test's leads). The curves are drawn with it; the library has the table's RDS(on).
- how much the graphs' test pulse warms the junction, also only drawn.
- two graphs that give different currents for the same VGS, VDS and TJ, and whether two
  temperatures' lines look swapped beyond the point where they cross. Correct the points and fit
  again.

**The check** (*Check on simulators*, `--check`) runs the model on each installed simulator and
compares with Vspice's own evaluation of the same equations: the DC characteristics at 25 °C and
hot, the capacitances, the gate charge, fT, the reverse recovery or storage time, the leakage or
breakdown, and the
self-heating. The simulators add their own GMIN (1 pS) across each junction, seen in a reverse
current of a few nA.

Not modelled: avalanche energy, a diode's forward recovery, and a BJT's quasi-saturation (its output
curves bend more softly than a high-voltage part's at low VCE) and reverse gain apart from what
VCE(sat) shows.

Examples: `examples/demofet.datasheet.edn` (a made-up MOSFET), `examples/1N4007FL.datasheet.edn`
(a rectifier), `examples/1N4448HWT.datasheet.edn` and `examples/BAS16L.datasheet.edn` (switching
diodes), `examples/MMBT3904.datasheet.edn` and `examples/BC817_40.datasheet.edn` (NPN),
`examples/BC856A.datasheet.edn` (PNP), `examples/MMBF4391.datasheet.edn` (an N-channel JFET) and
`examples/MMBFJ175.datasheet.edn` (a P-channel one).

### 6.5 Copies in the schematic

With `:schematic :embed-models true` (the default), saving a schematic stores copies in it:

- the models and subcircuits its parts and directives use, and what those use in turn;
- its symbols that are not built in;
- its Lua blocks, and the modules and data files they name (§5.7);
- the schematics its blocks are (§5.9). These copies are used only when the files are missing.

**The copy comes first.** The schematic's copies are used before your library, so it gives the
same result on every computer, and an update to your library does not change an old design.

**Taking your library's version.** Opening a schematic says which copies differ from your
library. *File › Update models from the library* (all of them), *Use the library's version* in a
part's editor (that one), or `vspice --embed file.edn --update` switches to your versions, with
what they use. The next save stores them.

---

## 7 Simulator support

| Feature | ngspice | Xyce | VACASK |
|---|---|---|---|
| `.plot`, `.meas`, `.four`, `.step`, `.fra` | Yes | Yes | Yes |
| `.noise` | Yes | Yes, but no other analysis in the same run | Yes |
| `.tf`, `.pz`, `.disto` | Yes | No | No |
| `.sens` | Yes | Its own form: `.sens objfunc={V(out)} param=R1:R` | No |
| `.print` | Left to ngspice (every signal is saved anyway) | Left out, with a warning | Left out, with a warning |
| `.noise` output `V(out,ref)` | Yes | No | No |
| `.step` and `.fra` runs in parallel | Yes | Yes | No: one after another |
| `.dc` of two sources | Yes | Yes | Yes |
| `.nodeset`, `.ic`, `IC=` with `uic` | Yes | Yes | Yes |
| `SFFM` sources, `.func` | Yes | Yes | Yes |
| Verilog-A devices | No | No | Yes |
| Lua blocks | Yes | No | Yes |

**Parameters and numbers.** LTspice's `.param Duty 0.46` (no `=`) and `1µ` work on every
simulator.

**Functions** have PSpice's and LTspice's meaning on every simulator, in `.param` lines, values
and B sources:

| Function | Meaning |
|---|---|
| `x^y`, `x**y`, `pow(x, y)` | x to the y; `2^3^2` is `(2^3)^2`; 0 for a negative x and a fraction y |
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

**Analyses.** `.ac` and `.noise` need `dec`, `oct` or `lin`, at least 1 point, a start frequency
above 0 (0 allowed for `lin`) and a stop no lower than the start. `.dc` needs a source, start,
stop and step.

**`.tran … startup`** ramps the DC sources up over 20 µs, as LTspice does.

**Small differences.** Results can differ between simulators by up to about 3e-4 at the default
tolerances; a tighter `.options reltol` makes them agree.

---

## 8 Command line

```
vspice [file.edn | file.asc …]              open schematics in the window (.asc: LTspice, imported)
vspice --waves [file.raw | file.csv …]      the waveform viewer by itself (§4.6)

Simulating
vspice --netlist <file> [--sim <id>]        print the netlist (id: ngspice, xyce, vacask, …)
vspice --run <file> [--sim <id>] [--csv out.csv] [--points] [--edn | --json | --text]
vspice --run <file> --trace 'EXPR' [--trace 'EXPR' …] [--from x] [--to x]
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
vspice --list symbols [text]                the symbols (those whose name, description or
                                           category has the text)
vspice --list actions|simulators
vspice --model-info <model> [field=value …] [--forget]
                                           give a model what its file does not state
                                           (fields: kind V I P R T F desc datasheet)
vspice --model-parts [<file> [<part> … | --none | --forget]]
                                           which entries of a library file are parts (§6.1)
vspice --datasheet-model <name.datasheet.edn> [-o out.lib] [--import] [--check]
vspice --spice-model <file.edn> <REF> [--sim <id>]
                                           the SPICE model a part uses, and what that uses
vspice --datasheet <file.edn> <REF> [--open]
                                           where a part's datasheet is (its own, else its model's)
vspice --embed <file.edn> [--update]        store copies of what the schematic uses (§6.5)
vspice --lua-template <name> [--inputs "inp a:bool"] [--outputs "out"] [--params "gain=2"]
                                           a new Lua block's code to fill in (pins are double
                                           unless typed :int or :bool)

Editing a schematic (-o out.edn writes a copy instead of changing the file)
vspice --new <file.edn> [--sim <id>] [--force]
vspice --get <file> [REF]                   parts, pins and their nets, wires, labels, directives
vspice --set <file> REF.FIELD=VALUE …       FIELD: value ref at=x,y rot=0..3 mirror=true|false,
                                           show-params, datasheet, lib (the library file of
                                           the value's model, §6.1), or a symbol's attribute;
                                           simulator=<id> for the schematic
vspice --add <file> <symbol> [REF] [--value V] [--lib FILE] [--at x,y] [--rot N] [--mirror]
vspice --add <file> ground|label [NAME] (--at x,y | --to REF.PIN) [--port in|out|inout]
vspice --make-symbol <file> [--force]       the schematic's symbol, to use it as a block (§5.9);
                                           --force: a new box in place of the one it has
vspice --add <file> directive|comment "<text>" [--at x,y]
vspice --add <file> wire x1,y1 x2,y2
vspice --add <file> --at x,y -- comment "--text"
                                           after --, everything is text, not options
vspice --remove <file> REF|wire:N|label:N|directive:N|comment:N …
vspice --connect <file> REF.PIN REF.PIN … [--net NAME]
vspice --set-panes <file> "EXPR, EXPR" "EXPR" … [--plot tran|ac|dc|noise|fra]
                                           the waveform panes saved with it: a pane per
                                           argument, its traces separated by commas
vspice --do <file> <action> [REF …]         a menu action: edit/rotate edit/mirror edit/delete
                                           view/netlist sim/run file/export-netlist <out> …

Setup
vspice --set-program <simulator> <path>     the program a simulator runs (saved in settings.edn)
vspice --paths                              where settings, symbols, models and logs live
vspice --check-config                       problems in the settings, theme, shortcut and symbol files
vspice --diagnostics                        versions, paths and environment, for bug reports
vspice --version | --help

AI assistants
vspice --mcp                                an MCP server for AI clients (§8.1)
```

**Output.** Queries and `--run` write EDN by default, JSON with `--json` and readable text with
`--text`. `--run` gives the `.meas` results and the plots of the run. Without `--points`, each
real vector gives its last value and range and each complex vector its last magnitude and phase;
`--points` adds every value (EDN and JSON only). `--trace` gives an expression's range and last
value; for a transient that has two or more cycles, its frequency too (as `.meas … FREQ`).
`--from` and `--to` limit the traces to a part of the run: a time, frequency or sweep value
(`--from 2.24m --to 2.26m`). `--csv` writes the last analysis with traces to a CSV file, without
one-point results.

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

### 8.1 MCP server

`vspice --mcp` lets an AI client (Claude, Cursor, VS Code, or any MCP client) build, check and
simulate schematics. Add it to the client as a command, for example in Claude Code:

```
claude mcp add vspice -- vspice --mcp
```

or in a client's JSON settings:

```json
{ "mcpServers": { "vspice": { "command": "vspice", "args": ["--mcp"] } } }
```

The client then has a tool for each command above: making a schematic, placing and connecting
parts, adding directives, checking, running and reading the results, importing models, and
making Lua blocks. Relative paths are from the folder the client starts Vspice in.

A schematic open in Vspice shows the client's changes as they are made, and the results of the
runs it starts. Undo goes back to the schematic as it was. If the tab has changes you have not
saved, Vspice asks before reloading it. This works for any program that changes the file, not
only an AI client.

When Vspice is rebuilt or reinstalled while the client is connected, the server switches to the
new program before the next call (Linux, macOS and the BSDs; on Windows each call already runs
the program file as it is). The client does not need restarting.

An AI client can make Lua blocks only while `:simulation :lua-full-access` is `false` (the
default), so the code it writes runs in the sandbox.
