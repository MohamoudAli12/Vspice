# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/). Releases
are tagged by year and month, with a number for each release in the month
(`2027-01.v01`, `2027-01.v02` …; until 2026-12c a letter). Vspice was called spicy until 2026-12c.

---

## 2027-01.v01 - 01 Jan 2027

Schematics can be placed as blocks in others. This release adds about 1,900 models of real parts,
an MCP server for AI clients, `.four` and more forms of `.meas`, and 21 themes.

### Added
- Syntax highlighting in *Show SPICE model*, *Show Lua code*, *Show Verilog-A code* and the netlist
  window, in the theme's colours; long texts scroll smoothly there
- A *Symbols* menu: make a symbol, from scratch or from the schematic, or a Lua block; edit the
  selected part's symbol; open a block's schematic; open the symbols folder
- `:engine` of a simulator in settings.edn (`:ngspice`, `:xyce`, `:vacask` or `:other`): says whose
  netlist fixes and result names it gets, for a wrapper script whose name does not tell
- Schematics as blocks: give net labels a *Port*, choose *Symbols › Create symbol from schematic…*,
  and place the schematic as a part in others, with its own parameters, on ngspice, Xyce and
  VACASK. Blocks can hold blocks; also `vspice --make-symbol` and `--port`, and over MCP
- *Open its schematic* on a block shows the values it has there and plots its nets and currents;
  *Back* returns to the circuit
- Saving a schematic whose ports changed offers to update its symbol
- LTspice import: port markers
- Syntax hints for source functions written without brackets (`PWL 0 0 1m 1`); PWL's pairs
  numbered as you type them (`T3 V3`) and its options `R=` and `TD=` described
- Nightly builds of the newest changes, as pre-releases named `nightly-…` on the releases page;
  releases there show their part of this changelog
- Drop model files on the window to import them (db4c978)
- Panes as cards, with a parts sidebar (69454ae)
- Waveform tabs; delete a pane; mark and read `.step` runs (257f699)
- Hover, readout and Split by trace for any traces (337fbc7)
- Built-in Lua blocks: PWM generator with dead time, discrete PID controller, ADC, DAC,
  RMS/average meter, and comparator with hysteresis, delay and leading-edge blanking
- Type SPICE directives straight onto the schematic: press `.` and type at the mouse,
  or double-click a directive to edit it in place (Place › SPICE directive… still
  opens the dialog)
- Syntax hints while typing a directive or a part's value: `.tran`, `.ac`, `.meas` …
  and `PULSE(`, `SIN(`, `PWL(` … show their parameters, the one being typed lit
- Coupled inductors as one part with four pins (Lp, Ls, k); the K coupling of separate
  inductors is drawn as a tag
- Phase dots: coupled inductors and the 2-winding transformer can be set out of phase in
  their dialog (common-mode or differential-mode choke, inverting winding); an inductor can
  show its phase dot
- Files are opened, saved and imported with the system's file dialog: Windows', macOS's, and
  zenity or kdialog on Linux and the BSDs; or with a terminal file manager (yazi, ranger, lf,
  nnn, vifm or your own) run in your terminal. `:ui :file-picker` in settings.edn chooses; the
  built-in browser stays for systems without one. zenity's dialog is drawn in Vspice's theme
- MCP server: `vspice --mcp` lets Claude, Cursor, VS Code and other AI clients build, check and
  simulate schematics, import models and make Lua blocks
- A schematic changed by another program is reloaded in its tab, with the results of runs made
  outside the window; undo goes back, and Vspice asks first when the tab has unsaved changes
- `.meas tran NAME FREQ EXPR` measures a waveform's frequency
- `.four FREQ [NHARMONICS] [NPERIODS] EXPR …` (or `.fourier`): the THD and harmonics of a
  transient, the same on ngspice, Xyce and VACASK, in the *Measurements* table: a row with the
  THD and fundamental, the DC value, and each harmonic's magnitude, phase and percentage of the
  fundamental; with `.step`, rows for each run, and the THD's spread over a Monte Carlo run
