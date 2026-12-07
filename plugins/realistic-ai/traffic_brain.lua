-- Per-vehicle behavioural planner for AI traffic.
-- Produces decisions only: this module never writes simulator variables.
local Decision = require("decision_engine")
local Profiles = require("driver_profiles")
local M = {}

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function has_reason(advisory, prefix)
    for _, reason in ipairs((advisory and advisory.reasons) or {}) do
        if string.sub(reason, 1, #prefix) == prefix then return true end
    end
    return false
end

function M.evaluate(observation, prediction, cfg, strategy, intersection, calibration, maneuver, lead_maneuvers)
    local base = Decision.evaluate(observation, cfg)
    local v, lead = observation.vehicle, observation.lead
    local base_profile = Profiles.get(v.id, v.kind)
    local profile = {}
    for key, value in pairs(base_profile) do profile[key] = value end
    -- Apply telemetry-derived comfort adjustments only after sufficient evidence.
    -- They can make following/braking more conservative, never less conservative.
    local class_key = tostring(v.kind or "unknown")
    local brake_stats = calibration and calibration.braking
        and calibration.braking.classes and calibration.braking.classes[class_key]
    local gap_stats = calibration and calibration.following
        and calibration.following.classes and calibration.following.classes[class_key]
    local adaptive_enabled = not cfg.adaptive_driver_behaviour
        or cfg.adaptive_driver_behaviour.enabled ~= false
    local minimum_confidence = (cfg.adaptive_driver_behaviour
        and cfg.adaptive_driver_behaviour.minimum_confidence) or 0.75
    if adaptive_enabled and brake_stats and (brake_stats.confidence or 0) >= minimum_confidence
        and type(brake_stats.recommended_braking_comfort) == "number" then
        local strength = math.min(1, brake_stats.confidence)
        local recommended = math.max(profile.braking_comfort,
            brake_stats.recommended_braking_comfort)
        profile.braking_comfort = clamp(profile.braking_comfort
            + (recommended - profile.braking_comfort) * strength,
            profile.braking_comfort, 0.90)
    end
    if adaptive_enabled and gap_stats and (gap_stats.confidence or 0) >= minimum_confidence
        and type(gap_stats.recommended_following_time_seconds) == "number" then
        local strength = math.min(1, gap_stats.confidence)
        local recommended = math.max(profile.following_time,
            gap_stats.recommended_following_time_seconds)
        profile.following_time = clamp(profile.following_time
            + (recommended - profile.following_time) * strength,
            profile.following_time, 5.0)
    end
    profile.calibration_applied = adaptive_enabled and ((brake_stats and (brake_stats.confidence or 0) >= minimum_confidence)
        or (gap_stats and (gap_stats.confidence or 0) >= minimum_confidence) or false)
    local speed = math.max(0, v.speed or 0)
    local target = base.target_speed_advisory or speed
    local state, action = "CRUISE", "MAINTAIN"
    local reason = "clear_road"

    if v.waiting_for == "light" or v.waiting_for == "people" then
        state, action, reason, target = "STOPPING", "STOP", "native_wait_state", 0
    elseif v.waiting_for == "yield" then
        state, action, reason = "YIELDING", "YIELD", "native_yield_state"
        target = math.min(target, math.max(0, (v.max_speed or speed) * 0.30))
    elseif lead then
        local lead_maneuver = lead_maneuvers and lead_maneuvers[lead.id]
        local lead_decelerating = lead_maneuver and lead_maneuver.state == "DECELERATING"
        state, action, reason = "FOLLOWING", "FOLLOW", "lead_vehicle"
        if lead.gap <= (cfg.emergency_gap_metres or 2.5) then
            state, action, reason, target = "STOPPING", "STOP", "emergency_gap", 0
        elseif (lead.braking or lead_decelerating) and speed > (lead.speed or 0) then
            local anticipation_gap = math.max(base.safe_gap or 0, 0)
                * (1.0 + profile.reaction_delay * 0.35 + profile.reaction * 0.35)
            if lead.gap <= anticipation_gap then
                state, action, reason = "ANTICIPATING", "EASE_OFF",
                    lead_decelerating and "lead_decelerating_trend" or "lead_braking"
                local response_margin = 1.0 + profile.braking_comfort * 2.5
                    + profile.reaction_delay * 0.8
                target = math.min(target, math.max(lead.speed or 0, speed - response_margin))
            end
        elseif base.safe_gap and lead.gap < base.safe_gap then
            target = math.min(target, math.max(0,
                (lead.speed or 0) + (lead.gap - base.safe_gap) * 0.8 * 3.6))
        end
    elseif v.waiting_for ~= nil then
        state, action, reason = "CAUTIOUS", "EASE_OFF", "native_wait_state_unknown"
    end

    local emergency = false
    if base.risk == "critical" then
        emergency = true
        state, action, reason, target = "EMERGENCY_BRAKE", "BRAKE_NOW",
            "observed_" .. tostring(base.risk_reason), 0
    end

    if prediction then
        if prediction.risk == "critical" then
            emergency = true
            state, action, reason = "EMERGENCY_BRAKE", "BRAKE_NOW",
                "predicted_" .. tostring(prediction.action)
            target = math.min(target, prediction.target_speed_advisory or 0)
        elseif prediction.risk == "warning" and action ~= "STOP" then
            state, action, reason = "ANTICIPATING", "EASE_OFF",
                "predicted_" .. tostring(prediction.action)
            if prediction.target_speed_advisory then
                target = math.min(target, prediction.target_speed_advisory)
            end
        end
    end

    -- Strategy output now influences the per-vehicle fleet plan. It can only
    -- make a plan more conservative; observed/predicted critical risk wins.
    local strategy_action = strategy and strategy.action or "MAINTAIN"
    local strategy_confidence = strategy and strategy.confidence or 0
    local strategy_applied = false
    if not emergency and strategy and strategy_confidence >= (cfg.strategy_min_confidence or 0.30) then
        local safe_stop = has_reason(strategy, "native_wait_")
            or has_reason(strategy, "very_short_following_gap")
            or has_reason(strategy, "predicted_critical")
            or has_reason(strategy, "fleet_emergency")
            or has_reason(strategy, "intersection_conflict")
        if strategy_action == "STOP" and safe_stop then
            state, action, reason, target = "STOPPING", "STOP",
                "strategy_" .. tostring(strategy.reasons[1] or "safety"), 0
            strategy_applied = true
        elseif strategy_action == "BRAKE_EARLY" then
            local reduction = math.max(1.5, speed * (0.035
                + profile.braking_comfort * 0.045 + profile.reaction_delay * 0.015))
            target = math.min(target, math.max(0, speed - reduction))
            if action ~= "STOP" then
                state, action, reason = "ANTICIPATING", "BRAKE_EARLY", "strategy_early_braking"
            end
            strategy_applied = true
        elseif strategy_action == "EASE_OFF" then
            local reduction = math.max(0.8, speed * (0.015
                + profile.acceleration_smoothness * 0.025 + profile.reaction_delay * 0.01))
            target = math.min(target, math.max(0, speed - reduction))
            if action == "MAINTAIN" or action == "FOLLOW" then
                state, action, reason = "CAUTIOUS", "EASE_OFF", "strategy_caution"
            end
            strategy_applied = true
        end
    end

    local intersection_applied = false
    if not emergency and intersection and intersection.confidence
        and intersection.confidence >= ((cfg.intersection and cfg.intersection.min_confidence) or 0.60) then
        if intersection.action == "STOP" then
            state, action, reason, target = "YIELDING", "STOP",
                "intersection_conflict_" .. tostring(intersection.priority_rule or "predicted"), 0
            intersection_applied = true
        elseif intersection.action == "BRAKE_EARLY" then
            local reduction = math.max(3.0, speed * 0.12)
            target = math.min(target, math.max(0, speed - reduction))
            if action ~= "STOP" then
                state, action, reason = "ANTICIPATING", "BRAKE_EARLY", "intersection_approach"
            end
            intersection_applied = true
        elseif intersection.action == "EASE_OFF" then
            local reduction = math.max(1.5, speed * 0.06)
            target = math.min(target, math.max(0, speed - reduction))
            if action == "MAINTAIN" or action == "FOLLOW" then
                state, action, reason = "CAUTIOUS", "EASE_OFF", "intersection_caution"
            end
            intersection_applied = true
        end
    end

    if not emergency then
        local comfort = 0.94 + (1 - profile.assertiveness) * 0.07
            - profile.acceleration_smoothness * 0.025
        target = target * comfort
    end
    target = clamp(target, 0, math.max(0, v.max_speed or target))
    if action == "STOP" or action == "BRAKE_NOW" then target = 0 end

    return {
        id=v.id, name=v.name, kind=v.kind, state=state, action=action,
        reason=reason, target_speed_kmh=target,
        current_speed_kmh=speed, lead_id=lead and lead.id or nil,
        lead_gap_metres=lead and lead.gap or nil,
        predicted_risk=prediction and prediction.risk or "none",
        profile=profile, maneuver=maneuver and maneuver.state or "UNKNOWN", strategy_action=strategy_action,
        strategy_confidence=strategy_confidence, strategy_applied=strategy_applied,
        strategy_reasons=strategy and strategy.reasons or {},
        intersection_applied=intersection_applied,
        intersection_action=intersection and intersection.action or "NONE",
        intersection_winner_id=intersection and intersection.winner_id or nil,
        intersection_time_to_conflict=intersection and intersection.time_to_conflict or nil,
        actuator="advisory_only"
    }
end

return M
