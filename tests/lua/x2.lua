-- x2: a gain block (the example of a Lua block): out = gain * inp
block = {
  inputs  = { {"inp", "double"} },
  outputs = { {"out", "double"} },
  params  = { gain = 2 },
}

function main(t, inp, out, state, params)
  out.out = params.gain * inp.inp
end