- `.meas` reads more forms: `WHEN EXPR=VALUE` or `WHEN V(a)=V(b)` (the time of a crossing),
  `FIND … WHEN …`, `DERIV … AT=` or `WHEN …` (a slope), `PARAM='EXPR'` (from the measurements
  above it by their names), `TD=` and `RISE/FALL/CROSS=LAST`
- `vdb()`, `vp()`, `vm()`, `vr()` and `vi()` of a net (or `V(a,b)`) in `.plot`, `.meas` and traces
- Command line: `--trace` gives a transient's frequency, and `--from`/`--to` limit it to a part
  of the run; `--set-panes` sets the waveform panes saved with a schematic; `--lua-template`
  prints a new Lua block's code; `--list symbols` takes a text to search for
- Non-ideal values for more parts, in their dialog: winding resistance, capacitance and core
  loss of transformers and coupled inductors; lead inductances and ratings of diodes and
  transistors; switches, controlled and behavioural sources, and the transmission line
- Saturating cores: a saturation current for inductors, transformers and coupled inductors
- Capacitors that lose capacitance with DC bias; a temperature coefficient for resistors
- Diode models fitted to a datasheet: forward and reverse characteristics, capacitance, reverse
  recovery, breakdown and self-heating; three example sheets
- BJT (NPN, PNP) and JFET (N- and P-channel) models fitted to a datasheet, with self-heating; five
  example sheets
- Models of about 1,900 real parts built in, fitted to their datasheets: MOSFETs, diodes, bipolar
  transistors and JFETs from Toshiba, ROHM, Vishay, Alpha & Omega, onsemi, Wolfspeed and others.
  They run on ngspice, Xyce and VACASK, and `TJ` on the part sets the junction temperature
- Say which entries of a model file are parts: a list to tick when importing a file Vspice is not
  sure of, *File › Import › Parts of model files…*, *Not a part* and *Hidden models…* in *Choose
  model…*, `vspice --model-parts`, and over MCP
- RthJA in datasheet sheets: the self-heating model then ends at the ambient temperature (`TA`)
  instead of the case (`TC`)
- *Temperature* part (*Sources*): sets the ambient or case temperature of a self-heating model in
  °C, without a ground. The junction (`TJ`) has a label of its own, `TJ_Q1`, and temperatures are
  shown in °C on the schematic, in the tables and in the waveforms
- Symbols can give a value or a pin a unit (`:unit "°C"`) and a shape its own colour (`:color`)
- A datasheet sheet is saved with the pictures of its graphs, so the one file opens complete on
  another computer
- A `.op` run writes every voltage and current on the schematic, with the currents' directions,
  and lists them in a table in place of the waveforms; *View › Operating point* hides them
- Drop a part on a wire to insert it in series: a new two-pin part turns along the wire, and the
  wire is cut between its pins
- Grounds and net labels are drawn clear of parts, wires, texts and each other;
  `:avoid-overlaps false` in settings.edn draws them exactly as placed
- 21 more themes: Catppuccin (Mocha, Macchiato, Frappé, Latte), Tokyo Night, Rosé Pine, Everforest,
  Kanagawa, Ayu, Night Owl, Palenight, VS Code Dark+, Synthwave '84 and One Light; every theme has
  its own schematic, waveform and trace colours
- `:waves-window :own-window` under `:ui` in settings.edn: a run opens the waveforms in their own
  window by itself; once docked, they stay docked until Vspice is restarted

### Changed
- The waveforms go to their own window with *Pop out* above the plots or Ctrl+Shift+W, no longer from
  the *Waveforms* menu
- The right-click menus show the keys set in shortcuts.edn, not always the default ones
- Schematics, datasheet sheets, symbols and the other EDN files Vspice saves are laid out for
  reading, in lines of at most 120 characters: a map's values in one column after its keys;
  parts, flags, wires and a curve's points as tables with aligned columns. Comments and blank
  lines are kept, and a file in any layout opens as before
