-- Coordinates independent behavioural plans for nearby AI vehicles.
-- It deliberately excludes the player vehicle: input is omsi.traffic.list().
local TrafficBrain = require("traffic_brain")
local M = {}
M.__index = M

function M.new(cfg)
    return setmetatable({cfg=cfg, plans={}, count=0}, M)
end

function M:update(observations, predictions, strategy_advisories, intersection_advisories, calibration, maneuvers)
    local plans, summary = {}, {
        total=0, cruise=0, following=0, anticipating=0,
        stopping=0, yielding=0, cautious=0, emergency=0,
        easing=0, braking_early=0, other=0, state_counts={},
        strategy_applied=0, intersection_applied=0, calibrated_profiles=0
    }
    for _, observation in ipairs(observations or {}) do
        local id = observation.vehicle and observation.vehicle.id
        if id ~= nil then
            local plan = TrafficBrain.evaluate(
                observation, predictions and predictions[id], self.cfg,
                strategy_advisories and strategy_advisories[id],
                intersection_advisories and intersection_advisories[id], calibration,
                maneuvers and maneuvers[id], maneuvers)
            plans[id] = plan
            summary.total = summary.total + 1
            if plan.profile and plan.profile.calibration_applied then
                summary.calibrated_profiles = summary.calibrated_profiles + 1
            end
            if plan.strategy_applied then
                summary.strategy_applied = summary.strategy_applied + 1
            end
            if plan.intersection_applied then
                summary.intersection_applied = summary.intersection_applied + 1
            end
            summary.state_counts[plan.state] = (summary.state_counts[plan.state] or 0) + 1
            if plan.state == "EMERGENCY_BRAKE" then summary.emergency = summary.emergency + 1 end
            if plan.state == "CRUISE" then summary.cruise = summary.cruise + 1 end
            if plan.state == "FOLLOWING" then summary.following = summary.following + 1 end
            if plan.state == "ANTICIPATING" then summary.anticipating = summary.anticipating + 1 end
            if plan.state == "STOPPING" then summary.stopping = summary.stopping + 1 end
            if plan.state == "YIELDING" then summary.yielding = summary.yielding + 1 end
            if plan.state == "CAUTIOUS" then summary.cautious = summary.cautious + 1 end
            if plan.action == "EASE_OFF" then summary.easing = summary.easing + 1 end
            if plan.action == "BRAKE_EARLY" then summary.braking_early = summary.braking_early + 1 end
        end
    end
    local classified = summary.cruise + summary.following + summary.anticipating
        + summary.stopping + summary.yielding + summary.cautious + summary.emergency
    summary.other = math.max(0, summary.total - classified)
    self.plans, self.count = plans, summary.total
    return plans, summary
end

function M:get(vehicle_id)
    return self.plans[vehicle_id]
end

return M
