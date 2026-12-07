-- Awareness of a single stopped AI vehicle ahead.
-- The API does not identify parked/broken-down vehicles, so this module reports
-- only an observed stationary vehicle and emits a conservative advisory.
local M = {}

local function finite(v)
    local n = tonumber(v)
    return n and n == n and n ~= math.huge and n ~= -math.huge
end

local function angle_delta(a, b)
    return math.abs((a - b + 180) % 360 - 180)
end

local function project(ego, other)
    local radians = math.rad(ego.heading)
    local fx, fy = math.sin(radians), math.cos(radians)
    local dx, dy = other.x - ego.x, other.y - ego.y
    return dx * fx + dy * fy, math.abs(dx * fy - dy * fx)
end

function M.evaluate(observations, cfg)
    cfg = cfg or {}
    local advisories = {}
    local summary = {vehicles=0, approaches=0}
    local max_distance = tonumber(cfg.lookahead_metres) or 65
    local min_distance = tonumber(cfg.minimum_ahead_metres) or 7
    local max_lateral = tonumber(cfg.max_lateral_metres) or 3
    local max_heading = tonumber(cfg.max_heading_difference_degrees) or 22
    local max_vertical = tonumber(cfg.max_vertical_separation_metres) or 3.5
    local stopped_speed = tonumber(cfg.stopped_speed_kmh) or 1
    local min_standing = tonumber(cfg.minimum_standing_seconds) or 3
    local approach_speed = tonumber(cfg.approach_speed_kmh) or 8
    local brake_distance = tonumber(cfg.brake_early_distance_metres) or 28
    local vehicles = {}

    for _, observation in ipairs(observations or {}) do
        local v = observation.vehicle
        if v and v.id ~= nil and finite(v.x) and finite(v.y)
            and finite(v.heading) and finite(v.speed) then
            vehicles[#vehicles + 1] = v
            summary.vehicles = summary.vehicles + 1
        end
    end

    for _, ego in ipairs(vehicles) do
        if ego.speed >= approach_speed then
            local nearest
            for _, other in ipairs(vehicles) do
                if other.id ~= ego.id and other.speed <= stopped_speed
                    and (tonumber(other.standing) or 0) >= min_standing
                    and angle_delta(ego.heading, other.heading) <= max_heading
                    and (ego.z == nil or other.z == nil
                        or math.abs(ego.z - other.z) <= max_vertical) then
                    local ahead, lateral = project(ego, other)
                    if ahead >= min_distance and ahead <= max_distance
                        and lateral <= max_lateral
                        and (not nearest or ahead < nearest.distance) then
                        nearest = {id=other.id, distance=ahead, lateral=lateral,
                            standing=other.standing, kind=other.kind}
                    end
                end
            end
            if nearest then
                local action = nearest.distance <= brake_distance and "BRAKE_EARLY" or "EASE_OFF"
                local target = math.min(ego.speed,
                    8 + math.max(0, nearest.distance - min_distance) * 0.45)
                advisories[ego.id] = {
                    vehicle_id=ego.id, action=action,
                    confidence=nearest.distance <= brake_distance and 0.82 or 0.72,
                    reason="stationary_vehicle_ahead",
                    obstacle_vehicle_id=nearest.id,
                    distance_to_obstacle_metres=nearest.distance,
                    obstacle_standing_seconds=nearest.standing,
                    target_speed_advisory=target,
                    mode="STOPPED_VEHICLE_AWARENESS"
                }
                summary.approaches = summary.approaches + 1
            end
        end
    end
    return advisories, summary
end

return M
