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

import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strconv"
import "core:strings"

// The OSDI device that runs a Lua block in ngspice and VACASK. One descriptor per pin count:
// vspice_lua_<inputs>_<outputs>, with the terminals in1 … inN, out1 … outM, ref. The instance
// parameters: file (the block's .lua), inputs (the descriptor's input count, which the file
// must still have: an instance's memory is laid out by it, and the simulator does not say
// which descriptor an instance is of), and p1 … p16: the block's parameters that the part
// sets, in the order of their names (true: 1).
//
// An output drives its pin to the block's value through 1 mΩ (a Norton source of G = 1000 S
// to ref): the value is what main computed from the inputs of the simulator's last iterate,
// so a block is no algebraic loop's link with a derivative (QSPICE's blocks are not either).

G_OUT :: 1e3

MAX_IN :: MAX_PINS
MAX_OUT :: MAX_PINS
NUM_DESCRIPTORS :: (MAX_IN + 1) * MAX_OUT

@(export, link_name = "OSDI_VERSION_MAJOR")
osdi_version_major: u32 = OSDI_VERSION_MAJOR
@(export, link_name = "OSDI_VERSION_MINOR")
osdi_version_minor: u32 = OSDI_VERSION_MINOR
@(export, link_name = "OSDI_NUM_DESCRIPTORS")
osdi_num_descriptors: u32 = NUM_DESCRIPTORS
@(export, link_name = "OSDI_DESCRIPTOR_SIZE")
osdi_descriptor_size: u32 = size_of(Osdi_Descriptor)
@(export, link_name = "osdi_log")
osdi_log: Osdi_Log_Proc
@(export, link_name = "OSDI_DESCRIPTORS")
osdi_descriptors: [NUM_DESCRIPTORS]Osdi_Descriptor

// What an instance holds before its arrays (their offsets: Layout).
Inst :: struct {
	mfactor:    f64,
	inputs:     f64,
	file:       cstring,
	p:          [MAX_PARAMS]f64,
	dir, lib:   cstring, // the folders' paths in hex (ngspice writes a text parameter in lower case)
	emb:        cstring, // the schematic's copies of its blocks' files (Vspice writes them), in hex
	given:      u32,
	collapsed:  [1]bool,
	bound_step: f64,
	block:      ^Block,
	failed:     bool,
	handle:     rawptr,
}

Model :: struct {
	given: u64,
}

// Where a descriptor's instance keeps its arrays, and its Jacobian's values (the same for all).
Layout :: struct {
	nin, nout, nodes, njac: int,
	node_mapping, jac_ptr, residual: u32, // offsets in the instance
	jac:      []f64,
	jac_rows: []int, // the entries' row and column nodes
	jac_cols: []int,
}

@(private = "file")
layouts: [NUM_DESCRIPTORS]Layout

// $mfactor, file, inputs, p1 … p16, dir, lib, emb
NUM_PARAMS :: 6 + MAX_PARAMS
@(private = "file")
PARAM_DIR :: 3 + MAX_PARAMS
@(private = "file")
PARAM_LIB :: 4 + MAX_PARAMS
@(private = "file")
PARAM_EMB :: 5 + MAX_PARAMS
@(private = "file")
param_names: [NUM_PARAMS][1]cstring
@(private = "file")
params_table: [NUM_PARAMS]Osdi_Param_Opvar

