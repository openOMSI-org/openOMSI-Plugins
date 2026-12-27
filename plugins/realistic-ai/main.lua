-- OMSI Realistic AI
-- Version: 1.0.1
-- Read-only traffic analysis and advisory shadow telemetry; no actuator writes.

local VERSION = "1.0.1"
local Config = require("config")
local Perception = require("perception")
local Decision = require("decision_engine")
local PlayerPerception = require("player_perception")
local RiskTracker = require("risk_tracker")
local SpeedAdvisor = require("speed_advisor")
local VariableProbe = require("variable_probe")
local ShadowController = require("shadow_controller")
local Golf2Adapter = require("golf2_adapter")
local TelemetryRecorder = require("telemetry_recorder")
local MotionPredictor = require("motion_predictor")
local PlayerTelemetry = require("player_telemetry")
local FleetBrain = require("fleet_brain")
local TrafficFlowBrain = require("traffic_flow_brain")
local StoppedVehicleBrain = require("stopped_vehicle_brain")
local CutInBrain = require("cut_in_brain")
local PedestrianBrain = require("pedestrian_brain")
local StrategyEngine = require("strategy_engine")
local IntersectionBrain = require("intersection_brain")
local IntersectionStability = require("intersection_stability")
local CirculatingMotionBrain = require("circulating_motion_brain")
local AdaptiveCalibrator = require("adaptive_calibrator")
local QueueWaveBrain = require("queue_wave_brain")
local FollowingCalibrator = require("following_calibrator")
local ManeuverBrain = require("maneuver_brain")

local DT = Config.update_seconds
local stats, elapsed = {}, 0
local recent_events, last_event_state = {}, {}
local risk_tracker = RiskTracker.new(Config.stability.risk_clear_delay_seconds)
local speed_advisor = SpeedAdvisor.new(Config.following.target_rise_rate_kmh_per_second,
    Config.following.target_fall_rate_kmh_per_second)
local current_player_lead_id
local panel_initialized = false
local dashboard_visible = true
local menu_registered = false
local golf_probe_id
local probe_status = "F9: read-only sample not captured yet."
local last_f9_probe_id
local f9_capture_pending = false
local latest_intersection_summary = {vehicles=0,pairs_checked=0,conflicts=0,yielding=0,braking=0,easing=0,native_control_skips=0,external_conflicts=0,player_conflicts=0}
local latest_strategy_advisory
local latest_shadow_command
local latest_golf_observation
local telemetry_recorder = TelemetryRecorder.new(Config.telemetry)
local motion_predictor = MotionPredictor.new(Config.prediction)
local player_telemetry = PlayerTelemetry.new(Config.player_telemetry)
local fleet_brain = FleetBrain.new(Config)
local intersection_stability = IntersectionStability.new(Config.intersection_stability)
local circulating_motion_brain = CirculatingMotionBrain.new(Config.circulating_motion_awareness)
local latest_circulating_summary = {vehicles=0,circulating=0,turning=0,unknown=0}
local adaptive_calibrator = AdaptiveCalibrator.new(Config.adaptive_calibration)
local latest_calibration_summary = {total_samples=0,calibrated_classes=0,classes={}}
local queue_wave_brain = QueueWaveBrain.new(Config.queue_wave_awareness)
local latest_queue_wave_summary = {vehicles=0,active_braking=0}
local following_calibrator = FollowingCalibrator.new(Config.following_calibration)
local latest_following_summary = {total_samples=0,calibrated_classes=0,classes={}}
local maneuver_brain = ManeuverBrain.new(Config.maneuver_awareness)
local latest_maneuver_states = {}
local latest_maneuver_summary = {vehicles=0,accelerating=0,decelerating=0,turning=0,steady=0,unknown=0}
local adaptive_driver_summary = {calibrated_classes=0}
local cut_in_brain = CutInBrain.new(Config.cut_in_awareness)
local latest_fleet_plans = {}
local latest_flow_summary = {vehicles=0,queue_approaches=0,queued_vehicles=0}

