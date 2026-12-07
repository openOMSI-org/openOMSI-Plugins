-- Advisory decision engine. No vehicle controls are issued.
-- Risk assessment is contextual: queue spacing is not treated as a collision
-- threat unless there is meaningful closing motion or an extremely small gap.
local Profiles = require("driver_profiles")
local TrafficContext = require("traffic_context")
local M = {}

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function classify_risk(vehicle, lead, headway, ttc, context, cfg)
    cfg = cfg or {}
    local gap = math.max(0, lead.gap or math.huge)
    local speed_mps = math.max(0, vehicle.speed or 0) / 3.6
    local closing_speed = context.closing_speed_kmh
    local critical_gap = cfg.critical_gap_metres or 0.5
    local close_gap = cfg.close_gap_metres or 1.5
    local moving_threshold = cfg.moving_speed_kmh or 8.0
    local closing_threshold = cfg.closing_speed_kmh or 3.0

    if gap <= critical_gap then return "critical", "near_contact_gap" end
    if not context.queue and gap <= close_gap and closing_speed >= closing_threshold then
        return "critical", "minimum_gap"
    end
    if not context.queue and vehicle.speed >= moving_threshold then
        if headway and headway <= (cfg.critical_headway_seconds or 0.5) then
            return "critical", "critical_headway"
        end
        if ttc and ttc <= (cfg.critical_ttc_seconds or 2.0) then
            return "critical", "critical_ttc"
        end
    end

    if lead.speed <= (cfg.stationary_lead_speed_kmh or 1.5)
        and speed_mps >= (cfg.stationary_min_speed_mps or 5.0)
        and gap <= math.max(5.0, speed_mps * (cfg.stationary_gap_speed_factor or 0.7)) then
        return "critical", "stationary_lead"
    end

    if not context.queue then
        if vehicle.speed >= moving_threshold and headway
            and headway <= (cfg.warning_headway_seconds or 1.0) then
            return "warning", "short_headway"
        end
        if ttc and ttc <= (cfg.warning_ttc_seconds or 4.0)
            and closing_speed >= closing_threshold then
            return "warning", "short_ttc"
        end
        if gap <= (cfg.warning_gap_metres or 3.0)
            and closing_speed >= closing_threshold then
            return "warning", "closing_short_gap"
        end
    end

    if lead.braking and closing_speed > 0.5 and vehicle.speed >= 3.0
        and gap <= math.max(12.0, speed_mps * 1.5) then
        return "warning", "lead_braking"
    end
    return "none", nil
end

function M.evaluate(observation, cfg)
    cfg = cfg or {}
    local vehicle, lead = observation.vehicle, observation.lead
    local profile = Profiles.get(vehicle.id, vehicle.kind)
    local max_speed = math.max(0, vehicle.max_speed or 0)
    local current_speed = math.max(0, vehicle.speed or 0)
    local target_speed = max_speed * (0.90 + profile.aggression * 0.10)
    local state, safe_gap, risk, risk_reason = "cruise", 0, "none", nil
    local traffic_context

    if vehicle.waiting_for == "light" then
        target_speed, state = 0, "traffic_light"
    elseif vehicle.waiting_for == "yield" then
        target_speed, state = max_speed * 0.30, "give_way"
    elseif vehicle.waiting_for == "people" then
        target_speed, state = 0, "pedestrians"
    elseif vehicle.waiting_for ~= nil and vehicle.waiting_for ~= "lead" then
        target_speed, state = max_speed * 0.45, "other_wait"
    end
    if state == "cruise" then target_speed = target_speed * (1.0 - profile.caution * 0.12) end

    if lead then
        traffic_context = TrafficContext.classify(vehicle, lead, cfg.traffic_context)
        local speed_mps = current_speed / 3.6
        safe_gap = (cfg.following and cfg.following.safe_gap_base_metres or 4.0)
            + speed_mps * profile.following_time
        if lead.gap < safe_gap or vehicle.waiting_for == "lead" or lead.braking then
            state = "following"
            local following_target
            if traffic_context.queue then
                following_target = lead.speed
            else
                following_target = lead.speed + (lead.gap - safe_gap)
                    * (cfg.following and cfg.following.target_distance_gain or 0.8) * 3.6
            end
            target_speed = math.min(target_speed, math.max(0, following_target))
        end
        local headway = lead.time_headway
        if not headway and speed_mps > 0.1 then headway = math.max(0, lead.gap or 0) / speed_mps end
        risk, risk_reason = classify_risk(vehicle, lead, headway,
            lead.time_to_collision, traffic_context, cfg.risk)
    elseif vehicle.waiting_for == "lead" then
        state = "following_unknown"
        target_speed = math.min(target_speed, max_speed * 0.45)
    end
    if vehicle.braking then state = "braking" end
    target_speed = clamp(target_speed, 0, max_speed)

    return {id=vehicle.id, kind=vehicle.kind, state=state,
        current_speed=current_speed, target_speed_advisory=target_speed,
        safe_gap=safe_gap, lead=lead, risk=risk, risk_reason=risk_reason,
        traffic_context=traffic_context, profile=profile}
end

return M
