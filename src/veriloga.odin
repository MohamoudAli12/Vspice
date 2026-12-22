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

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strings"

// Verilog-A devices: modules in .va files, run on VACASK (it compiles them with OpenVAF when
// it loads them). A module is a library entry of type VA_TYPE with ports, as a subcircuit is:
// a part's value names it, its pins meet the ports by name, the part dialog edits its
// parameters, and a schematic keeps a copy of its file. Vspice's own are in models/veriloga;
// imported ones in the data folder's models/ (import_model_file).

VA_TYPE :: "VA"
VA_EXTS := []string{"va", "vams"}

// Vspice's own Verilog-A devices (their symbols are in symbols/standard.edn)
VA_BUILTIN := #load_directory("../models/veriloga")

// The headers OpenVAF has built in: never looked for beside the file.
@(private = "file")
VA_STD_HEADERS := [?]string{"disciplines.vams", "constants.vams", "discipline.h", "disciplines.h", "constants.h"}

entry_is_va :: proc(e: ^Lib_Entry) -> bool {return e != nil && e.model_type == VA_TYPE}

// A subcircuit or a device (a Verilog-A module, a Lua block): an entry with ports, a part's
// pins meet them by name.
entry_has_ports :: proc(e: ^Lib_Entry) -> bool {return e != nil && (e.subckt || entry_is_device(e))}

// Whether a file's text is Verilog-A (a module … endmodule), not SPICE.
va_text :: proc(text: string) -> bool {
	if !strings.contains(text, "endmodule") do return false
	rest := text
	for l in strings.split_lines_iterator(&rest) {
		t := strings.trim_left_space(l)
		// "(* desc = "…" *) module m(…)"
		for strings.has_prefix(t, "(*") {
			z := strings.index(t, "*)")
			if z < 0 do break
			t = strings.trim_left_space(t[z + 2:])
		}
		for kw in ([]string{"module", "macromodule"}) do if strings.has_prefix(t, kw) && len(t) > len(kw) && (t[len(kw)] == ' ' || t[len(kw)] == '\t' || t[len(kw)] == '(') do return true
	}
	return false
}

// Whether a file name is a Verilog-A file's (.va, .vams).
va_file :: proc(path: string) -> bool {
	ext := file_ext_lower(path)
	for x in VA_EXTS do if ext == x do return true
	return false
}

// The modules of a Verilog-A file as library entries (the file's whole text in each: it is
// what VACASK loads).
va_parse_into :: proc(list: ^[dynamic]Lib_Entry, text: string, origin: Lib_Origin, file := "") {
	for m in va_modules(va_preprocess(text)) {
		ports := make([]string, len(m.ports))
		for p, i in m.ports do ports[i] = strings.clone(p)
		append(list, Lib_Entry{name = strings.clone(lower(m.name)), shown = strings.clone(m.name), model_type = strings.clone(VA_TYPE), text = strings.clone(text), origin = origin, file = strings.clone(file), ports = ports, pins = ports})
	}
}

// The `include lines of a Verilog-A file replaced by the files they name (from dir, the file's
// folder), so that the copy Vspice keeps stands alone; OpenVAF's own headers stay as they are.
// missing: the files not found (their lines stay). within: the files being copied in, around this
// one: one of them again would never end.
va_inline_includes :: proc(text, dir: string, within: []string = nil) -> (out: string, missing: []string) {
	b := strings.builder_make(context.temp_allocator)
	miss := make([dynamic]string, context.temp_allocator)
	rest := text
	for l in strings.split_lines_iterator(&rest) {
		name, is_inc := va_include_name(l)
		if !is_inc || va_std_header(name) {
			strings.write_string(&b, l)
			strings.write_byte(&b, '\n')
			continue
		}
		p := abs_path(name if is_abs(name) else path_join(dir, name))
		if slice.contains(within, p) {
			fmt.sbprintf(&b, "// `include \"%s\" (in itself: left out by Vspice)\n", name)
			continue
		}
		inc, ok := read_text(p, context.temp_allocator)
		if !ok {
			append(&miss, name)
			strings.write_string(&b, l)
			strings.write_byte(&b, '\n')
			continue
		}
		sub, m2 := va_inline_includes(cr_only_lines(inc), dir_of(p), slice.concatenate([][]string{within, {p}}, context.temp_allocator))
		append(&miss, ..m2)
		fmt.sbprintf(&b, "// `include \"%s\" (copied in by Vspice)\n%s", name, sub)
		if !strings.has_suffix(sub, "\n") do strings.write_byte(&b, '\n')
	}
	return strings.to_string(b), miss[:]
}

