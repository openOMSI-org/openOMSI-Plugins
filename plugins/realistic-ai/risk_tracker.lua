-- Stateful risk hysteresis. Escalations are immediate; de-escalations
-- require a lower-risk observation to persist for the configured delay.

local M = {}
local rank = { none = 0, warning = 1, critical = 2 }

function M.new(clear_delay)
    return setmetatable({
        clear_delay = math.max(0, tonumber(clear_delay) or 1.5),
        states = {}
    }, { __index = M })
end

function M.reset(self, key)
    self.states[key] = nil
end

function M.update(self, key, observed_risk, observed_reason, dt)
    if not rank[observed_risk] then observed_risk = "none" end
    dt = math.max(0, tonumber(dt) or 0)

    local state = self.states[key]
    if not state then
        state = {
            risk = "none",
            reason = nil,
            pending_risk = nil,
            pending_elapsed = 0
        }
        self.states[key] = state
    end

    local observed_rank = rank[observed_risk]
    local current_rank = rank[state.risk]

    if observed_rank > current_rank then
        -- Never delay an escalation.
        state.risk = observed_risk
        state.reason = observed_reason
        state.pending_risk = nil
        state.pending_elapsed = 0
    elseif observed_rank == current_rank then
        state.reason = observed_reason
        state.pending_risk = nil
        state.pending_elapsed = 0
    else
        -- Keep the more severe state until the lower state is stable.
        if state.pending_risk ~= observed_risk then
            state.pending_risk = observed_risk
            state.pending_elapsed = 0
        end
        state.pending_elapsed = state.pending_elapsed + dt

        if state.pending_elapsed >= self.clear_delay then
            state.risk = observed_risk
            state.reason = observed_reason
            state.pending_risk = nil
            state.pending_elapsed = 0
        end
    end

    return state.risk, state.reason, state.pending_risk
end

return M
