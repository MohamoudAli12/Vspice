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

// OSDI, the interface through which ngspice and VACASK load compiled devices (OpenVAF's
// output, and Vspice's own plugins). Version 0.5: ngspice reads 0.4 and later, VACASK 0.4 and
// 0.5. The layout is the C header's, field for field.

OSDI_VERSION_MAJOR :: 0
OSDI_VERSION_MINOR :: 5

OSDI_NONE :: max(u32) // an offset or index that is not there

// param_opvar flags
OSDI_PARA_TY_REAL :: 0
OSDI_PARA_TY_INT :: 1
OSDI_PARA_TY_STR :: 2
OSDI_PARA_KIND_MODEL :: 0 << 30
OSDI_PARA_KIND_INST :: 1 << 30
OSDI_PARA_KIND_OPVAR :: 2 << 30

OSDI_ACCESS_FLAG_SET :: 1
OSDI_ACCESS_FLAG_INSTANCE :: 4

OSDI_JACOBIAN_ENTRY_RESIST_CONST :: 1
OSDI_JACOBIAN_ENTRY_REACT_CONST :: 2
OSDI_JACOBIAN_ENTRY_RESIST :: 4
OSDI_JACOBIAN_ENTRY_REACT :: 8

// Osdi_Sim_Info flags
OSDI_CALC_RESIST_RESIDUAL :: 1
OSDI_CALC_RESIST_JACOBIAN :: 4
OSDI_ANALYSIS_DC :: 2048
OSDI_ANALYSIS_AC :: 4096
OSDI_ANALYSIS_TRAN :: 8192

OSDI_EVAL_RET_FLAG_FATAL :: 2
OSDI_EVAL_RET_FLAG_STOP :: 8

OSDI_LOG_LVL_DISPLAY :: 1
OSDI_LOG_LVL_INFO :: 2
OSDI_LOG_LVL_WARN :: 3
OSDI_LOG_LVL_ERR :: 4
OSDI_LOG_LVL_FATAL :: 5

OSDI_MODULEFLAG_ABSTIME :: 1

Osdi_Node :: struct {
	name, units, residual_units: cstring,
	resist_residual_off, react_residual_off, resist_limit_rhs_off, react_limit_rhs_off: u32,
	is_flow: bool,
}

Osdi_Node_Pair :: struct {
	node_1, node_2: u32,
}

Osdi_Jacobian_Entry :: struct {
	nodes:         Osdi_Node_Pair,
	react_ptr_off: u32,
	flags:         u32,
}

Osdi_Param_Opvar :: struct {
	name:        [^]cstring, // the name, then its aliases
	num_alias:   u32,
	description: cstring,
	units:       cstring,
	flags:       u32,
	len:         u32, // 0: a scalar
}

Osdi_Nature_Ref :: struct {
	ref_type, index: u32,
}

Osdi_Sim_Paras :: struct {
	names:     [^]cstring,
	vals:      [^]f64,
	names_str: [^]cstring,
	vals_str:  [^]cstring,
}

Osdi_Sim_Info :: struct {
	paras:      Osdi_Sim_Paras,
	abstime:    f64,
	prev_solve: [^]f64,
	prev_state: [^]f64,
	next_state: [^]f64,
	flags:      u32,
}

Osdi_Init_Error :: struct {
	code:         u32,
	parameter_id: u32,
}

Osdi_Init_Info :: struct {
	flags:      u32,
	num_errors: u32,
	errors:     [^]Osdi_Init_Error,
}

Osdi_Descriptor :: struct {
	name:                             cstring,
	num_nodes, num_terminals:         u32,
	nodes:                            [^]Osdi_Node,
	num_jacobian_entries:             u32,
	jacobian_entries:                 [^]Osdi_Jacobian_Entry,
	num_collapsible:                  u32,
	collapsible:                      [^]Osdi_Node_Pair,
	collapsed_offset:                 u32,
	noise_sources:                    rawptr,
	num_noise_src:                    u32,
	num_params:                       u32,
	num_instance_params:              u32,
	num_opvars:                       u32,
	param_opvar:                      [^]Osdi_Param_Opvar,
	node_mapping_offset:              u32,
	jacobian_ptr_resist_offset:       u32,
	num_states, state_idx_off:        u32,
	bound_step_offset:                u32,
	instance_size, model_size:        u32,
	access:                           proc "c" (inst, model: rawptr, id, flags: u32) -> rawptr,
	setup_model:                      proc "c" (
		handle, model: rawptr, sim_params: ^Osdi_Sim_Paras, res: ^Osdi_Init_Info,
	),
	setup_instance:                   proc "c" (
		handle, inst, model: rawptr, temperature: f64, num_terminals: u32, sim_params: ^Osdi_Sim_Paras,
		res: ^Osdi_Init_Info,
	),
	eval:                             proc "c" (handle, inst, model: rawptr, info: ^Osdi_Sim_Info) -> u32,
	load_noise:                       proc "c" (inst, model: rawptr, freq: f64, noise_dens: [^]f64),
	load_residual_resist:             proc "c" (inst, model: rawptr, dst: [^]f64),
	load_residual_react:              proc "c" (inst, model: rawptr, dst: [^]f64),
	load_limit_rhs_resist:            proc "c" (inst, model: rawptr, dst: [^]f64),
	load_limit_rhs_react:             proc "c" (inst, model: rawptr, dst: [^]f64),
	load_spice_rhs_dc:                proc "c" (inst, model: rawptr, dst, prev_solve: [^]f64),
	load_spice_rhs_tran:              proc "c" (inst, model: rawptr, dst, prev_solve: [^]f64, alpha: f64),
	load_jacobian_resist:             proc "c" (inst, model: rawptr),
	load_jacobian_react:              proc "c" (inst, model: rawptr, alpha: f64),
	load_jacobian_tran:               proc "c" (inst, model: rawptr, alpha: f64),
	given_flag_model:                 proc "c" (model: rawptr, id: u32) -> u32,
	given_flag_instance:              proc "c" (inst: rawptr, id: u32) -> u32,
	num_resistive_jacobian_entries:   u32,
	num_reactive_jacobian_entries:    u32,
	write_jacobian_array_resist:      proc "c" (inst, model: rawptr, dst: [^]f64),
	write_jacobian_array_react:       proc "c" (inst, model: rawptr, dst: [^]f64),
	num_inputs:                       u32,
	inputs:                           [^]Osdi_Node_Pair,
	load_jacobian_with_offset_resist: proc "c" (inst, model: rawptr, offset: c.size_t),
	load_jacobian_with_offset_react:  proc "c" (inst, model: rawptr, offset: c.size_t),
	unknown_nature:                   [^]Osdi_Nature_Ref,
	residual_nature:                  [^]Osdi_Nature_Ref,
	noise_source_type:                [^]u32,
	load_noise_params:                proc "c" (inst, model: rawptr, power, exponent: [^]f64),
	module_flags:                     u32,
	absdelay_count:                   u32,
	absdelays:                        rawptr,
}
#assert(size_of(Osdi_Descriptor) == 360 || size_of(rawptr) != 8)

// The simulator's logger: it sets osdi_log (a library's exported variable) before it uses the
// library.
Osdi_Log_Proc :: #type proc "c" (handle: rawptr, msg: cstring, lvl: u32)
