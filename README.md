<p align="center"><img src="assets/logo.png" alt="spicy logo: a dried red chilli" width="160"></p>

# spicy

A fast, single-binary schematic editor and waveform viewer for **ngspice**, **Xyce** and **VACASK**.

Draw a circuit, press **F5**, and probe voltages and currents right on the schematic.
Symbols, models and default settings are built into the binary, so nothing else needs to be installed besides a simulator.

## Features

### Schematic editor
- Place parts from a part picker (**F2**) or with single-key shortcuts (`R`, `C`, `L`, …). The picker has four tabs: *Built-in* (spicy's own parts and models), *Imported* (your imported models and symbols), *Verilog-A (VACASK)* and *Lua blocks*.
- Wires with Manhattan routing (Space flips the corner). A wire drawn through a part connects to its pins. Dragged parts pull their wires along (rubber-banding).
- Net labels, grounds, comments and SPICE directives (`.tran`, `.ac`, `.dc`, `.op`, `.noise`, `.param`, …), plus spicy's own `.plot`, `.meas` and `.step` (see the waveform viewer and simulation sections).
- Copy, paste, duplicate, rotate and mirror, plus undo/redo (200 levels).
- Tabs for several open schematics. They reopen at the next start.
- Net highlighting on hover. Operating-point voltages are shown on the wires after a `.op` run.

### Built-in parts and models
- **Passives:** resistor, capacitor, polarised capacitor, inductor, 2- and 3-winding transformers, ferrite bead (`ferrite`: Rdc, then L, R and C in parallel; `ferrite R=1.5k` changes its peak), lossless transmission line (`tline`, T: `Z0=50 TD=1n`), inductor coupling (`coupling`, K: `L1 L2 0.99`, any number of inductors; a part without pins).
- **Semiconductors:** diode, Zener, Schottky, LED, NPN/PNP BJTs, N/P MOSFETs (also with the bulk on a pin of its own: `nmos4`, `pmos4`), N/P JFETs (keys J and Shift+J), op-amp. An imported JFET subcircuit gets the JFET symbol, also when its ports are numbered (the pins are found from its J line).
- **Universal op-amps** (as LTspice's, with its parameters): `uopamp1`, a linear gain block with one pole; `uopamp2`, which adds the slew rate, the output swing to the supplies (`rail=`) and the output current limit (`ilimit=`); `uopamp3`, which adds a second pole set by the phase margin (`phimargin=`). All have offset, input resistance and input noise with 1/f corners (`en enk in ink`). The value is the level and the parameters you change: `uopamp3 GBW=10Meg Slew=10Meg phimargin=60`. LTspice's `UniversalOpAmp2` parts import pin for pin with their level. ngspice, Xyce and VACASK.
- **Digital:** logic gates (`inv`, `buf`, `and2`, `nand2`, `or2`, `nor2`, `xor2`, `xnor2`), latches (`dlatch`, `srlatch`) and flip-flops (`dff`, `jkff`, `tff`, rising edge, with asynchronous set and reset). They are behavioural subcircuits, so they run on ngspice, Xyce and VACASK and mix with analog parts on the same nets. Set the levels and the delay in the value: `and2 vhigh=3.3 td=2n`. See `reference/spicy_RG.md` §6.6.
- **Verilog-A devices (VACASK):** an op-amp (`va_opamp`: one pole, slew rate, output swing to the supplies), an NTC thermistor warmed by its own power (`va_ntc`), a memristor (`va_memristor`, HP's linear drift) and a solar cell or panel (`va_solar_cell`, irradiance `g`). They are on the parts picker's own *Verilog-A* tab and run on VACASK only, which compiles them when it loads them. See `reference/spicy_RG.md` §6.7.
- **Sources:** voltage and current sources (DC, pulse, sine, PWL, AC), behavioural sources (`V=…`, `I=…`), E/G (voltage-controlled) and F/H (current-controlled) sources, voltage- and current-controlled switches (S, W with a `CSW` model). F, H and W are controlled by the current into their CP pin and out of CN.
- **Model library:** you can type a part number as the value, e.g. `1N4148`, `1N4007`, `1N5819`, `BAT54`, `2N3904`, `2N3906`, `2N2222`, `BC547`, `2N7002`, `IRF540`, and more. Default `.model` cards are added when they're needed.

### Models and symbols
- **Import SPICE models** (`.lib`, `.mod`, …). spicy makes a symbol for each subcircuit, matching its pins to the ports. An op-amp or comparator gets the triangle, also one with numbered ports (PSpice's `.SUBCKT TL071 1 2 3 4 5`): their roles come from the `* CONNECTIONS:` comment over it, else PSpice's order, and only when its circuit shows them (an input pair at the two inputs, its supplies, an output apart from them); a comment about the pins spicy cannot read leaves the numbers. **File › Import** has one model file, many at once (pick them in the file list; a file that cannot be imported is named and left out), an LTspice schematic and a SPICE netlist.
- **Import Verilog-A** (`.va`, `.vams`; *Import Verilog-A…* on the parts picker's Verilog-A tab, *File › Import*, or `spicy --import-model file.va`): a part for each module, with its ports as pins. The files it `` `include``s are copied in, so the copy stands alone; its parameters (with their descriptions and units) are fields in the part's editor. VACASK only.
- **Lua blocks** (ngspice and VACASK, Linux for now): a part whose behaviour is Lua code, as QSPICE's C++ blocks. *Place › New Lua block…* (or *New Lua block…* on the parts picker's *Lua blocks* tab) opens its symbol in the symbol editor: a box with an input `inp` on the left and an output `out` on the right. Name it and draw its pins (voltages to ground); Save makes the block, the pins left of the middle its inputs and the others its outputs, writes its code in your models folder from a template and opens it in your editor (as `settings.edn`). A pin's *Role* (Input or Output, in the pin's panel) overrides its side. Saving the symbol later keeps the code's `block` table in step: new pins are added, renamed ones are renamed in the code too (`inp.old` → `inp.new`), deleted ones are taken out and a changed role moves the pin with its type; while `step` still uses a deleted or moved pin, Save refuses and names the line. Types (`en:bool`, `n:int`) and parameters (`gain=2`) go in the code's `block` table. The code declares `block = {inputs, outputs, params}` and a `step(t, inp, out, state, params)` the simulator calls at every time point; `setup(state, params)` starts the per-instance `state` (rolled back with a rejected time point), `max_step(t, state, params)` limits the next step. Saving the file checks it and updates the part. The code runs in a sandbox: it reads files (`io.open`, `io.lines`) and loads modules (`require`) only from the schematic's folder and your models folder, has the clock (`os.clock`, `os.time`, `os.date`) but no programs, `load` or other files, with a memory limit and an instruction budget per call; code that reaches further is refused with its line. With `:simulation :lua-full-access true` in `settings.edn`, your own blocks (the models folder) have all of Lua, relative paths still meaning the schematic's folder (then the models folder); a block that comes inside a schematic stays in the sandbox. A schematic keeps copies of the modules and files its blocks name (`require "interp"`, `io.lines("curve.csv")`), so it runs the same on another computer: as with models, the schematic's copy is used first, and *File › Update models from the library* (or `spicy --embed <file.edn> --update`) takes the folders' version of one you changed. A part's value sets its parameters: `x2 gain=3`. Runs through spicy's OSDI plugin (`make plugin`, built in with `make`). `spicy --import-model file.lua` imports one; `examples/lua_gain.edn` doubles a sine.
- **Models by kind:** the parts picker shows models as tiles by device kind (Rectifier, Schottky, Zener, NPN, N-MOSFET, Op-amp, Comparator …) in the Diodes, Transistors and Amplifiers groups: spicy's own models on the *Built-in* tab, yours on *Imported*. A tile, or *Choose model…* in a part's editor, opens a table of the models with their ratings (VR, IF, VCEO, VDS, RDS(on) …), sortable by any column. A part's table lists only the models that fit it: the same polarity (no N-channel MOSFET for a P-channel part, no NPN for a PNP) and the same kind (a Zener part's zeners; *Other kinds too* shows the rest of its device). A model of the other polarity already on a part is an error that stops the run. Kinds and ratings come from the vendor's `*SRC=` lines and the model's own values; you can give a model what its file does not state (kept in `model-info.edn`, the file stays as it is).
- **Datasheets:** every part has a *Datasheet* field in its editor: a PDF (or HTML) file, picked with *Browse…* or typed, or a `https://` link. A file in the schematic's folder or below is saved relative to it, so the folder can move with its datasheets. A model can have one too (the model table's editor): a part without its own opens its model's. *Open* in the editor, *Open datasheet* in a part's right-click menu or *Edit › Datasheet* opens it with your system's PDF viewer or browser. In the model table, *Save*, Enter in one of the editor's fields, or *Place* keeps what you typed.
- **Show SPICE model:** in a part's right-click menu (or *Edit › SPICE model*): the `.model` or `.subckt` the netlist takes for the part, from wherever it comes (a directive, an `.include` file, the copy saved in the schematic, a library, spicy's built-in models), with the models and subcircuits it uses after it, in a text window you can copy from.
- **Symbol editor:** draw graphics, place and name pins, map pins to subcircuit ports, and save to your own symbol library. It opens in a tab of its own beside the schematics; **Start from** searches the symbols (name, description, category) to copy one.
- **Model from datasheet** (*Place* or *File › Model from datasheet…*), in the datasheet model editor (its own tab, as the symbol editor): pick the device (a MOSFET so far) and its polarity, type the datasheet's values with their test conditions (VGS(th), RDS(on), V(BR)DSS, RG, Ciss/Coss/Crss, Qg, VSD, Qrr, RthJC …) and enter its curves (transfer, output, RDS(on) against ID, VGS or Tj, Vth against Tj, capacitances, body diode, breakdown against Tj, transient thermal impedance). A curve is read from a screenshot of the datasheet's graph: set the axes with two known ticks each (linear or log, negative values too), then trace each line with one click (spicy follows it across the picture) or click along it, within the axes' limits; or type or paste its points. A graph with several lines (output characteristics at nine VGS, transfer at 25 and 125 °C, Ciss/Coss/Crss together) is read from one picture: *Add a line…* adds the next, each with its own VGS (Tj …) and colour. **Fit** fits the model to all of it and shows how well, curve by curve, with the model drawn over the data; **Make model** writes `<name>.lib` beside the sheet and adds it to your library with symbols. The model is a subcircuit every simulator runs (level-3 MOSFET, RG/RD/RS with temperature, nonlinear Cgd and Cds, body diode with breakdown and recovery), plus `<name>_TH` with TJ and TC pins for self-heating (a Foster thermal network). **Check on simulators** runs it on ngspice, Xyce and VACASK and compares each with spicy's own result. The sheet is a `.datasheet.edn` file (`examples/demofet.datasheet.edn`), opened in its own tab; a `.mosfet.edn` sheet of the first format still opens.
- **Embed models:** a schematic can carry copies of the models and symbols it uses, so it simulates on any machine. When your library has another version of a saved model (or of a file a Lua block names), opening the file says so, and **File › Update models from the library** (all of them), the part's editor (that one) or `spicy --embed <file.edn> --update` switches to it. A saved copy of one of spicy's own models is used only where spicy lacks it, so a fix to them reaches older files.

