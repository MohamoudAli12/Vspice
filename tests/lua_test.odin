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

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import C "../src"
import "../src/lua_plugin/lualex"

// Lua blocks: what Vspice reads of a block's text, the fields of a new block, and the
// boilerplate it writes (which the plugin must find good: the check runs it).

@(test)
lua_ngspice_version :: proc(t: ^testing.T) {
	testing.expect(
		t, strings.contains(C.lua_ngspice_too_old("ngspice-42"), "need ngspice 44 or later; this one is ngspice-42"),
	)
	testing.expect(t, strings.contains(C.lua_ngspice_too_old("ngspice-43"), "ngspice-43"))
	for v in ([]string{"ngspice-44", "ngspice-47", "ngspice-100", "", "vacask 0.3.4", "ngspice-"}) {
		testing.expectf(t, C.lua_ngspice_too_old(v) == "", "%q", v)
	}
}

@(test)
lua_text_known :: proc(t: ^testing.T) {
	testing.expect(t, C.lua_text("block = { outputs = { {\"y\"} } }\nfunction main(t, inp, out, state, params) end\n"))
	testing.expect(t, C.lua_text("block={}\nfunction main() end"))
	testing.expect(t, !C.lua_text("function main() end"), "no block table")
	testing.expect(
		t, C.lua_text("block = { outputs = { {\"y\"} } }\nfunction mian() end\n"),
		"a block without main (here a typo) is a block, for the check to name what it lacks",
	)
	testing.expect(t, !C.lua_text(".subckt block 1 2\nR1 1 2 1k\n.ends\n"), "SPICE")
	testing.expect(t, !C.lua_text("module m(a); endmodule"), "Verilog-A")
}

@(test)
lua_new_fields :: proc(t: ^testing.T) {
	pins, err := C.lua_parse_pins("inp en:bool n:int", "inputs")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(pins), 3)
	if len(pins) == 3 {
		testing.expect_value(t, pins[0].type, "double")
		testing.expect_value(t, pins[1].name, "en")
		testing.expect_value(t, pins[1].type, "bool")
		testing.expect_value(t, pins[2].type, "int")
	}
	_, e3 := C.lua_parse_pins("1x", "outputs")
	testing.expect(t, strings.contains(e3, "1x is no name"), e3)
	params, e4 := C.lua_parse_params("gain=2 on=true f=1k")
	testing.expect_value(t, e4, "")
	testing.expect_value(t, len(params), 3)
	if len(params) == 3 do testing.expect_value(t, params[2][1], "1000") // as Lua writes it
	_, e5 := C.lua_parse_params("mode=fast")
	testing.expect(t, strings.contains(e5, "a number or true/false"), e5)
}

@(test)
lua_boilerplate_checks :: proc(t: ^testing.T) {
	setup()
	if _, perr := C.lua_plugin(); len(perr) > 0 {
		log.infof("skipped: %s", perr)
		return
	}
	cases := [?]struct {
		ins, outs, params: string,
	}{
		{"inp", "out", ""}, {"inp", "out", "gain=2"}, {"a b:bool", "y:bool n:int z", "k=1 on=false"},
		{"", "q:bool", "half=1m"},
	}
	for c in cases {
		ins, _ := C.lua_parse_pins(c.ins, "inputs")
		outs, _ := C.lua_parse_pins(c.outs, "outputs")
		params, _ := C.lua_parse_params(c.params)
		text := C.lua_boilerplate("blk", ins, outs, params)
		testing.expect(t, C.lua_text(text), "the boilerplate is known as a block")
		ch := C.lua_check(text, "blk.lua")
		testing.expectf(t, ch.err == "", "%v / %v / %v: %s", c.ins, c.outs, c.params, ch.err)
		testing.expect_value(t, len(ch.inputs), len(ins))
		testing.expect_value(t, len(ch.outputs), len(outs))
		testing.expect_value(t, len(ch.params), len(params))
	}
	// what a new block is given wrong, the check of the block made of it says
	bad := [?]struct {
		ins, outs, params, want: string,
	} {
		{"a:float", "y", "", "\"double\", \"int\" or \"bool\", not \"float\""},
		{"a", "", "", "a block needs an output"},
		{"a", "a", "", "two pins are named a"},
		{"a", "y", "a=1", "not a pin's name"},
	}
	for c in bad {
		params, _ := C.lua_parse_params(c.params)
		ins, _ := C.lua_parse_pins(c.ins, "inputs")
		outs, _ := C.lua_parse_pins(c.outs, "outputs")
		ch := C.lua_check(C.lua_boilerplate("blk", ins, outs, params), "blk.lua")
		testing.expectf(
			t, strings.contains(ch.err, c.want), "%v / %v / %v: wanted %q, got %q", c.ins, c.outs, c.params, c.want,
			ch.err,
		)
	}
}

