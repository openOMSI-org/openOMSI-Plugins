-- Read-only inspection of script variables on a selected AI vehicle.
-- This module deliberately never calls omsi.set_other_var().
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

-- Performs a reversible write/read-back test. The original value is restored
-- immediately in the same callback, before the next simulation update.
function M.test_write(api, vehicle_id, variable_name, test_value)
    if type(api) ~= "table" or type(api.other_var) ~= "function"
        or type(api.set_other_var) ~= "function" then
        return false, "read/write API unavailable"
    end
    if type(vehicle_id) ~= "number" or type(test_value) ~= "number" then
        return false, "invalid vehicle ID or test value"
    end

    local read_ok, original = pcall(api.other_var, vehicle_id, variable_name)
    if not read_ok or type(original) ~= "number" then
        return false, "original variable is not readable"
    end

    local write_ok, accepted = pcall(api.set_other_var, vehicle_id, variable_name, test_value)
    if not write_ok then
        return false, "write raised an error: " .. tostring(accepted)
    end
    if accepted ~= true then
        return false, "openOMSI rejected the write or variable is unavailable"
    end

    local verify_ok, observed = pcall(api.other_var, vehicle_id, variable_name)
    local restore_ok, restored = pcall(api.set_other_var, vehicle_id, variable_name, original)
    local final_ok, final_value = pcall(api.other_var, vehicle_id, variable_name)

    if not restore_ok or restored ~= true then
        return false, "write accepted, but restoring the original value failed"
    end
    if not verify_ok then
        return false, "write accepted; immediate read-back failed"
    end
    if not final_ok or type(final_value) ~= "number" then
        return false, "original value restored; final read-back unavailable"
    end

    return true, {
        original = original,
        requested = test_value,
        observed = observed,
        restored = final_value,
        write_visible = type(observed) == "number" and math.abs(observed - test_value) < 0.0001,
        restore_visible = math.abs(final_value - original) < 0.0001
    }
end


function M.variables()
    local copy = {}
    for i, name in ipairs(VARIABLES) do copy[i] = name end
    return copy
end

return M
