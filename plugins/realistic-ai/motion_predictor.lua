-- Short-horizon, read-only motion prediction for AI-to-AI following.
-- Acceleration is estimated from traffic API speed (km/h); no raw script units used.
local M = {}
local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

function M.new(cfg)
    return setmetatable({cfg=cfg or {}, tracks={}}, {__index=M})
end

function M.update(self, observations, dt, now)
    dt = math.max(0, tonumber(dt) or 0)
    now = tonumber(now) or 0
    local cfg = self.cfg
    local alpha = cfg.acceleration_filter_alpha or 0.45
    local max_accel = cfg.max_acceleration_kmh_s or 8
    local max_brake = cfg.max_deceleration_kmh_s or 12
    local tracks = self.tracks

    -- Update every vehicle first, so lead and follower estimates use the same frame.
    for _, observation in ipairs(observations or {}) do
        local v = observation.vehicle
        local old = tracks[v.id]
        local accel
        if old and dt > 0 and dt <= (cfg.max_sample_gap_seconds or 2) then
            local raw = clamp((v.speed - old.speed) / dt, -max_brake, max_accel)
            accel = old.acceleration and (alpha * raw + (1 - alpha) * old.acceleration) or raw
        end
        tracks[v.id] = {speed=v.speed, acceleration=accel, time=now}
    end

    -- Discard stale tracks to avoid carrying acceleration across disappearances.
    for id, track in pairs(tracks) do
        if now - track.time > (cfg.track_timeout_seconds or 8) then tracks[id] = nil end
    end

    local results = {}
    local horizon = cfg.horizon_seconds or 3
    local step = cfg.projection_step_seconds or 0.5
    for _, observation in ipairs(observations or {}) do
        local ego, lead = observation.vehicle, observation.lead
        local result = {risk="none", action="MAINTAIN", horizon_seconds=horizon,
            confidence="warming_up"}
        if lead and tracks[ego.id] and tracks[lead.id]
            and tracks[ego.id].acceleration ~= nil and tracks[lead.id].acceleration ~= nil then
            local closing = (ego.speed - lead.speed) / 3.6
            local relative_accel = (tracks[ego.id].acceleration - tracks[lead.id].acceleration) / 3.6
            local min_gap, min_time = math.max(0, lead.gap or 0), 0
            local t = step
            while t <= horizon + 0.0001 do
                local projected = (lead.gap or 0) - closing * t - 0.5 * relative_accel * t * t
                if projected < min_gap then min_gap, min_time = projected, t end
                t = t + step
            end
            result.predicted_gap = min_gap
            result.time_to_min_gap = min_time
            result.relative_acceleration = relative_accel
            result.confidence = "estimated"
            if min_gap <= (cfg.critical_gap_metres or 1.5) then
                result.risk, result.action = "critical", "BRAKE_EARLY"
            elseif min_gap <= (cfg.warning_gap_metres or 3.0) then
                result.risk, result.action = "warning", "EASE_OFF"
            end
            if result.risk ~= "none" then
                local safe_gap = (cfg.safe_gap_base_metres or 4)
                    + (math.max(0, ego.speed) / 3.6) * (cfg.safe_gap_headway_seconds or 1.6)
                local advisory = lead.speed + (min_gap - safe_gap) * (cfg.target_distance_gain or 0.6) * 3.6
                result.target_speed_advisory = clamp(advisory, 0, ego.speed)
            end
        end
        results[ego.id] = result
    end
    return results
end

return M