@(test)
lua_check_refuses :: proc(t: ^testing.T) {
	setup()
	if _, perr := C.lua_plugin(); len(perr) > 0 {
		log.infof("skipped: %s", perr)
		return
	}
	refused := [?]struct {
		text, want: string,
	} {
		{
			"block = { outputs = { {\"y\"} } }\nfunction main(t, i, o)\n  io.popen(\"ls\")\nend\n",
			"line 3: io.popen is not available",
		},
		{
			"block = { outputs = { {\"y\"} } }\nfunction main(t, i, o)\n  o.y = string.dump(main)\nend\n",
			"dump is not available",
		},
		{
			"block = { outputs = { {\"y\"} } }\nlocal f = load\nfunction main(t, i, o) o.y = 1 end\n",
			"load is not available",
		},
		{
			"block = { outputs = { {\"y\"} } }\nfunction main(t, i, o)\n  local n = 0\n" +
			"  while true do n = n + 1 end\nend\n",
			"too many instructions",
		},
		{
			"block = { outputs = { {\"y\"} } }\nfunction main(t, i, o)\n  local x = string.rep(\"x\", 100000000)\n" +
			"end\n",
			"not enough memory",
		},
		{
			"block = { outputs = { {\"y\", \"float\"} } }\nfunction main(t, i, o) end\n",
			"\"double\", \"int\" or \"bool\"",
		},
		{"block = { inputs = { {\"a\"} } }\nfunction main(t, i, o) end\n", "a block needs an output"},
		{
			"block = { outputs = { {\"y\"} } }\nfunction main(t, i, o) o.y = \"high\" end\n",
			"a number or a boolean is needed",
		},
		{"block = { outputs = { {\"y\"} } }\n", "no function main"},
	}
	for r in refused {
		ch := C.lua_check(r.text, "bad.lua")
		testing.expectf(t, strings.contains(ch.err, r.want), "wanted %q, got %q", r.want, ch.err)
	}
	// a field named as a forbidden name is fine (state.load), and so are strings and comments
	ok := C.lua_check(
		"-- os.exit()\nblock = { outputs = { {\"y\"} } }\nfunction main(t, i, o, state)\n  state.load = \"io\"\n" +
		"  o.y = 1\nend\n",
		"ok.lua",
	)
	testing.expect_value(t, ok.err, "")
	// the clock is there; a data file the check does not have (beside the schematic) is a note
	clock := C.lua_check(
		"block = { outputs = { {\"y\"} } }\nfunction main(t, i, o) o.y = os.clock() + os.time() * 0 + " +
		"#os.date(\"%Y\") * 0 end\n",
		"clock.lua",
	)
	testing.expect_value(t, clock.err, "")
	data := C.lua_check(
		"block = { outputs = { {\"y\"} } }\nfunction setup(s)\n  for l in io.lines(\"no_such_data.csv\") do end\n" +
		"end\nfunction main(t, i, o) o.y = 1 end\n",
		"data.lua",
	)
	testing.expect_value(t, data.err, "")
	testing.expect_value(t, len(data.outputs), 1)
	testing.expect(t, strings.contains(data.note, "no_such_data.csv"), data.note)
	// opened for writing: refused
	w := C.lua_check(
		"block = { outputs = { {\"y\"} } }\nfunction setup(s)\n  io.open(\"x.csv\", \"w\")\nend\n" +
		"function main(t, i, o) o.y = 1 end\n",
		"w.lua",
	)
	testing.expect(t, strings.contains(w.err, "reading only"), w.err)
}

