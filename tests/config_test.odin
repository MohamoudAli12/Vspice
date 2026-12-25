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

import "core:strings"
import "core:testing"
import C "../src"

// The config files and a new version's defaults (config_update.odin): what is added and
// removed, and the files edited in place.

@(private = "file")
keys_of :: proc(cs: [dynamic]C.Config_Change) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in cs {
		strings.write_string(&b, "+" if c.add else "-")
		strings.write_string(&b, c.key)
		strings.write_byte(&b, ' ')
	}
	return strings.trim_space(strings.to_string(b))
}

@(test)
config_settings_added_and_removed :: proc(t: ^testing.T) {
	def := `{:ui {:theme nil
      :statusbar true
      :parts-sidebar false   ; the parts on the left
      }
 :schematic {:grid 10}}`
	user := `{:ui {:theme "Light"   ; mine
      :old-thing 3          ; gone in this version
      :statusbar false}
 :retired {:x 1}}`
	cs, err := C.config_changes(.Settings, user, def)
	testing.expect_value(t, err, "")
	testing.expect_value(t, keys_of(cs), "+:ui :parts-sidebar -:ui :old-thing +:schematic -:retired")
	out, aerr := C.config_apply(.Settings, user, def, cs[:])
	testing.expect_value(t, aerr, "")
	// the user's values and comments stay; the new keys come with the defaults' comment
	testing.expect(t, strings.contains(out, `:theme "Light"   ; mine`), out)
	testing.expect(t, strings.contains(out, ":statusbar false"), out)
	testing.expect(t, strings.contains(out, ":parts-sidebar false   ; the parts on the left"), out)
	testing.expect(t, strings.contains(out, ":schematic {:grid 10}"), out)
	testing.expect(t, !strings.contains(out, "old-thing") && !strings.contains(out, "retired"), out)
	left, _ := C.config_changes(.Settings, out, def)
	testing.expect_value(t, len(left), 0)
}

@(test)
config_unticked_kept :: proc(t: ^testing.T) {
	def := `{:a 1 :b 2}`
	user := `{:a 1 :c 3}`
	cs, _ := C.config_changes(.Shortcuts, user, def)
	testing.expect_value(t, keys_of(cs), "+:b -:c")
	for &c in cs do if !c.add do c.on = false // keep :c
	out, err := C.config_apply(.Shortcuts, user, def, cs[:])
	testing.expect_value(t, err, "")
	left, _ := C.config_changes(.Shortcuts, out, def)
	testing.expect_value(t, keys_of(left), "-:c")
}

@(test)
config_map_closing_on_last_line :: proc(t: ^testing.T) {
	// the map closes on its last key's line, and that key is removed: the new one still goes in
	def := `{:ui {:a 1
      :b 2 ; new
      }}`
	user := `{:ui {:a 1 :z 9}}`
	cs, _ := C.config_changes(.Settings, user, def)
	out, err := C.config_apply(.Settings, user, def, cs[:])
	testing.expect_value(t, err, "")
	testing.expect(t, strings.contains(out, ":b 2 ; new\n"), out) // the comment does not swallow the "}"
	left, _ := C.config_changes(.Settings, out, def)
	testing.expect_value(t, len(left), 0)
}

@(test)
config_added_where_the_defaults_have_it :: proc(t: ^testing.T) {
	// after the key before it in the defaults; a comment after the map's "}" stays on its line
	def := `{:a 1
 :b 2 ; b
 :c 3
 :d 4}  ; d`
	user := `{:a 1
 :c 3
 :d 4}  ; d`
	cs, _ := C.config_changes(.Shortcuts, user, def)
	out, err := C.config_apply(.Shortcuts, user, def, cs[:])
	testing.expect_value(t, err, "")
	testing.expect_value(t, out, def)
	// the new key is the last one of the defaults, and the user's map closes on its last line
	def2 := `{:a 1
 :b 2 ; b
 :c 3 ; c
 }`
	user2 := `{:a 1
 :b 2}  ; mine`
	cs2, _ := C.config_changes(.Shortcuts, user2, def2)
	out2, err2 := C.config_apply(.Shortcuts, user2, def2, cs2[:])
	testing.expect_value(t, err2, "")
	testing.expect_value(t, out2, "{:a 1\n :c 3 ; c\n :b 2}  ; mine")
}

@(test)
config_comments_over_several_lines :: proc(t: ^testing.T) {
	// a key comes and goes with all its comment; one added after another goes below its comment
	def := `{:ui
 {:a 1     ; a
           ; more of a
  :b 2     ; b
           ; more of b
  ;; the next one
  :c 3}}`
	user := `{:ui
 {:a 1     ; a
           ; more of a
  :old 5   ; old
           ; more of old
  ;; the next one
  :c 3}}`
	cs, _ := C.config_changes(.Settings, user, def)
	testing.expect_value(t, keys_of(cs), "+:ui :b -:ui :old")
	out, err := C.config_apply(.Settings, user, def, cs[:])
	testing.expect_value(t, err, "")
	testing.expect_value(t, out, def)
}

@(test)
config_simulators_of_the_user_stay :: proc(t: ^testing.T) {
	def := `{:simulators {:ngspice {:command ["ngspice"]} :vacask {:command ["vacask"]}}}`
	user := `{:simulators {:ngspice {:command ["/opt/ngspice"] :mine 1} :spectre {:command ["spectre"]}}}`
	cs, _ := C.config_changes(.Settings, user, def)
	testing.expect_value(t, keys_of(cs), "+:simulators :vacask")
}

@(test)
config_themes :: proc(t: ^testing.T) {
	def := `[{:name "Dark" :bg "#000"}
 {:name "Nord" :bg "#123"}]`
	user := `[{:name "Dark" :bg "#111"}
 {:name "Retro" :bg "#222"}

 {:name "Mine" :bg "#333"}]`
	// Retro was built in before; Mine is the user's own
	cs, _ := C.config_changes(.Themes, user, def, {"Dark", "Retro"})
	testing.expect_value(t, keys_of(cs), `+"Nord" -"Retro"`)
	out, err := C.config_apply(.Themes, user, def, cs[:], {"Dark", "Retro"})
	testing.expect_value(t, err, "")
	testing.expect(
		t,
		strings.contains(out, `{:name "Dark" :bg "#111"}`) && strings.contains(out, `"Mine"`) &&
		strings.contains(out, `{:name "Nord" :bg "#123"}`),
		out,
	)
	testing.expect(t, !strings.contains(out, "Retro"), out)
	// with nothing recorded of the previous version, no theme is taken for a removed one
	cs2, _ := C.config_changes(.Themes, user, def, {"Dark", "Nord"})
	testing.expect_value(t, keys_of(cs2), `+"Nord"`)
}

@(test)
config_shipped_defaults_match_themselves :: proc(t: ^testing.T) {
	// a file just written from the defaults: nothing to add or remove
	for f in C.Config_File {
		def := C.DEFAULT_SETTINGS if f == .Settings else C.DEFAULT_SHORTCUTS if f == .Shortcuts else C.DEFAULT_THEMES
		cs, err := C.config_changes(f, def, def)
		testing.expect_value(t, err, "")
		testing.expect_value(t, len(cs), 0)
	}
}
