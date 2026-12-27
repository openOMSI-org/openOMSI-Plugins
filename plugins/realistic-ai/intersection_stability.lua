-- Stabilises tactical junction tie-breaks across consecutive updates.
-- Never overrides native signals/yield, occupied-junction rules, or known right-of-way.
local M = {}
M.__index = M

local function pair_key(a,b)
    local x,y=tostring(a),tostring(b)
    if x>y then x,y=y,x end
    return x.."|"..y
end

local function tactical(rule)
    return rule=="arrival_order_fallback" or rule=="courtesy_longest_wait"
end

function M.new(cfg)
    cfg=cfg or {}
    return setmetatable({
        hold_seconds=tonumber(cfg.hold_seconds) or 1.5,
        decisions={}
    },M)
end

function M:apply(advisories,now)
    advisories=advisories or {}
    now=tonumber(now) or 0
    local active={}
    local result={}
    for id,advisory in pairs(advisories) do result[id]=advisory end
    for loser_id,current in pairs(advisories) do
        if current and current.winner_id~=nil and tactical(current.priority_rule) then
            local key=pair_key(loser_id,current.winner_id)
            active[key]=true
            local previous=self.decisions[key]
            if previous and now-previous.time<=self.hold_seconds
                and tostring(previous.loser_id)~=tostring(loser_id) then
                -- Keep the first tactical decision while the same pair remains
                -- in conflict. Use current urgency/confidence, but preserve who yields.
                result[loser_id]=nil
                local action=current.action
                result[previous.loser_id]={
                    vehicle_id=previous.loser_id,
                    action=action,
                    confidence=current.confidence,
                    reason="junction_decision_stabilised",
                    priority_rule="temporal_hysteresis",
                    priority_confidence=current.priority_confidence,
                    winner_id=previous.winner_id,
                    time_to_conflict=current.time_to_conflict,
                    predicted_separation=current.predicted_separation,
                    clearance=current.clearance,
                    urgency=current.urgency,
                    mode="JUNCTION_STABILITY",
                    original_priority_rule=current.priority_rule
                }
                previous.time=now
            else
                self.decisions[key]={loser_id=loser_id,winner_id=current.winner_id,time=now}
            end
        end
    end
    for key,decision in pairs(self.decisions) do
        if not active[key] and now-decision.time>self.hold_seconds then
            self.decisions[key]=nil
        end
    end
    return result
end

function M:reset()
    self.decisions={}
end

return M
