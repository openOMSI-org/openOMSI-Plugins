-- Detects a nearby AI vehicle moving laterally toward our projected corridor.
-- This is a geometric cut-in risk estimate, not lane-change intent recognition.
local M = {}
function M.new(cfg)
    return setmetatable({cfg=cfg or {}, previous={}}, {__index=M})
end
local function finite(v)
    local n=tonumber(v)
    return n and n==n and n~=math.huge and n~=-math.huge
end
local function angle_delta(a,b) return math.abs((a-b+180)%360-180) end
function M.update(self, observations, dt)
    local cfg=self.cfg
    dt=tonumber(dt) or 0
    local max_age=cfg.max_sample_gap_seconds or 1.5
    local corridor_extra=cfg.corridor_margin_metres or 0.35
    local max_lateral=cfg.max_lateral_metres or 7
    local min_lateral_speed=cfg.minimum_lateral_closing_mps or 0.35
    local max_time=cfg.max_time_to_corridor_seconds or 2.5
    local max_ahead=cfg.lookahead_metres or 45
    local min_ahead=cfg.minimum_ahead_metres or 4
    local min_speed=cfg.minimum_ego_speed_kmh or 8
    local max_heading=cfg.max_heading_difference_degrees or 45
    local max_vertical=cfg.max_vertical_separation_metres or 3.5
    local current={}
    for _,o in ipairs(observations or {}) do
        local v=o.vehicle
        if v and v.id~=nil and finite(v.x) and finite(v.y) and finite(v.heading) then
            current[v.id]={x=v.x,y=v.y,heading=v.heading,z=v.z}
        end
    end
    local advisories={}
    for _,o in ipairs(observations or {}) do
        local ego=o.vehicle
        if ego and finite(ego.x) and finite(ego.y) and finite(ego.heading)
            and finite(ego.speed) and ego.speed>=min_speed then
            local rad=math.rad(ego.heading)
            local fx,fy=math.sin(rad),math.cos(rad)
            local rx,ry=math.cos(rad),-math.sin(rad)
            local best
            for _,other_o in ipairs(observations or {}) do
                local other=other_o.vehicle
                if other and other.id~=ego.id and finite(other.x) and finite(other.y)
                    and finite(other.heading) and angle_delta(ego.heading,other.heading)<=max_heading
                    and (ego.z==nil or other.z==nil or math.abs(ego.z-other.z)<=max_vertical) then
                    local dx,dy=other.x-ego.x,other.y-ego.y
                    local ahead=dx*fx+dy*fy
                    local lateral=dx*rx+dy*ry
                    local ego_width=tonumber(ego.width) or 2.5
                    local other_width=tonumber(other.width) or 2.5
                    local corridor=math.max(1.6,(ego_width+other_width)*0.5+corridor_extra)
                    local prev_e,prev_o=self.previous[ego.id],self.previous[other.id]
                    if prev_e and prev_o and dt>0 and dt<=max_age
                        and ahead>=min_ahead and ahead<=max_ahead
                        and math.abs(lateral)>corridor and math.abs(lateral)<=max_lateral then
                        local pdx,pdy=prev_o.x-prev_e.x,prev_o.y-prev_e.y
                        local prev_lateral=pdx*rx+pdy*ry
                        local lateral_closing=(math.abs(prev_lateral)-math.abs(lateral))/dt
                        if lateral_closing>=min_lateral_speed then
                            local time_to_corridor=(math.abs(lateral)-corridor)/lateral_closing
                            if time_to_corridor>0 and time_to_corridor<=max_time
                                and (not best or time_to_corridor<best.time_to_corridor) then
                                best={vehicle_id=other.id,ahead=ahead,lateral=lateral,
                                    lateral_closing_mps=lateral_closing,time_to_corridor=time_to_corridor}
                            end
                        end
                    end
                end
            end
            if best then
                advisories[ego.id]={
                    vehicle_id=ego.id,action="EASE_OFF",confidence=0.70,
                    reason="adjacent_vehicle_moving_into_corridor",
                    intruding_vehicle_id=best.vehicle_id,
                    distance_ahead_metres=best.ahead,
                    lateral_offset_metres=best.lateral,
                    lateral_closing_mps=best.lateral_closing_mps,
                    time_to_corridor_seconds=best.time_to_corridor,
                    mode="CUT_IN_AWARENESS"
                }
            end
        end
    end
    self.previous=current
    return advisories
end
return M
