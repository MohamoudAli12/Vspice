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

import "core:fmt"
import "core:math"
import "core:strings"

// .step: one run of the simulator per value of a parameter or of the temperature, for every
// simulator. The forms:
//   .step param R list 1k 2k 4.7k
//   .step param R 1k 10k 1k          (start, stop, increment; stop included)
//   .step temp list -40 25 85        (the temperature in °C; also .step temp -40 125 55)
//   .step dec param R 1k 100k 5      (LTspice's: points per decade; oct per octave)
//   .temp -40 25 85                  (PSpice's and HSPICE's: a .temp of several values)
// Each run gets its own netlist: with the value of the parameter set where the netlist defines
// it, or built at that temperature (netlist_build's temp).

Step_Value :: struct {
	label:  string, // "R=2k", "temp=85": names the run's plots and log
	assign: string, // "R=2k": the .param line
	temp:   string, // a temperature step's temperature (°C), "" for a parameter's
}

STEP_MAX :: 500

STEP_CORRECT :: "Correct: .step param R list 1k 2k 4.7k, .step param R 1k 10k 1k, .step dec param R 1k 100k 5 or .step temp list -40 25 85"

// The number of values of so many steps, or an error when there are too many (compared before the
// conversion: 1e60 is no int; written so that a NaN is an error too).
@(private = "file")
step_count :: proc(steps: f64) -> (count: int, err: string) {
	n := math.floor(steps + 1e-9) + 1
	if !(n <= STEP_MAX) do return 0, fmt.tprintf("%.0f values, more than the %d allowed. %s", n, STEP_MAX, STEP_CORRECT) if n < 1e15 else fmt.tprintf("more than the %d values allowed. %s", STEP_MAX, STEP_CORRECT)
	return int(n), ""
}

// The values of the arguments of a .step line, or an error with the correct syntax.
step_values :: proc(args: string) -> (vals: [dynamic]Step_Value, err: string) {
	t := strings.fields(args, context.temp_allocator)
	// "dec" or "oct" first: start, stop and the points per decade or octave
	per := 0.0
	if len(t) > 0 && (lower(t[0]) == "dec" || lower(t[0]) == "oct") {
		per = 10 if lower(t[0]) == "dec" else 2
		t = t[1:]
	}
	name: string
	temp := len(t) > 0 && lower(t[0]) == "temp"
	if temp {
		name, t = "temp", t[1:]
		if len(t) < 2 do return nil, fmt.tprintf("needs the temperatures. %s", STEP_CORRECT)
	} else {
		if len(t) < 4 || lower(t[0]) != "param" do return nil, fmt.tprintf("needs param, a name and the values (or temp and the temperatures). %s", STEP_CORRECT)
		name, t = t[1], t[2:]
		if !is_identifier(name) || (name[0] >= '0' && name[0] <= '9') do return nil, fmt.tprintf("\"%s\" is not a parameter name. %s", name, STEP_CORRECT)
	}
	vals = make([dynamic]Step_Value, context.temp_allocator)
	value :: proc(name, v: string, temp: bool) -> Step_Value {
		return {label = tcat(name, "=", v), assign = tcat(name, "=", v), temp = v if temp else ""}
	}
	if per != 0 {
		if len(t) != 3 do return vals, fmt.tprintf("needs a start, a stop and the points per %s. %s", "decade" if per == 10 else "octave", STEP_CORRECT)
		start, ok1 := parse_eng(t[0])
		stop, ok2 := parse_eng(t[1])
		n, ok3 := parse_eng(t[2])
		if !ok1 || !ok2 || !ok3 do return vals, fmt.tprintf("\"%s %s %s\" are not numbers. %s", t[0], t[1], t[2], STEP_CORRECT)
		if start <= 0 || stop < start || n < 1 do return vals, fmt.tprintf("needs 0 < start <= stop and at least 1 point. %s", STEP_CORRECT)
		count, cerr := step_count(math.log(stop / start, per) * n)
		if len(cerr) > 0 do return vals, cerr
		for i in 0 ..< count do append(&vals, value(name, fmt.tprintf("%.6g", start * math.pow(per, f64(i) / n)), temp))
		return vals, ""
	}
	if lower(t[0]) == "list" {
		for v in t[1:] {
			if _, ok := parse_eng(v); !ok do return vals, fmt.tprintf("\"%s\" is not a number. %s", v, STEP_CORRECT)
			append(&vals, value(name, v, temp))
		}
		return vals, ""
	}
	if len(t) != 3 do return vals, fmt.tprintf("needs a start, a stop and an increment. %s", STEP_CORRECT)
	start, ok1 := parse_eng(t[0])
	stop, ok2 := parse_eng(t[1])
	incr, ok3 := parse_eng(t[2])
	if !ok1 || !ok2 || !ok3 do return vals, fmt.tprintf("\"%s %s %s\" are not numbers. %s", t[0], t[1], t[2], STEP_CORRECT)
	if incr == 0 do return vals, fmt.tprintf("the increment is 0. %s", STEP_CORRECT)
	steps := (stop - start) / incr
	if steps < 0 do return vals, fmt.tprintf("stop is on the other side of start for this increment. %s", STEP_CORRECT)
	count, cerr := step_count(steps)
	if len(cerr) > 0 do return vals, cerr
	for i in 0 ..< count {
		v := start + f64(i) * incr
		// 0.1 + 0.2 is 0.30000000000000004: 12 digits drop the rounding error, and a value that
		// should be 0 (-0.3 + 3 × 0.1) is 0
		if abs(v) < abs(incr) * 1e-9 do v = 0
		append(&vals, value(name, fmt.tprintf("%.12g", v), temp))
	}
	return vals, ""
}

