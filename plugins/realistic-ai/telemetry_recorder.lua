-- Bounded, read-only telemetry recorder for VW Golf 2 AI vehicles.
-- Traffic API speed is km/h. Raw script Velocity is preserved without unit assumptions.
local M = {}
function M.new(cfg)
    return setmetatable({cfg=cfg or {}, samples={}, previous={}, elapsed=0,
        total=0, logged=0, peak_accel=nil, peak_decel=nil, brake_samples=0,
        shadow_matches=0, shadow_interventions=0, shadow_brake_abs_error_sum=0,
        shadow_brake_abs_error_max=0, shadow_throttle_abs_error_sum=0,
        shadow_brake_delta_sum=0, last_log_elapsed=-math.huge}, {__index=M})
end
function M:push(vehicle, raw, now)
    if type(vehicle) ~= "table" or type(vehicle.id) ~= "number" then return nil end
    raw = raw or {}
    local speed = tonumber(vehicle.speed)
    if speed == nil then return nil end
    local prev = self.previous[vehicle.id]
    local dt = prev and (now - prev.time) or nil
    local acceleration = dt and dt > 0 and ((speed - prev.speed) / dt) or nil
    local sample = {
        time=now, id=vehicle.id, name=vehicle.name, speed=speed,
        acceleration=acceleration, throttle=tonumber(raw.Throttle),
        brake=tonumber(raw.Brake), raw_velocity=tonumber(raw.Velocity),
        ai_motor=tonumber(raw.AI_Motor), brakeforce=tonumber(raw.Brakeforce),
        m_wheel=tonumber(raw.M_Wheel), lead_id=vehicle.lead_id,
        waiting_for=vehicle.waiting_for
    }
    self.previous[vehicle.id] = {time=now, speed=speed}
    self.samples[#self.samples+1] = sample
    self.total = self.total + 1
    if sample.brake and sample.brake > 0.02 then self.brake_samples = self.brake_samples + 1 end
    if acceleration then
        self.peak_accel = self.peak_accel and math.max(self.peak_accel, acceleration) or acceleration
        self.peak_decel = self.peak_decel and math.min(self.peak_decel, acceleration) or acceleration
    end
    local max_samples = self.cfg.max_samples or 240
    while #self.samples > max_samples do table.remove(self.samples, 1) end
    return sample
end

-- Attach the hypothetical controller output to the exact native telemetry
-- sample from the same vehicle and update. This is a command-input comparison,
-- not a measurement of physical braking effectiveness.
function M:attach_shadow(sample, shadow)
    if type(sample) ~= "table" or type(shadow) ~= "table"
        or sample.id == nil or sample.id ~= shadow.vehicle_id then
        return false, "shadow/sample vehicle ID mismatch"
    end
    sample.shadow_target = tonumber(shadow.target_speed)
    sample.shadow_throttle = tonumber(shadow.throttle)
    sample.shadow_brake = tonumber(shadow.brake)
    sample.shadow_intervention = shadow.intervention == true
    sample.shadow_reason = tostring(shadow.reason or "unknown")
    if sample.brake ~= nil and sample.shadow_brake ~= nil then
        local delta = sample.shadow_brake - sample.brake
        sample.shadow_brake_delta = delta
        local absolute = math.abs(delta)
        self.shadow_matches = self.shadow_matches + 1
        self.shadow_brake_abs_error_sum = self.shadow_brake_abs_error_sum + absolute
        self.shadow_brake_abs_error_max = math.max(self.shadow_brake_abs_error_max, absolute)
        self.shadow_brake_delta_sum = self.shadow_brake_delta_sum + delta
    end
    if sample.throttle ~= nil and sample.shadow_throttle ~= nil then
        sample.shadow_throttle_delta = sample.shadow_throttle - sample.throttle
        self.shadow_throttle_abs_error_sum = self.shadow_throttle_abs_error_sum
            + math.abs(sample.shadow_throttle_delta)
    end
    if sample.shadow_intervention then self.shadow_interventions = self.shadow_interventions + 1 end
    return true
end

function M:should_log(now)
    local interval = self.cfg.log_interval_seconds or 1
    if now - self.last_log_elapsed < interval then return false end
    self.last_log_elapsed = now
    self.logged = self.logged + 1
    return true
end
function M:summary()
    local last = self.samples[#self.samples]
    local matches = self.shadow_matches
    return {count=self.total, retained=#self.samples, brake_samples=self.brake_samples,
        peak_accel=self.peak_accel, peak_decel=self.peak_decel,
        last_speed=last and last.speed or nil, last_brake=last and last.brake or nil,
        last_id=last and last.id or nil,
        shadow_matches=matches, shadow_interventions=self.shadow_interventions,
        shadow_brake_mae=matches > 0 and self.shadow_brake_abs_error_sum / matches or nil,
        shadow_brake_bias=matches > 0 and self.shadow_brake_delta_sum / matches or nil,
        shadow_brake_max_error=matches > 0 and self.shadow_brake_abs_error_max or nil,
        shadow_throttle_mae=matches > 0 and self.shadow_throttle_abs_error_sum / matches or nil}
end
function M:latest()
    return self.samples[#self.samples]
end
return M
