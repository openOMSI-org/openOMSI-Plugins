-- Stable, session-local human-like driver profiles.
-- Profiles are deterministic per vehicle ID and vehicle class.
local M = {}
local cache = {}
local function unit_value(id, salt)
    local numeric_id = tonumber(id) or 0
    local n = math.abs((numeric_id * 7919 + salt * 104729) % 1000003)
    return n / 1000003
end
local class_traits = {
    car = {headway=0.00, caution=0.00, braking=0.00},
    taxi = {headway=0.00, caution=0.00, braking=0.00},
    bus = {headway=0.45, caution=0.08, braking=0.12},
    timetable_bus = {headway=0.50, caution=0.10, braking=0.14},
    truck = {headway=0.65, caution=0.12, braking=0.18},
    tram = {headway=0.60, caution=0.10, braking=0.16},
    bicycle = {headway=0.20, caution=0.05, braking=0.04}
}
local function build_profile(id, kind)
    local roll = unit_value(id, 17)
    local temperament = roll < 0.22 and "CAUTIOUS"
        or (roll < 0.72 and "NORMAL" or (roll < 0.90 and "ASSERTIVE" or "HESITANT"))
    local aggression = 0.15 + unit_value(id, 1) * 0.70
    local caution = 0.20 + unit_value(id, 2) * 0.75
    local reaction = 0.25 + unit_value(id, 3) * 0.70
    local following_time = 1.2 + unit_value(id, 4) * 1.8
    if temperament == "CAUTIOUS" then
        aggression, caution, following_time = aggression * 0.78,
            math.min(1.0, caution + 0.12), following_time + 0.25
    elseif temperament == "ASSERTIVE" then
        aggression, caution, following_time = math.min(0.82, aggression + 0.08),
            math.max(0.20, caution - 0.08), math.max(1.2, following_time - 0.15)
    elseif temperament == "HESITANT" then
        aggression, caution, reaction = aggression * 0.82,
            math.min(1.0, caution + 0.08), math.min(0.95, reaction + 0.10)
    end
    local traits = class_traits[kind] or class_traits.car
    caution = math.min(1.0, caution + traits.caution)
    following_time = following_time + traits.headway
    return {
        temperament=temperament, vehicle_class=kind or "unknown",
        aggression=aggression, caution=caution, reaction=reaction,
        following_time=following_time,
        reaction_delay=0.35 + (1.0 - reaction) * 0.75,
        assertiveness=0.25 + aggression * 0.65,
        courtesy=0.30 + unit_value(id, 5) * 0.65,
        acceleration_smoothness=0.45 + unit_value(id, 6) * 0.50,
        braking_comfort=math.min(1.0, 0.40 + unit_value(id, 7) * 0.55 + traits.braking),
        hesitation=temperament == "HESITANT" and 0.25 + unit_value(id, 8) * 0.25
            or 0.05 + unit_value(id, 8) * 0.15
    }
end
function M.get(id, kind)
    if id == nil then id = 0 end
    local key = tostring(id) .. ":" .. tostring(kind or "unknown")
    if cache[key] then return cache[key] end
    cache[key] = build_profile(id, kind)
    return cache[key]
end
function M.clear() cache = {} end
return M
