-- shaper: the input mapped through curve.csv (beside the schematic), with the module interp
-- (in the models folder): reads a file, requires a module, uses the clock
local interp = require("interp")
block = {
  inputs  = { {"vin", "double"} },
  outputs = { {"vout", "double"} },
}
function setup(state, params)
  state.curve = {}
  for line in io.lines("curve.csv") do
    local x, y = line:match("([^,]+),([^,]+)")
    if tonumber(x) then table.insert(state.curve, {tonumber(x), tonumber(y)}) end
  end
  state.started = os.clock()
end
function main(t, inp, out, state, params)
  out.vout = interp.at(state.curve, inp.vin)
end