local function reset_stats()
    stats = { total=0, cars=0, taxis=0, buses=0, timetable_buses=0,
        trucks=0, trams=0, bicycles=0, cruise=0, following=0,
        waiting=0, braking=0, warnings=0, critical=0, closest_gap=nil,
        closest_pair=nil, overlap_suspected=0, predicted_warnings=0, predicted_critical=0 }
end

local function count_kind(kind)
    return ({ car="cars", taxi="taxis", bus="buses", timetable_bus="timetable_buses",
        truck="trucks", tram="trams", bicycle="bicycles" })[kind]
end

local function record_event(key, label, risk, reason)
    local state = risk .. ":" .. tostring(reason or "")
    if risk == "none" then last_event_state[key] = nil; return end
    if last_event_state[key] == state then return end
    last_event_state[key] = state
    table.insert(recent_events, 1, { elapsed=elapsed, label=label, risk=risk,
        reason=tostring(reason or "unspecified") })
    while #recent_events > Config.max_recent_events do table.remove(recent_events) end
end

local function read_player_snapshot()
    if type(omsi.position) ~= "function" or type(omsi.speed) ~= "function" then
        return nil, "player telemetry API unavailable"
    end
    local pos_ok, x, y, z, heading = pcall(omsi.position)
    if not pos_ok or x == nil or y == nil or heading == nil then
        return nil, "player position unavailable"
    end
    local speed_ok, speed = pcall(omsi.speed)
    if not speed_ok or type(speed) ~= "number" then return nil, "player speed unavailable" end
    local player = { x=x, y=y, z=z, heading=heading, speed=speed }
    if speed < 0 then return player, nil, nil end
    if not omsi.traffic or type(omsi.traffic.ahead) ~= "function" then
        return player, nil, "traffic.ahead API unavailable"
    end
    local ahead_ok, ahead = pcall(omsi.traffic.ahead, Config.player_ahead_reach_metres)
    if not ahead_ok then return player, nil, "traffic.ahead failed: " .. tostring(ahead) end
    if type(ahead) ~= "table" then return player, nil, nil end
    local lead = {}
    for key, value in pairs(ahead) do lead[key] = value end
    if lead.id ~= nil and type(omsi.traffic.get) == "function" then
        local get_ok, full = pcall(omsi.traffic.get, lead.id)
        if get_ok and type(full) == "table" then
            local api_distance = lead.distance
            for key, value in pairs(full) do lead[key] = value end
            lead.distance = api_distance
        end
    end
    return player, lead, nil
end

local function fmt(value, pattern)
    if type(value) ~= "number" then return "n/a" end
    return string.format(pattern or "%.1f", value)
end

local latest_fleet_summary = {total=0, cruise=0, following=0, anticipating=0, stopping=0, yielding=0, cautious=0, emergency=0, easing=0, braking_early=0, other=0}

