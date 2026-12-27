-- Pairwise predictive intersection conflict analysis.
-- Read-only advisory: no map mutation, traffic writes, or actuator commands.
local M = {}
local RightOfWay = require("right_of_way")

local function finite(value)
    local n = tonumber(value)
    return n and n == n and n ~= math.huge and n ~= -math.huge
end

local function clamp(value, lo, hi)
    return math.max(lo, math.min(hi, value))
end

local function heading_delta(a, b)
    return math.abs((a - b + 180) % 360 - 180)
end

local function motion(vehicle)
    if not finite(vehicle.x) or not finite(vehicle.y)
        or not finite(vehicle.heading) or not finite(vehicle.speed) then
        return nil
    end
    local radians = math.rad(vehicle.heading)
    local speed = math.max(0, vehicle.speed) / 3.6
    return {
        x = vehicle.x, y = vehicle.y, z = finite(vehicle.z) and vehicle.z or nil,
        vx = math.sin(radians) * speed,
        vy = math.cos(radians) * speed,
        speed = speed,
        heading = vehicle.heading,
        width = math.max(1.4, tonumber(vehicle.width) or 2.2),
        length = math.max(2.0, tonumber(vehicle.length) or 4.5),
        waiting_for = vehicle.waiting_for,
        standing = math.max(0, tonumber(vehicle.standing) or 0),
        id = vehicle.id,
        kind = vehicle.kind or "car",
        is_external = vehicle.is_external == true
    }
end

local function dot(ax, ay, bx, by)
    return ax * bx + ay * by
end

local function half_extent(vehicle, nx, ny)
    local radians = math.rad(vehicle.heading)
    local fx, fy = math.sin(radians), math.cos(radians)
    local rx, ry = math.cos(radians), -math.sin(radians)
    return 0.5 * (vehicle.length * math.abs(dot(nx, ny, fx, fy))
        + vehicle.width * math.abs(dot(nx, ny, rx, ry)))
end


