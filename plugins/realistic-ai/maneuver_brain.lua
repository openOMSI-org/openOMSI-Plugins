-- Short-horizon observed maneuver classification for AI traffic.
-- Detects motion phases only; it does not infer lane changes, routes or intent.
local M={}
M.__index=M
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge
end
local function angle_delta(a,b) return (b-a+180)%360-180 end
function M.new(cfg)
 return setmetatable({cfg=cfg or {},previous={}},M)
end
function M:update(observations,dt)
 local cfg=self.cfg
 dt=tonumber(dt) or 0
 local min_dt=tonumber(cfg.minimum_sample_interval_seconds) or 0.2
 local max_dt=tonumber(cfg.maximum_sample_interval_seconds) or 1.5
 local accel_threshold=tonumber(cfg.acceleration_threshold_mps2) or 0.45
 local turn_threshold=tonumber(cfg.turn_rate_threshold_degrees_per_second) or 7
 local states={}
 local summary={vehicles=0,accelerating=0,decelerating=0,turning=0,steady=0,unknown=0}
 local current={}
 for _,o in ipairs(observations or {}) do
  local v=o.vehicle
  if v and v.id~=nil and finite(v.speed) and finite(v.heading) then
   summary.vehicles=summary.vehicles+1
   current[v.id]={speed=v.speed,heading=v.heading}
   local prev=self.previous[v.id]
   local state={vehicle_id=v.id,state="UNKNOWN"}
   if prev and dt>=min_dt and dt<=max_dt then
    local acceleration=((v.speed-prev.speed)/3.6)/dt
    local turn_rate=angle_delta(prev.heading,v.heading)/dt
    if math.abs(turn_rate)>=turn_threshold then
     state.state="TURNING"
     state.turn_rate_degrees_per_second=turn_rate
     summary.turning=summary.turning+1
    elseif acceleration>=accel_threshold then
     state.state="ACCELERATING"
     state.acceleration_mps2=acceleration
     summary.accelerating=summary.accelerating+1
    elseif acceleration<=-accel_threshold then
     state.state="DECELERATING"
     state.acceleration_mps2=acceleration
     summary.decelerating=summary.decelerating+1
    else
     state.state="STEADY"
     state.acceleration_mps2=acceleration
     summary.steady=summary.steady+1
    end
   else
    summary.unknown=summary.unknown+1
   end
   states[v.id]=state
  end
 end
 self.previous=current
 return states,summary
end
function M:reset() self.previous={} end
return M
