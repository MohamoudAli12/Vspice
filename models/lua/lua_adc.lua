-- Vspice's ADC: vin sampled at fs and held, quantized to bits bits between vmin and vmax.
-- code is the output code (0 to 2^bits - 1) as a voltage, vq the voltage that code stands
-- for (vmin + code*LSB, LSB = (vmax - vmin)/2^bits; codes change half an LSB past each step,
-- as an ideal converter's do). fs = 0 quantizes at every time point (no sample-and-hold).
--   bits          resolution
--   vmin, vmax    input range (V)
--   fs            sample rate (Hz), 0: none
--   tr            time the outputs take to change after a sample (s)
block = {
  inputs  = { {"vin", "double"} },
  outputs = { {"code", "int"}, {"vq", "double"} },
  params  = { bits = 8, vmin = 0, vmax = 1, fs = 1e6, tr = 10e-9 },
}

-- An output that follows its target tr later: it ramps over tr between two time points.
local function follow(o, t, target, tr, eps)
  if target ~= o.target then o.target, o.at = target, t + tr end
  if o.at and t >= o.at - eps then o.shown, o.at = o.target, nil end
  return o.shown
end

local function quantize(v, params)
  local n = 2 ^ math.floor(params.bits)
  local lsb = (params.vmax - params.vmin) / n
  local code = math.floor((v - params.vmin) / lsb + 0.5)
  code = math.max(0, math.min(n - 1, code))
  return code, params.vmin + code * lsb
end

function setup(state, params)
  assert(params.bits >= 1 and params.bits <= 32, "bits must be 1 to 32")
  assert(params.vmax > params.vmin, "vmax must be above vmin")
  assert(params.fs >= 0, "fs must not be below 0")
  state.next = 0 -- the next sample's time
  local code, vq = quantize(params.vmin, params)
  state.code = { shown = code, target = code }
  state.vq = { shown = vq, target = vq }
end

function main(t, inp, out, state, params)
  if params.fs == 0 then
    out.code, out.vq = quantize(inp.vin, params)
    return
  end
  local Ts = 1 / params.fs
  local eps = Ts * 1e-9
  local code, vq = state.code.target, state.vq.target
  if t >= state.next - eps then
    code, vq = quantize(inp.vin, params)
    while state.next <= t + eps do state.next = state.next + Ts end
  end
  out.code = follow(state.code, t, code, params.tr, eps)
  out.vq = follow(state.vq, t, vq, params.tr, eps)
end

-- Lands on each sample and on the end of the outputs' change.
function max_step(t, state, params)
  if params.fs == 0 then return nil end
  local eps = 1e-9 / params.fs
  local h = state.next - t
  if state.vq.at then h = math.min(h, state.vq.at - t) end
  return math.max(h, eps)
end
