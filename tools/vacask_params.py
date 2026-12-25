#!/usr/bin/env python3
# Vspice
# Copyright (C) 2026 Mohamoud Ali
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# Writes src/vacask_params.odin: the model parameters of VACASK's SPICE devices, from the device
# sources VACASK ships (src/vacask/devices/spice in a release, devices/spice in its repository).
#
#   python3 tools/vacask_params.py <vacask>/src/vacask/devices/spice > src/vacask_params.odin
import re,sys,textwrap
D=sys.argv[1]
mods=["diode","bjt","jfet1","jfet2","vdmos","mos1","mos2","mos3","mos6","mos9","bsim3v3","bsim4v8"]
out=[]
for m in mods:
    t=open(f"{D}/{m}.va").read()
    t=re.sub(r'//.*','',t)
    model=set(); inst=set()
    for a,typ,name in re.findall(r'(\(\*[^*]*\*\))?\s*parameter\s+(real|integer|string)\s+([A-Za-z_]\w*)',t):
        # a text parameter (BSIM4's version="4.8.3") takes no SPICE number: left out
        if typ == "string": continue
        (inst if 'type = "instance"' in (a or '') or 'type="instance"' in (a or '') else model).add(name.lower())
    for al,tg in re.findall(r'aliasparam\s+([A-Za-z_]\w*)\s*=\s*([A-Za-z_]\w*)',t):
        if tg.lower() in model: model.add(al.lower())
    mn=re.search(r'module\s+(\w+)',t).group(1)
    out.append((mn,sorted(model)))
# the licence notice every source file of Vspice starts with (this script's own, as "//" lines)
own=open(__file__).read().split("\n")
notice=own[1:own.index("")]
print("\n".join("//"+l[1:] for l in notice)+"\n")
print("package vspice\n")
print("// The model parameters of VACASK's SPICE devices, aliases included (generated from the")
print("// device sources of VACASK 0.3.4, devices/spice/*.va, by tools/vacask_params.py: the")
print("// parameters that are neither instance parameters nor text, as BSIM4's version is). A")
print("// model card's parameter that is not in its device's list is left out of the VACASK")
print("// netlist, as ngspice leaves it out: VACASK would stop at it.\n")
for mn,ps in out:
    print('@(private = "file")')
    line=f'{mn.upper()}_PARAMS := []string{{' + ", ".join(f'"{p}"' for p in ps) + "}"
    # 120 columns at most, a tab counted as 4
    if len(line)>120:
        rows=textwrap.wrap(", ".join(f'"{p}"' for p in ps)+",",116,break_on_hyphens=False)
        line=line[:line.index("{")+1]+"\n"+"\n".join("\t"+r for r in rows)+"\n}"
    print(line+"\n")
print("vacask_model_params :: proc(module: string) -> []string {")
print("\tswitch module {")
for mn,ps in out:
    print(f'\tcase "{mn}": return {mn.upper()}_PARAMS')
print("\t}")
print("\treturn nil")
print("}")
