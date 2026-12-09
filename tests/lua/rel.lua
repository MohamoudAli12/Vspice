-- rel: full access, relative paths: reads curve.csv and writes log.txt beside the schematic
block = { outputs = { {"y", "double"} } }
function setup(state, params)
  local n = 0
  for l in io.lines("curve.csv") do n = n + 1 end
  local f = assert(io.open("log.txt", "w"))
  f:write("lines " .. n .. "\n")
  f:close()
  state.n = n
end
function step(t, inp, out, state, params) out.y = state.n end
