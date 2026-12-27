-- Read-only, class-level adaptive calibration from observed AI braking telemetry.
-- Produces recommendations only; it never changes driver profiles or simulator controls.
local M = {}
M.__index = M
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge
end
function M.new(cfg)
 cfg=cfg or {}
 return setmetatable({cfg=cfg,previous={},classes={},total_samples=0},M)
end
function M:update(observations,dt)
 local cfg=self.cfg
 dt=tonumber(dt) or 0
 local min_dt=cfg.minimum_sample_interval_seconds or 0.2
 local max_dt=cfg.maximum_sample_interval_seconds or 1.5
 local min_speed=cfg.minimum_speed_kmh or 5
 local min_decel=cfg.minimum_braking_deceleration_mps2 or 0.35
 local max_decel=cfg.maximum_braking_deceleration_mps2 or 6.0
 local alpha=clamp(tonumber(cfg.ema_alpha) or 0.12,0.01,1)
 for _,o in ipairs(observations or {}) do
  local v=o.vehicle
  if v and v.id~=nil and finite(v.speed) then
   local kind=tostring(v.kind or "unknown")
   local prev=self.previous[v.id]
   if prev and dt>=min_dt and dt<=max_dt and prev.kind==kind
    and v.speed>=min_speed and prev.speed>=min_speed and v.braking==true then
    local acceleration=((v.speed-prev.speed)/3.6)/dt
    local deceleration=-acceleration
    if finite(deceleration) and deceleration>=min_decel and deceleration<=max_decel then
     local stats=self.classes[kind] or {samples=0,mean_braking_deceleration_mps2=nil}
     local mean=stats.mean_braking_deceleration_mps2
     stats.mean_braking_deceleration_mps2=mean and (mean+(deceleration-mean)*alpha) or deceleration
     stats.samples=stats.samples+1
     local midpoint=tonumber(cfg.reference_braking_deceleration_mps2) or 2.5
     local scale=tonumber(cfg.recommendation_scale_mps2) or 3.0
     local comfort=clamp(0.45+((stats.mean_braking_deceleration_mps2-midpoint)/scale)*0.35,0.45,0.80)
     stats.recommended_braking_comfort=comfort
     stats.confidence=clamp(stats.samples/(tonumber(cfg.minimum_samples_for_confidence) or 30),0,1)
     self.classes[kind]=stats
     self.total_samples=self.total_samples+1
    end
   end
   self.previous[v.id]={speed=v.speed,kind=kind}
  end
 end
 local summary={total_samples=self.total_samples,calibrated_classes=0,classes={}}
 for kind,stats in pairs(self.classes) do
  local item={samples=stats.samples,
   mean_braking_deceleration_mps2=stats.mean_braking_deceleration_mps2,
   recommended_braking_comfort=stats.recommended_braking_comfort,
   confidence=stats.confidence}
  summary.classes[kind]=item
  if stats.samples>=(tonumber(cfg.minimum_samples_for_confidence) or 30) then
   summary.calibrated_classes=summary.calibrated_classes+1
  end
 end
 return summary
end
function M:reset()
 self.previous={}
 self.classes={}
 self.total_samples=0
end
return M
