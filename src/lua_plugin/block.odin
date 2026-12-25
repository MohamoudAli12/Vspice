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

package lua_plugin

import "core:c"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "lua"

// A Lua block: its file declares the pins and parameters in a table named block, and the
// simulator calls its functions:
//
//   block = {
//     inputs  = { {"inp", "double"} },          -- "double", "int" or "bool"
//     outputs = { {"out", "double"} },
//     params  = { gain = 2 },                   -- numbers or true/false; the part may set them
//   }
//   function setup(state, params) … end         -- optional: once, before the simulation
//   function main(t, input, output, state, params) … end   -- at each time point tried
//   function max_step(t, state, params) … end  -- optional: the longest next time step (s)
//
// Pins are voltages to the block's reference (ground): a double input is the voltage, an int
// one the voltage rounded, a bool one true above 0.5 V; an output is driven to the value
// (a bool: 1 V or 0 V). An output keeps its value until main sets it again. state keeps what
// main wants between time points: the simulator may try a time point several times and
// reject it, and each try starts from the state of the last accepted point.

MAX_PINS :: 16

Pin_Type :: enum u8 {Double, Int, Bool}
PIN_TYPE_NAMES := [Pin_Type]string{.Double = "double", .Int = "int", .Bool = "bool"}

Pin :: struct {
	name: string,
	type: Pin_Type,
}

// A parameter is a number or true/false: the simulator passes it as a real (p1 … in the
// parameters' order, by name), and ngspice reads no text parameter with spaces, = or commas.
Param_Kind :: enum u8 {Number, Bool}
PARAM_KIND_NAMES := [Param_Kind]string{.Number = "number", .Bool = "bool"}
MAX_PARAMS :: 16

Param :: struct {
	name: string,
	def:  f64, // true: 1
	kind: Param_Kind,
}

Spec :: struct {
	inputs, outputs: []Pin,
	params:          []Param,
	has_setup:       bool,
	has_max_step:    bool,
}

// Deep copy of a value (tables with their tables): the state of a try (trusted, loaded before
// the block's own text, with the functions it needs kept in locals).
@(private = "file")
PRELUDE :: `local next, type, getmetatable, setmetatable = next, type, getmetatable, setmetatable
local function copy(v, seen)
  if type(v) ~= "table" then return v end
  if seen[v] then return seen[v] end
  local t = {}
  seen[v] = t
  for k, x in next, v do t[copy(k, seen)] = copy(x, seen) end
  return setmetatable(t, getmetatable(v))
end
return function(v) return copy(v, {}) end
`

Block :: struct {
	sb:        Sandbox,
	name:      string, // the file's name, for messages
	spec:      Spec,
	ref_copy:  c.int,
	ref_main:  c.int,
	ref_max:   c.int, // NOREF: no max_step
	ref_param: c.int,
	ref_inp:   c.int,
	ref_done:  c.int, // {state =, out =} of the last accepted time point
	ref_try:   c.int, // the same, of the time point being tried
	t_try:     f64,
	tried:     bool,
	outs:      []f64, // the outputs' voltages after the last step
	max_step:  f64, // the longest next step (+Inf: no limit)
	spec_read: bool, // its declaration is read (spec)
}