@(init)
descriptors_init :: proc "contextless" () {
	context = runtime.default_context()
	for k in 0 ..< NUM_PARAMS {
		name, desc: cstring
		flags := u32(OSDI_PARA_KIND_INST | OSDI_PARA_TY_REAL)
		switch k {
		case 0: name, desc = "$mfactor", "multiplier (ignored)"
		case 1: name, desc, flags = "file", "the block's Lua file", OSDI_PARA_KIND_INST | OSDI_PARA_TY_STR
		case 2: name, desc = "inputs", "the number of inputs (the descriptor's)"
		case PARAM_DIR:
			name, desc, flags = "dir", "the schematic's folder, in hex: the block's files",
				OSDI_PARA_KIND_INST | OSDI_PARA_TY_STR
		case PARAM_LIB:
			name, desc, flags = "lib", "the models folder, in hex: the block's files and modules",
				OSDI_PARA_KIND_INST | OSDI_PARA_TY_STR
		case PARAM_EMB:
			name, desc, flags = "emb", "the schematic's copies of the block's files, in hex",
				OSDI_PARA_KIND_INST | OSDI_PARA_TY_STR
		case: name, desc = fmt.caprintf("p%d", k - 2), "a parameter of the block (by name order)"
		}
		param_names[k][0] = name
		params_table[k] = {name = &param_names[k][0], description = desc, units = "", flags = flags}
	}
	for nout in 1 ..= MAX_OUT do for nin in 0 ..= MAX_IN {
		k := descriptor_index(nin, nout)
		ly := &layouts[k]
		ly.nin, ly.nout = nin, nout
		ly.nodes = nin + nout + 1
		ref := nin + nout
		// per output: (o,o) (o,ref) (ref,o); then (ref,ref)
		ly.njac = 3 * nout + 1
		ly.jac = make([]f64, ly.njac)
		ly.jac_rows = make([]int, ly.njac)
		ly.jac_cols = make([]int, ly.njac)
		entries := make([]Osdi_Jacobian_Entry, ly.njac)
		for o in 0 ..< nout {
			on := nin + o
			set :: proc(ly: ^Layout, e: []Osdi_Jacobian_Entry, j, r, c: int, v: f64) {
				ly.jac_rows[j], ly.jac_cols[j], ly.jac[j] = r, c, v
				e[j] = {
					nodes = {u32(r), u32(c)}, react_ptr_off = OSDI_NONE,
					flags = OSDI_JACOBIAN_ENTRY_RESIST | OSDI_JACOBIAN_ENTRY_REACT_CONST,
				}
			}
			set(ly, entries, 3 * o, on, on, G_OUT)
			set(ly, entries, 3 * o + 1, on, ref, -G_OUT)
			set(ly, entries, 3 * o + 2, ref, on, -G_OUT)
		}
		ly.jac_rows[ly.njac - 1], ly.jac_cols[ly.njac - 1], ly.jac[ly.njac - 1] = ref, ref, G_OUT * f64(nout)
		entries[ly.njac - 1] = {
			nodes = {u32(ref), u32(ref)}, react_ptr_off = OSDI_NONE,
			flags = OSDI_JACOBIAN_ENTRY_RESIST | OSDI_JACOBIAN_ENTRY_REACT_CONST,
		}
		// the instance: Inst, then node_mapping [nodes]u32, jac_ptr [njac]^f64, residual [nodes]f64
		off := align(size_of(Inst), 8)
		ly.node_mapping = u32(off)
		off = align(off + 4 * ly.nodes, 8)
		ly.jac_ptr = u32(off)
		off += 8 * ly.njac
		ly.residual = u32(off)
		off += 8 * ly.nodes
		nodes := make([]Osdi_Node, ly.nodes)
		for n in 0 ..< ly.nodes {
			name := fmt.caprintf("in%d", n + 1) if n < nin else fmt.caprintf("out%d", n - nin + 1) if n < ref else "ref"
			res := OSDI_NONE if n < nin else ly.residual + u32(8 * n) // the inputs draw no current
			nodes[n] = {
				name = name, units = "V", residual_units = "A", resist_residual_off = res,
				react_residual_off = OSDI_NONE, resist_limit_rhs_off = OSDI_NONE, react_limit_rhs_off = OSDI_NONE,
			}
		}
		inputs := make([]Osdi_Node_Pair, nin)
		for i in 0 ..< nin do inputs[i] = {u32(i), u32(ref)}
		natures := make([]Osdi_Nature_Ref, ly.nodes)
		osdi_descriptors[k] = Osdi_Descriptor {
			name                             = fmt.caprintf("vspice_lua_%d_%d", nin, nout),
			num_nodes                        = u32(ly.nodes),
			num_terminals                    = u32(ly.nodes),
			nodes                            = raw_data(nodes),
			num_jacobian_entries             = u32(ly.njac),
			jacobian_entries                 = raw_data(entries),
			collapsed_offset                 = u32(offset_of(Inst, collapsed)),
			num_params                       = len(params_table),
			num_instance_params              = len(params_table),
			param_opvar                      = &params_table[0],
			node_mapping_offset              = ly.node_mapping,
			jacobian_ptr_resist_offset       = ly.jac_ptr,
			state_idx_off                    = u32(offset_of(Inst, given)),
			bound_step_offset                = u32(offset_of(Inst, bound_step)),
			instance_size                    = u32(off),
			model_size                       = size_of(Model),
			access                           = dev_access,
			setup_model                      = dev_setup_model,
			setup_instance                   = dev_setup_instance,
			eval                             = dev_eval,
			load_noise                       = dev_load_noise,
			load_residual_resist             = dev_load_residual,
			load_residual_react              = dev_nothing_dst,
			load_limit_rhs_resist            = dev_nothing_dst,
			load_limit_rhs_react             = dev_nothing_dst,
			load_spice_rhs_dc                = dev_rhs_dc,
			load_spice_rhs_tran              = dev_rhs_tran,
			load_jacobian_resist             = dev_load_jacobian,
			load_jacobian_react              = dev_nothing_alpha,
			load_jacobian_tran               = dev_load_jacobian_tran,
			given_flag_model                 = dev_given_model,
			given_flag_instance              = dev_given_instance,
			num_resistive_jacobian_entries   = u32(ly.njac),
			write_jacobian_array_resist      = dev_write_jacobian,
			write_jacobian_array_react       = dev_nothing_dst,
			num_inputs                       = u32(nin),
			inputs                           = raw_data(inputs) if nin > 0 else nil,
			load_jacobian_with_offset_resist = dev_load_jacobian_offset,
			load_jacobian_with_offset_react  = dev_nothing_offset,
			unknown_nature                   = raw_data(natures),
			residual_nature                  = raw_data(natures),
			load_noise_params                = dev_load_noise_params,
			module_flags                     = OSDI_MODULEFLAG_ABSTIME,
		}
	}
}

