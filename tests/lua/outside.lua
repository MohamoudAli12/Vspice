-- outside: opens a file outside the schematic's and the models folder; refused. The test
-- writes the file and puts its path for OUTSIDE (a file that is there on every system).
block = { outputs = { {"y"} } }
function setup(state, params)
  state.f = io.open([[OUTSIDE]])
end
function main(t, inp, out, state, params) out.y = 1 end