// Opens a block from its text: runs it, reads its declaration, sets its parameters (values[k]
// for the k-th of spec.params where given[k], else its default) and runs setup. On error the
// block is closed, except for a missing file after its declaration in check mode (the check
// gives its pins). b.sb's full, check, dir and lib are set before.
block_open :: proc(b: ^Block, text, name: string, values: []f64 = nil, given: []bool = nil) -> (err: string) {
	b.name = strings.clone(name)
	if !sandbox_init(&b.sb) do return "Lua cannot start (out of memory)"
	defer if len(err) > 0 && !(b.sb.check && b.spec_read && strings.contains(err, MISSING)) do block_close(b)
	if !b.sb.full do if f := forbidden_use(text); len(f) > 0 do return fmt.tprintf("%s: %s", name, f)
	L := b.sb.L
	// the copy function
	prelude := PRELUDE
	if lua.L_loadbuffer(L, raw_data(prelude), len(prelude), "=prelude", "t") != .OK {
		return "Lua: the prelude does not load"
	}
	if e := sandbox_pcall(&b.sb, 0, 1, SETUP_BUDGET); len(e) > 0 do return e
	b.ref_copy = lua.L_ref(L, lua.REGISTRYINDEX)
	if e := sandbox_run_text(&b.sb, text, name); len(e) > 0 do return e
	if e := read_spec(b); len(e) > 0 do return fmt.tprintf("%s: %s", name, e)
	b.spec_read = true
	b.ref_main = global_ref(L, "main")
	b.ref_max = global_ref(L, "max_step") if b.spec.has_max_step else lua.NOREF
	// the parameters: the defaults, then the part's
	lua.createtable(L, 0, c.int(len(b.spec.params)))
	for p, k in b.spec.params {
		v := values[k] if k < len(values) && k < len(given) && given[k] else p.def
		if p.kind == .Bool do lua.pushboolean(L, b32(v != 0))
		else do lua.pushnumber(L, lua.Number(v))
		lua.setfield(L, -2, strings.clone_to_cstring(p.name, context.temp_allocator))
	}
	b.ref_param = lua.L_ref(L, lua.REGISTRYINDEX)
	lua.createtable(L, 0, c.int(len(b.spec.inputs)))
	b.ref_inp = lua.L_ref(L, lua.REGISTRYINDEX)
	// the first state: outputs at 0 (false), then setup's
	lua.createtable(L, 0, 2)
	lua.newtable(L)
	lua.setfield(L, -2, "state")
	lua.createtable(L, 0, c.int(len(b.spec.outputs)))
	for p in b.spec.outputs {
		if p.type == .Bool do lua.pushboolean(L, false)
		else if p.type == .Int do lua.pushinteger(L, 0)
		else do lua.pushnumber(L, 0)
		lua.setfield(L, -2, strings.clone_to_cstring(p.name, context.temp_allocator))
	}
	lua.setfield(L, -2, "out")
	b.ref_done = lua.L_ref(L, lua.REGISTRYINDEX)
	b.ref_try = lua.NOREF
	b.outs = make([]f64, len(b.spec.outputs))
	b.max_step = math.inf_f64(1)
	// (Vspice's check of a trusted block runs none of its code but the file: setup and main may
	// write files or run programs, which only the simulation should do)
	if b.spec.has_setup && !(b.sb.check && b.sb.full) {
		raw_global(L, "setup")
		lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_done))
		lua.getfield(L, -1, "state")
		lua.remove(L, -2)
		lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_param))
		if e := sandbox_pcall(&b.sb, 2, 0, SETUP_BUDGET); len(e) > 0 do return e
	}
	return ""
}

block_close :: proc(b: ^Block) {
	sandbox_close(&b.sb)
	delete(b.outs)
	spec_free(&b.spec)
	delete(b.name)
	b^ = {}
}

spec_free :: proc(s: ^Spec) {
	for p in s.inputs do delete(p.name)
	for p in s.outputs do delete(p.name)
	for p in s.params do delete(p.name)
	delete(s.inputs)
	delete(s.outputs)
	delete(s.params)
	s^ = {}
}