local function render_panel(message, player_result, player_error, probe_result, probe_error)
    -- Keep the simulation running while the optional dashboard is hidden.
    -- Do not call ui.set() while hidden: some openOMSI builds make a panel
    -- visible again when its contents are refreshed.
    if not dashboard_visible then return end
    if not omsi.ui or (omsi.ui.version or 0) < 1 then
        omsi.message(message, 3)
        return
    end
    -- Keep the default dashboard deliberately short so it fits smaller screens.
    -- Detailed diagnostics remain in the log/telemetry; this panel is a quick status view.
    local player_speed = player_result and player_result.player_speed
    local player_risk = player_result and string.upper(player_result.risk or "unknown") or "n/a"
    local lead_text = "No lead vehicle"
    if player_result and player_result.lead then
        local lead = player_result.lead
        lead_text = string.format("Lead #%s: %.0f m / %.0f km/h",
            tostring(lead.id or "?"), lead.distance or 0, lead.speed or 0)
    end
    local shadow_text = "Golf 2 shadow: idle"
    if latest_shadow_command then
        shadow_text = string.format("Golf 2 shadow: #%s | %s",
            tostring(latest_shadow_command.vehicle_id or "?"),
            tostring(latest_shadow_command.reason or latest_shadow_command.mode or "observing"))
    end
    local children = {
        {type="text", text="OMSI REALISTIC AI  v"..VERSION, size=13, weight="bold"},
        {type="text", text=message, size=9},
        {type="text", text=string.format("TRAFFIC  %d vehicles | %d cars | %d buses | %d trucks",
            stats.total, stats.cars, stats.buses + stats.timetable_buses, stats.trucks), size=10, weight="bold"},
        {type="text", text=string.format("AI safety  %d warnings | %d critical | %d predicted",
            stats.warnings, stats.critical, stats.predicted_warnings + stats.predicted_critical), size=9},
        {type="text", text=string.format("FLOW  %d queue approaches | %d queued",
            latest_flow_summary.queue_approaches or 0, latest_flow_summary.queued_vehicles or 0), size=9},
        {type="text", text=string.format("FLEET  %d planned | %d following | %d anticipating",
            latest_fleet_summary.total or 0, latest_fleet_summary.following or 0,
            latest_fleet_summary.anticipating or 0), size=9},
        {type="text", text=string.format("JUNCTIONS  %d conflicts | %d yielding | %d braking",
            latest_intersection_summary.conflicts or 0, latest_intersection_summary.yielding or 0,
            latest_intersection_summary.braking or 0), size=9},
        {type="text", text="YOUR VEHICLE  "..fmt(player_speed, "%.0f").." km/h | risk "..player_risk, size=10, weight="bold"},
        {type="text", text=lead_text, size=9},
        {type="text", text=shadow_text, size=9},
        {type="text", text="Actuator writes: disabled; native vehicle control is unchanged.", size=9},
        {type="text", text="Dashboard can be hidden from the pause menu; AI analysis keeps running.", size=8}
    }
    if #recent_events > 0 then
        local event = recent_events[1]
        children[#children+1] = {type="text", text=string.format(
            "LATEST  %s: %s (%s)", event.label, string.upper(event.risk), event.reason), size=9}
    end
    local ok, why = omsi.ui.set("realistic_ai_status", {
        anchor="top_right", x=12, y=48, width=320, accent="#36A3D9", children=children
    })
    if not ok then
        omsi.log("[Realistic AI] UI panel error: "..tostring(why))
    elseif not panel_initialized then
        panel_initialized = true
        -- Visibility is remembered by openOMSI. Explicitly show it in case an
        -- earlier version left this panel hidden.
        if type(omsi.ui.show) == "function" then
            local shown, show_error = omsi.ui.show("realistic_ai_status", true)
            if not shown then
                omsi.log("[Realistic AI] Could not show dashboard: " .. tostring(show_error))
            end
        end
    end
end

