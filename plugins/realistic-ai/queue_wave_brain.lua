-- Tracks observed braking/deceleration trends for AI vehicles.
-- Read-only signal for upstream queue-wave anticipation.
local M={}
M.__index=M
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge
end
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
function M.new(cfg)
 return setmetatable({cfg=cfg or {},previous={},states={}},M)
end
function M:update(observations,dt)
 local cfg=self.cfg
 dt=tonumber(dt) or 0
 local min_dt=cfg.minimum_sample_interval_seconds or 0.2
 local max_dt=cfg.maximum_sample_interval_seconds or 1.5
 local alpha=clamp(tonumber(cfg.ema_alpha) or 0.35,0.01,1)
 local current={}
 local summary={vehicles=0,active_braking=0}
 for _,o in ipairs(observations or {}) do
  local v=o.vehicle
  if v and v.id~=nil and finite(v.speed) then
   summary.vehicles=summary.vehicles+1
   local prev=self.previous[v.id]
   local state=self.states[v.id] or {deceleration_mps2=0,samples=0}
   if prev and prev.kind==v.kind and dt>=min_dt and dt<=max_dt then
    local acceleration=((v.speed-prev.speed)/3.6)/dt
    if finite(acceleration) and math.abs(acceleration)<=6 then
     local measured=v.braking==true and math.min(0,acceleration) or 0
     state.deceleration_mps2=state.deceleration_mps2
      +(measured-state.deceleration_mps2)*alpha
     state.samples=state.samples+1
     state.braking=v.braking==true and measured<0
    else
     state.braking=false
    end
   else
    state.braking=false
   end
   self.states[v.id]=state
   self.previous[v.id]={speed=v.speed,kind=v.kind}
   if state.braking then summary.active_braking=summary.active_braking+1 end
   current[v.id]={deceleration_mps2=state.deceleration_mps2,
    braking=state.braking==true,samples=state.samples}
  end
 end
 for id in pairs(self.previous) do
  if not current[id] then self.previous[id]=nil; self.states[id]=nil end
 end
 return current,summary
end
function M:reset()
 self.previous={}
 self.states={}
end
return M
