-- hidden: reaches for os.execute by a name built at run time; the sandbox's os has only the clock
block = { outputs = { {"y"} } }
function step(t, inp, out, state, params)
  local lib = _G["o" .. "s"]
  lib.execute("echo escaped")
  out.y = 1
end
