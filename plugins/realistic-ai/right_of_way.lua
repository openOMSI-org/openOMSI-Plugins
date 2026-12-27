-- Conservative right-of-way resolver for predicted crossing conflicts.
-- Missing junction/sign topology is unknown and is never guessed.
local M = {}
local function dot(ax, ay, bx, by) return ax * bx + ay * by end
local function distance_to(a, p)
 local dx, dy = p.x-a.x, p.y-a.y
 return math.sqrt(dx*dx+dy*dy)
end
local function arrival_time(v,p) return distance_to(v,p)/math.max(v.speed,0.1) end

function M.resolve(a,b,point,cfg)
 cfg=cfg or {}
 local aw,bw=a.waiting_for,b.waiting_for
 if aw=="yield" and bw~="yield" then return a,b,"native_yield",0.99 end
 if bw=="yield" and aw~="yield" then return b,a,"native_yield",0.99 end
 if aw=="yield" and bw=="yield" then return nil,nil,"both_native_yield",0 end
 if aw=="light" or bw=="light" or aw=="people" or bw=="people" then
  return nil,nil,"native_control_unknown_aspect",0
 end
 local da,db=distance_to(a,point),distance_to(b,point)
 local occupied=tonumber(cfg.occupied_radius_metres) or 3.5
 if da<=occupied and db>occupied then return b,a,"junction_occupied",0.95 end
 if db<=occupied and da>occupied then return a,b,"junction_occupied",0.95 end
 if da<=occupied and db<=occupied then return nil,nil,"both_in_conflict_area",0 end
 local dx,dy=b.x-a.x,b.y-a.y
 local ar,br=math.rad(a.heading),math.rad(b.heading)
 local right_a=dot(dx,dy,math.cos(ar),-math.sin(ar))
 local right_b=dot(-dx,-dy,math.cos(br),-math.sin(br))
 local eps=tonumber(cfg.right_of_way_side_epsilon_metres) or 0.25
 local left=cfg.left_hand_traffic==true
 local a_right = left and right_a < -eps or (not left and right_a > eps)
 local b_right = left and right_b < -eps or (not left and right_b > eps)
 if a_right~=b_right then
  if a_right then return a,b,left and "yield_to_left" or "yield_to_right",0.88 end
  return b,a,left and "yield_to_left" or "yield_to_right",0.88
 end
 -- Tactical fallback only; this is not represented as a legal priority rule.
 local ta,tb=arrival_time(a,point),arrival_time(b,point)
 local margin=tonumber(cfg.arrival_priority_margin_seconds) or 0.65
 if math.abs(ta-tb)>margin then
  if ta<tb then return b,a,"arrival_order_fallback",0.55 end
  return a,b,"arrival_order_fallback",0.55
 end
 return nil,nil,"priority_ambiguous",0
end
return M