### Simulation
- Supports **ngspice**, **Xyce** and **VACASK**, and you can switch between them with **F7**. spicy translates the netlist to VACASK's own language automatically.
- Simulations run as a separate process, so a simulator crash can't take spicy down.
- **`.step param R list 1k 2k 4.7k`** or **`.step param R 1k 10k 1k`** (start, stop, increment), and **`.step temp list -40 25 125`** (or `.temp -40 25 125`) for the temperature: one run per value, with the plots labelled by value, on all three simulators; every run's traces are drawn together in one plot, the legend naming each run's value in its colour and a cursor reading every run, or each run in a plot of its own with `:step-runs :separate` in `settings.edn`. The start, stop and increment form gives at most 500 values.
- **Monte Carlo and worst case**, as in LTspice: `{mc(1k,tol)}`, `gauss()`, `flat()` and `wc()` in values, with `.step param run 1 100 1`. spicy draws the numbers, so the runs are the same on every simulator; each `.meas` also gives its mean, σ, min and max over the runs.
- **`.noise V(out) V1 dec 10 10 1Meg`** works with all three simulators and gives the output and input noise spectral density in V/√Hz (`onoise_spectrum`, `inoise_spectrum`). Show it with `.plot onoise_spectrum`: each analysis shows the `.plot` traces it can evaluate, and **Tab** switches to the others. Xyce runs only its `.noise` analysis per netlist, so spicy warns when other analyses are in the same schematic.
- **`.fra 100 100k`** measures the **loop gain** of a feedback loop, such as a switching power supply's, in the time domain, as a bench frequency response analyser does. Put an **FRA injection** part (*Sources*) in series in the loop, with OUT to the output and FB to the feedback divider. spicy runs one transient per frequency in parallel and shows `loop_gain` as a Bode plot, with the **crossover, phase margin and gain margin**. The injection starts at the stop time of your `.tran` (the start-up), or at `settle=`. *Simulate › Edit simulation command › FRA* fills in the line. This works with all three simulators.
- Optionally re-run on every save, set a run timeout, add extra libraries or SPICE lines to every netlist.
- View the generated netlist (**Ctrl+Shift+N**) and the simulator log (**Ctrl+L**). A run that fails in the simulator shows its log straight away, with spicy's summary of the error above it.
- You can add any SPICE-compatible simulator by editing `settings.edn`.

