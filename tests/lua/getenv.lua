-- getenv: os.getenv is beyond the sandbox: only with settings.edn :simulation :lua-full-access
block = { outputs = { {"y"} } }
function main(t, inp, out, state, params)
  out.y = os.getenv("PATH") and 1 or 0
end
