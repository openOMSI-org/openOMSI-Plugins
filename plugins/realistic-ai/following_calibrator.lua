-- Read-only class-level following-headway calibration from observed AI traffic.
-- Recommendations are advisory only and never mutate driver profiles.
local M={}
M.__index=M
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge
end
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
function M.new(cfg)
 return setmetatable({cfg=cfg or {},classes={},total_samples=0},M)
end
function M:update(observations)
 local cfg=self.cfg
 local min_speed=tonumber(cfg.minimum_speed_kmh) or 10
 local max_speed_difference=tonumber(cfg.maximum_speed_difference_kmh) or 5
 local min_gap=tonumber(cfg.minimum_gap_metres) or 5
 local max_gap=tonumber(cfg.maximum_gap_metres) or 60
 local target=tonumber(cfg.target_following_time_seconds) or 1.8
 local alpha=clamp(tonumber(cfg.ema_alpha) or 0.1,0.01,1)
 for _,o in ipairs(observations or {}) do
  local v,lead=o.vehicle,o.lead
  if v and lead and v.id~=nil and finite(v.speed) and finite(lead.speed)
   and finite(lead.gap) and v.speed>=min_speed
   and math.abs(v.speed-lead.speed)<=max_speed_difference
   and lead.gap>=min_gap and lead.gap<=max_gap
   and v.braking~=true and lead.braking~=true then
   local headway=lead.gap/(v.speed/3.6)
   if finite(headway) and headway>=0.3 and headway<=8 then
    local kind=tostring(v.kind or "unknown")
    local stats=self.classes[kind] or {samples=0,mean_headway_seconds=nil,
      minimum_headway_seconds=nil}
    stats.mean_headway_seconds=stats.mean_headway_seconds
      and (stats.mean_headway_seconds+(headway-stats.mean_headway_seconds)*alpha)
      or headway
    stats.minimum_headway_seconds=stats.minimum_headway_seconds
      and math.min(stats.minimum_headway_seconds,headway) or headway
    stats.samples=stats.samples+1
    stats.recommended_following_time_seconds=math.max(target,
      stats.mean_headway_seconds<target and target or stats.mean_headway_seconds)
    stats.confidence=clamp(stats.samples/(tonumber(cfg.minimum_samples_for_confidence) or 40),0,1)
    self.classes[kind]=stats
    self.total_samples=self.total_samples+1
   end
  end
 end
 local summary={total_samples=self.total_samples,calibrated_classes=0,classes={}}
 for kind,stats in pairs(self.classes) do
  summary.classes[kind]={samples=stats.samples,
   mean_headway_seconds=stats.mean_headway_seconds,
   minimum_headway_seconds=stats.minimum_headway_seconds,
   recommended_following_time_seconds=stats.recommended_following_time_seconds,
   confidence=stats.confidence}
  if stats.samples>=(tonumber(cfg.minimum_samples_for_confidence) or 40) then
   summary.calibrated_classes=summary.calibrated_classes+1
  end
 end
 return summary
end
function M:reset()
 self.classes={}
 self.total_samples=0
end
return M
