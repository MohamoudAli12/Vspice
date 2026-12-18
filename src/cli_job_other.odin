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

#+build !windows
package vspice

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// A command run in a fork of this process (cli_job.odin): stdin empty, stdout and stderr to
// out and err, a process group of its own. The pid, or why it cannot start.
cli_fork :: proc(args: []string, out, err: ^os.File) -> (pid: int, why: string) {
	p := posix.fork()
	if p < 0 do return 0, fmt.tprintf("cannot start a process (%v)", posix.errno())
	if p > 0 do return int(p), ""
	// the child
	posix.setpgid(0, 0)
	null := posix.open("/dev/null", {})
	if null >= 0 do posix.dup2(null, 0)
	posix.dup2(posix.FD(os.fd(out)), 1)
	posix.dup2(posix.FD(os.fd(err)), 2)
	out_fmt, out_fmt_given = .Edn, false
	rest := out_fmt_parse(args)
	if len(rest) == 0 || !cli_main(rest) {
		fmt.eprintln("not a command:", rest[0] if len(rest) > 0 else "(none)")
		os.exit(EXIT_USAGE)
	}
	os.exit(EXIT_OK)
}

// Replaces this process by the program at path, started with args (args[0] its name): the same
// process, its open files kept (stdin, stdout). Returns only when it cannot: why.
program_exec :: proc(path: string, args: []string) -> string {
	argv := make([]cstring, len(args) + 1, context.temp_allocator)
	for a, i in args do argv[i] = strings.clone_to_cstring(a, context.temp_allocator)
	posix.execv(strings.clone_to_cstring(path, context.temp_allocator), raw_data(argv))
	return fmt.tprintf("%v", posix.errno())
}

// Ends a process and every process of its group (the simulators a run started).
cli_kill_group :: proc(pid: int) {
	posix.kill(posix.pid_t(-pid), .SIGKILL)
	posix.kill(posix.pid_t(pid), .SIGKILL) // its group not made yet: itself

}
