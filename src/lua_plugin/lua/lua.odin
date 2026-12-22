// The part of Lua 5.4's C API the plugin uses, linked to the Lua that is compiled from
// src/lua_plugin/lua-5.4.9 for the target (tools/build_plugin.sh), so the plugin carries its
// own Lua on every platform. The declarations are Odin's vendor:lua/5.4 binding's (zlib
// licence, Copyright (c) 2016-2025 Ginger Bill), which links Odin's prebuilt Lua instead:
// a static library on Linux x86_64 only.
package lua

import "core:c"

when ODIN_OS == .Windows {
	foreign import lib "../../../build/lua/lua.lib"
} else {
	foreign import lib "../../../build/lua/liblua.a"
}

#assert(size_of(c.int) == size_of(b32))

MULTRET :: -1
MAXSTACK :: 1000000 // LUAI_MAXSTACK
REGISTRYINDEX :: -MAXSTACK - 1000
RIDX_GLOBALS :: 2 // the registry's entry of the globals
EXTRASPACE :: size_of(rawptr)
IDSIZE :: 60
NOREF :: -2

Status :: enum c.int {
	OK        = 0,
	YIELD     = 1,
	ERRRUN    = 2,
	ERRSYNTAX = 3,
	ERRMEM    = 4,
	ERRERR    = 5,
	ERRFILE   = 6,
}

Type :: enum c.int {
	NONE          = -1,
	NIL           = 0,
	BOOLEAN       = 1,
	LIGHTUSERDATA = 2,
	NUMBER        = 3,
	STRING        = 4,
	TABLE         = 5,
	FUNCTION      = 6,
	USERDATA      = 7,
	THREAD        = 8,
}

Number :: distinct (f32 when size_of(uintptr) == 4 else f64)
Integer :: distinct (i32 when size_of(uintptr) == 4 else i64)
Unsigned :: distinct (u32 when size_of(uintptr) == 4 else u64)
KContext :: distinct int

CFunction :: #type proc "c" (L: ^State) -> c.int
KFunction :: #type proc "c" (L: ^State, status: c.int, ctx: KContext) -> c.int
Alloc :: #type proc "c" (ud: rawptr, ptr: rawptr, osize, nsize: c.size_t) -> rawptr

HookEvent :: enum c.int {
	CALL     = 0,
	RET      = 1,
	LINE     = 2,
	COUNT    = 3,
	TAILCALL = 4,
}
HookMask :: distinct bit_set[HookEvent;c.int]
MASKCOUNT :: HookMask{.COUNT}

// activation record
Debug :: struct {
	event:           HookEvent,
	name:            cstring,
	namewhat:        cstring,
	what:            cstring,
	source:          cstring,
	srclen:          c.size_t,
	currentline:     c.int,
	linedefined:     c.int,
	lastlinedefined: c.int,
	nups:            u8,
	nparams:         u8,
	isvararg:        bool,
	istailcall:      bool,
	ftransfer:       u16,
	ntransfer:       u16,
	short_src:       [IDSIZE]u8,
	i_ci:            rawptr, // private
}

Hook :: #type proc "c" (L: ^State, ar: ^Debug)

State :: struct {} // opaque

