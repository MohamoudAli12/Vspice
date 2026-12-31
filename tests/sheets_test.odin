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

package vspice_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import C "../src"

// Schematics as blocks of others (sheets.odin): ports, and the paths kept in a file.

@(test)
port_labels :: proc(t: ^testing.T) {
	setup()
	s, err := C.sch_from_edn(`{:vspice-schematic 1 :flags [{:name "a" :at [0 0] :port :in} {:name "b" :at [16 0]}
		{:name "A" :at [32 0] :port :in} {:name "q" :at [48 0] :port :out} {:name "0" :at [64 0] :port :in}]}`)
	testing.expect_value(t, err, "")
	// (one of a name; ground is none)
	ports := C.sheet_ports(&s)
	testing.expect_value(t, len(ports), 2)
	testing.expect_value(t, ports[0].kind, C.Port_Kind.In)
	testing.expect_value(t, ports[1].name, "q")
	again, _ := C.sch_from_edn(C.sch_to_edn(&s))
	testing.expect_value(t, again.flags[3].port, C.Port_Kind.Out)
	testing.expect_value(t, again.flags[1].port, C.Port_Kind.None)
	// copies (undo, a move, the clipboard) keep them
	full := C.sch_copy_full(&s)
	testing.expect_value(t, full.flags[3].port, C.Port_Kind.Out)
}

@(test)
port_ltspice :: proc(t: ^testing.T) {
	setup()
	s, _, err := C.asc_import(transmute([]u8)string(
		"Version 4\nSHEET 1 880 680\nFLAG 0 0 in\nIOPIN 0 0 In\nFLAG 64 0 out\nIOPIN 64 0 Out\nFLAG 96 0 x\n",
	))
	testing.expect_value(t, err, "")
	testing.expect_value(t, s.flags[0].port, C.Port_Kind.In)
	testing.expect_value(t, s.flags[1].port, C.Port_Kind.Out)
	testing.expect_value(t, s.flags[2].port, C.Port_Kind.None)
}

@(test)
sheet_paths_saved :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows do root :: "C:/w"
	else do root :: "/w"
	testing.expect_value(t, C.sheet_ref_saved(root + "/p/amp.edn", root + "/p"), "amp.edn")
	testing.expect_value(t, C.sheet_ref_saved(root + "/p/sub/amp.edn", root + "/p/"), "sub/amp.edn")
	testing.expect_value(t, C.sheet_ref_saved(root + "/other/amp.edn", root + "/p"), "amp.edn")
	testing.expect_value(t, C.sheet_ref_saved(root + "/pq/amp.edn", root + "/p"), "amp.edn")
	testing.expect_value(t, C.sheet_ref_saved("sub/amp.edn", root + "/p"), "sub/amp.edn")
}

// The names a current in a block has on each simulator.
@(test)
block_vectors :: proc(t: ^testing.T) {
	setup()
	path := []string{"x1", "x2"}
	testing.expect_value(t, C.block_vector_names(path, "i(@r1[i])")[0], "i(@r.x1.x2.r1[i])")
	testing.expect_value(t, C.block_vector_names(path, "I(R1)")[1], "I(x1:x2:R1)")
	testing.expect_value(t, C.block_vector_names(path, "ID(M1)")[1], "ID(x1:x2:M1)")
	testing.expect_value(t, C.block_vector_names(path, "vsns_r1_a:flow(br)")[1], "x1:x2:vsns_r1_a:flow(br)")
	testing.expect_value(t, C.block_vector_names(path, "V1#branch")[2], "V:x1:x2:1#branch")
}

// ngspice: an argument that names a parameter the subcircuit has too is the one outside.
@(test)
block_arguments_outside :: proc(t: ^testing.T) {
	setup()
	text := "* t\n.param Rf=5k\nX1 a s zz={Rf}\nX2 a s Rf={Rf}\nX3 a s zz={Rg}\n" +
		".subckt s p params: Rf=1k zz=2k\nR1 p 0 {zz}\n.ends"
	testing.expect_value(t, C.x_args_outside(text), "* t\n.param Rf=5k\n.param arg1_zz={Rf}\nX1 a s zz={arg1_zz}\n" +
		"X2 a s Rf={Rf}\nX3 a s zz={Rg}\n.subckt s p params: Rf=1k zz=2k\nR1 p 0 {zz}\n.ends")
	plain := "* t\nX1 a s zz={Rg}\n.subckt s p params: zz=2k\nR1 p 0 {zz}\n.ends"
	testing.expect_value(t, C.x_args_outside(plain), plain)
}