@(test)
lua_module_changed :: proc(t: ^testing.T) {
	setup()
	if _, perr := C.lua_plugin(); len(perr) > 0 {
		log.infof("skipped: %s", perr)
		return
	}
	dir := C.user_models_dir()
	os.make_directory_all(dir)
	mod := C.path_join(dir, "unit_mod.lua")
	defer os.remove(mod)
	block := "local m = require(\"unit_mod\")\nblock = { outputs = { {\"y\"} } }\n" +
		"function main(t, i, o) o.y = m.k end\n"
	_ = os.write_entire_file(mod, transmute([]u8)string("return { k = 1 }\n"))
	testing.expect_value(t, C.lua_check(block, "uses.lua").err, "")
	// the module changed (broken): the same block checked again, and the module's error shown
	_ = os.write_entire_file(mod, transmute([]u8)string("return { k = \n"))
	bad := C.lua_check(block, "uses.lua")
	testing.expect(t, strings.contains(bad.err, "unit_mod.lua"), bad.err)
	// what a block names: modules and files, by strings
	mods, files := C.lua_refs(
		"local a = require \"util.interp\"\nfor l in io.lines(\"curve.csv\") do end\n" +
		"local f = io.open('data/x.txt')\nmy_require(\"no\")\nlocal g = io.open(\"log.txt\", \"w\")\n" +
		"local h = io.open(\"in.txt\", \"r\")\n",
	)
	testing.expect_value(t, len(mods), 1)
	if len(mods) == 1 do testing.expect_value(t, mods[0], "util/interp.lua")
	testing.expect_value(t, len(files), 3) // curve.csv, data/x.txt, in.txt: not log.txt, written
	for f in files do testing.expect(t, f != "log.txt", "a file written is no file read")
}

// The code of a Lua text: comments and strings' contents blanked, the same length and lines.
@(test)
lua_code_masked :: proc(t: ^testing.T) {
	src := "x = \"a{b\" -- c{\ny = [[\n{]] --[==[ z\n]==] w = 'q}'\n"
	code := lualex.code(src, context.temp_allocator)
	testing.expect_value(t, len(code), len(src))
	testing.expect_value(t, strings.count(code, "\n"), strings.count(src, "\n"))
	testing.expect_value(t, strings.count(code, "{"), 0)
	testing.expect_value(t, strings.count(code, "}"), 0)
	testing.expect(t, strings.contains(code, "w = '  '"), code)
	// "\z" skips the newline after it: the string goes on
	z := lualex.code("s = \"a\\z\n  b{\" x = {}", context.temp_allocator)
	testing.expect(t, strings.count(z, "{") == 1 && strings.contains(z, "x = {}"), z)
}

