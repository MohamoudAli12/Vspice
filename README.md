<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/vspice.svg">
  <img src="assets/vspice-light.svg" alt="Vspice logo: a red V with an orbit, and the word spice" width="420">
</picture></p>

# Vspice

A schematic editor and waveform viewer for **ngspice**, **Xyce** and **VACASK**, in one binary.
Draw a circuit, press **F5**, and probe voltages and currents on the schematic. Symbols, models
and default settings are built in, so the only other thing you need is a simulator.

And when a part is easier to write than to draw, write it in Lua: a
[Lua block](#lua-blocks-parts-written-as-code) is a part whose behaviour is a few lines of code,
running inside the simulator.

Vspice is for engineers who already know SPICE from LTspice or ngspice. These docs explain what
Vspice does and how it differs, not SPICE itself.

## Install

Prebuilt binaries for Linux (x86_64, arm64), macOS (universal) and Windows are on the releases
page. To build from source you need only the [Odin](https://odin-lang.org) compiler (raylib
comes with it and is linked statically):

```sh
make            # ./vspice
make install    # into ~/.local/bin
```

On FreeBSD, OpenBSD and NetBSD, build with GNU make (`gmake`, `gmake install`). Odin ships no
raylib for them, so the first build downloads raylib's source at the version Odin's binding
expects and builds it; that needs curl, clang and the X11 headers (on FreeBSD: `pkg install
gmake curl libX11 libXrandr libXinerama libXcursor libXi libXext xorgproto`). On OpenBSD, Odin
needs more memory than the default login class allows a process: put your user in the `staff`
class (`usermod -L staff you`, then log in again) and run `ulimit -d "$(ulimit -H -d)"` before
building. CI builds and
tests them for x86-64 (FreeBSD 15.1, OpenBSD 7.8, NetBSD 11.1). OpenBSD needs Odin dev-2026-12
or later (older ones wait for child processes with the wrong flags there, so a simulation never
ends), and so OpenBSD 7.8 or later (dev-2026-12 links stdout through `__stdout`, new in 7.8).

You also need a simulator: [ngspice](https://ngspice.sourceforge.io),
[Xyce](https://xyce.sandia.gov) or [VACASK](https://codeberg.org/arpadbuermen/VACASK). Vspice
finds it on your `PATH`; if it isn't there, tell Vspice where it is:

```sh
vspice --set-program vacask /opt/vacask/bin/vacask
```

## Your first simulation

This draws an RC low-pass filter, runs it, and measures its rise time. It takes a few minutes.

1. Start `vspice`. An empty schematic opens.
2. Press **V** and click to place a voltage source. Press **Esc** to stop placing.
3. Double-click the source and set its value to `PULSE(0 1 0 1n 1n 10u 20u)`.
4. Press **R** and place a resistor to the right of the source. Set its value to `1k`.
5. Press **C** and place a capacitor after the resistor. Set its value to `1n`.
6. Press **G** and place a ground under the source and one under the capacitor.
7. Press **W** and draw wires: source + to the resistor, the resistor to the capacitor's top.
   Click to start and end each wire; **Space** flips the corner.
8. Press **N**, type `out`, and place the label on the wire between the resistor and the
   capacitor.
9. Press **.** (a full stop) and enter two directives, one per line:

   ```
   .tran 20u
   .meas tran trise TRIG V(out) VAL=0.1 RISE=1 TARG V(out) VAL=0.9 RISE=1
   ```

10. Press **F5**. The simulation runs, and the status bar shows `trise` close to 2.2 µs
    (ln 9 × RC).
11. The mouse now probes: click the `out` wire to plot `V(out)`, or click the resistor to plot
    its current. **Esc** goes back to editing.
12. Save with **Ctrl+S** as `rc.edn`. Run it again without the window:

    ```sh
    vspice --run rc.edn --text
    ```

    The output lists the same `trise`, so a script or CI job can check a circuit.

Press **F7** and pick another simulator, then **F5** again: the same schematic and the same
`.meas` give the same result on ngspice, Xyce and VACASK.

## Lua blocks: parts written as code

Some parts are easy to describe in code and hard to build from SPICE elements: a controller that
samples its input at a fixed rate, a state machine, a lookup table read from a file, a digital
filter. In SPICE they become a pile of behavioural sources, switches and capacitors holding
state. In Vspice they are a **Lua block**: a part with a symbol and pins, whose behaviour is a Lua
function, `main`, that the simulator calls at every time point.

This block is a PI controller that samples its error input every 10 µs, as a microcontroller
does, and clamps its output to 0…1:

```lua
block = {
  inputs  = { {"err", "double"} },
  outputs = { {"duty", "double"} },
  params  = { kp = 0.5, ki = 2000, ts = 10e-6 },
}

function setup(state, params)
  state.next, state.sum = 0, 0
end

function main(t, input, output, state, params)
  if t >= state.next then                       -- a sample
    state.sum = state.sum + params.ki * input.err * params.ts
    local u = params.kp * input.err + state.sum
    output.duty = math.min(math.max(u, 0), 1)   -- clamp to 0…1
    state.next = state.next + params.ts
  end
end

function max_step(t, state, params)             -- don't step over a sample
  return state.next - t
end
```

Placed as `pi ki=4000`, it is wired like any other part, and its parameters are set in its
value.

Why this works well:

- **It is a real part of the circuit.** Inputs are node voltages and outputs drive their nets.
  The block can set the simulator's next time step, so it never steps over an event. When the
  simulator rejects a time point, the block's `state` goes back with it.
- **It runs inside the simulator.** Vspice's OSDI plugin, built into Vspice, loads the block
  into ngspice or VACASK as a device. It is not a co-simulation: no second program, files or
  sockets between them.
- **The symbol and the code stay in step.** *Place › New Lua block…* opens the symbol editor;
  saving it writes the code's pin list. Adding, renaming or deleting a pin later changes the
  code too, renaming the pin where `main` uses it.
- **It is checked as you write.** Saving the file checks it at once, and an error names its
  line.
- **It is safe to receive.** A block may come inside a schematic someone sends you, so it runs
  in a sandbox: no programs, files read only from the schematic's and your models' folders,
  limits on memory and run time. Your own blocks can have all of Lua when you turn that on.
- **It travels with the schematic.** The code, and the modules and data files it reads, are
  copied into the saved schematic.

Lua blocks run on ngspice (44 or later) and VACASK, on Linux, macOS and Windows. To make one, see
[Make a Lua block](docs/vspice_howto.md#make-a-lua-block); for every rule, see
[Lua blocks](docs/vspice_RG.md#57-lua-blocks) in the reference guide.

## How Vspice differs from a plain SPICE front end

- **The analysis directives you look at are Vspice's own.** `.plot`, `.meas`, `.step` and `.fra`
  are handled by Vspice, not passed to the simulator. That is why one schematic gives the same
  plots and numbers on all three simulators, whose own versions of these commands differ or are
  missing.
- **One schematic, three netlist dialects.** Vspice writes each simulator's netlist from the
  schematic, translating what one simulator reads and another does not (PSpice and LTspice
  model forms, functions, VACASK's own language). What cannot be translated is an error before
  the run, not a wrong result after it.
- **Errors are caught before the run.** Directives, expressions and model features are checked
  first, and each message gives the correct form.
- **The simulator is a separate process.** A simulator that crashes or hangs cannot take Vspice
  down; a waveform window popped out is a process of its own too.
- **A schematic carries its models.** A saved schematic keeps copies of the models, symbols and
  Lua files it uses, and uses those copies first, so it simulates the same on another computer.
  Your library's newer versions are used only when you ask for them.
- **Settings are plain files that reload.** Everything configurable is an EDN file that Vspice
  rereads when you save it.

## What it can do

Each item links to the place it is described.

- **Analyses beyond the simulator's:** parameter, temperature and Monte Carlo sweeps
  ([`.step`](docs/vspice_RG.md#23-step)), measurements
  ([`.meas`](docs/vspice_RG.md#22-meas)), and a switching converter's loop gain and margins
  ([`.fra`](docs/vspice_RG.md#26-fra-and-the-fra-part)).
- **Waveforms:** probing on the schematic, [trace expressions](docs/vspice_RG.md#3-trace-expressions)
  with units, cursors, FFT, Bode plots, a [window of its own](docs/vspice_RG.md#45-the-waveform-window),
  and [results files](docs/vspice_RG.md#46-results-files) from other tools.
- **Models:** [vendor libraries](docs/vspice_RG.md#61-importing-models) with symbols made
  for them, [PSpice and LTspice models](docs/vspice_RG.md#62-pspice-and-ltspice-compatibility)
  on every simulator, and [MOSFET models fitted to a datasheet](docs/vspice_RG.md#64-models-from-datasheets).
- **Parts of your own:** [Lua blocks](#lua-blocks-parts-written-as-code) whose behaviour is
  Lua code, [Verilog-A devices](docs/vspice_RG.md#56-verilog-a-devices) on VACASK, and
  symbols drawn in the symbol editor.
- **LTspice schematics:** opened and simulated directly
  ([how](docs/vspice_howto.md#open-an-ltspice-schematic)).
- **Reports and scripts:** [PDF export](docs/vspice_RG.md#47-pdf-export) and a
  [command line](docs/vspice_RG.md#8-command-line) that simulates, measures and edits
  schematics without the window.

## Essential shortcuts

| Key | Action |
|---|---|
| `F2` / `P` | Part picker |
| `R` `C` `L` `V` `G` … | Place a resistor, capacitor, inductor, voltage source, ground … |
| `W` | Draw a wire |
| `N` | Net label |
| `.` | SPICE directive |
| `Ctrl+R` / `Ctrl+E` | Rotate / mirror |
| `F5` / `Ctrl+Enter` | Run the simulation |
| `F6` | Edit the simulation command |
| `F7` | Choose the simulator |
| `Alt+P` | Probe mode |
| `F` | Fit to view |
| `Ctrl+B` | Show or hide the waveforms |
| `Tab` | Next analysis of the run (in the waveforms) |
| `1` / `2` / `M` | Cursor 1 / cursor 2 / marker |
| `F1` | Every shortcut |

In a text or number field, `Tab` keeps what you typed and moves to the next field, and a
right-click gives Cut, Copy, Paste and Select all.

## Configuration

Everything you can configure is plain [EDN](https://github.com/edn-format/edn), and Vspice
reloads a file as soon as you save it. A setting you leave out keeps its default, a typo is
reported (also by `vspice --check-config`), and deleting a file restores its defaults. Each file
documents its own keys in comments.

| File | What it controls |
|---|---|
| `settings.edn` | The window, the schematic editor, the waveform viewer, the simulators and their programs |
| `themes.edn` | Colour themes, built in or your own |
| `shortcuts.edn` | Every keyboard shortcut |
| `symbols/*.edn` | Your own symbols, which add to or replace the built-in ones |

`vspice --paths` shows where these files live. *Help › Settings* opens `settings.edn` in your
editor: the one set by `:ui :editor` or `VSPICE_EDITOR`, else one Vspice finds.

## Where to go next

- **[How-to guides](docs/vspice_howto.md):** recipes for common tasks, such as importing
  a vendor model, measuring a loop's gain, making a Lua block and sharing a schematic.
- **[Reference guide](docs/vspice_RG.md):** every directive, trace expression, built-in
  part and simulator difference, and the full command line.
- **[`examples/`](examples/):** one schematic per feature, with comments explaining each line.
  They run on all three simulators.

## Developing

```sh
make            # vspice, with the Lua blocks' plugin built in
make vet        # static checks, also for the Windows, macOS and BSD targets
make test       # vet, unit tests and command-line tests
make test-gui   # a smoke test of the window (uses xvfb-run when it is there)
```

Set `VSPICE_CONFIG_DIR` to a scratch folder when you run Vspice or its tests by hand, so they
don't write into your own configuration.

| Folder | What lives there |
|---|---|
| `src/` | Vspice itself: one Odin package |
| `src/lua_plugin/` | The OSDI plugin that runs Lua blocks inside ngspice and VACASK, with Lua 5.4 compiled in; built by `tools/build_plugin.sh` and embedded in vspice |
| `config/`, `symbols/`, `models/` | The defaults built into the binary |
| `tests/` | Unit tests (`*_test.odin`), the command-line test script and the circuits they run |
| `examples/` | The example schematics |
