-- Vspice's RMS and average meter: over each window (one period of the signal, 1/f, or a
-- whole number of them), rms = sqrt(mean of vin^2) and avg = mean of vin, held until the next
-- window ends; both are 0 during the first window.
--   window        the averaging time (s)
block = {
  inputs  = { {"vin", "double"} },
  outputs = { {"rms", "double"}, {"avg", "double"} },
  params  = { window = 1e-3 },
}

function setup(state, params)
  assert(params.window > 0, "window must be above 0")
  state.wend = params.window -- the window's end
  state.s1, state.s2 = 0, 0  -- the integrals of vin and vin^2 so far in the window
  state.rms, state.avg = 0, 0
end

-- vin taken as a straight line between time points: the integrals of the piece from a to b.
local function add(state, ta, va, tb, vb)
  local dt = tb - ta
  state.s1 = state.s1 + dt * (va + vb) / 2
  state.s2 = state.s2 + dt * (va * va + va * vb + vb * vb) / 3
end

function main(t, inp, out, state, params)
  local w = params.window
  local eps = w * 1e-9
  local v = inp.vin
  if state.tp ~= nil and t > state.tp then
    local ta, va = state.tp, state.vp
    -- each window ended since the last point: its averages, then the next window
    while t >= state.wend - eps do
      local vw = va + (v - va) * (state.wend - ta) / (t - ta)
      add(state, ta, va, state.wend, vw)
      state.avg = state.s1 / w
      state.rms = math.sqrt(math.max(state.s2 / w, 0))
      state.s1, state.s2 = 0, 0
      ta, va = state.wend, vw
      state.wend = state.wend + w
    end
    add(state, ta, va, t, v)
  end
  state.tp, state.vp = t, v
  out.rms, out.avg = state.rms, state.avg
end

-- Lands on each window's end.
function max_step(t, state, params)
  return math.max(state.wend - t, params.window * 1e-9)
end
