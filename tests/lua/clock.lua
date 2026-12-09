-- clock: no inputs; q toggles every `half` seconds and count counts the edges. Keeps state
-- between time points, and max_step makes the simulator land on each edge.
block = {
  inputs  = {},
  outputs = { {"q", "bool"}, {"count", "int"} },
  params  = { half = 0.5e-3 },
}

function setup(state, params)
  state.next = params.half
  state.q = false
  state.n = 0
end

function step(t, inp, out, state, params)
  if t >= state.next then
    state.q = not state.q
    state.n = state.n + 1
    state.next = state.next + params.half
  end
  out.q = state.q
  out.count = state.n
end

function max_step(t, state, params)
  return math.max(state.next - t, 1e-9)
end
