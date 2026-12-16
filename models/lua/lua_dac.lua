-- Vspice's DAC: code (a voltage, rounded to a whole number, 0 to 2^bits - 1) to
-- vout = vmin + code*LSB, LSB = (vmax - vmin)/2^bits: what lua_adc's vq is for the same code.
-- With fs above 0 the code is read at fs and held (a zero-order hold); fs = 0 follows it at
-- once.
--   bits          resolution
--   vmin, vmax    output range (V)
--   fs            update rate (Hz), 0: none
--   tr            time the output takes to change after an update (s)
block = {
  inputs  = { {"code", "int"} },
  outputs = { {"vout", "double"} },
  params  = { bits = 8, vmin = 0, vmax = 1, fs = 0, tr = 10e-9 },
}

-- An output that follows its target tr later: it ramps over tr between two time points.
local function follow(o, t, target, tr, eps)
  if target ~= o.target then o.target, o.at = target, t + tr end
  if o.at and t >= o.at - eps then o.shown, o.at = o.target, nil end
  return o.shown
end

local function convert(code, params)
  local n = 2 ^ math.floor(params.bits)
  code = math.max(0, math.min(n - 1, code))
  return params.vmin + code * (params.vmax - params.vmin) / n
end

function setup(state, params)
  assert(params.bits >= 1 and params.bits <= 32, "bits must be 1 to 32")
  assert(params.fs >= 0, "fs must not be below 0")
  state.next = 0 -- the next update's time
  state.vout = { shown = params.vmin, target = params.vmin }
end

function main(t, inp, out, state, params)
  if params.fs == 0 then
    out.vout = convert(inp.code, params)
    return
  end
  local Ts = 1 / params.fs
  local eps = Ts * 1e-9
  local v = state.vout.target
  if t >= state.next - eps then
    v = convert(inp.code, params)
    while state.next <= t + eps do state.next = state.next + Ts end
  end
  out.vout = follow(state.vout, t, v, params.tr, eps)
end

-- Lands on each update and on the end of the output's change.
function max_step(t, state, params)
  if params.fs == 0 then return nil end
  local eps = 1e-9 / params.fs
  local h = state.next - t
  if state.vout.at then h = math.min(h, state.vout.at - t) end
  return math.max(h, eps)
end