@(private = "file")
va_include_name :: proc(l: string) -> (string, bool) {
	t := strings.trim_space(l)
	if !strings.has_prefix(t, "`include") do return "", false
	a := strings.index_byte(t, '"')
	if a < 0 do return "", false
	z := strings.index_byte(t[a + 1:], '"')
	if z < 0 do return "", false
	return t[a + 1:a + 1 + z], true
}

@(private = "file")
va_std_header :: proc(name: string) -> bool {
	for h in VA_STD_HEADERS do if strings.equal_fold(base_name(name), h) do return true
	return false
}

// ---- the preprocessor: comments out, `define / `ifdef … expanded (what Vspice reads of a
// file: its modules, ports and parameters; CMC models declare their parameters with macros)

@(private = "file")
Va_Macro :: struct {
	fn:   bool, // takes arguments
	args: []string,
	body: string,
}

@(private = "file")
Va_Cond :: struct {
	active, taken, outer: bool,
}

// The text with comments out, macros expanded and only the `ifdef branches that hold (temporary).
va_preprocess :: proc(text: string) -> string {
	context.allocator = context.temp_allocator
	src := va_strip_comments(text)
	macros := make(map[string]Va_Macro, 64)
	left := 64 << 20 // bytes of macros expanded: far more than any model has, less than one that never ends
	conds := make([dynamic]Va_Cond)
	b := strings.builder_make()
	active :: proc(conds: []Va_Cond) -> bool {return len(conds) == 0 || conds[len(conds) - 1].active}
	lines := strings.split_lines(src)
	for i := 0; i < len(lines); i += 1 {
		l := lines[i]
		t := strings.trim_space(l)
		if !strings.has_prefix(t, "`") {
			if active(conds[:]) {
				strings.write_string(&b, va_expand(l, macros, &left))
				strings.write_byte(&b, '\n')
			}
			continue
		}
		word, rest := va_word(t[1:])
		switch word {
		case "define":
			// the body goes on over lines ending in "\"
			full := rest
			for strings.has_suffix(strings.trim_right_space(full), "\\") && i + 1 < len(lines) {
				full = tcat(strings.trim_suffix(strings.trim_right_space(full), "\\"), " ", lines[i + 1])
				i += 1
			}
			if !active(conds[:]) do continue
			name, after := va_word(strings.trim_left_space(full))
			if len(name) == 0 do continue
			m: Va_Macro
			if strings.has_prefix(after, "(") {
				// "`define NAME(a, b) body": the parenthesis right after the name
				if z := strings.index_byte(after, ')'); z > 0 {
					m.fn = true
					args := strings.split(after[1:z], ",")
					for &a in args do a = strings.trim_space(a)
					m.args = args
					after = after[z + 1:]
				}
			}
			m.body = strings.trim_space(after)
			macros[name] = m
		case "undef":
			if active(conds[:]) {
				n, _ := va_word(strings.trim_left_space(rest))
				delete_key(&macros, n)
			}
		case "ifdef", "ifndef":
			n, _ := va_word(strings.trim_left_space(rest))
			outer := active(conds[:])
			holds := (n in macros) == (word == "ifdef")
			append(&conds, Va_Cond{active = outer && holds, taken = holds, outer = outer})
		case "elsif":
			if len(conds) == 0 do continue
			c := &conds[len(conds) - 1]
			n, _ := va_word(strings.trim_left_space(rest))
			holds := !c.taken && n in macros
			c.active = c.outer && holds
			c.taken ||= holds
		case "else":
			if len(conds) == 0 do continue
			c := &conds[len(conds) - 1]
			c.active = c.outer && !c.taken
			c.taken = true
		case "endif":
			if len(conds) > 0 do pop(&conds)
		case "include", "timescale", "resetall", "default_discipline", "default_transition", "celldefine", "endcelldefine":
		// nothing Vspice reads
		case:
			// a macro used at the start of a line (a CMC model's "`MPRnb(…)")
			if active(conds[:]) {
				strings.write_string(&b, va_expand(l, macros, &left))
				strings.write_byte(&b, '\n')
			}
		}
	}
	return strings.to_string(b)
}

// The identifier at the start of s and what follows it.
@(private = "file")
va_word :: proc(s: string) -> (word, rest: string) {
	n := 0
	for n < len(s) && (is_ident_char(s[n]) || s[n] == '$') do n += 1
	return s[:n], s[n:]
}

// The index after the string literal starting at s[i] (its closing quote, or the line's end).
@(private = "file")
va_string_end :: proc(s: string, i: int) -> int {
	j := i + 1
	for j < len(s) && s[j] != '"' && s[j] != '\n' {
		if s[j] == '\\' do j += 1
		j += 1
	}
	return min(j + 1, len(s))
}

