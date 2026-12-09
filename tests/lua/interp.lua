-- interp: a module (no block table) for require: linear interpolation in a table of {x, y}
local M = {}
function M.at(tbl, x)
  if x <= tbl[1][1] then return tbl[1][2] end
  for k = 2, #tbl do
    if x <= tbl[k][1] then
      local a, b = tbl[k - 1], tbl[k]
      return a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
    end
  end
  return tbl[#tbl][2]
end
return M
