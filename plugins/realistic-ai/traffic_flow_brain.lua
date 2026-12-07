-- Fleet-level traffic-flow awareness.
-- Detects contiguous slow/stopped queues using observed geometry and speed.
-- Advisory only: never commands simulator variables.
local M = {}
local function finite(v)
    local n=tonumber(v)
    return n and n==n and n~=math.huge and n~=-math.huge
end
local function angle_delta(a,b) return math.abs((a-b+180)%360-180) end
local function project(observer,other)
    local r=math.rad(observer.heading)
    local fx,fy=math.sin(r),math.cos(r)
    local dx,dy=other.x-observer.x,other.y-observer.y
    return dx*fx+dy*fy,math.abs(dx*fy-dy*fx)
end
function M.evaluate(observations,cfg,motion_states)
    cfg=cfg or {}
    local advisories={}
    local summary={vehicles=0,queue_approaches=0,queued_vehicles=0,queue_clusters=0}
    local max_distance=tonumber(cfg.lookahead_metres) or 45
    local max_lateral=tonumber(cfg.max_lateral_metres) or 3.2
    local max_heading=tonumber(cfg.max_heading_difference_degrees) or 25
    local queue_speed=tonumber(cfg.queue_speed_kmh) or 8
    local min_queue=tonumber(cfg.minimum_queue_vehicles) or 2
    local trigger_speed=tonumber(cfg.approach_speed_kmh) or 12
    local slow_speed=tonumber(cfg.slow_target_speed_kmh) or 12
    local link_gap=tonumber(cfg.queue_link_gap_metres) or 16
    local vehicles={}
    for _,o in ipairs(observations or {}) do
        local v=o.vehicle
        if v and v.id~=nil and finite(v.x) and finite(v.y)
            and finite(v.heading) and finite(v.speed) then
            vehicles[#vehicles+1]=v
            summary.vehicles=summary.vehicles+1
            if v.speed<=queue_speed then summary.queued_vehicles=summary.queued_vehicles+1 end
        end
    end
    for _,ego in ipairs(vehicles) do
        if ego.speed>=trigger_speed then
            local candidates={}
            for _,other in ipairs(vehicles) do
                if other.id~=ego.id and other.speed<=queue_speed
                    and angle_delta(ego.heading,other.heading)<=max_heading then
                    local ahead,lateral=project(ego,other)
                    if ahead>0 and ahead<=max_distance and lateral<=max_lateral then
                        candidates[#candidates+1]={vehicle=other,ahead=ahead,speed=other.speed}
                    end
                end
            end
            table.sort(candidates,function(a,b) return a.ahead<b.ahead end)
            local clusters,current={},nil
            for _,candidate in ipairs(candidates) do
                if not current or candidate.ahead-current.last_ahead>link_gap then
                    current={vehicles={},first_ahead=candidate.ahead,last_ahead=candidate.ahead,
                        speed_sum=0,deceleration_sum=0,deceleration_samples=0}
                    clusters[#clusters+1]=current
                end
                current.vehicles[#current.vehicles+1]=candidate.vehicle
                current.last_ahead=candidate.ahead
                current.speed_sum=current.speed_sum+candidate.speed
                local motion=motion_states and motion_states[candidate.vehicle.id]
                if motion and motion.braking and finite(motion.deceleration_mps2) then
                    current.deceleration_sum=current.deceleration_sum+motion.deceleration_mps2
                    current.deceleration_samples=current.deceleration_samples+1
                end
            end
            local chosen
            for _,cluster in ipairs(clusters) do
                if #cluster.vehicles>=min_queue then
                    chosen=cluster
                    break
                end
            end
            if chosen then
                local count=#chosen.vehicles
                local average_speed=chosen.speed_sum/count
                local severity=math.min(1,count/(min_queue+2))
                local distance=chosen.first_ahead
                local average_deceleration=chosen.deceleration_samples>0
                    and chosen.deceleration_sum/chosen.deceleration_samples or 0
                local wave_threshold=tonumber(cfg.queue_wave_deceleration_threshold_mps2) or 0.45
                local queue_wave=chosen.deceleration_samples>=min_queue
                    and average_deceleration<=-wave_threshold
                local target=average_speed+(distance*0.25)
                target=math.min(slow_speed,target)
                if queue_wave then
                    local wave_buffer=math.min(3.0,math.abs(average_deceleration)*1.5)
                    target=math.max(average_speed,target-wave_buffer)
                end
                advisories[ego.id]={
                    vehicle_id=ego.id,action="EASE_OFF",
                    confidence=0.62+severity*0.18,
                    reason=queue_wave and "decelerating_queue_wave_ahead"
                        or "contiguous_congestion_queue_ahead",
                    queue_wave=queue_wave,
                    queue_average_deceleration_mps2=average_deceleration,
                    queue_vehicles=count,distance_to_queue_metres=distance,
                    queue_tail_distance_metres=chosen.last_ahead,
                    queue_average_speed_kmh=average_speed,
                    queue_cluster_count=#clusters,
                    target_speed_advisory=math.min(ego.speed,math.max(0,target)),
                    mode="TRAFFIC_FLOW"
                }
                summary.queue_approaches=summary.queue_approaches+1
                summary.queue_clusters=summary.queue_clusters+#clusters
            end
        end
    end
    return advisories,summary
end
function M.merge_advisory(current,flow)
    if type(flow)~="table" then return current end
    if type(current)~="table" then return flow end
    local action=current.action
    if action=="STOP" or action=="BRAKE_EARLY" then return current end
    if action=="EASE_OFF" and (tonumber(flow.confidence) or 0)<=(tonumber(current.confidence) or 0) then
        return current
    end
    if action=="MAINTAIN" or action=="EASE_OFF" then return flow end
    return current
end
return M
