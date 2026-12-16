-- Vspice's comparator: out is vhigh while inp is above inn, with hysteresis (split evenly
-- about inn) and a delay td from the crossing to the output. For current-mode control it has
-- leading-edge blanking: for tblank after each rising edge of blank (the switch turning on),
-- out stays at vlow. Tie blank to ground when it is not needed.
--   hyst          hysteresis (V)
--   td            delay from the crossing to the output starting to switch (s)
--   tr            time the output takes to switch (s)
--   tblank        blanking time after a rising edge of blank (s)
--   vhigh, vlow   the output's levels (V)
block = {
  inputs  = { {"inp", "double"}, {"inn", "double"}, {"blank", "bool"} },
  outputs = { {"out", "double"} },
  params  = { hyst = 0, td = 0, tr = 10e-9, tblank = 0, vhigh = 1, vlow = 0 },
}

-- An output that follows its target tr later: it ramps over tr between two time points.
local function follow(o, t, target, tr, eps)
  if target ~= o.target then o.target, o.at = target, t + tr end
  if o.at and t >= o.at - eps then o.shown, o.at = o.target, nil end
  return o.shown
end

function setup(state, params)
  assert(params.hyst >= 0 and params.td >= 0 and params.tblank >= 0, "hyst, td and tblank must not be below 0")
  state.q = false  -- the decision, at the crossing
  state.y = false  -- the decision td later
  state.bl = -1    -- blanked until then
  state.out = { shown = params.vlow, target = params.vlow }
end

function main(t, inp, out, state, params)
  local eps = 1e-15
  local vd = inp.inp - inp.inn
  local q = state.q
  if q and vd < -params.hyst / 2 then q = false
  elseif not q and vd > params.hyst / 2 then q = true end
  if q ~= state.q then
    state.q = q
    state.at, state.to = t + params.td, q
  end
  if state.at and t >= state.at - eps then state.y, state.at = state.to, nil end
  if inp.blank and not state.bp then state.bl = t + params.tblank end
  state.bp = inp.blank
  local high = state.y and t >= state.bl - eps
  out.out = follow(state.out, t, high and params.vhigh or params.vlow, params.tr, eps)
end

-- Lands on the delayed decision, the end of the blanking and the end of the output's switching.
function max_step(t, state, params)
  local h = math.huge
  for _, x in ipairs({ state.at or -1, state.bl, state.out.at or -1 }) do
    if x > t then h = math.min(h, x - t) end
  end
  if h == math.huge then return nil end
  return math.max(h, 1e-15)
end
