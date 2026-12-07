-- Read-only player telemetry. Speeds are km/h; lead distance is the openOMSI API value in metres.
local M = {}
function M.new(cfg)
    return setmetatable({cfg=cfg or {}, samples={}, previous=nil, total=0,
        brake_samples=0, peak_accel=nil, peak_decel=nil, last_log=-math.huge}, {__index=M})
end
function M:push(result, now)
    if type(result) ~= "table" or type(result.player_speed) ~= "number" then return nil end
    now = tonumber(now) or 0
    local acceleration
    if self.previous then
        local dt = now - self.previous.time
        if dt > 0 and dt <= (self.cfg.max_sample_gap_seconds or 2) then
            acceleration = (result.player_speed - self.previous.speed) / dt
        end
    end
    local lead = result.lead
    local sample = {time=now, speed=result.player_speed, acceleration=acceleration,
        lead_id=lead and lead.id or nil, lead_distance=lead and lead.distance or nil,
        lead_speed=lead and lead.speed or nil, headway=lead and lead.headway or nil,
        ttc=lead and lead.ttc or nil, risk=result.risk or "none",
        risk_reason=result.risk_reason, target_raw=result.target_speed_raw_advisory,
        target_smoothed=result.target_speed_advisory}
    self.previous = {time=now, speed=result.player_speed}
    self.samples[#self.samples+1] = sample
    self.total = self.total + 1
    if acceleration and acceleration <= (self.cfg.braking_threshold_kmh_s or -0.5) then
        self.brake_samples = self.brake_samples + 1
    end
    if acceleration then
        self.peak_accel = self.peak_accel and math.max(self.peak_accel, acceleration) or acceleration
        self.peak_decel = self.peak_decel and math.min(self.peak_decel, acceleration) or acceleration
    end
    while #self.samples > (self.cfg.max_samples or 240) do table.remove(self.samples, 1) end
    return sample
end
function M:should_log(now)
    if now - self.last_log < (self.cfg.log_interval_seconds or 1) then return false end
    self.last_log = now
    return true
end
function M:summary()
    return {count=self.total, retained=#self.samples, brake_samples=self.brake_samples,
        peak_accel=self.peak_accel, peak_decel=self.peak_decel, latest=self.samples[#self.samples]}
end
return M