function M.evaluate(observations, cfg)
    cfg = cfg or {}
    local vehicles = {}
    for _, observation in ipairs(observations or {}) do
        local v = observation.vehicle
        if v and v.id ~= nil then
            local p = motion(v)
            if p then
                p.vehicle = v
                vehicles[#vehicles + 1] = p
            end
        end
    end

    local advisories = {}
    local summary = {vehicles=#vehicles, pairs_checked=0, conflicts=0, yielding=0,
        braking=0, easing=0, native_control_skips=0, external_conflicts=0, player_conflicts=0, priority_unknown=0, courtesy_priorities=0}
    local horizon = clamp(tonumber(cfg.horizon_seconds) or 4.0, 1.0, 8.0)
    local min_time = tonumber(cfg.minimum_conflict_time_seconds) or 0.35
    local max_angle = tonumber(cfg.maximum_crossing_angle_degrees) or 150
    local min_angle = tonumber(cfg.minimum_crossing_angle_degrees) or 30
    local base_clearance = tonumber(cfg.clearance_metres) or 1.0
    local class_clearance = cfg.vehicle_class_clearance_metres or {}

    for i = 1, #vehicles - 1 do
        local a = vehicles[i]
        for j = i + 1, #vehicles do
            local b = vehicles[j]
            local angle = heading_delta(a.heading, b.heading)
            local stopped_speed = tonumber(cfg.courtesy_stopped_speed_mps) or 0.35
            local courtesy_wait = tonumber(cfg.courtesy_wait_seconds) or 8.0
            local a_waited = a.speed <= stopped_speed and a.standing >= courtesy_wait
                and a.waiting_for == nil and not a.is_external
            local b_waited = b.speed <= stopped_speed and b.standing >= courtesy_wait
                and b.waiting_for == nil and not b.is_external
            local a_participates = a.speed >= (cfg.minimum_vehicle_speed_mps or 0.7) or a_waited
            local b_participates = b.speed >= (cfg.minimum_vehicle_speed_mps or 0.7) or b_waited
            if angle >= min_angle and angle <= max_angle
                and a_participates and b_participates then
                summary.pairs_checked = summary.pairs_checked + 1
                local rx, ry = b.x - a.x, b.y - a.y
                local vx, vy = b.vx - a.vx, b.vy - a.vy
                local vv = vx * vx + vy * vy
                if vv > 0.04 then
                    local t = clamp(-dot(rx, ry, vx, vy) / vv, 0, horizon)
                    if t >= min_time and t <= horizon then
                        local ax, ay = a.x + a.vx * t, a.y + a.vy * t
                        local bx, by = b.x + b.vx * t, b.y + b.vy * t
                        local separation = math.sqrt((bx - ax)^2 + (by - ay)^2)
                        local nx, ny
                        if separation > 0.001 then
                            nx, ny = (bx - ax) / separation, (by - ay) / separation
                        else
                            local relative_speed = math.sqrt(vv)
                            nx, ny = -vx / relative_speed, -vy / relative_speed
                        end
                        local clearance = half_extent(a, nx, ny)
                            + half_extent(b, nx, ny) + base_clearance
                            + (tonumber(class_clearance[a.kind]) or 0)
                            + (tonumber(class_clearance[b.kind]) or 0)
                        local vertical_clear = not (a.z and b.z)
                            or math.abs(a.z - b.z) <= (cfg.maximum_vertical_separation_metres or 3.5)
                        if vertical_clear and separation <= clearance then
                            summary.conflicts = summary.conflicts + 1
                            if a.is_external or b.is_external then
                                summary.player_conflicts = summary.player_conflicts + 1
                            end
                            local midpoint = {x=(ax + bx) * 0.5, y=(ay + by) * 0.5}
                            local loser, winner, priority, priority_confidence
                            -- A vehicle stopped at an uncontrolled conflict approach
                            -- for long enough may be given a chance to proceed. Geometry
                            -- must already predict a real conflict; native wait states
                            -- and the player vehicle are never overridden.
                            if a_waited and not b_waited then
                                loser, winner = b, a
                                priority, priority_confidence = "courtesy_after_wait", 0.72
                            elseif b_waited and not a_waited then
                                loser, winner = a, b
                                priority, priority_confidence = "courtesy_after_wait", 0.72
                            else
                                loser, winner, priority, priority_confidence =
                                    RightOfWay.resolve(a, b, midpoint, cfg)
                                -- Fairness fallback is deliberately narrow: only when
                                -- both AI vehicles have been stopped/creeping for the
                                -- courtesy interval AND legal/geometric priority is
                                -- unresolved. It never overrides signals, native yield,
                                -- a known right-of-way winner, or an occupied junction.
                                local advantage = tonumber(cfg.courtesy_wait_advantage_seconds) or 4.0
                                if not loser and priority == "priority_ambiguous"
                                    and a_waited and b_waited
                                    and math.abs(a.standing - b.standing) >= advantage then
                                    if a.standing > b.standing then
                                        loser, winner = b, a
                                    else
                                        loser, winner = a, b
                                    end
                                    priority, priority_confidence = "courtesy_longest_wait", 0.68
                                    summary.courtesy_priorities = summary.courtesy_priorities + 1
                                end
                            end
                            if not loser then
                                summary.native_control_skips = summary.native_control_skips + 1
                                summary.priority_unknown = summary.priority_unknown + 1
                            elseif loser.is_external then
                                summary.external_conflicts = summary.external_conflicts + 1
                            else
                                local action, urgency
                                if t <= (cfg.stop_threshold_seconds or 1.35) then
                                    action, urgency = "STOP", 3
                                elseif t <= (cfg.brake_threshold_seconds or 2.8) then
                                    action, urgency = "BRAKE_EARLY", 2
                                else
                                    action, urgency = "EASE_OFF", 1
                                end
                                local existing = advisories[loser.id]
                                if not existing or urgency > existing.urgency
                                    or (urgency == existing.urgency and t < existing.time_to_conflict) then
                                    advisories[loser.id] = {
                                        vehicle_id=loser.id, action=action, confidence=math.min(priority_confidence or 0.6, clamp(0.92 - t * 0.035, 0.65, 0.92)),
                                        reason="intersection_conflict", priority_rule=priority, priority_confidence=priority_confidence,
                                        winner_id=winner.id, time_to_conflict=t,
                                        predicted_separation=separation, clearance=clearance,
                                        urgency=urgency, mode="PREDICTIVE_INTERSECTION"
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    for _, advisory in pairs(advisories) do
        if advisory.action == "STOP" then summary.yielding = summary.yielding + 1
        elseif advisory.action == "BRAKE_EARLY" then summary.braking = summary.braking + 1
        else summary.easing = summary.easing + 1 end
    end
    return advisories, summary
end

return M