- A datasheet sheet's pictures are saved in lines of 100 characters; earlier versions of Vspice
  open such a sheet without its pictures
- Dialogs show less text: shorter titles, and no explanations you do not need
- *Measurements* and *Values* are buttons next to the analysis selector in the waveform view, no
  longer entries in its drop-down
- A trace that the shown analysis does not have says which analysis of the run has it
- Waveforms with millions of points are drawn faster, also while the simulation is running
- Vspice and its waveform window start faster. The waveform window appears placed and drawn, and
  popped out by hand the waveforms stay in the schematic's window till it is on the screen;
  docking it puts them back at once, without a gap
- A theme picked in the schematic's window or its waveform window changes both
- `.meas` `TRIG … TARG`: the target's crossings are counted from the start of the run, as the
  trigger's are; a target before the trigger gives a negative time
- Settings files are updated to the new version (47bdc7a)
- Settings and shortcuts Vspice no longer uses are offered for removal at any start, not only
  after an update
- Switching converter models with logic sources run on ngspice, Xyce and VACASK
  (1bf22cf)
- A failed operating point suggests adding `uic` (1bf22cf)
- Tidier menus: Place holds only what goes on the schematic, importing is all
  under File › Import, and each menu is grouped; the UI scale is set in
  View › Appearance…
- 1N4148, 1N914, 1N4007, 1N5819, BAT54, 2N3904, 2N3906, 2N7002, BS170 and BSS84 are now such
  datasheet models, as subcircuits; netlist lines like `Q1 c b e 2N3904` still work
- MOSFET models from datasheets match the graphs, the capacitances and the gate charge more
  closely; what the datasheet does not give is left out of the model and listed in the report.
  Fit a sheet from an earlier version again
- Several datasheet sheets and symbols can be open at once, each in its own tab
- *Back* in the model list returns to the parts picker, with its search as you left it
- Saving or exporting over a file that exists asks first in a question of its own; only a click on
  *Replace* replaces it
- The built-in file browser stays fast in folders with thousands of files
- Probing a transistor names the terminal under the mouse (`Ic(Q1)`, `Id(M1)`), in the right-click
  menu too; the base or gate is probed on its own side of the bar only
- Monte Carlo runs draw other random numbers than earlier versions did
- Large schematics are drawn faster, and `.step` and Monte Carlo runs of many steps start and
  finish without a long pause

### Fixed
- Results files opened in the waveform window are no longer lost when it is docked: each is a tab
  beside the schematic's waveforms, and goes along when they are popped out again
- A schematic saved with *Save as* in a folder reached through a symbolic link, then opened again, is
  shown in the tab it has; it got a second tab
- `vspice --run --trace` of a net in a block whose file changed after the schematic was saved: it is
  found from any folder, not only from the schematic's own
- Repairing a model with an unclosed `{` or `'` lists it to check, instead of adding a `)` each time
- Very small values, such as a charge of 0.1602 aC, are shown with all their digits
- Powers, `log`, `exp` and `sqrt` in expressions give the same values on ngspice, Xyce and VACASK, of
  negative numbers and in `.func` bodies too, and no longer stop the operating point at 0 V
- `{…}` inside a B source's expression (`V(a)*{x+1}`) is calculated first, as a bracket is
- A `PULSE` without a width stays at its second level on ngspice too
- `log10()` in traces and measurements is the logarithm to the base 10
- Tables pasted or opened with tabs between the cells may have decimal commas
- A crash when a second trace was added while the first was still loading
- `.step` runs on ngspice no longer slow each other down when several run at a time
- `µ`, `é` and other such characters in schematics and datasheets saved by older editors are kept
- `vspice --add` stops at an option it does not have; a text that starts with `--` goes after `--`
- *Previous zoom* on a logarithmic x axis, back to a range that started at 0, shows the waveform
  again
- The waveforms look the same popped out and docked again: hidden `.step` runs and traces, zoom,
  cursors, markers, colours and tabs are kept. Hidden runs and traces are saved with the schematic