### Waveform viewer
- Click a wire to plot its voltage, or click a part to plot its current (probe mode).
- **Trace expressions:** `V(out)`, `V(a,b)`, `I(R1)`, `Ic(Q1)`, arithmetic, comparisons (`<`, `>`, `<=`, `>=`, `==`, `!=`, giving 1 or 0 per point, e.g. `V(out) > 0.5`), and functions such as `db`, `mag`, `ph`, `abs`, `sqrt`, `ln`, `log10`, `d` (derivative), `int` (integral), `min`, `max`, and `if(cond, a, b)`, which gives `a` where `cond` is nonzero and `b` elsewhere, e.g. `if(V(out) > 0.5, V(out), 0)`. Results carry the unit the expression gives (`V(out) * I(R1)` is in W, `int(I(C1))` in C), and a number can carry one after its scale factor: `I(R1) * 1kohm` is in V.
- **Axes:** right-click a plot (or the *Waveforms* menu) for a **logarithmic x or y axis**, or *Axes…* to set the range and the **tick spacing** of each axis (empty fields stay automatic). The settings are saved with the schematic.
- Multiple panes, two cursors with readout (drag the readout box to move it, its lower-right corner to resize it, and the text wraps to fit; a double-click puts it back), markers, box zoom and zoom-back.
- **FFT:** right-click a transient trace and choose **FFT** to see its spectrum in a new pane. The pane has its own frequency axis and a choice of Hann, Hamming, Blackman, flat-top or rectangular window. Amplitude can be in dB or linear, and the FFT covers the time range you're zoomed into. The defaults are set in `settings.edn` (`:waveform :fft-…`).
- AC results as Bode plots (magnitude in dB + phase), magnitude, phase or real/imaginary. **Bode, phase below** (in the display menu above the plot, or `:ac-display :bode-split` in `settings.edn`) puts the phase in a plot of its own under the gain, on the same frequency axis.
- Fast with very long traces (min/max decimation).
- **Load last results** (*Simulate* menu): the results of the schematic's last run, read again from its results folder instead of running a long simulation again (also on opening a schematic, with `:simulation :load-last-results true` in `settings.edn`). If the circuit or the simulator was changed since that run, a message says so.
- **Big results:** only the signals you plot (and the `.meas` use) are read from the simulator's raw file, when they are first needed, so a run that saved every node of a big circuit (tens of GB) can still be viewed. Signals that need more memory than the computer has free are not loaded: a message says how much they need, and the traces show it. Signals that take more than half of the free memory are loaded, with a warning. A big file is read in the background: the window keeps working, the top right corner says how far it is (`loading time, v(out)  37 %`, where a run shows its time), and Simulate › Stop stops it; the traces are drawn as far as they are read. While a simulation runs, the waveform viewer draws what the simulator has written so far (ngspice, Xyce and VACASK write their raw files as they go): the traces grow every 0.4 s, and you can probe meanwhile. When the run ends, the values already read are kept, not read again; a run stopped (or past its timeout) keeps what it had written. A `.step` or `.fra` run, and a raw file in ASCII, are shown when they end. The command line (`spicy --run`) lists every vector, so it reads them all, under the same rule. (macOS: the free memory is not checked.)
- Switch between analyses of a run (op, tran, ac, …) with **Tab**.
- **`.plot` directive:** `.plot V(out), I(R1)` in a SPICE directive shows those traces after every run, in the analysis they belong to. The line is checked before the run: syntax, and that the nets and parts it names exist in the schematic.
- **`.meas` directive:** measurements on the results, printed in the status bar and the simulator log, and by the command line. spicy computes them from the data, so they work with every simulator:
  - `.meas tran vmax MAX V(out) [FROM=1m TO=2m]`, also `MIN`, `AVG`, `RMS`, `PP` (peak to peak) and `INTEG`
  - `.meas tran v2m FIND V(out) AT=2m`
  - `.meas tran tdelay TRIG V(in) VAL=0.5 RISE=1 TARG V(out) VAL=0.9 RISE=1` (time between two crossings; `RISE=`, `FALL=` or `CROSS=`)