// Comments out (line and block); strings and attributes (* … *) kept.
@(private = "file")
va_strip_comments :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		switch {
		case c == '"':
			j := va_string_end(s, i)
			strings.write_string(&b, s[i:j])
			i = j
		case c == '/' && i + 1 < len(s) && s[i + 1] == '/':
			for i < len(s) && s[i] != '\n' do i += 1
		case c == '/' && i + 1 < len(s) && s[i + 1] == '*':
			j := strings.index(s[i + 2:], "*/")
			end := len(s) if j < 0 else i + 2 + j + 2
			// the lines it spans stay (a `define's "\" lines do not end inside it)
			for k in i ..< end do if s[k] == '\n' do strings.write_byte(&b, '\n')
			i = end
		case:
			strings.write_byte(&b, c)
			i += 1
		}
	}
	return strings.to_string(b)
}

// A line with the macros it uses expanded ("`NAME", "`NAME(a, b)"); unknown ones (`M_PI of
// constants.vams) stay as they are.
@(private = "file")
va_expand :: proc(l: string, macros: map[string]Va_Macro, left: ^int, depth := 0) -> string {
	left^ -= len(l)
	if strings.index_byte(l, '`') < 0 || depth > 32 || left^ < 0 do return l
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(l) {
		c := l[i]
		if c == '"' {
			j := va_string_end(l, i)
			strings.write_string(&b, l[i:j])
			i = j
			continue
		}
		if c != '`' {
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		name, _ := va_word(l[i + 1:])
		m, has := macros[name]
		if len(name) == 0 || !has {
			strings.write_string(&b, l[i:i + 1 + len(name)])
			i += 1 + len(name)
			continue
		}
		i += 1 + len(name)
		body := m.body
		if m.fn {
			// its arguments: commas outside parentheses and strings
			j := i
			for j < len(l) && (l[j] == ' ' || l[j] == '\t') do j += 1
			if j < len(l) && l[j] == '(' {
				args := make([dynamic]string, context.temp_allocator)
				dep, k, start := 0, j + 1, j + 1
				done := false
				for k < len(l) && !done {
					switch l[k] {
					case '"':
						k = va_string_end(l, k) - 1
					case '(', '[', '{':
						dep += 1
					case ')', ']', '}':
						if dep == 0 {
							append(&args, strings.trim_space(l[start:k]))
							done = true
						} else do dep -= 1
					case ',':
						if dep == 0 {
							append(&args, strings.trim_space(l[start:k]))
							start = k + 1
						}
					}
					k += 1
				}
				i = min(k, len(l))
				body = va_substitute(m.body, m.args, args[:])
			}
		}
		strings.write_string(&b, va_expand(body, macros, left, depth + 1))
	}
	return strings.to_string(b)
}

// A macro's body with its formal arguments replaced (whole identifiers outside strings).
@(private = "file")
va_substitute :: proc(body: string, formals, actuals: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(body) {
		c := body[i]
		if c == '"' {
			j := va_string_end(body, i)
			strings.write_string(&b, body[i:j])
			i = j
			continue
		}
		if is_ident_char(c) && !(c >= '0' && c <= '9') && (i == 0 || (!is_ident_char(body[i - 1]) && body[i - 1] != '`' && body[i - 1] != '$')) {
			w, _ := va_word(body[i:])
			done := false
			for f, k in formals do if f == w && k < len(actuals) {
				strings.write_string(&b, actuals[k])
				done = true
				break
			}
			if !done do strings.write_string(&b, w)
			i += len(w)
			continue
		}
		strings.write_byte(&b, c)
		i += 1
	}
	return strings.to_string(b)
}

// ---- modules, ports and parameters

Va_Param_Kind :: enum u8 {Real, Integer, String}

Va_Param :: struct {
	name, def, desc, units: string,
	kind:                   Va_Param_Kind,
	instance:               bool, // (*type="instance"*): on the instance line; else on its model's
}

Va_Module :: struct {
	name:   string,
	ports:  []string,
	params: []Va_Param,
}

@(private = "file")
va_tokens :: proc(s: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		switch {
		case c == ' ' || c == '\t' || c == '\n' || c == '\r':
			i += 1
		case c == '"':
			j := va_string_end(s, i)
			append(&out, s[i:j])
			i = j
		case c >= '0' && c <= '9' || (c == '.' && i + 1 < len(s) && s[i + 1] >= '0' && s[i + 1] <= '9'):
			// a number, with its exponent and scale factor ("1.5e-3", "10k")
			j := i
			for j < len(s) && ((s[j] >= '0' && s[j] <= '9') || s[j] == '.' || s[j] == '_') do j += 1
			if j < len(s) && (s[j] == 'e' || s[j] == 'E') {
				k := j + 1
				if k < len(s) && (s[k] == '+' || s[k] == '-') do k += 1
				if k < len(s) && s[k] >= '0' && s[k] <= '9' {
					j = k
					for j < len(s) && s[j] >= '0' && s[j] <= '9' do j += 1
				}
			}
			for j < len(s) && is_ident_char(s[j]) do j += 1
			append(&out, s[i:j])
			i = j
		case is_ident_char(c) || c == '$' || c == '`' || c == '\\':
			j := i + 1
			for j < len(s) && (is_ident_char(s[j]) || s[j] == '$') do j += 1
			append(&out, s[i:j])
			i = j
		case:
			two := s[i:min(i + 2, len(s))]
			if two == "(*" && !(i + 2 < len(s) && s[i + 2] == ')') || two == "*)" || two == "<+" || two == "==" || two == "!=" || two == "<=" || two == ">=" || two == "&&" || two == "||" || two == "**" {
				append(&out, two)
				i += 2
			} else {
				append(&out, s[i:i + 1])
				i += 1
			}
		}
	}
	return out[:]
}

