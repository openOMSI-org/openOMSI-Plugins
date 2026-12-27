-- Read-only inspection of script variables on a selected AI vehicle.
local M = {}

local VARIABLES = {
    "Throttle",
    "Brake",
    "Velocity",
    "AI_Engine",
    "AI_Motor",
    "Brakeforce",
    "M_Wheel"
}

function M.inspect(api, vehicle_id)
    local result = {}
    if type(api) ~= "table" or type(api.other_var) ~= "function" then
        return result, "omsi.other_var API unavailable"
    end
    if type(vehicle_id) ~= "number" then
        return result, "invalid AI vehicle ID"
    end

    for _, name in ipairs(VARIABLES) do
        local ok, value = pcall(api.other_var, vehicle_id, name)
        if ok and type(value) == "number" then
            result[#result + 1] = { name = name, available = true, value = value }
        elseif ok then
            result[#result + 1] = { name = name, available = false }
        else
            result[#result + 1] = { name = name, available = false, error = tostring(value) }
        end
    end
    return result
end

function M.variables()
    local copy = {}
    for i, name in ipairs(VARIABLES) do copy[i] = name end
    return copy
end

return M