descriptor_index :: proc "contextless" (nin, nout: int) -> int {return (nout - 1) * (MAX_IN + 1) + nin}

@(private = "file")
align :: proc "contextless" (n, a: int) -> int {return (n + a - 1) / a * a}

// The layout of an instance: its block's pin counts (dev_setup_instance checked them against
// the descriptor's), nil without a block.
@(private = "file")
inst_layout :: proc "contextless" (i: ^Inst) -> ^Layout {
	if i.block == nil do return nil
	return &layouts[descriptor_index(len(i.block.spec.inputs), len(i.block.spec.outputs))]
}

@(private = "file")
u32s :: proc "contextless" (i: ^Inst, off: u32) -> [^]u32 {return ([^]u32)(uintptr(i) + uintptr(off))}
@(private = "file")
f64s :: proc "contextless" (i: ^Inst, off: u32) -> [^]f64 {return ([^]f64)(uintptr(i) + uintptr(off))}
@(private = "file")
ptrs :: proc "contextless" (i: ^Inst, off: u32) -> [^]^f64 {return ([^]^f64)(uintptr(i) + uintptr(off))}

@(private = "file")
log_msg :: proc(handle: rawptr, msg: string, lvl: u32) {
	if osdi_log == nil {
		fmt.eprintln(msg)
		return
	}
	// the simulator owns the message (VACASK frees it, as OpenVAF's devices malloc theirs)
	cs := ([^]u8)(libc.malloc(c.size_t(len(msg) + 1)))
	if cs == nil do return
	copy(cs[:len(msg)], msg)
	cs[len(msg)] = 0
	osdi_log(handle, cstring(cs), lvl)
}

@(private = "file")
dev_access :: proc "c" (inst, model: rawptr, id, flags: u32) -> rawptr {
	i := (^Inst)(inst)
	if id >= NUM_PARAMS do return nil
	if flags & OSDI_ACCESS_FLAG_SET != 0 do i.given |= 1 << id
	switch id {
	case 0: return &i.mfactor
	case 1: return &i.file
	case 2: return &i.inputs
	case PARAM_DIR: return &i.dir
	case PARAM_LIB: return &i.lib
	case PARAM_EMB: return &i.emb
	}
	return &i.p[id - 3]
}

@(private = "file")
dev_given_model :: proc "c" (model: rawptr, id: u32) -> u32 {return 0}
@(private = "file")
dev_given_instance :: proc "c" (inst: rawptr, id: u32) -> u32 {return ((^Inst)(inst).given >> id) & 1}

@(private = "file")
dev_setup_model :: proc "c" (handle, model: rawptr, sim_params: ^Osdi_Sim_Paras, res: ^Osdi_Init_Info) {
	res^ = {}
}