// One try of time point t (s) with the inputs' voltages vin: b.outs and b.max_step.
// A later t than the last try's accepts that try; an earlier one rejects it.
block_step :: proc(b: ^Block, t: f64, vin: []f64) -> (err: string) {
	L := b.sb.L
	if b.tried && t != b.t_try && b.ref_try != lua.NOREF {
		if t > b.t_try {
			lua.L_unref(L, lua.REGISTRYINDEX, b.ref_done)
			b.ref_done = b.ref_try
		} else do lua.L_unref(L, lua.REGISTRYINDEX, b.ref_try)
		b.ref_try = lua.NOREF
	}
	b.t_try, b.tried = t, true
	// the try's state: a copy of the accepted one
	if b.ref_try != lua.NOREF do lua.L_unref(L, lua.REGISTRYINDEX, b.ref_try)
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_copy))
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_done))
	if e := sandbox_pcall(&b.sb, 1, 1, STEP_BUDGET); len(e) > 0 {
		b.ref_try = lua.NOREF
		return e
	}
	b.ref_try = lua.L_ref(L, lua.REGISTRYINDEX)
	// main(t, input, output, state, params)
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_main))
	lua.pushnumber(L, lua.Number(t))
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_inp))
	for p, i in b.spec.inputs {
		v := vin[i] if i < len(vin) else 0
		switch p.type {
		case .Double: lua.pushnumber(L, lua.Number(v))
		case .Int: lua.pushinteger(L, lua.Integer(math.round(v)))
		case .Bool: lua.pushboolean(L, b32(v > 0.5))
		}
		raw_setfield(L, -2, strings.clone_to_cstring(p.name, context.temp_allocator))
	}
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_try))
	lua.getfield(L, -1, "out")
	lua.getfield(L, -2, "state")
	lua.remove(L, -3)
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_param))
	if e := sandbox_pcall(&b.sb, 5, 0, STEP_BUDGET); len(e) > 0 do return e
	// the outputs
	lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_try))
	lua.getfield(L, -1, "out")
	for p, i in b.spec.outputs {
		raw_field(L, -1, strings.clone_to_cstring(p.name, context.temp_allocator))
		#partial switch lua.type(L, -1) {
		case .NUMBER:
			v := f64(lua.tonumber(L, -1))
			if p.type == .Int do v = math.round(v)
			if p.type == .Bool do v = 1 if v != 0 else 0
			if math.is_nan(v) || math.is_inf(v) {
				lua.pop(L, 3)
				return fmt.tprintf("%s: output %s is %v at t = %g s", b.name, p.name, v, t)
			}
			b.outs[i] = v
		case .BOOLEAN:
			b.outs[i] = 1 if lua.toboolean(L, -1) else 0
		case:
			tn := string(lua.L_typename(L, -1))
			lua.pop(L, 3)
			return fmt.tprintf("%s: main set output %s to a %s (a number or a boolean is needed)", b.name, p.name, tn)
		}
		lua.pop(L, 1)
	}
	lua.pop(L, 2)
	// max_step(t, state, params)
	b.max_step = math.inf_f64(1)
	if b.ref_max != lua.NOREF {
		lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_max))
		lua.pushnumber(L, lua.Number(t))
		lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_try))
		lua.getfield(L, -1, "state")
		lua.remove(L, -2)
		lua.rawgeti(L, lua.REGISTRYINDEX, lua.Integer(b.ref_param))
		if e := sandbox_pcall(&b.sb, 3, 1, STEP_BUDGET); len(e) > 0 do return e
		if lua.type(L, -1) == .NUMBER {
			h := f64(lua.tonumber(L, -1))
			if h > 0 && !math.is_nan(h) do b.max_step = h
		} else if lua.type(L, -1) != .NIL {
			lua.pop(L, 1)
			return fmt.tprintf("%s: max_step returned no number", b.name)
		}
		lua.pop(L, 1)
	}
	return ""
}

@(private = "file")
global_ref :: proc(L: ^lua.State, name: cstring) -> c.int {
	raw_global(L, name)
	return lua.L_ref(L, lua.REGISTRYINDEX)
}