local function capture_f9_sample(sampled_id)
    -- Capture only after update() has selected the current probe target.
    -- This avoids sampling the previous frame's Golf ID when F9 and update coincide.
    if not sampled_id then
        write_probe_status = "F9 read-only: no VW Golf 2 target found."
        omsi.message(write_probe_status, 5)
        return
    end
    local result, err = VariableProbe.inspect(omsi, sampled_id)
    if err then
        write_probe_status = "F9 read-only failed: " .. tostring(err)
        omsi.message(write_probe_status, 5)
        return
    end
    local values = {}
    for _, item in ipairs(result) do
        values[#values + 1] = item.name .. "=" ..
            (item.available and fmt(item.value, "%.3f") or "unavailable")
    end
    last_f9_probe_id = sampled_id
    write_probe_status = "F9 read-only Golf #" .. tostring(sampled_id) ..
        ": " .. table.concat(values, " | ")
    omsi.message("F9 read-only diagnostic refreshed. No variables were written.", 5)
end


local function update()
    elapsed = elapsed + DT
    reset_stats()
    if not omsi.has_vehicle() then
        current_player_lead_id = nil
        risk_tracker:reset("player")
        speed_advisor:reset("player", 0)
        render_panel("Enter a vehicle to start traffic analysis.", nil, "player is on foot")
        return
    end

    local player, raw_lead, player_error = read_player_snapshot()
    local player_result
    if player then player_result, player_error = PlayerPerception.analyze(player, raw_lead, Config) end
    if player_result and Config.pedestrian_awareness and Config.pedestrian_awareness.enabled
        and omsi.people and type(omsi.people.list) == "function" then
        local people_ok, people = pcall(omsi.people.list, Config.pedestrian_awareness.radius_metres)
        if people_ok and type(people) == "table" then
            player_result.pedestrian = PedestrianBrain.evaluate(player, people, Config.pedestrian_awareness)
        else
            player_result.pedestrian = {risk="unknown", reason="people_api_unavailable"}
        end
    end

    if player_result then
        player_result.target_speed_raw_advisory = player_result.target_speed_advisory
        local lead_id = player_result.lead and player_result.lead.id or nil
        if lead_id ~= nil and lead_id ~= current_player_lead_id then
            risk_tracker:reset("player")
            last_event_state.player = nil
            current_player_lead_id = lead_id
        end
        local stable_risk, stable_reason = risk_tracker:update(
            "player", player_result.risk or "none", player_result.risk_reason, DT)
        player_result.risk, player_result.risk_reason = stable_risk, stable_reason
        local urgent_ttc = Config.following.urgent_advisory_ttc_seconds or 2.5
        local urgent_warning = player_result.risk == "warning"
            and player_result.lead and player_result.lead.ttc
            and player_result.lead.ttc <= urgent_ttc
        if player_result.risk == "critical" or urgent_warning then
            -- This is a driver-facing recommendation only. Never let display
            -- smoothing hide a critical/near-critical raw target.
            speed_advisor:reset("player", player_result.target_speed_advisory or 0)
            player_result.target_speed_advisory = player_result.target_speed_raw_advisory
        else
            player_result.target_speed_advisory = speed_advisor:update(
                "player", player_result.target_speed_advisory or player_result.player_speed, DT)
        end
        local label = "PLAYER lead"
        if player_result.lead then
            label = "PLAYER -> "..player_result.lead.name.." (#"..tostring(player_result.lead.id or "?")..")"
        end
        local player_sample = player_telemetry:push(player_result, elapsed)
        if player_sample and player_telemetry:should_log(elapsed) then
            omsi.log(string.format(
                "[Realistic AI player telemetry] t=%.1f speed_kmh=%.2f accel_kmh_s=%s lead_id=%s lead_distance_api_m=%s lead_speed_kmh=%s headway_s=%s ttc_s=%s risk=%s reason=%s target_raw_kmh=%s target_smoothed_kmh=%s",
                player_sample.time, player_sample.speed, fmt(player_sample.acceleration, "%.3f"),
                tostring(player_sample.lead_id or "none"), fmt(player_sample.lead_distance, "%.2f"),
                fmt(player_sample.lead_speed, "%.2f"), fmt(player_sample.headway, "%.3f"),
                fmt(player_sample.ttc, "%.3f"), tostring(player_sample.risk),
                tostring(player_sample.risk_reason or "none"), fmt(player_sample.target_raw, "%.2f"),
                fmt(player_sample.target_smoothed, "%.2f")))
        end
        record_event("player", label, stable_risk, stable_reason)
    end

    if not omsi.traffic or type(omsi.traffic.list) ~= "function" then
        render_panel("AI traffic.list API unavailable.", player_result, player_error)
        return
    end
    local ok, raw_vehicles = pcall(omsi.traffic.list, Config.traffic_radius_metres)
    if not ok then
        render_panel("AI traffic API error: "..tostring(raw_vehicles), player_result, player_error)
        return
    end
    local observations = Perception.analyze(raw_vehicles or {})
    local predictions = motion_predictor:update(observations, DT, elapsed)
    if Config.maneuver_awareness and Config.maneuver_awareness.enabled then
        latest_maneuver_states, latest_maneuver_summary = maneuver_brain:update(observations, DT)
    else
        latest_maneuver_states = {}
        latest_maneuver_summary = {vehicles=#observations,accelerating=0,decelerating=0,turning=0,steady=0,unknown=#observations}
    end
    if Config.following_calibration and Config.following_calibration.enabled then
        latest_following_summary = following_calibrator:update(observations)
    else
        latest_following_summary = {total_samples=0,calibrated_classes=0,classes={}}
    end
    local queue_motion_states
    if Config.queue_wave_awareness and Config.queue_wave_awareness.enabled then
        queue_motion_states, latest_queue_wave_summary = queue_wave_brain:update(observations, DT)
    else
        queue_motion_states = {}
        latest_queue_wave_summary = {vehicles=#observations,active_braking=0}
    end
    if Config.adaptive_calibration and Config.adaptive_calibration.enabled then
        latest_calibration_summary = adaptive_calibrator:update(observations, DT)
    else
        latest_calibration_summary = {total_samples=0,calibrated_classes=0,classes={}}
    end
    if Config.circulating_motion_awareness and Config.circulating_motion_awareness.enabled then
        local _, summary = circulating_motion_brain:update(observations, DT)
        latest_circulating_summary = summary
    else
        latest_circulating_summary = {vehicles=#observations,circulating=0,turning=0,unknown=0}
    end

    -- Fleet-level queue awareness: identify dense slow queues before local planning.
    local flow_advisories = {}
    if Config.traffic_flow and Config.traffic_flow.enabled then
        flow_advisories, latest_flow_summary = TrafficFlowBrain.evaluate(observations, Config.traffic_flow, queue_motion_states)
    else
        latest_flow_summary = {vehicles=#observations,queue_approaches=0,queued_vehicles=0}
    end

    -- Detect a single stopped vehicle ahead, including a long stationary obstruction.
    local stopped_vehicle_advisories, stopped_vehicle_summary = {}, {approaches=0}
    local cut_in_advisories = {}
    if Config.cut_in_awareness and Config.cut_in_awareness.enabled then
        cut_in_advisories = cut_in_brain:update(observations, DT)
    end
    if Config.stopped_vehicle_awareness and Config.stopped_vehicle_awareness.enabled then
        stopped_vehicle_advisories, stopped_vehicle_summary = StoppedVehicleBrain.evaluate(observations, Config.stopped_vehicle_awareness)
    end

    -- First pass: local strategy inference from perception and prediction.
    -- Each advisory is fed into the matching vehicle's fleet plan.
    local strategy_advisories = {}
    for _, observation in ipairs(observations) do
        local id = observation.vehicle.id
        local advisory = StrategyEngine.evaluate(observation, predictions[id], nil, Config)
        if advisory then strategy_advisories[id] = advisory end
        local flow = flow_advisories[id]
        if flow then
            strategy_advisories[id] = TrafficFlowBrain.merge_advisory(
                strategy_advisories[id], flow)
        end
    end

    local intersection_advisories = {}
    if Config.intersection and Config.intersection.enabled then
        local intersection_observations = {}
        for _, observation in ipairs(observations) do
            intersection_observations[#intersection_observations + 1] = observation
        end
        -- The player's bus is a perception-only participant: AI vehicles can
        -- yield to it, but it is never inserted into the fleet planner.
        if player and player.x and player.y and player.heading then
            local player_heading = player.heading
            local player_speed = player.speed
            if player_speed < 0 then
                player_heading = (player_heading + 180) % 360
                player_speed = -player_speed
            end
            intersection_observations[#intersection_observations + 1] = {
                vehicle = {id="player", name="Player vehicle", kind="player",
                    x=player.x, y=player.y, heading=player_heading,
                    speed=player_speed, width=2.5, length=12.0,
                    z=player.z, is_external=true}
            }
        end
        local intersection_cfg = {}
        for key, value in pairs(Config.intersection) do intersection_cfg[key] = value end
        if omsi.map and type(omsi.map.info) == "function" then
            local map_ok, map_info = pcall(omsi.map.info)
            if map_ok and type(map_info) == "table" then
                intersection_cfg.left_hand_traffic = map_info.left_hand_traffic == true
            end
        end
        intersection_advisories, latest_intersection_summary =
            IntersectionBrain.evaluate(intersection_observations, intersection_cfg)
        if Config.intersection_stability and Config.intersection_stability.enabled then
            intersection_advisories = intersection_stability:apply(intersection_advisories, elapsed)
            latest_intersection_summary.stabilised_decisions = 0
            for _, advisory in pairs(intersection_advisories) do
                if advisory.priority_rule == "temporal_hysteresis" then
                    latest_intersection_summary.stabilised_decisions = latest_intersection_summary.stabilised_decisions + 1
                end
            end
        end
    else
        latest_intersection_summary = {vehicles=#observations,pairs_checked=0,conflicts=0,
            yielding=0,braking=0,easing=0,native_control_skips=0}
    end

    local fleet_plans
    adaptive_driver_summary = {
        braking = latest_calibration_summary,
        following = latest_following_summary
    }
    fleet_plans, latest_fleet_summary = fleet_brain:update(
        observations, predictions, strategy_advisories, intersection_advisories,
        adaptive_driver_summary, latest_maneuver_states)
    latest_fleet_plans = fleet_plans or {}
    latest_flow_summary.stopped_obstacle_approaches = stopped_vehicle_summary.approaches or 0
    local cut_in_count = 0
    for _ in pairs(cut_in_advisories) do cut_in_count = cut_in_count + 1 end
    latest_flow_summary.cut_in_approaches = cut_in_count

    -- Second pass enriches the dashboard advisory with the resulting fleet state.
    latest_strategy_advisory = nil
    for _, observation in ipairs(observations) do
        local id = observation.vehicle.id
        local advisory = StrategyEngine.evaluate(
            observation, predictions[id], fleet_plans[id], Config)
        if advisory then
            advisory.applied_to_fleet_plan = fleet_plans[id] ~= nil
            if advisory.applied_to_fleet_plan then
                advisory.planned_action = fleet_plans[id].action
                advisory.planned_state = fleet_plans[id].state
            end
            if not latest_strategy_advisory
                or advisory.confidence > latest_strategy_advisory.confidence then
                latest_strategy_advisory = advisory
            end
        end
    end
    latest_golf_observation = nil
    latest_shadow_command = nil
    local golf_candidate
    for _, vehicle in ipairs(raw_vehicles or {}) do
        local name = string.lower(tostring(vehicle.name or ""))
        if vehicle.kind == "car" and (name:find("golf", 1, true) or name:find("vw_golf_2", 1, true)) then
            if not golf_candidate or (tonumber(vehicle.distance) or math.huge) < (tonumber(golf_candidate.distance) or math.huge) then
                golf_candidate = vehicle
            end
        end
    end
    local probe_result, probe_error
    if golf_candidate then
        local next_probe_id = golf_candidate.id
        -- Keep the F9 snapshot as a historical read-only sample even when
        -- the nearest Golf candidate changes on subsequent updates.
        golf_probe_id = next_probe_id
        probe_result, probe_error = VariableProbe.inspect(omsi, golf_candidate.id)
    else
        golf_probe_id = nil
        probe_error = "No Golf 2 candidate in traffic radius."
    end
    if f9_capture_pending then
        f9_capture_pending = false
        capture_f9_sample(golf_candidate and golf_candidate.id or nil)
    end
    if golf_candidate then
        for _, observation in ipairs(observations) do
            if observation.vehicle.id == golf_candidate.id then
                latest_golf_observation = observation
                break
            end
        end
    local current_golf_sample
    if golf_candidate and probe_result then
        local raw = {}
        for _, item in ipairs(probe_result) do
            if item.available then raw[item.name] = item.value end
        end
        current_golf_sample = telemetry_recorder:push(golf_candidate, raw, elapsed)
        if current_golf_sample and latest_golf_observation then
            current_golf_sample.lead_id = latest_golf_observation.lead and latest_golf_observation.lead.id or nil
            current_golf_sample.waiting_for = latest_golf_observation.vehicle.waiting_for
        end
    end
    latest_shadow_command = nil
    if latest_golf_observation then
        local golf_id = latest_golf_observation.vehicle.id
        local golf_prediction = predictions[golf_id]
        local golf_plan = fleet_plans[golf_id]
        local shadow, shadow_error = ShadowController.evaluate(
            latest_golf_observation, golf_prediction, Config.controller,
            golf_plan, current_golf_sample)
        if shadow then
            latest_shadow_command = shadow
            if current_golf_sample then
                local attached, attach_error = telemetry_recorder:attach_shadow(current_golf_sample, shadow)
                if not attached then
                    omsi.log("[Realistic AI shadow telemetry] " .. tostring(attach_error))
                end
            end
        elseif shadow_error then
            omsi.log("[Realistic AI shadow] " .. tostring(shadow_error))
        end
    end
    if current_golf_sample and telemetry_recorder:should_log(elapsed) then
        local sample = current_golf_sample
        omsi.log(string.format(
            "[Realistic AI auto telemetry] t=%.1f id=%d speed_kmh=%.3f accel_kmh_s=%s throttle=%s brake=%s brakeforce=%s raw_velocity=%s ai_motor=%s m_wheel=%s lead=%s waiting_for=%s shadow_target=%s shadow_throttle=%s shadow_brake=%s shadow_brake_delta=%s shadow_intervention=%s shadow_reason=%s",
            sample.time, sample.id, sample.speed, fmt(sample.acceleration, "%.4f"),
            fmt(sample.throttle, "%.4f"), fmt(sample.brake, "%.4f"),
            fmt(sample.brakeforce, "%.4f"), fmt(sample.raw_velocity, "%.6f"),
            fmt(sample.ai_motor, "%.6f"), fmt(sample.m_wheel, "%.6f"),
            tostring(sample.lead_id or "none"), tostring(sample.waiting_for or "none"),
            fmt(sample.shadow_target, "%.2f"), fmt(sample.shadow_throttle, "%.4f"),
            fmt(sample.shadow_brake, "%.4f"), fmt(sample.shadow_brake_delta, "%.4f"),
            tostring(sample.shadow_intervention or false), tostring(sample.shadow_reason or "none")))
    end
    stats.total = #observations
    for _, observation in ipairs(observations) do
        local vehicle = observation.vehicle
        local bucket = count_kind(vehicle.kind)
        if bucket then stats[bucket] = stats[bucket] + 1 end
        local result = Decision.evaluate(observation, Config)
        result.behaviour_plan = fleet_plans[vehicle.id]
        local prediction = predictions[vehicle.id]
        if prediction then
            result.prediction = prediction
            if prediction.risk == "critical" then stats.predicted_critical = stats.predicted_critical + 1
            elseif prediction.risk == "warning" then stats.predicted_warnings = stats.predicted_warnings + 1 end
            if prediction.target_speed_advisory then
                result.target_speed_advisory = math.min(result.target_speed_advisory, prediction.target_speed_advisory)
            end
        end
        if result.state == "cruise" then stats.cruise = stats.cruise + 1
        elseif result.state == "following" or result.state == "following_unknown" then stats.following = stats.following + 1
        elseif result.state == "braking" then stats.braking = stats.braking + 1
        else stats.waiting = stats.waiting + 1 end

        local risk_key = "ai:"..tostring(vehicle.id)
        local stable_risk, stable_reason = risk_tracker:update(
            risk_key, result.risk or "none", result.risk_reason, DT)
        if stable_risk == "warning" then stats.warnings = stats.warnings + 1
        elseif stable_risk == "critical" then stats.critical = stats.critical + 1 end
        if result.lead then
            if result.lead.overlap_suspected then
                stats.overlap_suspected = stats.overlap_suspected + 1
            end
            if not stats.closest_pair or result.lead.raw_gap < stats.closest_pair.raw_gap then
                stats.closest_gap = result.lead.gap
                stats.closest_pair = {
                    follower_id = vehicle.id,
                    follower_name = vehicle.name,
                    lead_id = result.lead.id,
                    lead_name = result.lead.name,
                    center_distance = result.lead.center_distance or 0,
                    raw_gap = result.lead.raw_gap or result.lead.gap
                }
            end
        end
        local lead_id = result.lead and result.lead.id or "none"
        if prediction and prediction.risk ~= "none" then
            record_event("prediction:"..tostring(vehicle.id), "PREDICT AI #"..tostring(vehicle.id).." -> #"..tostring(lead_id), prediction.risk, prediction.action)
        end
        record_event(risk_key, "AI #"..tostring(vehicle.id).." -> #"..tostring(lead_id), stable_risk, stable_reason)
    end
    render_panel("Player-to-AI and AI-to-AI perception active.", player_result, player_error, probe_result, probe_error)
end

local function toggle_dashboard()
    if not omsi.ui then
        omsi.message("Realistic AI dashboard controls are not supported by this openOMSI version.", 4)
        return
    end

    dashboard_visible = not dashboard_visible
    if type(omsi.ui.show) == "function" then
        local ok, why = omsi.ui.show("realistic_ai_status", dashboard_visible)
        if not ok then
            omsi.log("[Realistic AI] Could not change dashboard visibility: " .. tostring(why))
        end
    elseif type(omsi.ui.toggle) == "function" then
        -- Compatibility fallback for older openOMSI UI implementations.
        omsi.ui.toggle("realistic_ai_status")
    else
        dashboard_visible = true
        omsi.message("Realistic AI dashboard controls are not supported by this openOMSI version.", 4)
    end
end

local function cleanup()
    if omsi.ui then
        if type(omsi.ui.remove_menu_item) == "function" then
            omsi.ui.remove_menu_item("realistic_ai_dashboard")
        end
        omsi.ui.remove("realistic_ai_status")
    end
end

-- The custom pause-menu line was added in openOMSI 0.3.36.
-- Guard the API so older versions still load the plugin without crashing.
if omsi.ui and type(omsi.ui.set_menu_item) == "function" then
    local menu_ok, menu_error = omsi.ui.set_menu_item(
        "realistic_ai_dashboard", "OMSI Realistic AI", "directions_bus"
    )
    if menu_ok then
        menu_registered = true
        omsi.on("menu_item", function(id)
            if id == "realistic_ai_dashboard" then toggle_dashboard() end
        end)
        omsi.log("[Realistic AI] Pause-menu entry registered.")
    else
        omsi.log("[Realistic AI] Could not register pause-menu entry: " .. tostring(menu_error))
    end
else
    omsi.log("[Realistic AI] Pause-menu entry needs openOMSI 0.3.36 or newer.")
end

reset_stats()
update()
omsi.every(DT, update)
omsi.on("vehicle", update)
omsi.on("key", function(key, down)
    if key == "F9" and down then
        f9_capture_pending = true
        omsi.message("F9 read-only sample queued; capturing current Golf on next update.", 4)
    end
end)
omsi.on("stop", cleanup)
omsi.log("[Realistic AI] v"..VERSION.." loaded; analysis and shadow telemetry are read-only; no actuator writes are available.")