// Pins drawn on a block's symbol go into its block table: added at the ends of its lists (a
// list added when it has none), renamed with their uses, deleted, moved with their types;
// nothing found in comments or strings.
@(test)
lua_pins_set :: proc(t: ^testing.T) {
	W :: C.Lua_Pin_Want
	keep_io := []W{{"inp", "inp"}}
	cases := [?]struct {
		text:          string,
		inputs, outputs: []W,
		want:          string,
	} {
		// added: the template's form
		{
			"block = {\n  inputs  = { {\"inp\", \"double\"} },\n  outputs = { {\"out\", \"double\"} },\n}",
			{{"inp", "inp"}, {"a", ""}}, {{"out", "out"}, {"q", ""}},
			"block = {\n  inputs  = { {\"inp\", \"double\"}, {\"a\", \"double\"} },\n" +
			"  outputs = { {\"out\", \"double\"}, {\"q\", \"double\"} },\n}",
		},
		// added: an empty list, a trailing comma, a plain name
		{
			"block={inputs={}, outputs={\"out\",}}", {{"a", ""}}, {{"out", "out"}, {"q", ""}},
			"block={inputs={ {\"a\", \"double\"} }, outputs={\"out\", {\"q\", \"double\"}}}",
		},
		// added: no inputs list; a comment and a string that look like one
		{
			"-- block = { inputs = {} }\ns = \"inputs = {\"\nblock = { outputs = { \"out\" } }", {{"a", ""}},
			{{"out", "out"}},
			"-- block = { inputs = {} }\ns = \"inputs = {\"\nblock = {\n" +
			"  inputs = { {\"a\", \"double\"} }, outputs = { \"out\" } }",
		},
		// a nested params table: the block's own inputs only
		{
			"block = { params = { inputs = {} }, inputs = { \"i\" }, outputs = {\"o\"} }", {{"i", "i"}, {"a", ""}},
			{{"o", "o"}},
			"block = { params = { inputs = {} }, inputs = { \"i\", {\"a\", \"double\"} }, outputs = {\"o\"} }",
		},
		// renamed, with its uses under main's own names, not other fields named so
		{
			"block = { inputs = { {\"en\", \"bool\"} }, outputs = { \"y\" } }\nfunction main(t, i, o, s)\n" +
			"  o.y = i.en and 1 or s.en -- i.en\nend",
			{{"enable", "en"}}, {{"y", "y"}},
			"block = { inputs = { {\"enable\", \"bool\"} }, outputs = { \"y\" } }\nfunction main(t, i, o, s)\n" +
			"  o.y = i.enable and 1 or s.en -- i.en\nend",
		},
		// deleted (not used): first, middle, last
		{
			"block = { inputs = { \"a\", \"b\", \"c\" }, outputs = { \"y\" } }", {{"b", "b"}}, {{"y", "y"}},
			"block = { inputs = { \"b\" }, outputs = { \"y\" } }",
		},
		// renamed to the name of one deleted; a pin read as i["en"]
		{
			"block = { inputs = { \"a\", \"b\" }, outputs = { \"y\" } }\nfunction main(t, i, o)\n" +
			"  o.y = i[\"a\"] + i.a\nend",
			{{"b", "a"}}, {{"y", "y"}},
			"block = { inputs = { \"b\" }, outputs = { \"y\" } }\nfunction main(t, i, o)\n  o.y = i[\"b\"] + i.b\nend",
		},
		// two that change names
		{
			"block = { inputs = { \"a\", \"b\" }, outputs = { \"y\" } }", {{"b", "a"}, {"a", "b"}}, {{"y", "y"}},
			"block = { inputs = { \"b\", \"a\" }, outputs = { \"y\" } }",
		},
		// moved, with its type, to the end of the outputs
		{
			"block = { inputs = { {\"a\", \"int\"}, \"b\" }, outputs = { \"y\" } }", {{"b", "b"}},
			{{"y", "y"}, {"a", "a"}}, "block = { inputs = { \"b\" }, outputs = { \"y\", {\"a\", \"int\"} } }",
		},
		// the same pins: the text as it is
		{
			"block = { inputs = { \"inp\" }, outputs = { \"out\" } } -- x", keep_io, {{"out", "out"}},
			"block = { inputs = { \"inp\" }, outputs = { \"out\" } } -- x",
		},
	}
	for c in cases {
		got, err := C.lua_set_pins(c.text, c.inputs, c.outputs)
		testing.expectf(t, err == "" && got == c.want, "%q:\ngot  %q (%s)\nwant %q", c.text, got, err, c.want)
	}
	_, err := C.lua_set_pins("x = 1", {{"a", ""}}, nil)
	testing.expect(t, strings.contains(err, "no block"), err)
	// deleted or moved while main uses it: refused, with the line
	used := "block = { inputs = { \"a\", \"b\" }, outputs = { \"y\" } }\nfunction main(t, inp, out)\n" +
		"  out.y = inp.a\nend"
	_, e1 := C.lua_set_pins(used, {{"b", "b"}}, {{"y", "y"}})
	testing.expect(t, strings.contains(e1, "a (deleted) is used as inp.a on line 3"), e1)
	_, e2 := C.lua_set_pins(used, {{"b", "b"}}, {{"y", "y"}, {"a", "a"}})
	testing.expect(t, strings.contains(e2, "a (now an output) is used as inp.a on line 3"), e2)
	// b is not used: deleting it is fine
	got, e3 := C.lua_set_pins(used, {{"a", "a"}}, {{"y", "y"}})
	testing.expectf(t, e3 == "" && strings.has_prefix(got, "block = { inputs = { \"a\" }"), "%q %s", got, e3)
}

