-- Vspice's discrete PID controller: out = kp*e + ki*(sum of e*Ts) + kd*(e - e_last)/Ts with
-- e = ref - fb, sampled at fs and held between samples (as a microcontroller's control loop
-- runs). The integral stops growing while the output is at a limit (anti-windup).
--   fs            sample rate (Hz)
--   kp, ki, kd    gains (ki in 1/s, kd in s)
--   umin, umax    the output's limits
--   u0            the output before the first sample
--   tr            time the output takes to change after a sample (s)
block = {
  inputs  = { {"ref", "double"}, {"fb", "double"} },
  outputs = { {"out", "double"} },
  params  = { fs = 100e3, kp = 1, ki = 0, kd = 0, umin = 0, umax = 1, u0 = 0, tr = 10e-9 },
}

-- An output that follows its target tr later: it ramps over tr between two time points.
local function follow(o, t, target, tr, eps)
  if target ~= o.target then o.target, o.at = target, t + tr end
  if o.at and t >= o.at - eps then o.shown, o.at = o.target, nil end
  return o.shown
end

function setup(state, params)
  assert(params.fs > 0, "fs must be above 0")
  assert(params.umin <= params.umax, "umin must not be above umax")
  local u0 = math.max(params.umin, math.min(params.umax, params.u0))
  state.next = 0 -- the next sample's time
  state.i = 0    -- the integral term
  state.out = { shown = u0, target = u0 }
end

function main(t, inp, out, state, params)
  local Ts = 1 / params.fs
  local eps = Ts * 1e-9
  local target = state.out.target
  if t >= state.next - eps then
    local e = inp.ref - inp.fb
    local d = state.e and params.kd * (e - state.e) / Ts or 0
    local i = state.i + params.ki * e * Ts
    local u = params.kp * e + i + d
    -- anti-windup: at a limit, the integral is not taken further into it
    if u > params.umax then
      u = params.umax
      if e > 0 then i = state.i end
    elseif u < params.umin then
      u = params.umin
      if e < 0 then i = state.i end
    end
    state.i, state.e, target = i, e, u
    while state.next <= t + eps do state.next = state.next + Ts end
  end
  out.out = follow(state.out, t, target, params.tr, eps)
end

-- Lands on each sample and on the end of the output's change.
function max_step(t, state, params)
  local eps = 1e-9 / params.fs
  local h = state.next - t
  if state.out.at then h = math.min(h, state.out.at - t) end
  return math.max(h, eps)
end
