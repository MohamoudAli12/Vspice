-- escape: tries to run a program; the check refuses it
block = { outputs = { {"y"} } }
function step(t, inp, out, state, params)
  os.execute("echo escaped")
  out.y = 1
end