// The block's declaration (the global table block) and its functions, after its text ran.
@(private = "file")
read_spec :: proc(b: ^Block) -> string {
	L := b.sb.L
	s := &b.spec
	if raw_global(L, "block") != .TABLE {
		lua.pop(L, 1)
		return "no table named block (block = { inputs = …, outputs = …, params = … })"
	}
	ins, e1 := read_pins(L, "inputs")
	s.inputs = ins
	if len(e1) > 0 {lua.pop(L, 1); return e1}
	outs, e2 := read_pins(L, "outputs")
	s.outputs = outs
	if len(e2) > 0 {lua.pop(L, 1); return e2}
	if len(s.outputs) == 0 {lua.pop(L, 1); return "block.outputs: a block needs an output"}
	seen := make(map[string]bool, 32, context.temp_allocator)
	for pins in ([2][]Pin{s.inputs, s.outputs}) do for p in pins {
		if seen[p.name] {lua.pop(L, 1); return fmt.tprintf("two pins are named %s", p.name)}
		seen[p.name] = true
	}
	// params: name = default
	params := make([dynamic]Param)
	if raw_field(L, -1, "params") == .TABLE {
		lua.pushnil(L)
		for lua.next(L, -2) != 0 {
			if lua.type(L, -2) != .STRING {
				lua.pop(L, 3)
				s.params = params[:]
				return "block.params: write each as name = default"
			}
			k := string(lua.tostring(L, -2))
			p := Param{name = strings.clone(k)}
			#partial switch lua.type(L, -1) {
			case .NUMBER:
				p.kind = .Number
				p.def = f64(lua.tonumber(L, -1))
			case .BOOLEAN:
				p.kind = .Bool
				p.def = 1 if lua.toboolean(L, -1) else 0
			case:
				append(&params, p)
				lua.pop(L, 4)
				s.params = params[:]
				return fmt.tprintf("block.params.%s: a number or true/false", k)
			}
			if !is_name(k) || seen[k] {
				append(&params, p)
				lua.pop(L, 4)
				s.params = params[:]
				return fmt.tprintf(
					"block.params: %s is no name for a parameter (letters, digits and _, not a pin's name)", k,
				)
			}
			append(&params, p)
			if math.is_nan(p.def) || math.is_inf(p.def) {
				lua.pop(L, 4)
				s.params = params[:]
				return fmt.tprintf("block.params.%s: a finite number", k)
			}
			lua.pop(L, 1)
		}
	} else if lua.type(L, -1) != .NIL {
		lua.pop(L, 2)
		return "block.params: a table, name = default"
	}
	lua.pop(L, 2) // params, block
	if len(params) > MAX_PARAMS {
		s.params = params[:]
		return fmt.tprintf("block.params: at most %d parameters", MAX_PARAMS)
	}
	slice.sort_by(params[:], proc(a, b: Param) -> bool {return a.name < b.name})
	s.params = params[:]
	is_fn :: proc(L: ^lua.State, name: cstring) -> bool {
		t := raw_global(L, name)
		lua.pop(L, 1)
		return t == .FUNCTION
	}
	if !is_fn(L, "main") do return "no function main(t, input, output, state, params)"
	s.has_setup = is_fn(L, "setup")
	s.has_max_step = is_fn(L, "max_step")
	return ""
}

// block.inputs or block.outputs: a list of {"name", "type"} (or "name": a double).
@(private = "file")
read_pins :: proc(L: ^lua.State, field: cstring) -> (pins: []Pin, err: string) {
	out := make([dynamic]Pin)
	t := raw_field(L, -1, field)
	defer lua.pop(L, 1)
	if t == .NIL do return out[:], ""
	if t != .TABLE do return out[:], fmt.tprintf("block.%s: a list of pins, { {\"name\", \"double\"}, … }", field)
	n := int(lua.rawlen(L, -1))
	if n > MAX_PINS do return out[:], fmt.tprintf("block.%s: at most %d pins", field, MAX_PINS)
	for i in 1 ..= n {
		lua.rawgeti(L, -1, lua.Integer(i))
		p: Pin
		name, type_name := "", "double"
		#partial switch lua.type(L, -1) {
		case .STRING:
			name = strings.clone(string(lua.tostring(L, -1)), context.temp_allocator)
		case .TABLE:
			lua.rawgeti(L, -1, 1)
			lua.rawgeti(L, -2, 2)
			if lua.type(L, -2) == .STRING do name = strings.clone(string(lua.tostring(L, -2)), context.temp_allocator)
			if lua.type(L, -1) == .STRING {
				type_name = strings.clone(string(lua.tostring(L, -1)), context.temp_allocator)
			} else if lua.type(L, -1) != .NIL do type_name = "?"
			lua.pop(L, 2)
		}
		lua.pop(L, 1)
		if !is_name(name) {
			return out[:], fmt.tprintf(
				"block.%s[%d]: a pin is {\"name\", \"type\"}, its name letters, digits and _", field, i,
			)
		}
		found := false
		for tn, ty in PIN_TYPE_NAMES do if tn == type_name {
			p.type = ty
			found = true
		}
		if !found {
			return out[:], fmt.tprintf(
				"block.%s[%d] (%s): the type is \"double\", \"int\" or \"bool\", not \"%s\"", field, i, name, type_name,
			)
		}
		p.name = strings.clone(name)
		append(&out, p)
	}
	return out[:], ""
}

is_name :: proc(s: string) -> bool {
	if len(s) == 0 || (s[0] >= '0' && s[0] <= '9') do return false
	for ch in transmute([]u8)s {
		if !(ch == '_' || (ch | 0x20 >= 'a' && ch | 0x20 <= 'z') || (ch >= '0' && ch <= '9')) do return false
	}
	return true
}