// Opens the block (again: each setup starts it afresh, from setup()). The descriptor's pin
// counts are checked against the file's at the first eval (the simulator passes no
// descriptor here; num_terminals is the netlist's count).
@(private = "file")
dev_setup_instance :: proc "c" (
	handle, inst, model: rawptr, temperature: f64, num_terminals: u32, sim_params: ^Osdi_Sim_Paras,
	res: ^Osdi_Init_Info,
) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	res^ = {}
	i := (^Inst)(inst)
	i.handle = handle
	if i.given & 1 == 0 do i.mfactor = 1
	if i.block != nil {
		block_close(i.block)
		free(i.block)
		i.block = nil
	}
	i.failed = false
	i.bound_step = max(f64)
	file := string(i.file) if i.file != nil else ""
	if len(file) == 0 {
		fail(i, "a Lua block needs file=\"<its .lua file>\"")
		return
	}
	// a name alone: in the lua folder beside the plugin's (Vspice's state folder: plugins/ and
	// lua/). ngspice writes a string parameter in lower case, so Vspice puts no path there.
	if strings.index_any(file, "/\\") < 0 do file = tcat(scripts_dir(), "/", file)
	text, err := os.read_entire_file(file, context.allocator)
	if err != nil {
		fail(i, fmt.tprintf("cannot read the Lua block %s", file))
		return
	}
	defer delete(text)
	b := new(Block)
	b.sb.print = proc(sb: ^Sandbox, msg: string) {
		i := (^Inst)(sb.user)
		log_msg(i.handle, fmt.tprintf("%s: %s\n", base(i.block.name if i.block != nil else ""), msg), OSDI_LOG_LVL_INFO)
	}
	b.sb.user = i
	b.sb.dir = unhex(i.dir)
	b.sb.lib = unhex(i.lib)
	b.sb.emb = unhex(i.emb)
	b.sb.full = trusted(string(text))
	given: [MAX_PARAMS]bool
	for k in 0 ..< MAX_PARAMS do given[k] = i.given & (1 << u32(k + 3)) != 0
	if e := block_open(b, string(text), base(file), i.p[:], given[:]); len(e) > 0 {
		free(b)
		fail(i, e)
		return
	}
	if i.given & 4 == 0 || int(i.inputs) != len(b.spec.inputs) ||
			len(b.spec.inputs) + len(b.spec.outputs) + 1 != int(num_terminals) {
		fail(i, fmt.tprintf(
			"%s has %d inputs and %d outputs, and the netlist gives it %d pins (with ref) and inputs=%g: simulate " +
			"again (Vspice writes the netlist anew)",
			base(file), len(b.spec.inputs), len(b.spec.outputs), num_terminals, i.inputs,
		))
		block_close(b)
		free(b)
		return
	}
	i.block = b
}

// A hex parameter's text ("" when not given or not hex).
@(private = "file")
unhex :: proc(h: cstring) -> string {
	s := string(h) if h != nil else ""
	if len(s) % 2 != 0 do return ""
	out := make([]u8, len(s) / 2, context.temp_allocator)
	for k in 0 ..< len(out) {
		v, ok := strconv.parse_uint(s[2 * k:2 * k + 2], 16)
		if !ok do return ""
		out[k] = u8(v)
	}
	return string(out)
}

// Whether Vspice trusts a block's text with all of Lua: its hash is in lua/trusted (Vspice
// writes it: the user's own blocks, with settings.edn :simulation :lua-full-access). A netlist
// cannot ask for it.
@(private = "file")
trusted :: proc(text: string) -> bool {
	data, err := os.read_entire_file(tcat(scripts_dir(), "/trusted"), context.temp_allocator)
	if err != nil do return false
	h := fmt.tprintf("%016x", hash.fnv64a(transmute([]u8)text))
	rest := string(data)
	for l in strings.split_lines_iterator(&rest) do if strings.trim_space(l) == h do return true
	return false
}

// The folder of the blocks' files: lua/ beside the folder this library is in.
@(private = "file")
scripts_dir :: proc() -> string {
	lib := library_file(rawptr(dev_setup_instance))
	if len(lib) == 0 do return "lua"
	k := max(strings.last_index_byte(lib, '/'), strings.last_index_byte(lib, '\\'))
	dir := lib[:k] if k > 0 else "."
	k = max(strings.last_index_byte(dir, '/'), strings.last_index_byte(dir, '\\'))
	return tcat(dir[:k] if k > 0 else ".", "/lua")
}

@(private = "file")
base :: proc(path: string) -> string {
	k := max(strings.last_index_byte(path, '/'), strings.last_index_byte(path, '\\'))
	return path[k + 1:]
}

@(private = "file")
fail :: proc(i: ^Inst, msg: string) {
	i.failed = true
	log_msg(i.handle, tcat("Lua block: ", msg, "\n"), OSDI_LOG_LVL_FATAL)
}

tcat :: proc(s: ..string) -> string {return strings.concatenate(s, context.temp_allocator)}

