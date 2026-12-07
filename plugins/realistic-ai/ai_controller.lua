-- Experimental longitudinal controller for supported VW Golf 2 AI vehicles.
-- Steering and route decisions remain under native OMSI AI control.
local M = {}

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

function M.target_speed(observation, cfg, fleet_plan)
    local v, lead = observation.vehicle, observation.lead
    local max_speed = math.min(tonumber(v.max_speed) or 0, cfg.max_speed_kmh)
    local target = math.min(max_speed * cfg.cruise_fraction,
        cfg.max_speed_without_lead_kmh or cfg.max_speed_kmh)

    if v.waiting_for == "light" or v.waiting_for == "people" then
        target = 0
    elseif v.waiting_for == "yield" then
        target = math.min(target, max_speed * 0.30)
    elseif v.waiting_for ~= nil and v.waiting_for ~= "lead" then
        target = math.min(target, max_speed * 0.40)
    end

    -- Consume only explicit safety plans. Ordinary CRUISE/FOLLOW comfort
    -- targets must never force the experimental controller to brake.
    if type(fleet_plan) == "table" then
        local state = fleet_plan.state
        local safety_state = state == "EMERGENCY_BRAKE" or state == "STOPPING"
            or state == "YIELDING" or state == "ANTICIPATING" or state == "CAUTIOUS"
        local planned_target = tonumber(fleet_plan.target_speed_kmh)
        if safety_state and planned_target then
            target = math.min(target, clamp(planned_target, 0, max_speed))
        end
    end

    if lead then
        if (lead.gap or math.huge) <= (cfg.emergency_gap_metres or 0) then
            return 0
        end
        local speed_mps = math.max(0, v.speed or 0) / 3.6
        local safe_gap = cfg.safe_gap_base_metres + speed_mps * cfg.following_headway_seconds
        local follow_target = (lead.speed or 0)
            + ((lead.gap or 0) - safe_gap) * cfg.distance_gain * 3.6
        target = math.min(target, clamp(follow_target, 0, max_speed))
        if lead.braking then target = math.min(target, math.max(0, (lead.speed or 0) - 2)) end
    elseif v.waiting_for == "lead" then
        target = math.min(target, max_speed * 0.30)
    end

    return clamp(target, 0, cfg.max_speed_kmh)
end

function M.outputs(current_speed, target_speed, cfg)
    local error = target_speed - math.max(0, current_speed or 0)
    local throttle, brake = 0, 0
    if error > cfg.deadband_kmh then
        throttle = clamp(error * cfg.throttle_gain, 0, cfg.max_throttle)
    elseif error < -cfg.deadband_kmh then
        brake = clamp(-error * cfg.brake_gain, 0, cfg.max_brake)
    end
    return throttle, brake
end

function M.new(cfg)
    return setmetatable({cfg=cfg, active=false, vehicle_id=nil, last_target=0},
        {__index=M})
end

function M.arm(self, vehicle_id)
    if type(vehicle_id) ~= "number" then return false, "invalid target vehicle" end
    self.active, self.vehicle_id, self.last_target = true, vehicle_id, 0
    return true
end

function M.disarm(self)
    local id = self.vehicle_id
    self.active, self.vehicle_id, self.last_target = false, nil, 0
    return id
end

function M.command(self, observation, fleet_plan)
    if not self.active or type(observation) ~= "table"
        or not observation.vehicle or observation.vehicle.id ~= self.vehicle_id then
        return nil, "controller target unavailable"
    end
    local target = M.target_speed(observation, self.cfg, fleet_plan)
    local throttle, brake = M.outputs(observation.vehicle.speed, target, self.cfg)
    self.last_target = target
    return {throttle=throttle, brake=brake, target_speed=target}
end

return M