// The netlist of one .step run: the value of the parameter is set where the netlist defines it
// (Xyce keeps the first definition of a parameter and VACASK refuses a second one, so a line
// appended at the end would not work). A parameter the netlist does not define gets a new line.
step_netlist :: proc(text, assign: string, vacask: bool) -> string {
	eq := strings.index_byte(assign, '=')
	name, value := assign[:eq], assign[eq + 1:]
	out := make([dynamic]string, context.temp_allocator)
	done := false
	for l in split_lines(text) {
		f := strings.fields(l, context.temp_allocator)
		if len(f) < 2 {
			append(&out, l)
			continue
		}
		key := lower(f[0])
		// VACASK: the parameters line, and the control block's var line of a parameter an
		// analysis uses
		is_def := (key == "parameters" || key == "var") if vacask else (key == ".param" || key == ".params")
		if !is_def {
			append(&out, l)
			continue
		}
		if a, b, ok := param_value_span(l, name); ok {
			append(&out, tcat(l[:a], value, l[b:]))
			done = true
		} else {
			append(&out, l)
		}
	}
	text2 := strings.join(out[:], "\n", context.temp_allocator)
	if done do return text2
	if vacask {
		// before the control block
		cut := strings.index(text2, "\ncontrol")
		if cut < 0 do return tcat(text2, "\nparameters ", assign, "\n")
		return tcat(text2[:cut + 1], "parameters ", assign, "\n", text2[cut + 1:])
	}
	line := tcat(".param ", assign, "\n")
	cut := strings.last_index(text2, "\n.end")
	if cut < 0 do return tcat(text2, "\n", line)
	return tcat(text2[:cut + 1], line, text2[cut + 1:])
}

// Where the value of name is in a .param (or VACASK parameters) line: l[a:b]. The forms
// "R=1k", "R = 1k" and "R={a + b}"; a value runs to the next "name=" outside braces, parentheses
// and quotes.
param_value_span :: proc(l, name: string) -> (a, b: int, ok: bool) {
	Assign :: struct {at, value: int}
	list := make([dynamic]Assign, context.temp_allocator)
	t := strings.trim_left_space(l)
	i := len(l) - len(t)
	for i < len(l) && l[i] != ' ' && l[i] != '\t' do i += 1 // the keyword
	depth := 0
	quote: u8 = 0
	for i < len(l) {
		c := l[i]
		switch {
		case quote != 0:
			if c == quote do quote = 0
		case c == '"' || c == '\'':
			quote = c
		case c == '{' || c == '(':
			depth += 1
		case c == '}' || c == ')':
			depth = max(depth - 1, 0)
		case depth == 0 && is_ident_start(c) && (i == 0 || !is_ident_char(l[i - 1])):
			j := i
			for j < len(l) && is_ident_char(l[j]) do j += 1
			k := j
			for k < len(l) && (l[k] == ' ' || l[k] == '\t') do k += 1
			if k < len(l) && l[k] == '=' && (k + 1 >= len(l) || l[k + 1] != '=') {
				v := k + 1
				for v < len(l) && (l[v] == ' ' || l[v] == '\t') do v += 1
				append(&list, Assign{i, v})
				// the target is l[i:j]; go on from the value
				i = v
				continue
			}
			i = j
			continue
		}
		i += 1
	}
	for e, n in list {
		j := e.at
		for j < len(l) && is_ident_char(l[j]) do j += 1
		if !strings.equal_fold(l[e.at:j], name) do continue
		end := list[n + 1].at if n + 1 < len(list) else len(l)
		for end > e.value && (l[end - 1] == ' ' || l[end - 1] == '\t' || l[end - 1] == '\r') do end -= 1
		return e.value, end, true
	}
	return 0, 0, false
}

// What the random functions of the k-th .step run draw from: its value, and wc()'s run number
// (the value when it is a whole number, else k).
step_draw :: proc(st: Step_Value, k: int) -> Random_Run {
	eq := strings.index_byte(st.assign, '=')
	v, ok := parse_eng(st.assign[eq + 1:])
	run := int(v) if ok && v == math.round(v) && abs(v) < 1e15 else k
	return {seed = st.assign, run = run}
}

// The .step lines of the schematic (a .temp of several temperatures is one): at most one. Fills
// nl.steps.
step_check :: proc(nl: ^Netlist, sim: ^Simulator_Def, steps, temps: []string) {
	lines := make([dynamic]string, context.temp_allocator)
	append(&lines, ..steps)
	for a in temps do if len(strings.fields(a, context.temp_allocator)) > 1 do append(&lines, tcat("temp list ", a))
	if len(lines) == 0 do return
	if len(lines) > 1 {
		append(&nl.errors, fmt.tprintf(".step \"%s\": only one .step line is allowed. %s", lines[1], STEP_CORRECT))
		return
	}
	vals, err := step_values(lines[0])
	if len(err) > 0 {
		append(&nl.errors, fmt.tprintf(".step \"%s\": %s", lines[0], err))
		return
	}
	nl.steps = vals[:]
}

// A .temp line of one temperature: the option every simulator reads (.options temp=, which each
// netlist translates as it does any option: Xyce's .options device, VACASK's options). One of
// several temperatures is a .step (step_check); a temperature step's run gives its own (temp).
temp_line :: proc(l, temp: string) -> (out: string, is_temp: bool) {
	args, ok := card_args(l, ".temp")
	if !ok do return l, false
	if len(temp) > 0 do return "", true
	f := strings.fields(args, context.temp_allocator)
	if len(f) != 1 do return "", true
	return tcat(".options temp=", f[0]), true
}
