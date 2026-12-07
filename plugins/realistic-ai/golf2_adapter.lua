-- Read-only adapter for the supplied VW_Golf_2 / AI_Cars script pair.
-- Equations mirror AI_Cars/main_AI.osc and VW_Golf_2/script/AI_constfile.txt.
local M = {}

local CURVE = {
    {-40, 2}, {0, 0.3}, {15, 1}, {17, 0.8},
    {40, 1}, {42, 0.8}, {68, 1}, {70, 0.8}, {220, 2}
}

local function curve_value(x)
    if x <= CURVE[1][1] then return CURVE[1][2] end
    for i = 1, #CURVE - 1 do
        local a, b = CURVE[i], CURVE[i + 1]
        if x <= b[1] then
            local ratio = (x - a[1]) / (b[1] - a[1])
            return a[2] + (b[2] - a[2]) * ratio
        end
    end
    return CURVE[#CURVE][2]
end

local function check(label, actual, expected, tolerance)
    if type(actual) ~= "number" or type(expected) ~= "number" then
        return {label=label, status="NOT AVAILABLE"}
    end
    local ok = math.abs(actual - expected) <= tolerance * math.max(1, math.abs(expected))
    return {label=label, status=ok and "MATCH" or "MISMATCH",
        actual=actual, expected=expected}
end

function M.audit(raw)
    raw = raw or {}
    local throttle, brake, velocity = raw.Throttle, raw.Brake, raw.Velocity
    local result = {}
    if type(throttle) == "number" and type(velocity) == "number" then
        local expected_wheel = throttle * 1000 * (1 - velocity / 190)
        local expected_motor = math.max(throttle, 0.7) * curve_value(velocity)
        result[#result + 1] = check("M_Wheel", raw.M_Wheel, expected_wheel, 0.02)
        result[#result + 1] = check("AI_Motor", raw.AI_Motor, expected_motor, 0.02)
    else
        result[#result + 1] = {label="M_Wheel", status="NEEDS Throttle + Velocity"}
        result[#result + 1] = {label="AI_Motor", status="NEEDS Throttle + Velocity"}
    end
    if type(brake) == "number" then
        result[#result + 1] = check("Brakeforce", raw.Brakeforce, brake * 10000, 0.02)
    else
        result[#result + 1] = {label="Brakeforce", status="NEEDS Brake"}
    end
    return result
end

function M.motor_curve_value(velocity)
    if type(velocity) ~= "number" then return nil end
    return curve_value(velocity)
end

return M
