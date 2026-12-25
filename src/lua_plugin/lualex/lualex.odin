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

// Lua source scanning shared by Vspice (editing a block's text) and its Lua blocks' plugin
// (the sandbox's check of a text).
package lualex

import "core:strings"

// The code of a Lua text: its comments and the contents of its strings blanked (spaces), the
// strings' quotes and long brackets kept, and every newline: the same length and lines, so a
// position or line in it is one in the text.
code :: proc(text: string, allocator := context.allocator) -> string {
	b := make([]u8, len(text), allocator)
	copy(b, text)
	blank :: proc(b: []u8, from, to: int) {
		for k in from ..< min(to, len(b)) do if b[k] != '\n' do b[k] = ' '
	}
	n := len(b)
	i := 0
	for i < n {
		ch := text[i]
		switch {
		case ch == '-' && i + 1 < n && text[i + 1] == '-':
			_, _, e, long := long_bracket(text, i + 2)
			if !long {
				e = i
				for e < n && text[e] != '\n' do e += 1
			}
			blank(b, i, e)
			i = e
		case ch == '"' || ch == '\'':
			j := i + 1
			for j < n && text[j] != ch && text[j] != '\n' {
				if text[j] == '\\' do j += 1
				j += 1
				// "\z" skips the white space after it, newlines too
				if j <= n && text[j - 1] == 'z' && text[j - 2] == '\\' {
					for j < n && strings.is_space(rune(text[j])) do j += 1
				}
			}
			blank(b, i + 1, j)
			i = j + 1
		case ch == '[':
			if from, to, e, long := long_bracket(text, i); long {
				blank(b, from, to)
				i = e
			} else do i += 1
		case:
			i += 1
		}
	}
	return string(b)
}

// A long bracket [[ … ]] / [==[ … ]==] that starts at i (long false when none does): its
// body text[from:to] and its end (the text's end when it is not closed).
long_bracket :: proc(text: string, i: int) -> (from, to, end: int, long: bool) {
	if i >= len(text) || text[i] != '[' do return
	j := i + 1
	level := 0
	for j < len(text) && text[j] == '=' {level += 1; j += 1}
	if j >= len(text) || text[j] != '[' do return
	close := strings.concatenate({"]", strings.repeat("=", level, context.temp_allocator), "]"}, context.temp_allocator)
	k := strings.index(text[j + 1:], close)
	if k < 0 do return j + 1, len(text), len(text), true
	return j + 1, j + 1 + k, j + 1 + k + len(close), true
}
