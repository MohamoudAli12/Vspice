# Vspice how-to guides

Each guide solves one task, step by step. The guides assume you have drawn and run a circuit
before (the [README's first simulation](../README.md#your-first-simulation)). For the full
details of a feature, follow the link to the [reference guide](vspice_RG.md).

- [Import a vendor model](#import-a-vendor-model)
- [Open an LTspice schematic](#open-an-ltspice-schematic)
- [Insert a part into a wired circuit](#insert-a-part-into-a-wired-circuit)
- [Read the voltages and currents of a DC circuit](#read-the-voltages-and-currents-of-a-dc-circuit)
- [Sweep a parameter or the temperature](#sweep-a-parameter-or-the-temperature)
- [Run a Monte Carlo or worst-case analysis](#run-a-monte-carlo-or-worst-case-analysis)
- [Measure a loop's gain and margins](#measure-a-loops-gain-and-margins)
- [Use a schematic inside other schematics](#use-a-schematic-inside-other-schematics)
- [Make a Lua block](#make-a-lua-block)
- [Give your own Lua blocks all of Lua](#give-your-own-lua-blocks-all-of-lua)
- [Share a schematic so it simulates the same elsewhere](#share-a-schematic-so-it-simulates-the-same-elsewhere)
- [Make a device model from its datasheet](#make-a-device-model-from-its-datasheet)
- [Draw your own symbol](#draw-your-own-symbol)
- [Simulate without the window](#simulate-without-the-window)
- [View results from other tools](#view-results-from-other-tools)
- [Use a simulator that is not on your PATH](#use-a-simulator-that-is-not-on-your-path)
- [Get the new settings after an update](#get-the-new-settings-after-an-update)

---

## Import a vendor model

Goal: place a part from a manufacturer's `.lib` file.

1. Choose *File › Import › SPICE model…* and pick the file. To import many files at once, use
   *Multiple SPICE models…* instead and select them in the list. Or drop the files on the
   Vspice window: model files (`.lib`, `.mod`, Verilog-A `.va`, Lua `.lua` …) are imported,
   schematics (`.edn`, `.asc`) and circuit netlists are opened.
2. If Vspice finds faults it can repair, it asks what to do: repair them, import the file as it
   is, or leave it out. Repairing changes only Vspice's copy in your models folder, never your
   file. To see the faults without importing, run `vspice --check-model <file>`.
3. Vspice makes a symbol for each part in the file; an op-amp or comparator gets the triangle.
   Things it cannot decide for you are listed, to check in the datasheet.
4. Press **F2** and open the *Imported* tab. The parts are there, and the models are also
   sorted by kind (Zener, N-MOSFET, Op-amp …) with their ratings.

You can also type a model's name as a part's value: a diode with the value `1N4148` uses that
model. Many real parts are [built in](vspice_RG.md#6-models) and need no import. See
[Importing models](vspice_RG.md#61-importing-models) and
[PSpice and LTspice compatibility](vspice_RG.md#62-pspice-and-ltspice-compatibility).

## Open an LTspice schematic

Goal: simulate an `.asc` file on ngspice, Xyce or VACASK.

1. Open the `.asc` file with *File › Open…*, drop it on the window, or start `vspice file.asc`.
   To convert it without the window: `vspice --import-asc in.asc out.edn`.
2. Read the messages. An LTspice symbol Vspice has no equivalent for is kept as a placeholder
   that names it; replace it with a part.
3. Press **F5**.

A part's LTspice extras (`Rser=`, `Lser=`, `Rpar=` …) become its non-ideal values in its editor,
which every simulator runs. See [LTspice instance parameters](vspice_RG.md#63-ltspice-instance-parameters).

## Insert a part into a wired circuit

1. Pick the part and move the mouse over a wire. A two-pin part turns to lie along the wire, and
   keeps clear of the wire's ends, branches and labels.
2. Click. The wire is cut between the part's pins, so the part is in series with it.

Dragging, pasting or rotating a part so that its pins are on a wire does the same; a dragged part
keeps its direction (Ctrl+R turns it). The wire must be as long as the part. To put a part across
two wires instead, place it between them with one pin on each.

`:cut-through-parts false` in settings.edn leaves the wires as they are.

## Keep grounds and labels off the circuit

Grounds and net labels are drawn where they cover nothing. One that would lie on a part, a wire, a
text or another label is turned, or drawn at the end of a short line from its point. It moves by
itself as the circuit around it changes, in the PDF too. Where there is no empty place nearby, it
goes where it covers the least.

Only the drawing changes: the flag stays connected at its point, and the file keeps the place and
rotation you gave it. That rotation is used whenever there is room for it.

`:avoid-overlaps false` in settings.edn draws them exactly as placed.

## Read the voltages and currents of a DC circuit

Goal: the bias point of a circuit, read on the schematic.

1. Add the directive `.op` (press `.` and type it), and no other analysis.
2. Press **F5**. Each net's voltage and each part's current are written on the schematic, an
   arrow showing the current's direction. The waveform view lists them in a table.
3. For the power in a part or another expression, press *+ Trace* and type it, for example
   `V(out)*I(R1)`. It becomes a row of the table.

*View › Operating point* hides the values on the schematic. See
[Operating point](vspice_RG.md#48-operating-point).

## Sweep a parameter or the temperature

Goal: see how a circuit changes with a part's value or the temperature.

1. Give the part a parameter as its value, in braces: a resistor's value `{R}`.
2. Add the directives:

   ```
   .param R=1k
   .step param R list 1k 2.2k 4.7k
   ```

   For a range, write `.step param R 1k 10k 1k` (start, stop, increment). For the temperature,
   write `.step temp list -40 25 125`.
3. Press **F5**. Every run's traces are drawn in one plot, and the legend names each run's value
   in its colour. Each `.meas` gives one row per run.

The same lines run on all three simulators. See [`.step`](vspice_RG.md#23-step).

## Run a Monte Carlo or worst-case analysis

Goal: see the spread of a result over part tolerances.

1. Write the tolerances into the values: a resistor `{mc(1k, tol)}`, a capacitor
   `{mc(1n, tol)}`.
2. Add the directives:

   ```
   .param tol=0.05
   .step param run 1 100 1
   ```

3. Add a `.meas` for the result you care about, then press **F5**.
4. Read the *Monte Carlo* row of the measurement table: the mean, σ, minimum and maximum over the
   runs.

For the worst cases, use `wc(1k, tol)` and step `run` from 0 to 2^N − 1 for N parts. See
[Monte Carlo and worst case](vspice_RG.md#24-monte-carlo-and-worst-case) and
`examples/monte_carlo.edn`.

## Measure a loop's gain and margins

Goal: the crossover frequency and the phase and gain margins of a feedback loop, such as a
switching converter's.

1. Break the loop with an **FRA injection** part (*Sources*). Connect its **OUT** pin to the side
   the loop drives (the converter's output) and its **FB** pin to the side that feeds back (the
   top of the feedback divider). On its own, the part is a wire.
2. Keep the `.tran` that shows the circuit starting up: the measurement starts at its stop time.
3. Add `.fra 100 100k` (or use *Simulate › Edit simulation command › FRA*).
4. Press **F5**. Vspice shows `loop_gain` as a Bode plot, and `fc`, `pm` and `gm` in the
   measurement table.
5. If a warning says a frequency was not in steady state, raise `settle=`. If the curve of a
   switching converter is ragged, raise `amp=` (to 50m–200m) or lower `dtmax=`.

See [`.fra` and the FRA part](vspice_RG.md#26-fra-and-the-fra-part) and `examples/fra_loop.edn`.

## Use a schematic inside other schematics

Goal: draw a circuit once, and place it as a block wherever you need it.

1. Draw the circuit and save it, for example as `filter.edn`.
2. Place a net label (**N**) on each net to connect from outside, and set its *Port* to *Input*,
   *Output* or *In/out*. For a label that is already there, double-click it.
3. For values each block can set, write them as parameters: a resistor's value `{Rf}`, and a
   directive `.param Rf=1k` with the default.
4. Choose *Symbols › Create symbol from schematic…*. The symbol editor shows a box with a
   pin for each port. Change it if you like, then press *Save*.
5. In another schematic, open the parts picker (**F2**), search for `filter` and place it.
6. Double-click the block to set its parameters, here `Rf`.
7. Run as usual. To look inside, right-click the block and choose *Open its schematic*. It shows
   this block's values, and a click on a wire or part plots it. *Back* returns to the circuit.

If you change the ports later, save the schematic and choose *Update* when Vspice asks: the symbol
gets the new pins and loses the old ones.

See [Schematics as blocks](vspice_RG.md#59-schematics-as-blocks) and
`examples/lowpass_4th_order.edn`.

## Make a Lua block

Goal: a part whose behaviour you write in Lua, as QSPICE's C++ blocks. Lua blocks run on ngspice
(44 or later) and VACASK, on Linux, macOS and Windows.

1. Choose *Symbols › New Lua block…*. The symbol editor opens on a box with an input `inp` on the
   left and an output `out` on the right.
2. Give the block its name in the *Name* field. Add pins with the Pin tool (**P**): pins left of
   the box's middle become inputs, pins right of it outputs. To choose otherwise, select a pin
   and set its *Role*.
3. Press *Save*. Vspice writes the block's code into your models folder from a template and opens
   it in your editor.
4. Write `main`, which the simulator calls at every time point:

   ```lua
   function main(t, input, output, state, params)
     output.out = params.gain * input.inp
   end
   ```

   Declare a parameter in the code's `block` table (`params = { gain = 2 }`), and a pin's type
   there too (`{"en", "bool"}`).
5. Save the file. Vspice checks it at once and shows any error, with its line, in the status bar.
6. Press **F2**, open the *Lua blocks* tab and place the block. Set its parameters in its value:
   `amp gain=3`.

To add, rename or delete pins later, select the part and choose *Edit symbol…*, change the
pins, and save: the code's `block` table follows. A deleted pin that `main` still uses is
refused until you change the code. See [Lua blocks](vspice_RG.md#57-lua-blocks).

## Give your own Lua blocks all of Lua

Goal: a block that writes files, runs programs or loads any module.

1. Open `settings.edn` (*Help › Settings*) and set:

   ```clojure
   :simulation {:lua-full-access true}
   ```

2. Save it. Blocks in your models folder (made or imported there) now run with all of Lua. A
   relative path still means the schematic's folder first.

A block that comes inside someone else's schematic stays in the sandbox, whatever this setting
says. See [Sandbox and full access](vspice_RG.md#57-lua-blocks).

## Share a schematic so it simulates the same elsewhere

Goal: send a schematic to someone, and have it give the same results there.

1. Check that `:schematic :embed-models` is on in `settings.edn` (it is by default).
2. Save the schematic. It now holds copies of the models, symbols and Lua blocks it uses.
3. Send the `.edn` file.

When the other computer's library has a different version of a model, opening the file says so;
*File › Update models from the library* switches to the library's versions.
See [Copies in the schematic](vspice_RG.md#65-copies-in-the-schematic).

## Make a device model from its datasheet

Goal: a SPICE model of a MOSFET, diode, bipolar transistor or JFET that matches its datasheet, on every simulator.

1. Choose *File › Model from datasheet…*. Pick the device (MOSFET, Diode, BJT
   or JFET), and a transistor's polarity.
2. Type the datasheet's values with their test conditions: a MOSFET's VGS(th), RDS(on) and
   V(BR)DSS, a BJT's hFE, VCE(sat) and VBE(sat), a JFET's VGS(off) and IDSS, the
   capacitances and so on.
3. Add its curves. For each graph, save a screenshot of it and open it with *Load picture…*,
   set each axis by clicking two known ticks, then click on a line: Vspice traces it across the
   picture. *Add a line…* adds the next line of the same graph. You can also type or paste a
   curve's points. Saving the sheet saves its pictures in it: the one file is all another
   computer needs.
4. Press **Fit**. The report gives each curve's error and draws the model over the data.
5. Press **Make model**. Vspice writes `<name>.lib` beside the sheet and adds it to your library.
6. Press **Check on simulators** to run the model on each installed simulator and compare.

Without the window: `vspice --datasheet-model part.datasheet.edn --import --check`. See
[Models from datasheets](vspice_RG.md#64-models-from-datasheets) and
the examples `demofet` (a MOSFET), `BAS16L` (a diode), `MMBT3904` (a BJT) and `MMBF4391` (a
JFET), each an `examples/<name>.datasheet.edn`.

## Draw your own symbol

Goal: a symbol for an imported subcircuit, or a new look for a part.

1. Select a part and choose *Edit symbol…* from its right-click menu, or choose *Place › New
   symbol…* for a new one.
2. To start from an existing drawing, search for it under *Start from* and press *Use*.
3. Draw with the tools above the canvas (Line, Rectangle, Circle, Arc, Text) and place pins with
   the Pin tool. For a subcircuit, give each pin its *Model port*: the panel lists any port
   without a pin.
4. Press *Save*. The symbol goes into your symbols folder, and every part that uses it changes.

## Simulate without the window

Goal: run a schematic from a script or a CI job and check its results.

1. Run it and read the results:

   ```sh
   vspice --run circuit.edn --text                 # readable
   vspice --run circuit.edn --json                 # for a script
   vspice --run circuit.edn --trace 'V(out)'       # the range and last value of an expression
   vspice --run circuit.edn --trace 'V(out)' --from 2m --to 3m   # between 2 and 3 ms
   ```

   A transient trace also gives its frequency when it has two or more cycles.

   The `.meas` results are in the output. The exit code is 0 when the run worked and 1 when it
   failed.
2. To save a trace's data, add `--csv out.csv`.
3. To make a report, write a PDF of the schematic and its waveforms:

   ```sh
   vspice --do circuit.edn file/export-pdf report.pdf --trace 'V(out)'
   ```

4. To check a schematic without running it, use `vspice --check circuit.edn`.

See [Command line](vspice_RG.md#8-command-line).

## View results from other tools

Goal: plot a `.raw` file or a CSV table that Vspice did not make.

1. Run `vspice --waves file.raw data.csv`, or choose *File › Open results…* (**Ctrl+Shift+O**),
   or drop the file on a Vspice window.
2. Open the *Signals…* list above the plot and pick the signals to plot; pick one again to
   remove it. *+ Trace* takes an expression of them, such as `db(V(out)/V(in))`.
3. Press **F5** to read the file again after the other tool rewrites it.

See [Results files](vspice_RG.md#46-results-files).

## Use a simulator that is not on your PATH

Goal: run a simulator installed somewhere Vspice does not look.

1. Run `vspice --set-program vacask /opt/vacask/bin/vacask` (or `ngspice`, `xyce`). Or choose
   *Simulate › Simulators and their programs…* and type the path there.
2. Press **F7** and pick the simulator.

The program is saved in `settings.edn` under `:simulators`, where you can also add another
SPICE-compatible simulator.

## Get the new settings after an update

Goal: see the settings, shortcuts and themes a new version of Vspice added, and drop the ones it
no longer uses.

1. Start the new version. If your files lack new settings or keep old ones, a dialog lists each
   change to *Add* or *Remove*. Your own themes are never removed.
2. Untick what you want to leave as it is, then choose *Apply*. Your own values and comments
   stay, and the old files are kept as `.bak`. *Later* asks again at the next start.
   Settings Vspice no longer uses are offered for removal at any start, not only after an update.
3. *Help › Check for new settings…* lists every change at any time.