@(private = "file")
dev_eval :: proc "c" (handle, inst, model: rawptr, info: ^Osdi_Sim_Info) -> u32 {
	i := (^Inst)(inst)
	i.handle = handle // the simulator's handle lives only during the call (setup's too)
	if i.failed || i.block == nil do return OSDI_EVAL_RET_FLAG_FATAL
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	ly := inst_layout(i)
	m := u32s(i, ly.node_mapping)
	v :: proc "contextless" (info: ^Osdi_Sim_Info, m: [^]u32, n: int) -> f64 {return info.prev_solve[m[n]]}
	ref := ly.nin + ly.nout
	vref := v(info, m, ref)
	vin: [MAX_IN]f64
	for k in 0 ..< ly.nin do vin[k] = v(info, m, k) - vref
	if e := block_step(i.block, info.abstime, vin[:ly.nin]); len(e) > 0 {
		fail(i, e)
		return OSDI_EVAL_RET_FLAG_FATAL
	}
	r := f64s(i, ly.residual)
	sum := 0.0
	for o in 0 ..< ly.nout {
		cur := G_OUT * (v(info, m, ly.nin + o) - vref - i.block.outs[o])
		r[ly.nin + o] = cur
		sum += cur
	}
	r[ref] = -sum
	i.bound_step = i.block.max_step if i.block.max_step < max(f64) else max(f64)
	return 0
}

@(private = "file")
dev_load_residual :: proc "c" (inst, model: rawptr, dst: [^]f64) {
	i := (^Inst)(inst)
	ly := inst_layout(i)
	if ly == nil do return
	m := u32s(i, ly.node_mapping)
	r := f64s(i, ly.residual)
	for n in ly.nin ..< ly.nodes do dst[m[n]] += r[n]
}

// SPICE's right-hand side: J·x − f at the last iterate.
@(private = "file")
rhs :: proc "contextless" (i: ^Inst, dst, prev: [^]f64) {
	ly := inst_layout(i)
	if ly == nil do return
	m := u32s(i, ly.node_mapping)
	r := f64s(i, ly.residual)
	for n in ly.nin ..< ly.nodes do dst[m[n]] -= r[n]
	for j in 0 ..< ly.njac do dst[m[ly.jac_rows[j]]] += ly.jac[j] * prev[m[ly.jac_cols[j]]]
}

@(private = "file")
dev_rhs_dc :: proc "c" (inst, model: rawptr, dst, prev: [^]f64) {rhs((^Inst)(inst), dst, prev)}
@(private = "file")
dev_rhs_tran :: proc "c" (inst, model: rawptr, dst, prev: [^]f64, alpha: f64) {rhs((^Inst)(inst), dst, prev)}

@(private = "file")
dev_load_jacobian :: proc "c" (inst, model: rawptr) {
	i := (^Inst)(inst)
	ly := inst_layout(i)
	if ly == nil do return
	p := ptrs(i, ly.jac_ptr)
	for j in 0 ..< ly.njac do p[j]^ += ly.jac[j]
}

@(private = "file")
dev_load_jacobian_tran :: proc "c" (inst, model: rawptr, alpha: f64) {dev_load_jacobian(inst, model)}

@(private = "file")
dev_load_jacobian_offset :: proc "c" (inst, model: rawptr, offset: c.size_t) {
	i := (^Inst)(inst)
	ly := inst_layout(i)
	if ly == nil do return
	p := ptrs(i, ly.jac_ptr)
	for j in 0 ..< ly.njac do ([^]f64)(p[j])[offset] += ly.jac[j]
}

@(private = "file")
dev_write_jacobian :: proc "c" (inst, model: rawptr, dst: [^]f64) {
	i := (^Inst)(inst)
	ly := inst_layout(i)
	if ly == nil do return
	for j in 0 ..< ly.njac do dst[j] = ly.jac[j]
}

@(private = "file")
dev_nothing_dst :: proc "c" (inst, model: rawptr, dst: [^]f64) {}
@(private = "file")
dev_nothing_alpha :: proc "c" (inst, model: rawptr, alpha: f64) {}
@(private = "file")
dev_nothing_offset :: proc "c" (inst, model: rawptr, offset: c.size_t) {}
@(private = "file")
dev_load_noise :: proc "c" (inst, model: rawptr, freq: f64, noise_dens: [^]f64) {}
@(private = "file")
dev_load_noise_params :: proc "c" (inst, model: rawptr, power, exponent: [^]f64) {}
