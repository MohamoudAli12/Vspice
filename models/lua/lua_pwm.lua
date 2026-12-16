-- Vspice's PWM generator: a high-side and a low-side gate signal at a fixed frequency, with
-- dead time before each turns on. duty is a voltage, 0 to 1 for 0 to 100 %, read at the start
-- of each period (as a PWM peripheral's compare register is).
--   freq          switching frequency (Hz)
--   dead          dead time: both outputs low before each one turns on (s)
--   tr            time an output takes to switch (s)
--   vhigh, vlow   the outputs' levels (V)
--   dmin, dmax    the duty's limits (0 to 1)
block = {
  inputs  = { {"duty", "double"} },
  outputs = { {"hi", "double"}, {"lo", "double"} },
  params  = { freq = 100e3, dead = 0, tr = 10e-9, vhigh = 5, vlow = 0, dmin = 0, dmax = 1 },
}

-- An output that follows its target tr later: it ramps over tr between two time points.
local function follow(o, t, target, tr, eps)
  if target ~= o.target then o.target, o.at = target, t + tr end
  if o.at and t >= o.at - eps then o.shown, o.at = o.target, nil end
  return o.shown
end

function setup(state, params)
  assert(params.freq > 0, "freq must be above 0")
  state.t0 = 0 -- this period's start
  state.hi = { shown = params.vlow, target = params.vlow }
  state.lo = { shown = params.vlow, target = params.vlow }
end

-- This period's edges: hi on at 0 and off at ton, lo on at ton + dead and off at T - dead.
local function edges(state, params)
  local T = 1 / params.freq
  local ton = state.d * T
  return T, ton, ton + params.dead, T - params.dead
end

function main(t, inp, out, state, params)
  local T = 1 / params.freq
  local eps = T * 1e-9
  local function duty() return math.max(params.dmin, math.min(params.dmax, inp.duty)) end
  if state.d == nil then state.d = duty() end
  while t >= state.t0 + T - eps do
    state.t0 = state.t0 + T
    state.d = duty()
  end
  local p = t - state.t0
  local _, ton, lon, loff = edges(state, params)
  local hi = p < ton - eps
  local lo = p >= lon - eps and p < loff - eps
  out.hi = follow(state.hi, t, hi and params.vhigh or params.vlow, params.tr, eps)
  out.lo = follow(state.lo, t, lo and params.vhigh or params.vlow, params.tr, eps)
end

-- Lands on each edge and on the end of each output's switching.
function max_step(t, state, params)
  if state.d == nil then return nil end
  local T, ton, lon, loff = edges(state, params)
  local eps = T * 1e-9
  local p = t - state.t0
  local h = T
  for _, e in ipairs({ ton, lon, loff, T }) do
    if e > p + eps then h = math.min(h, e - p) end
  end
  for _, o in ipairs({ state.hi, state.lo }) do
    if o.at then h = math.min(h, o.at - t) end
  end
  return math.max(h, eps)
end