- **Waveforms in their own window** (**Ctrl+Shift+W**, or *Pop out* above the plots): a separate spicy process, beside the schematic's window, e.g. on a second monitor or full screen (F11). If it crashes, the schematic keeps running: a message says so, and the traces are kept. If the schematic's process ends, the waveforms stay open. Probing in the schematic adds traces there, each run sends its results, and closing the window puts the waveforms back. The waveform pane inside the main window is unchanged. See `reference/spicy_RG.md` §4.5.
- **Waveform viewer for results files:** `spicy --waves out.raw data.csv`, *File › Open results…* (**Ctrl+Shift+O**), or drop a file on a spicy window. It opens raw files of ngspice, Xyce, VACASK and LTspice (ASCII), and tables of numbers: CSV, TSV and LTspice's *Export data as text*, including its AC cells `(-3dB,-45°)`. Each file gets its own tab and opens with nothing plotted: pick the signals to plot from the *Signals…* list above the plot (pick one again to take it away), or type an expression with *+ Trace*; **F5** reads the file again.
- Export the traces to CSV.
- **Export PDF** (*File* menu): the schematic and its waveforms as the viewer shows them, with the simulator that ran them and its version, the analyses, run time and warnings. You choose what goes in: also every simulator's version, the `.meas` results, the operating point, a part list, the netlist and the simulator's log, in a white page or the theme's colours, on A4 or Letter. It is saved in the schematic's results folder (beside the run's netlist and log) unless you type another path or pick one with *Browse…*. What cannot go in yet is greyed with the reason (not run yet, still running, the run failed, no traces shown). If the circuit was changed after the run, the waveform page says so. See `reference/spicy_RG.md` §4.4.

### Import
- **LTspice `.asc` schematics:** open them directly or convert them with `--import-asc`. A part's `Rser=`, `Lser=`, `Rpar=`, `Cpar=` become its ESR, ESL, leakage, DC resistance … (which every simulator runs), its ratings (`V=`, `Ipk=`) spicy's ratings, and `mfg=`, `pn=`, `type=` stay with the part. A symbol spicy has no equivalent for (an LTspice chip such as the LT8648S) is kept as a placeholder, drawn as "? name": the circuit does not run until it is replaced.
- **SPICE netlists** (`.cir`, `.net`, `.sp`, …): each element becomes a part, wired up with net labels.
- **PSpice and LTspice models:** ngspice runs in its PSpice or LTspice compatibility mode when a model needs it (`mfg=`, LTspice's ideal diode, `uplim()`, PSpice's `VALUE` sources …). What a simulator cannot run (an LTspice function Xyce lacks, VDMOS on Xyce) is an error before the run; an ideal diode on Xyce or VACASK, which they simulate as a plain diode, is a warning. See `reference/spicy_RG.md` §6.1.

### Customisation
All configuration is plain [EDN](https://github.com/edn-format/edn) and **reloads as soon as you save it**:

| File | What it controls |
|---|---|
| `settings.edn` | UI, layout, schematic editor, waveform viewer, simulators |
| `themes.edn` | Colour themes: Dark, Light, Classic, Oscilloscope, Nord, Solarized Light, or your own |
| `shortcuts.edn` | Every keyboard shortcut |
| `symbols/*.edn` | Your own symbols, which add to or replace the built-in ones |

A setting you leave out keeps its default, and typos are reported. To restore the defaults, delete the file. Run `spicy --paths` to see where the files are.

## Build

You only need the [Odin](https://odin-lang.org) compiler. raylib comes with Odin and is linked statically.

```sh
make            # optimised build -> ./spicy
make install    # install to ~/.local/bin
```

On Windows spicy is built as a GUI program (`-subsystem:windows`, which the Makefile and CI add), so no console window opens with it. Run from a terminal, its command-line options still print there.

Prebuilt binaries for Linux (x86_64, arm64), macOS (universal) and Windows are published on the releases page.

You also need at least one simulator on your `PATH`: [ngspice](https://ngspice.sourceforge.io), [Xyce](https://xyce.sandia.gov) or [VACASK](https://codeberg.org/arpadbuermen/VACASK). If a simulator isn't on your `PATH`, point spicy at it:

```sh
spicy --set-program vacask /opt/vacask/bin/vacask
```

## Usage

```sh
spicy                                   # start the GUI
spicy circuit.edn other.asc             # open schematics (LTspice files are imported)
spicy --waves out.raw data.csv          # the waveform viewer by itself: results files and tables
```

### Command line (no GUI)

```sh
spicy --netlist <file> [--sim <id>]                 # print the netlist
spicy --run <file> [--sim <id>] [--csv out.csv]     # simulate and list or save the results
spicy --run <file> --trace 'V(out)' [--trace …]    # range and last value of trace expressions
spicy --do <file> sim/load-results                  # the last run's results, listed as --run does, without running again
spicy --do <file> file/export-pdf [out.pdf] [--parts schematic,waveforms,…] [--trace 'V(out)'] [--no-run | --last-results]  # run (or the last run's results), then a PDF (in the results folder)
spicy --import-asc <in.asc> <out.edn>               # convert an LTspice schematic
spicy --import-model <file>                         # add a SPICE model library
spicy --list models [kind]                          # the models by kind, with their ratings
spicy --model-info <model> [V=40 I=1A kind=… datasheet=…] [--forget]  # give a model ratings or a datasheet its file does not state
spicy --set file.edn D1.datasheet=docs/1n4148.pdf   # a part's datasheet (a file or a link)
spicy --datasheet file.edn D1 [--open]             # where it is (the part's, else its model's); --open opens it
spicy --spice-model file.edn U1                     # the SPICE model a part uses, and what that uses
spicy --datasheet-model <name.datasheet.edn> [-o out.lib] [--import] [--check]  # fit a device's model (a MOSFET's) to its datasheet sheet
spicy --embed <file.edn> [--update]                 # embed used models and symbols in the file
                                                    # (--update: your library's versions of those that differ)
spicy --set-program <simulator> <path>              # set the program a simulator runs
spicy --paths                                       # where settings, symbols, models and logs live
spicy --check-config                                # check the config files for problems
spicy --diagnostics                                 # versions, paths, environment (for bug reports)
spicy --version | --help
```

Logging options: `--log-level <debug|info|warning|error|fatal>`, `-v`, `-q`, `--log-file <path|none>`.

The toolbar is `:ui :toolbar` in `settings.edn`: `true`, `false`, or its items in order: spicy's buttons (`:new :open :save :undo :redo :wire :ground :label :parts :directive :sim-command :probe :simulator :run`), `:sep`, any symbol by name (`"npn"`, an imported part) and any action with a label (`{:action "file/export-netlist" :label "Netlist"}`). An item that does not exist is named by `spicy --check-config` and in the window.

Environment variables: `SPICY_CONFIG_DIR` (config folder), `SPICY_SCALE` (UI scale), `SPICY_EDITOR` (the program Help › Settings, Themes and Shortcuts open their file with, e.g. `code -w` or `gedit`).

Help › Settings (and Themes, Shortcuts) opens the file with `:ui :editor` of `settings.edn` when it is set (`"code -w"`, `"gedit"`, `"nvim"`: a terminal editor runs in `:ui :terminal`, or one spicy finds). On Linux without it, spicy finds a text editor: `SPICY_EDITOR`, else an editor with a window (VS Code, Zed, gedit, Kate, Mousepad …), else `$VISUAL`, `$EDITOR`, nvim, vim or nano in a terminal (`$TERMINAL`, WezTerm, kitty, Alacritty, foot …). Without a desktop environment `xdg-open` often has no program for these files. Config folder and Symbols folder open a file manager, or a terminal in the folder when there is none.

## Essential shortcuts

| Key | Action |
|---|---|
| `F2` / `P` | Part picker |
| `W` | Draw wire |
| `N` | Net label |
| `.` | SPICE directive |
| `Ctrl+R` / `Ctrl+E` | Rotate / mirror |
| `F5` / `Ctrl+Enter` | Run simulation |
| `F6` | Edit simulation command |
| `F7` | Choose simulator |
| `Alt+P` | Probe mode |
| `F` | Fit to view |
| `Ctrl+B` | Show/hide waveforms |
| `1` / `2` / `M` | Cursor 1 / cursor 2 / marker |
| `F1` | All shortcuts |

In any text or number field, `Tab` (`Shift+Tab`) keeps what you typed and goes on to the next (previous) field, and a right-click gives Cut, Copy, Paste and Select all.

## Examples

The `examples/` folder has ready-to-run schematics: an RC low-pass filter (transient and AC), an inverting op-amp, a switch and a transformer.

```sh
spicy examples/rc_lowpass.edn
spicy --run examples/rc_ac.edn
```

One example per feature shows every form it takes, with comments in the schematic. They run on ngspice, Xyce and VACASK, and F5 runs them:

| Example | Shows |
|---|---|
| `examples/plot.edn` | `.plot`: one trace, several per line, `V(a,b)`, currents, expressions |
| `examples/expressions.edn` | Comparisons, `if()`, `min`, `max`, `abs`, `sqrt`, `d()` and `int()` |
| `examples/meas.edn` | `.meas`: `MAX`, `MIN`, `AVG`, `RMS`, `PP`, `INTEG`, `FIND`, and `TRIG`/`TARG` with `RISE`, `FALL` and `CROSS` |
| `examples/step.edn` | `.step param` with a list, and the start/stop/increment form in a comment |
| `examples/monte_carlo.edn` | Monte Carlo: ±5 % parts (`mc`), 50 runs, the rise time's mean and σ |
| `examples/noise.edn` | `.noise` with both spectra; other sweeps and the reference node in comments |
| `examples/fra_loop.edn` | `.fra`: the loop gain of an op-amp regulator with the FRA part in its loop, crossover and margins |
| `examples/uopamp.edn` | The universal op-amps: level 2 slew-limited and clipping at its rails beside a linear level 1 |