// The modules of preprocessed Verilog-A text (temporary).
va_modules :: proc(pre: string) -> []Va_Module {
	context.allocator = context.temp_allocator
	t := va_tokens(pre)
	out := make([dynamic]Va_Module)
	i := 0
	for i < len(t) {
		if t[i] != "module" && t[i] != "macromodule" {
			i += 1
			continue
		}
		i += 1
		if i >= len(t) do break
		m := Va_Module{name = t[i]}
		i += 1
		if i < len(t) && t[i] == "#" do i = va_skip_group(t, i + 1)
		ports := make([dynamic]string)
		if i < len(t) && t[i] == "(" {
			// "(a, b, c)", or "(inout electrical a, b)": a port is a group's last name
			dep := 0
			last := ""
			for i < len(t) {
				w := t[i]
				i += 1
				switch w {
				case "(": dep += 1
				case ")":
					dep -= 1
					if dep == 0 {
						if len(last) > 0 do append(&ports, last)
						break
					}
				case ",":
					if dep == 1 && len(last) > 0 do append(&ports, last)
					last = ""
				case:
					if dep == 1 && va_ident(w) do last = w
				}
				if dep == 0 do break
			}
		}
		m.ports = ports[:]
		params := make([dynamic]Va_Param)
		attrs := ""
		for i < len(t) && t[i] != "endmodule" {
			switch t[i] {
			case "(*":
				j := i + 1
				for j < len(t) && t[j] != "*)" do j += 1
				attrs = strings.join(t[i + 1:min(j, len(t))], " ")
				i = j + 1
			case "parameter":
				i = va_param_decl(t, i + 1, attrs, &params)
				attrs = ""
			case ";":
				attrs = ""
				i += 1
			case:
				i += 1
			}
		}
		m.params = params[:]
		append(&out, m)
		i += 1
	}
	return out[:]
}

@(private = "file")
VA_KEYWORDS := [?]string{"inout", "input", "output", "electrical", "thermal", "real", "integer", "wire", "wreal", "ground", "branch", "signed"}

@(private = "file")
va_ident :: proc(w: string) -> bool {
	if len(w) == 0 || !(is_ident_char(w[0]) || w[0] == '\\') || (w[0] >= '0' && w[0] <= '9') do return false
	for k in VA_KEYWORDS do if w == k do return false
	return true
}

// The index after the group of brackets starting at t[i].
@(private = "file")
va_skip_group :: proc(t: []string, i: int) -> int {
	dep := 0
	k := i
	for k < len(t) {
		switch t[k] {
		case "(", "[", "{": dep += 1
		case ")", "]", "}": dep -= 1
		}
		k += 1
		if dep <= 0 do break
	}
	return k
}

