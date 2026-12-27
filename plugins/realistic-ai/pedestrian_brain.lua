-- Player-bus pedestrian proximity awareness.
-- omsi.people.list is player-centred; this module never attributes these
-- positions to nearby AI vehicles and never controls the player's bus.
local M = {}
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge
end
function M.evaluate(player, people, cfg)
 cfg=cfg or {}
 if type(player)~="table" or not finite(player.x) or not finite(player.y)
  or not finite(player.heading) or not finite(player.speed) then
  return {risk="unknown",reason="player_position_unavailable"}
 end
 local radius=cfg.radius_metres or 35
 local corridor=cfg.forward_corridor_metres or 3.5
 local lookahead=cfg.lookahead_metres or 25
 local min_speed=cfg.minimum_speed_kmh or 5
 if player.speed<min_speed then return {risk="none",reason="low_player_speed"} end
 local rad=math.rad(player.heading)
 local fx,fy=math.sin(rad),math.cos(rad)
 local rx,ry=math.cos(rad),-math.sin(rad)
 local best
 for _,p in ipairs(people or {}) do
  if p and p.aboard~=true and p.state~="riding" and p.state~="seated"
   and finite(p.x) and finite(p.y) then
   local dx,dy=p.x-player.x,p.y-player.y
   local ahead=dx*fx+dy*fy
   local lateral=math.abs(dx*rx+dy*ry)
   local distance=math.sqrt(dx*dx+dy*dy)
   if distance<=radius and ahead>=0 and ahead<=lookahead and lateral<=corridor then
    if not best or ahead<best.ahead then
     best={id=p.id,state=p.state,ahead=ahead,lateral=lateral,distance=distance}
    end
   end
  end
 end
 if not best then return {risk="none",reason="no_pedestrian_in_forward_corridor"} end
 local threshold=cfg.critical_distance_metres or 5
 local warning=cfg.warning_distance_metres or 12
 local risk=best.ahead<=threshold and "critical"
  or (best.ahead<=warning and "warning" or "caution")
 return {risk=risk,reason="pedestrian_in_player_forward_corridor",
  pedestrian_id=best.id,pedestrian_state=best.state,
  distance_ahead_metres=best.ahead,lateral_offset_metres=best.lateral,
  euclidean_distance_metres=best.distance,mode="PLAYER_READ_ONLY"}
end
return M
