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

import "core:fmt"
import "core:os"
import "core:time"

_ :: fmt // Windows only

// A command-line command (cli_main) run in a process of its own, its stdout and stderr caught
// in files, while the caller goes on: the MCP server's tools (mcp.odin).
//
// On Unix the process is a fork of this one: it starts with the settings and libraries already
// loaded (load_config_once), so a command costs what the command does, not Vspice's start; one
// that fails (cli_fail ends its process) or crashes leaves the caller as it was. It leads a
// process group of its own, so that stopping it stops the simulators it started. Windows has
// no fork: Vspice is started again with the arguments.

Cli_Job :: struct {
	proc_:    os.Process,
	running:  bool,
	out, err: string, // the files its stdout and stderr went to
}

// Starts args (as on the command line: "--get", "x.edn", "--json"). out, err: the files to
// catch its output in (made or emptied). "" or why it cannot start.
cli_job_start :: proc(job: ^Cli_Job, args: []string, out, err: string) -> string {
	fo, e1 := os.open(out, {.Write, .Create, .Trunc}, os.Permissions_Read_Write_All)
	if e1 != nil do return tcat("cannot write ", out)
	defer os.close(fo)
	fe, e2 := os.open(err, {.Write, .Create, .Trunc}, os.Permissions_Read_Write_All)
	if e2 != nil do return tcat("cannot write ", err)
	defer os.close(fe)
	job.out, job.err = out, err
	when ODIN_OS == .Windows {
		exe, eerr := os.get_executable_path(context.temp_allocator)
		if eerr != nil do return "cannot find Vspice's own program"
		cmd := make([dynamic]string, context.temp_allocator)
		append(&cmd, exe)
		append(&cmd, ..args)
		p, perr := os.process_start({command = cmd[:], stdout = fo, stderr = fe})
		if perr != nil do return fmt.tprintf("cannot start Vspice (%v)", perr)
		job.proc_ = p
	} else {
		pid, ferr := cli_fork(args, fo, fe)
		if len(ferr) > 0 do return ferr
		p, oerr := os.process_open(pid)
		if oerr != nil {
			// waited for by its pid (process_wait knows both)
			p = os.Process{pid = pid}
		}
		job.proc_ = p
	}
	job.running = true
	return ""
}

// Waits for the job up to timeout. Done: it has ended, with its exit code (crashed: ended by a
// signal or a fault).
cli_job_wait :: proc(job: ^Cli_Job, timeout: time.Duration) -> (done: bool, code: int, crashed: bool) {
	if !job.running do return true, 0, false
	st, err := os.process_wait(job.proc_, timeout)
	if err == .Timeout do return false, 0, false
	job.running = false
	if err != nil do return true, EXIT_TOOL, true
	// a command ends with an EXIT_* code; another is a signal's number (Unix) or a fault's code
	return true, st.exit_code, st.exit_code < 0 || st.exit_code > EXIT_TOOL
}

// Stops the job and what it started (Unix: its process group).
cli_job_stop :: proc(job: ^Cli_Job) {
	if !job.running do return
	when ODIN_OS == .Windows {
		_ = os.process_kill(job.proc_)
	} else {
		cli_kill_group(job.proc_.pid)
	}
	cli_job_wait(job, 2 * time.Second)
}

// What it wrote to stdout and stderr (temp allocator).
cli_job_output :: proc(job: ^Cli_Job) -> (out, err: string) {
	out, _ = read_text(job.out, context.temp_allocator)
	err, _ = read_text(job.err, context.temp_allocator)
	return
}