- Text copied from the model, code, netlist and log windows keeps its blank lines
- Imported SPICE, Verilog-A and Lua files keep their author's own header: Vspice no longer writes that
  it generated them
- A net label such as `X1_in` or `R1_A` is no longer joined to a node Vspice adds by itself
- ngspice: a subcircuit's parameter set from one of the schematic's (`zz={Rf}`) no longer takes
  the subcircuit's own parameter of that name
- *Choose model…* for a diode or transistor no longer lists chips with one inside, or the models
  a chip's file uses or leaves unused
- Several chips whose files use the same names inside work in one schematic, from
  `:model-libraries` and `.include` files too: each keeps its own models
- Saving a schematic no longer copies models of unrelated chips into it
- Xyce: `SINE(…)` sources run (written as `SIN`), and a `.print` no longer stops the run: it is
  left out with a warning, on VACASK too
- `.tf`, `.pz`, `.disto` and `.sens` (ngspice's form) on Xyce or VACASK stop with an error that
  says to run them on ngspice, instead of a run with no results
- Opening a source written without brackets (`PWL 1m 0 1.001m 1`, `DC 1 SIN 0 1 1k AC 1`) in
  the part editor and pressing OK no longer cuts its value down to the function's name; `SINE(…)`
  and PWL's `r=`/`td=` after its brackets are read too
- Loading the last run's results after an update of Vspice no longer warns that the circuit was
  changed when it was not
- Dialogs grow with the text size (`:font-size`), and long titles no longer run out of them
- Xyce: `I(C1)` of a part with non-ideal values is the current at its pins
- `.save I(…)` of a transformer on Xyce and VACASK, and of a resistor, capacitor or diode on
  VACASK
- The waveform window shows a run's results as they are written, as the schematic's window
  does, and what a stopped run had written; it shows the results of schematics with imported
  models too (it showed nothing for them)
- A large schematic no longer freezes Vspice while its waveform window is busy
- *Edit Lua…* on a built-in Lua block opens an editable copy of it (the part uses the copy),
  and on a saved schematic opens the block's file from the models folder
- Sharp text and lines on Windows with display scaling (125 %, 150 % …): the window is drawn
  in screen pixels, no longer stretched, and the UI is no longer scaled twice
- Crisper text everywhere (`:font-gamma` in settings.edn sets how full it is) and lines and
  borders on whole pixels
- A double-click that opens a part's dialog no longer clicks the dialog button under the mouse
- Transformer winding currents on ngspice and Xyce (fee0508)
- Lua blocks on VACASK on Windows (d0c1868)
- VACASK uses a schematic's saved model copies (1bf22cf)
- ngspice: PSpice BSIM3 MOSFET models (1bf22cf)
- ngspice: `.ic` lines with spaces inside `V( )` (1bf22cf)
- Xyce: capacitor and inductor `IC=` values without `uic` (1bf22cf)
- Xyce: nested braces in PSpice expressions (1bf22cf)
- LTspice import: AC-only sources (b5f16b6)
- The hide-waveforms button position (48cc847)
- Opening another datasheet sheet keeps the one open, with its unsaved changes, and closing
  Vspice asks about unsaved sheets and symbols
- Settings added after an update come with their whole comment
- Text stays sharp when you zoom in on a schematic, and zooming uses less memory
- Leakage in models from datasheets no longer grows without limit at high temperatures
- Xyce: `.op` gives the current of every part, not only of the sources
- A part dragged, pasted or rotated onto a wire is no longer shorted by it
- Starting several Vspices at once no longer crashes one of them now and then
- A damaged Lua plugin file is repaired; it made Vspice crash at every start
- Two versions of Vspice can be used side by side with Lua blocks
- ngspice: switches that are closed when off, in models such as voltage regulators
- Xyce: `LIMIT()` takes its two limits in either order, as PSpice does
- Xyce: model parameters named as Xyce's own variables (`FREQ`, `TEMP` …) on the continuation
  lines of a `.param`
- NetBSD: saving over a file no longer fails at times and leaves it empty. Building there needs
  Odin dev-2026-12 or later
- Crashes when drawing a wire with operating-point values shown, clicking after emptying a
  comment, choosing from a menu while the file changed on disk, and opening very deeply nested files
- Moving a part, or copying it to another schematic, no longer drops the models saved in the schematic
- A save that fails half way, such as on a full disk, leaves the file as it was
- Opening an `.asc` file beside an `.edn` of the same name and saving no longer replaces the `.edn`
- Quitting and then cancelling keeps every tab open; quitting during a run stops the simulator
- Net labels that differ only in case (`OUT`, `out`) are one net, as in the simulators
- A broken `model-info.edn` or symbol file is reported and kept, no longer written over
- `.meas` uses the exact `FROM` and `TO` times, and `TRIG`/`TARG` work on a sweep going down
- Values such as `4k7`, `0R05` and `1kΩ` run the same on every simulator; `1,5k`, `1 k` and `10u 16V`
  get an error showing the correct form
- LTspice import: UTF-8 files, tabs and negative rotations
- Models made from datasheets with impossible numbers name them instead of giving a broken model
- Imported model files: two models of one name, `AKO:` models, and `.PARAM` over several lines
- The symbol editor keeps optional pins when saving
- Long lists in a PDF export continue on the next page
- `.step` with a huge number of points and `.fra` with too many frequencies are refused
- ngspice: its corrections also apply to `.include`d files
- MCP server: answers come in the order of the calls
- `.step param` changes only the circuit's own parameter, not one of the same name in a subcircuit
- `.ac` currents of diodes, transistors, coupled inductors and parts with expressions; where a
  current is not available, an error says how to measure it
- Flip-flops and latches switch after their delay `td`, no longer about three times as long
- Imported netlists and model files with a subcircuit inside a subcircuit are read whole, and run
  on VACASK
- Powers of negative values in `.ac` traces keep their sign, and `--trace` gives the magnitude of
  an `.ac` value, as `.meas` does
- `.noise` with a current source as its input: the input noise is in A/√Hz and its total in A
- VACASK: `.ac lin 1` gives one point
- ngspice: counters and dividers made of flip-flops count correctly with larger time steps
- Traces and `.plot` take numbers with `µ` and `Ω` (`V(in)*2µ`)
- Large schematics open, check and run faster: finding the nets no longer slows down with the
  square of their size
- VACASK: a subcircuit that contains itself no longer hangs Vspice
- Models with blank lines in their text, and deeply nested functions such as `int()`, no longer
  crash Vspice or use up its memory
- A `.dc` of two sources gives a labelled curve for each value of the second source, and each
  `.meas` a result per curve; it was drawn and measured as one line
- `.meas` with `AT=` gives the right value at the low end of a wide frequency sweep
- Every Monte Carlo run has its own random numbers, however long the stepped parameter's name is
- The spectrum of a long waveform no longer shows false peaks from frequencies above its range
- Integrated noise is more accurate, and ngspice's input noise total agrees with Xyce's and VACASK's
- `d(x)` is right where the time steps are uneven
- Dividing by zero in a trace or `.meas` keeps the sign, and points of `0/0` are left out
- Tables whose x values go up and then down are drawn and scaled as they are
- An expression nested too deeply gets an error; it crashed Vspice

---

## 2026-12c - 12 Dec 2026

spicy is now Vspice. This release adds digital parts, Verilog-A devices and Lua
blocks, and builds on FreeBSD, OpenBSD and NetBSD.

### Added
- Digital gates, latches and flip-flops (813f761)
- Verilog-A devices on VACASK, five of them built in (7e2e713, 1ef759f)
- Built-in, Imported and Verilog-A tabs in the parts picker (7e2e713)
- Lua blocks: parts whose behaviour is Lua code, on ngspice and VACASK
  (8020e09, a33bbb4, e12c98f)
- Results files and CSV tables (63efb21)
- FreeBSD, OpenBSD and NetBSD builds (946bc0e)
- A how-to guide and a rewritten reference guide (0494922)

### Changed
- spicy renamed to Vspice, with a new logo (7177f3c, 6f08ac2)
- License: AGPLv3 (deb0cbc)
- The waveform viewer runs in its own process (63efb21)
- A part keeps the library its model was picked from (eb51e96)

### Fixed
- Simulator output and ngspice runs on Windows (bf96dbb, 967cff9)
- Verilog-A IGBT convergence (3326de0)

---

## 2026-12b - 06 Dec 2026

### Changed
- Results load in the background while the run goes (75085b0)
- Importing a vendor file creates symbols only for its parts (b918849)

### Fixed
- PDF export page sizes and colours (c85eec7)
- Simulator features that did not run on every simulator (f2e3aea)

---

## 2026-12a - 05 Dec 2026

### Added
- Universal op-amps `uopamp1/2/3` (aef0cb8)
- Subcircuit parameters in the part dialog (aef0cb8)
- Import many model files at once; JFET symbols; a configurable toolbar
  (0bb6fd1)
- MOSFET models fitted to a datasheet (81ea6ec)
- Ferrite bead (2dc20e6)
- F, H, W, T and K sources and 4-pin MOSFETs (1f27930)
- Monte Carlo: `mc`, `flat`, `gauss` and `wc` (3abc57a)
- `.temp` and `.step temp` (07a4a18)
- PDF export of the schematic, waveforms and results (2fb70cb)
- File › Open recent (a5e6148)
- Cut, Copy, Paste and Select all in text fields (4b41b16)

### Changed
- Run files go in a folder per schematic (bf49d12)
- The legend names each `.step` run (f09bd81)
- Analysis lines are checked before a run (2dc20e6)

### Fixed
- Current source currents in `.ac` and on Xyce (fd479db)
- `.tran` with a step of 0 on ngspice (cf507b3)
- Op-amps sorted as transistors (514af72)
- A slow status bar after Monte Carlo runs (ee303e5)

---

## 2026-11d - 30 Nov 2026

### Added
- `.fra`: loop gain measured in the time domain, with a Bode plot and margins
  (5b83067)
- A second y axis; log axes; tick spacing (2f92dca, 5b83067)
- Non-ideal R, C, L and sources, and LTspice's `Rser=`, `Lser=`, `Rpar=`,
  `Cpar=` (042097b, c27dad3)
- Vendor model libraries repaired on import (9703d27)
- A model table by kind, with ratings (210e538)
- Choose model… lists the models that fit the part (a742184)
- Datasheets for parts and models (05383e0)
- A logo and app icon (806d653)
- Drag a part's name and value (91f2653)

### Changed
- PSpice and LTspice models run on every simulator (9f5c685)
- One command line for every command (a7349f5)
- A failed run shows its log; the symbol editor opens in a tab (f37b892)

### Fixed
- `µ` in values, `.param` without `=`, and `.param` stop times (4ba1d9d,
  32e3e24, 808e9b6)
- VACASK: `SINE(…)` sources and VDMOS models (e9ed4ca, 1a14490)
- `.options` read as `.op` (90e4b4b)
- Stale `.step` results (2e51595)

---

## 2026-11c - 26 Nov 2026

### Added
- `.plot` (e4c5bde)
- `.meas`, `.step` and `.noise` on all simulators; units; `if()`; a reference
  guide (2cebc6c)

### Fixed
- LTspice import: mirrored parts, pnp and pmos pins, switches (df3eda1)
- Windows: no console window; a themed title bar (5e569da, eeb494c)

---

## 2026-11b - 23 Nov 2026

### Added
- A command line for scripts and AI agents (7df5373)
- A parts picker and selectable text (891f225)

### Changed
- Smoother wire dragging (7df5373)

---

## 2026-11a - 23 Nov 2026

### Changed
- New look, shared with loomer and zapped (f262e33)

---

## 2026-11 - 22 Nov 2026

The first release, as spicy: a schematic editor and waveform viewer for
ngspice, Xyce and VACASK (1b190ca).