// Xyce: a block's own .param of a name that the circuit has too is renamed in the block.
@(test)
block_params_shadowing :: proc(t: ^testing.T) {
	setup()
	text := "* t\n.param rb=1k\nR2 a 0 {rb}\n.subckt s p params: G=2k\n.param rb={G} K1={rb}\nR1 p 0 {K1}\n.ends"
	names := C.shadowing_params(text)
	testing.expect_value(t, len(names), 1)
	testing.expect_value(t, C.reserved_params_renamed(text, nil, nil, names), "* t\n.param rb=1k\nR2 a 0 {rb}\n" +
		".subckt s p params: G=2k\n.param rb_={G} K1={rb_}\nR1 p 0 {K1}\n.ends")
}

// Which ports have no pin, and which pins no port.
@(test)
block_pins_differ :: proc(t: ^testing.T) {
	setup()
	sym := C.Symbol{pins = {{name = "outp"}, {name = "b"}, {name = "old"}}}
	missing, left := C.sheet_pins_differ({"OUT+", "B", "en"}, &sym)
	testing.expect_value(t, len(missing), 1)
	testing.expect_value(t, len(left), 1)
	if len(missing) == 1 && len(left) == 1 {
		testing.expect_value(t, missing[0], "en")
		testing.expect_value(t, left[0], "old")
	}
}

// A netlist depends on what it is given: a block open in the editor is as it is there only for who asks
// the editor (Sch_Base.open), and the settings can be others than the user's (Netlist_Options).
@(test)
netlist_of_what_it_is_given :: proc(t: ^testing.T) {
	setup()
	ng := C.simulator_def("ngspice")
	block, _ := C.sch_from_edn(`{:vspice-schematic 1 :flags [{:name "in" :at [16 16] :port :in} {:name "0" :at [16 96]}]
		:components [{:symbol "res" :ref "R1" :value "1k" :at [0 0]}]}`)
	dir, _ := os.make_directory_temp("", "vspice-base-*", context.temp_allocator)
	defer os.remove_all(dir)
	path := C.path_join(dir, "given.edn")
	testing.expect(t, C.write_text(path, C.sch_to_edn(&block)))
	path = C.abs_path(path) // as a tab has it (macOS: the temporary folder is behind a symbolic link)
	_, _, made := C.sheet_symbol(&block, ng, path)
	m, _ := C.edn_parse(C.symbol_to_edn(&made), context.temp_allocator)
	sym, sok := C.symbol_from_edn(m, "test", "test")
	testing.expect(t, sok)
	C.symbol_add(sym)
	s, err := C.sch_from_edn(fmt.tprintf(`{{:vspice-schematic 1 :flags [{{:name "0" :at [0 0]}}]
		:components [{{:symbol "%s" :ref "X1" :value "given" :at [0 0]}}]}}`, sym.name))
	testing.expect_value(t, err, "")

	// the same schematic in a tab, changed there and not saved
	docs, cur := C.app.docs, C.app.cur
	defer C.app.docs, C.app.cur = docs, cur
	C.app.docs = {}
	d := C.doc_new()
	append(&C.app.docs, d)
	d.path, d.sch = path, C.sch_copy_full(&block)
	C.set_str(&d.sch.comps[0].value, "2k")
	files := C.netlist_build(&s, ng, "x", {dir = dir})
	testing.expectf(t, strings.contains(files.text, " 1k"), "from the file: %s %v", files.text, files.errors)
	editor := C.netlist_build(&s, ng, "x", C.editor_base(C.path_join(dir, "top.edn")))
	testing.expectf(t, strings.contains(editor.text, " 2k"), "from the tab: %s", editor.text)

	o := C.netlist_options()
	o.extra_lines = {"* one more line"}
	more := C.netlist_build(&s, ng, "x", {dir = dir}, options = o)
	testing.expect(t, strings.contains(more.text, "\n* one more line\n"))
	testing.expect(t, !strings.contains(files.text, "one more line"))
}