@(link_prefix = "lua_")
@(default_calling_convention = "c")
foreign lib {
	newstate :: proc(f: Alloc, ud: rawptr) -> ^State ---
	close :: proc(L: ^State) ---

	gettop :: proc(L: ^State) -> c.int ---
	settop :: proc(L: ^State, idx: c.int) ---
	pushvalue :: proc(L: ^State, idx: c.int) ---
	rotate :: proc(L: ^State, idx: c.int, n: c.int) ---
	copy :: proc(L: ^State, fromidx, toidx: c.int) ---

	type :: proc(L: ^State, idx: c.int) -> Type ---
	typename :: proc(L: ^State, tp: Type) -> cstring ---
	@(link_name = "lua_tonumberx")
	tonumber :: proc(L: ^State, idx: c.int, isnum: ^b32 = nil) -> Number ---
	toboolean :: proc(L: ^State, idx: c.int) -> b32 ---
	tolstring :: proc(L: ^State, idx: c.int, len: ^c.size_t) -> cstring ---
	rawlen :: proc(L: ^State, idx: c.int) -> Unsigned ---

	pushnil :: proc(L: ^State) ---
	pushnumber :: proc(L: ^State, n: Number) ---
	pushinteger :: proc(L: ^State, n: Integer) ---
	pushstring :: proc(L: ^State, s: cstring) -> cstring ---
	pushcclosure :: proc(L: ^State, fn: CFunction, n: c.int) ---
	pushboolean :: proc(L: ^State, b: b32) ---

	getglobal :: proc(L: ^State, name: cstring) -> c.int ---
	getfield :: proc(L: ^State, idx: c.int, k: cstring) -> c.int ---
	rawgeti :: proc(L: ^State, idx: c.int, n: Integer) -> c.int ---
	rawget :: proc(L: ^State, idx: c.int) -> c.int ---
	rawset :: proc(L: ^State, idx: c.int) ---
	createtable :: proc(L: ^State, narr, nrec: c.int) ---
	setglobal :: proc(L: ^State, name: cstring) ---
	setfield :: proc(L: ^State, idx: c.int, k: cstring) ---

	@(link_name = "lua_callk")
	call :: proc(L: ^State, nargs, nresults: c.int, ctx: KContext = 0, k: KFunction = nil) ---
	@(link_name = "lua_pcallk")
	pcall :: proc(L: ^State, nargs, nresults: c.int, errfunc: c.int, ctx: KContext = 0, k: KFunction = nil) -> c.int ---

	error :: proc(L: ^State) -> Status ---
	next :: proc(L: ^State, idx: c.int) -> c.int ---
	sethook :: proc(L: ^State, func: Hook, mask: HookMask, count: c.int) ---
}

@(link_prefix = "lua")
@(default_calling_convention = "c")
foreign lib {
	open_base :: proc(L: ^State) -> c.int ---
	open_table :: proc(L: ^State) -> c.int ---
	open_io :: proc(L: ^State) -> c.int ---
	open_os :: proc(L: ^State) -> c.int ---
	open_string :: proc(L: ^State) -> c.int ---
	open_utf8 :: proc(L: ^State) -> c.int ---
	open_math :: proc(L: ^State) -> c.int ---
	L_openlibs :: proc(L: ^State) ---

	@(link_name = "luaL_tolstring")
	L_tostring :: proc(L: ^State, idx: c.int, len: ^c.size_t = nil) -> cstring ---
	@(link_name = "luaL_checklstring")
	L_checkstring :: proc(L: ^State, arg: c.int, l: ^c.size_t = nil) -> cstring ---
	@(link_name = "luaL_optlstring")
	L_optstring :: proc(L: ^State, arg: c.int, def: cstring, l: ^c.size_t = nil) -> cstring ---
	L_error :: proc(L: ^State, fmt: cstring, #c_vararg args: ..any) -> Status ---
	L_ref :: proc(L: ^State, t: c.int) -> c.int ---
	L_unref :: proc(L: ^State, t: c.int, ref: c.int) ---
	@(link_name = "luaL_loadbufferx")
	L_loadbuffer :: proc(L: ^State, buff: [^]byte, sz: c.size_t, name: cstring, mode: cstring = nil) -> Status ---
	L_requiref :: proc(L: ^State, modname: cstring, openf: CFunction, glb: c.int) ---
}

// Lua's macros
getextraspace :: #force_inline proc "c" (L: ^State) -> rawptr {return rawptr(([^]byte)(L)[-EXTRASPACE:])}
pop :: #force_inline proc "c" (L: ^State, n: c.int) {settop(L, -n - 1)}
newtable :: #force_inline proc "c" (L: ^State) {createtable(L, 0, 0)}
pushcfunction :: #force_inline proc "c" (L: ^State, f: CFunction) {pushcclosure(L, f, 0)}
isnil :: #force_inline proc "c" (L: ^State, n: c.int) -> bool {return type(L, n) == .NIL}
tostring :: #force_inline proc "c" (L: ^State, i: c.int) -> cstring {return tolstring(L, i, nil)}
insert :: #force_inline proc "c" (L: ^State, idx: c.int) {rotate(L, idx, 1)}
remove :: #force_inline proc "c" (L: ^State, idx: c.int) {
	rotate(L, idx, -1)
	pop(L, 1)
}
replace :: #force_inline proc "c" (L: ^State, idx: c.int) {
	copy(L, -1, idx)
	pop(L, 1)
}
L_typename :: #force_inline proc "c" (L: ^State, i: c.int) -> cstring {return typename(L, type(L, i))}
