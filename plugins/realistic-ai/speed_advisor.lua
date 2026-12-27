-- Advisory speed smoothing. Risk classification remains immediate; this module never controls the simulator.
local M = {}
function M.new(rise_rate, fall_rate)
    return setmetatable({rise_rate=math.max(0, tonumber(rise_rate) or 2.5),
        fall_rate=math.max(0, tonumber(fall_rate) or 4.0), values={}}, {__index=M})
end
function M.reset(self, key, value) self.values[key] = tonumber(value) end
function M.update(self, key, target, dt)
    target = math.max(0, tonumber(target) or 0)
    dt = math.max(0, tonumber(dt) or 0)
    local current = self.values[key]
    if current == nil then self.values[key] = target; return target end
    if target <= current then current = math.max(target, current - self.fall_rate * dt)
    else current = math.min(target, current + self.rise_rate * dt) end
    self.values[key] = current
    return current
end
return M
