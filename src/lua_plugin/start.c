// The plugin's start and end on Linux and macOS: Odin's runtime set up (its globals, its
// @(init) procedures) as the simulator loads the library, and cleaned up as it unloads it.
// Odin's own link would ask the linker for this (-init), but this Odin passes the name in
// quotes, which the linker does not find; a constructor works with any linker. On Windows
// Odin's DllMain does it. Built and linked by tools/build_plugin.sh.

extern void _odin_entry_point(void);
extern void _odin_exit_point(void);

__attribute__((constructor)) static void vspice_lua_start(void) { _odin_entry_point(); }
__attribute__((destructor)) static void vspice_lua_end(void) { _odin_exit_point(); }
