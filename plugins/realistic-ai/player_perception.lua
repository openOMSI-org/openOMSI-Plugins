local M = {}
local Defaults = require("config")

local function finite_number(value)
    local n = tonumber(value)
    if not n or n ~= n or n == math.huge or n == -math.huge then return nil end
    return n
end

local function classify(distance, headway, ttc, player_speed, lead_speed, braking, cfg)
    local risk = cfg.risk or Defaults.risk
    local speed_mps = math.max(0, player_speed) / 3.6
    if distance <= risk.critical_distance_metres then return "critical", "very_short_api_distance" end
    if headway and headway <= risk.critical_headway_seconds then return "critical", "critical_headway" end
    if ttc and ttc <= risk.critical_ttc_seconds then return "critical", "critical_ttc" end
    if lead_speed ~= nil and lead_speed <= risk.stationary_lead_speed_kmh
        and speed_mps >= risk.stationary_min_player_speed_mps
        and distance <= math.max(5.0, speed_mps * risk.stationary_gap_speed_factor) then
        return "critical", "stationary_lead"
    end
    if headway and headway <= risk.warning_headway_seconds then return "warning", "short_headway" end
    if ttc and ttc <= risk.warning_ttc_seconds then return "warning", "short_ttc" end
    if distance <= risk.warning_distance_metres then return "warning", "short_api_distance" end
    if braking and lead_speed ~= nil and player_speed > lead_speed
        and distance <= math.max(risk.braking_range_min_metres, speed_mps * risk.braking_range_speed_factor) then
        return "warning", "lead_braking"
    end
    return "none", nil
end

function M.analyze(player, raw_lead, cfg)
    cfg = cfg or Defaults
    if type(player) ~= "table" then return nil, "player telemetry unavailable" end
    local player_speed = finite_number(player.speed)
    if player_speed == nil then return nil, "player speed unavailable" end
    if player_speed < 0 then return nil, "reverse gear: forward lead analysis paused" end
    if type(raw_lead) ~= "table" then
        return { player_speed = player_speed, lead = nil, risk = "none",
            risk_reason = nil, target_speed_advisory = player_speed }
    end
    local distance = finite_number(raw_lead.distance)
    if distance == nil or distance < 0 then return nil, "lead distance unavailable" end
    local lead_speed = finite_number(raw_lead.speed)
    if lead_speed ~= nil then lead_speed = math.max(0, lead_speed) end
    local speed_mps = player_speed / 3.6
    local headway = speed_mps > 0.1 and distance / speed_mps or nil
    local closing_speed = lead_speed ~= nil and (player_speed - lead_speed) or nil
    local ttc
    if closing_speed and closing_speed > 0.5 then ttc = distance / (closing_speed / 3.6) end
    local braking = raw_lead.braking == true
    local risk, reason = classify(distance, headway, ttc, player_speed, lead_speed, braking, cfg)
    local following = cfg.following or Defaults.following
    local safe_gap = following.safe_gap_base_metres + speed_mps * following.safe_gap_headway_seconds
    local target_speed = player_speed
    if lead_speed ~= nil and closing_speed ~= nil and closing_speed > 0 then
        local gap_correction = (distance - safe_gap) * following.target_distance_gain * 3.6
        -- Keep the advisory at or above a moving lead's speed. Risk classification
        -- remains independent, so short headway still warns even if no braking is needed.
        target_speed = math.min(player_speed, math.max(lead_speed, lead_speed + gap_correction))
    end
    return {
        player_speed = player_speed,
        lead = {
            id = raw_lead.id, name = tostring(raw_lead.name or "AI vehicle"),
            kind = tostring(raw_lead.kind or "unknown"), distance = distance,
            speed = lead_speed, braking = braking, closing_speed = closing_speed,
            headway = headway, ttc = ttc
        },
        safe_gap_advisory = safe_gap, target_speed_advisory = target_speed,
        risk = risk, risk_reason = reason
    }
end

return M
