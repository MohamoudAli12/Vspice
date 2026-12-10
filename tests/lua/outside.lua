-- outside: opens a file outside the schematic's and the models folder; refused
block = { outputs = { {"y"} } }
function setup(state, params)
  state.f = io.open("/etc/hostname")
end
function main(t, inp, out, state, params) out.y = 1 end
