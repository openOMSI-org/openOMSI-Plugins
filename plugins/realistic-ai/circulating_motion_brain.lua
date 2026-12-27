-- Detects sustained circular/circulating motion from consecutive AI telemetry.
-- This does not identify a mapped roundabout, lane, exit, or legal priority.
local M = {}
M.__index = M
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge
end
local function signed_angle(a,b) return (b-a+180)%360-180 end
function M.new(cfg)
 cfg=cfg or {}
 return setmetatable({cfg=cfg,previous={},tracks={}},M)
end
function M:update(observations,dt)
 local cfg=self.cfg
 dt=tonumber(dt) or 0
 local max_gap=cfg.max_sample_gap_seconds or 1.5
 local min_speed=cfg.minimum_speed_kmh or 5
 local min_turn=cfg.minimum_turn_rate_degrees_per_second or 8
 local max_turn=cfg.maximum_turn_rate_degrees_per_second or 70
 local min_radius=cfg.minimum_radius_metres or 5
 local max_radius=cfg.maximum_radius_metres or 35
 local sustain=cfg.minimum_turn_duration_seconds or 1.0
 local min_distance=cfg.minimum_sample_displacement_metres or 0.25
 local current,summary={}, {vehicles=0,circulating=0,turning=0,unknown=0}
 local states={}
 for _,o in ipairs(observations or {}) do
  local v=o.vehicle
  if v and v.id~=nil and finite(v.x) and finite(v.y) and finite(v.heading)
   and finite(v.speed) then
   summary.vehicles=summary.vehicles+1
   current[v.id]={x=v.x,y=v.y,heading=v.heading,speed=v.speed,z=v.z}
   local prev=self.previous[v.id]
   local track=self.tracks[v.id] or {duration=0,direction=0}
   local state={vehicle_id=v.id,state="STRAIGHT_OR_UNCONFIRMED"}
   if prev and dt>0 and dt<=max_gap then
    local dx,dy=v.x-prev.x,v.y-prev.y
    local displacement=math.sqrt(dx*dx+dy*dy)
    local delta=signed_angle(prev.heading,v.heading)
    local rate=delta/dt
    local speed_mps=math.max(0,v.speed)/3.6
    local radius=math.abs(rate)>0.001 and speed_mps/math.rad(math.abs(rate)) or math.huge
    local direction=delta>0 and 1 or (delta<0 and -1 or 0)
    local valid=speed_mps>=min_speed/3.6 and displacement>=min_distance
     and math.abs(rate)>=min_turn and math.abs(rate)<=max_turn
     and radius>=min_radius and radius<=max_radius
    if valid and (track.direction==0 or track.direction==direction) then
     track.duration=track.duration+dt
     track.direction=direction
     track.rate=rate
     track.radius=radius
     track.speed=v.speed
    elseif valid then
     track.duration=dt
     track.direction=direction
     track.rate=rate
     track.radius=radius
     track.speed=v.speed
    else
     track.duration=0
     track.direction=0
     track.rate=nil
     track.radius=nil
    end
    if track.duration>=sustain then
     state={vehicle_id=v.id,state="CIRCULATING_MOTION",
      turn_direction=track.direction>0 and "RIGHT" or "LEFT",
      turn_rate_degrees_per_second=track.rate,
      estimated_turn_radius_metres=track.radius,
      speed_kmh=track.speed,confidence=math.min(0.85,0.55+track.duration*0.08)}
     summary.circulating=summary.circulating+1
    elseif track.duration>0 then
     state={vehicle_id=v.id,state="TURNING",
      turn_direction=track.direction>0 and "RIGHT" or "LEFT",
      turn_rate_degrees_per_second=track.rate,
      estimated_turn_radius_metres=track.radius}
     summary.turning=summary.turning+1
    end
   else
    track.duration=0
    track.direction=0
    summary.unknown=summary.unknown+1
   end
   self.tracks[v.id]=track
   states[v.id]=state
  end
 end
 self.previous=current
 for id in pairs(self.tracks) do
  if not current[id] then self.tracks[id]=nil end
 end
 return states,summary
end
function M:reset()
 self.previous={}
 self.tracks={}
end
return M