// "parameter real a = 1 from [0:inf), b = 2;" from after "parameter"; the index after its ";".
@(private = "file")
va_param_decl :: proc(t: []string, at: int, attrs: string, out: ^[dynamic]Va_Param) -> int {
	i := at
	kind := Va_Param_Kind.Real
	typed := false
	if i < len(t) {
		switch t[i] {
		case "real": typed = true; i += 1
		case "integer": kind, typed = .Integer, true; i += 1
		case "string": kind, typed = .String, true; i += 1
		}
	}
	if i < len(t) && t[i] == "[" do i = va_skip_group(t, i) // a range of the type
	desc, units, inst := va_attr(attrs, "desc"), va_attr(attrs, "units"), va_attr(attrs, "type") == "instance"
	for i < len(t) && t[i] != ";" {
		name := t[i]
		i += 1
		if i < len(t) && t[i] == "[" do i = va_skip_group(t, i) // an array parameter: left as is
		if i >= len(t) || t[i] != "=" {
			for i < len(t) && t[i] != ";" && t[i] != "," do i += 1
			if i < len(t) && t[i] == "," do i += 1
			continue
		}
		i += 1
		// the default: up to a range ("from", "exclude"), "," or ";" outside brackets
		dep := 0
		start := i
		for i < len(t) {
			w := t[i]
			if dep == 0 && (w == ";" || w == "," || w == "from" || w == "exclude") do break
			switch w {
			case "(", "[", "{": dep += 1
			case ")", "]", "}": dep -= 1
			}
			i += 1
		}
		def := va_join(t[start:i])
		for i < len(t) && t[i] != ";" && !(t[i] == "," && dep == 0) {
			switch t[i] {
			case "(", "[", "{": dep += 1
			case ")", "]", "}": dep -= 1
			}
			i += 1
		}
		k := kind
		// untyped: the default's type
		if !typed && strings.has_prefix(def, "\"") do k = .String
		else if !typed && len(def) > 0 && is_integer_text(def) do k = .Integer
		if va_ident(name) do append(out, Va_Param{name = name, def = def, desc = desc, units = units, kind = k, instance = inst})
		if i < len(t) && t[i] == "," do i += 1
	}
	return i + 1
}

@(private = "file")
is_integer_text :: proc(s: string) -> bool {
	x := strings.trim_prefix(s, "-")
	if len(x) == 0 do return false
	for c in transmute([]u8)x do if c < '0' || c > '9' do return false
	return true
}

// An expression's tokens as text: spaces only between two words ("1.0e-3", "2*`M_PI", "a + b").
@(private = "file")
va_join :: proc(t: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for w, k in t {
		word :: proc(s: string) -> bool {return len(s) > 0 && (is_ident_char(s[len(s) - 1]) || s[0] == '"')}
		if k > 0 && word(t[k - 1]) && word(w) do strings.write_byte(&b, ' ')
		strings.write_string(&b, va_number_spice(w))
	}
	return strings.to_string(b)
}

// A Verilog-A number with a scale factor as SPICE writes it: 1M is a mega there, 1a an atto
// ("1Meg", "1e-18"); others are the same.
@(private = "file")
va_number_spice :: proc(w: string) -> string {
	if len(w) < 2 || !(w[0] >= '0' && w[0] <= '9' || w[0] == '.') do return w
	last := w[len(w) - 1]
	head := w[:len(w) - 1]
	if len(head) == 0 || !(head[len(head) - 1] >= '0' && head[len(head) - 1] <= '9' || head[len(head) - 1] == '.') do return w
	switch last {
	case 'M': return tcat(head, "Meg")
	case 'K': return tcat(head, "k")
	case 'a': return tcat(head, "e-18")
	}
	return w
}

// An attribute's value in "desc = \"…\" , type = \"instance\"" ("" when not there).
@(private = "file")
va_attr :: proc(attrs, key: string) -> string {
	t := va_tokens(attrs)
	for k := 0; k + 2 < len(t); k += 1 do if t[k] == key && t[k + 1] == "=" {
		return strings.trim(t[k + 2], "\"")
	}
	return ""
}

// The parameters of a Verilog-A entry's module (temporary). Read once per text: the part
// dialog asks every frame.
va_params :: proc(e: ^Lib_Entry) -> []Va_Param {
	if !entry_is_va(e) do return nil
	entry_load(e)
	@(static) cache: map[u64][]Va_Param
	key := hash.fnv64a(transmute([]u8)e.text) ~ hash.fnv64a(transmute([]u8)e.name)
	if ps, ok := cache[key]; ok do return ps
	// kept for good (a few per module): the heap's, whatever the caller's allocator
	context.allocator = runtime.heap_allocator()
	found: []Va_Param
	for m in va_modules(va_preprocess(e.text)) do if lower(m.name) == e.name {
		found = make([]Va_Param, len(m.params))
		for p, i in m.params do found[i] = Va_Param{name = strings.clone(p.name), def = strings.clone(p.def), desc = strings.clone(p.desc), units = strings.clone(p.units), kind = p.kind, instance = p.instance}
		break
	}
	if cache == nil do cache = make(map[u64][]Va_Param)
	cache[key] = found
	return found
}
