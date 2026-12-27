-- Context classification for realistic following and risk assessment.
-- Speeds are km/h; gaps are metres. This is a deterministic heuristic layer.
local M = {}

local function number(value, fallback)
    local n = tonumber(value)
    if not n or n ~= n or n == math.huge or n == -math.huge then return fallback end
    return n
end

function M.classify(vehicle, lead, cfg)
    cfg = cfg or {}
    local ego_speed = math.max(0, number(vehicle and vehicle.speed, 0))
    local lead_speed = math.max(0, number(lead and lead.speed, 0))
    local closing = ego_speed - lead_speed
    local gap = math.max(0, number(lead and lead.gap, math.huge))
    local stopped = number(cfg.stopped_speed_kmh, 2.0)
    local creep = number(cfg.creep_speed_kmh, 8.0)
    local moving = number(cfg.moving_speed_kmh, 8.0)
    local queue_closing = number(cfg.queue_closing_speed_kmh, 3.0)

    local state
    if ego_speed <= stopped and lead_speed <= stopped then
        state = "QUEUE_STOPPED"
    elseif ego_speed <= creep and lead_speed <= creep and math.abs(closing) <= queue_closing then
        state = "QUEUE_CREEPING"
    elseif ego_speed >= moving and math.abs(closing) <= queue_closing then
        state = "STEADY_FOLLOW"
    elseif closing > queue_closing then
        state = "CLOSING"
    elseif closing < -queue_closing then
        state = "OPENING"
    else
        state = "FOLLOWING"
    end

    return {
        state = state,
        ego_speed_kmh = ego_speed,
        lead_speed_kmh = lead_speed,
        closing_speed_kmh = closing,
        gap_metres = gap,
        queue = state == "QUEUE_STOPPED" or state == "QUEUE_CREEPING",
        moving = ego_speed >= moving,
        stopped = state == "QUEUE_STOPPED"
    }
end

return M
