-- Safety-overlay shadow controller for the selected VW Golf 2.
-- No actuator API is called here: this module only returns hypothetical values.
local Controller = require("ai_controller")
local M = {}

local function finite(value)
    local n = tonumber(value)
    return n and n == n and n ~= math.huge and n ~= -math.huge and n or nil
end
local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

function M.evaluate(observation, prediction, cfg, fleet_plan, telemetry)
    if type(observation) ~= "table" or type(observation.vehicle) ~= "table" then
        return nil, "vehicle observation unavailable"
    end
    local v = observation.vehicle
    local speed, max_speed = finite(v.speed), finite(v.max_speed)
    if v.id == nil or speed == nil or max_speed == nil then
        return nil, "required speed telemetry unavailable"
    end

    local lead = observation.lead
    local cruise_reference = math.min(math.max(0, max_speed),
        math.max(0, finite(cfg.max_speed_kmh) or max_speed))
    local target = math.max(0, speed)
    local reason, source, intervention = "clear_road_no_intervention", "neutral", false
    local desired_gap, gap_margin

    -- Native wait states are explicit stop/yield requests from the AI.
    if v.waiting_for == "light" or v.waiting_for == "people" then
        target, reason, source, intervention = 0, "native_wait_" .. tostring(v.waiting_for), "native_wait", true
    elseif v.waiting_for == "yield" then
        target = math.min(target, math.max(0, max_speed * 0.30))
        reason, source, intervention = "native_yield", "native_wait", target < speed
    elseif lead then
        local lead_speed = math.max(0, finite(lead.speed) or 0)
        local gap = math.max(0, finite(lead.gap) or 0)
        local headway = math.max(0, finite(cfg.following_headway_seconds) or 1.8)
        local base_gap = math.max(0, finite(cfg.safe_gap_base_metres) or 4)
        local gain = math.max(0, finite(cfg.distance_gain) or 0.6)
        desired_gap = base_gap + (math.max(0, speed) / 3.6) * headway
        gap_margin = gap - desired_gap

        if gap <= (finite(cfg.emergency_gap_metres) or 2.5) then
            target, reason, source, intervention = 0, "emergency_short_gap", "lead_geometry", true
        elseif gap < desired_gap then
            target = clamp(lead_speed + (gap - desired_gap) * gain * 3.6, 0, speed)
            reason, source, intervention = "following_gap_below_safe", "lead_geometry", target < speed
        elseif lead.braking and gap <= desired_gap * 1.5 and speed > lead_speed then
            target = math.min(speed, lead_speed)
            reason, source, intervention = "lead_braking_within_buffer", "lead_geometry", target < speed
        end
    elseif v.waiting_for == "lead" then
        target = math.min(target, max_speed * 0.30)
        reason, source, intervention = "native_lead_not_resolved", "native_wait", target < speed
    end

    -- Ignore ordinary CRUISE comfort caps: they are not a safety reason to brake.
    -- Apply only explicit safety-oriented fleet states as additional conservative caps.
    local plan_state = type(fleet_plan) == "table" and fleet_plan.state or nil
    local plan_action = type(fleet_plan) == "table" and fleet_plan.action or nil
    local plan_is_safety = plan_state == "ANTICIPATING" or plan_state == "EMERGENCY_BRAKE"
        or plan_state == "STOPPING" or plan_state == "YIELDING" or plan_state == "CAUTIOUS"
    local plan_target = type(fleet_plan) == "table" and finite(fleet_plan.target_speed_kmh) or nil
    if plan_is_safety and plan_target and plan_target < target then
        target = math.max(0, plan_target)
        reason, source, intervention = "fleet_" .. tostring(plan_state), "fleet_plan", true
    end

    local prediction_risk = prediction and prediction.risk or "none"
    if prediction_risk == "critical" then
        local predicted_target = finite(prediction.target_speed_advisory) or 0
        target = math.min(target, math.max(0, predicted_target))
        reason, source, intervention = "predicted_critical", "motion_predictor", true
    elseif prediction_risk == "warning" then
        local predicted_target = finite(prediction.target_speed_advisory)
        if predicted_target then
            target = math.min(target, math.max(0, predicted_target))
            reason, source, intervention = "predicted_warning", "motion_predictor", true
        end
    end

    target = clamp(target, 0, math.min(math.max(0, speed), math.max(0, max_speed)))
    -- Report an intervention only when the final safety target actually asks
    -- the vehicle to decelerate; a warning by itself is not a brake command.
    intervention = target < speed - (finite(cfg.deadband_kmh) or 0.5)
    -- This is a safety overlay: it never accelerates the native AI and never
    -- brakes merely to enforce the experimental cruise-speed reference.
    local throttle, brake = Controller.outputs(speed, target, cfg)
    local observed_brake = type(telemetry) == "table"
        and telemetry.id == v.id and finite(telemetry.brake) or nil

    return {
        vehicle_id=v.id, current_speed=speed, target_speed=target,
        cruise_reference_speed=cruise_reference,
        desired_gap=desired_gap, gap_margin=gap_margin,
        intervention=intervention,
        throttle=throttle, brake=brake, reason=reason,
        target_source=source, fleet_state=plan_state,
        fleet_action=plan_action, prediction_risk=prediction_risk,
        lead_id=lead and lead.id or nil, lead_gap=lead and finite(lead.gap) or nil,
        lead_speed=lead and finite(lead.speed) or nil,
        observed_brake=observed_brake,
        brake_delta=observed_brake and (brake - observed_brake) or nil,
        mode="SHADOW_ONLY", writes_performed=false
    }
end
return M