// file_put: a file with exactly its content: left alone when it has it, written again when it was
// cut short, no temporary file left behind, false when it cannot be written.
@(test)
file_put :: proc(t: ^testing.T) {
	setup()
	dir := C.path_join(C.state_dir(), "file_put")
	path := C.path_join(dir, "a.txt")
	os.remove(path)
	testing.expect(t, C.file_put(path, "whole text"), "a folder that is not there yet")
	before := C.file_mtime(path)
	hour_ago := time.time_add(time.now(), -time.Hour)
	testing.expect(t, os.change_times(path, hour_ago, hour_ago) == nil)
	kept := C.file_mtime(path)
	testing.expect(t, kept < before)
	testing.expect(t, C.file_put(path, "whole text"))
	testing.expect_value(t, C.file_mtime(path), kept) // not written again
	for damaged in ([?]string{"whole", "", "whole tex?"}) {
		testing.expect(t, C.write_text(path, damaged))
		testing.expect(t, C.file_put(path, "whole text"))
		text, _ := C.read_text(path, context.temp_allocator)
		testing.expect_value(t, text, "whole text")
	}
	testing.expect(t, !C.file_put(dir, "x"), "a folder is no file to write")
	_, left := C.list_dir(C.state_dir(), {"part"})
	_, left_in := C.list_dir(dir, {"part"})
	testing.expect_value(t, len(left) + len(left_in), 0)
}

// The plugins of other Vspice versions stay for 30 days after their last use, and so do files a
// killed Vspice left; the plugin's own time follows its use, and it is written again when it is
// gone while Vspice runs.
@(test)
lua_plugin_files :: proc(t: ^testing.T) {
	setup()
	path, perr := C.lua_plugin()
	if len(perr) > 0 {
		log.infof("skipped: %s", perr)
		return
	}
	dir := C.dir_of(path)
	now := time.now()
	day :: 24 * time.Hour
	files := [?]struct {
		name: string,
		age:  time.Duration,
		kept: bool,
	} {
		{"vspice_lua-1.osdi", 0, true},
		{"vspice_lua-2.osdi", 29 * day, true},
		{"vspice_lua-3.osdi", 31 * day, false},
		{"vspice_lua-4.osdi.77-ab.part", 0, true},
		{"vspice_lua-5.osdi.78-ab.part", 31 * day, false},
		{"other.osdi", 31 * day, true},
	}
	for f in files {
		p := C.path_join(dir, f.name)
		testing.expect(t, C.write_text(p, "x"))
		then := time.time_add(now, -f.age)
		testing.expect(t, os.change_times(p, then, then) == nil)
	}
	// one written: the old ones go (one not loaded: Windows lets nothing change a loaded one)
	put := C.path_join(dir, "vspice_lua-6.osdi")
	testing.expect(t, C.lua_plugin_put(put))
	testing.expect(t, C.file_exists(put), "written")
	for f in files do testing.expectf(t, C.file_exists(C.path_join(dir, f.name)) == f.kept, "%s", f.name)
	for f in files do os.remove(C.path_join(dir, f.name))
	// used today: its time is today's
	old := time.time_add(now, -40 * day)
	testing.expect(t, os.change_times(put, old, old) == nil)
	testing.expect(t, C.lua_plugin_put(put))
	testing.expect(t, C.file_mtime(put) > time.time_add(now, -day)._nsec, "its last use")
	os.remove(put)
	// gone while Vspice runs (the library stays loaded; Windows does not let it go)
	if os.remove(path) == nil {
		again, err := C.lua_plugin()
		testing.expect_value(t, err, "")
		testing.expect_value(t, again, path)
		testing.expect(t, C.file_exists(path), "written again")
	}
}
