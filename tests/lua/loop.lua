-- loop: never returns; the instruction limit stops it
block = { outputs = { {"y"} } }
function step(t, inp, out, state, params)
  while true do end
end
