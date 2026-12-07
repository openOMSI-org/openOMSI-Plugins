-- Local-first strategy inference baseline.
-- Bounded deterministic feature scorer; NOT a trained ML model or generative LLM.
local Profiles = require("driver_profiles")
local M = {}
local function num(v, fallback)
 local n=tonumber(v)
 if not n or n~=n or n==math.huge or n==-math.huge then return fallback end
 return n
end
local function clamp(v,a,b) return math.max(a,math.min(b,v)) end
function M.evaluate(observation,prediction,fleet_plan,cfg)
 if type(observation)~="table" or type(observation.vehicle)~="table" then return nil,"vehicle observation unavailable" end
 local v,lead=observation.vehicle,observation.lead
 local speed=num(v.speed,nil)
 if speed==nil then return nil,"vehicle speed unavailable" end
 local profile=Profiles.get(v.id, v.kind)
 local scores={maintain=0.55,ease_off=0,brake_early=0,stop=0}
 local reasons={}
 local function add(action,amount,reason)
  scores[action]=scores[action]+amount
  if amount>0 then reasons[#reasons+1]=reason end
 end
 if v.waiting_for=="light" or v.waiting_for=="people" then add("stop",1,"native_wait_"..tostring(v.waiting_for))
 elseif v.waiting_for=="yield" then add("brake_early",0.65,"native_yield") end
 if lead then
  local gap=math.max(0,num(lead.gap,9999))
  local lead_speed=math.max(0,num(lead.speed,speed))
  local desired=math.max(0,num(cfg and cfg.safe_gap_base_metres,4))+speed/3.6*math.max(0,num(profile.following_time,1.8))
  local ratio=desired>0 and gap/desired or 1
  if ratio<0.55 then add("stop",0.8,"very_short_following_gap")
  elseif ratio<1 then add("brake_early",clamp((1-ratio)*1.4,0.15,0.65),"short_following_gap")
  elseif lead.braking and lead_speed<speed then add("ease_off",0.45,"lead_vehicle_braking") end
  if lead_speed<speed-8 then add("brake_early",0.35 + (1-profile.reaction)*0.25,"large_lead_speed_difference") end
  if lead.braking and lead_speed<speed and gap<=desired*(1.2+profile.reaction*0.8) then
   add("ease_off",0.35 + profile.reaction*0.2,"profiled_braking_anticipation")
  end
 end
 local risk=type(prediction)=="table" and prediction.risk or "none"
 if risk=="critical" then add("stop",1.2,"predicted_critical")
 elseif risk=="warning" then add("brake_early",0.7,"predicted_warning") end
 local state=type(fleet_plan)=="table" and fleet_plan.state or nil
 if state=="EMERGENCY_BRAKE" then add("stop",1,"fleet_emergency")
 elseif state=="ANTICIPATING" or state=="CAUTIOUS" then add("ease_off",0.65,"fleet_caution") end
 local chosen,best="maintain",-math.huge
 for _,action in ipairs({"maintain","ease_off","brake_early","stop"}) do if scores[action]>best then chosen,best=action,scores[action] end end
 local total=scores.maintain+scores.ease_off+scores.brake_early+scores.stop
 return {vehicle_id=v.id,action=string.upper(chosen),confidence=total>0 and clamp(best/total,0,1) or 0,
  scores=scores,reasons=reasons,risk=risk,fleet_state=state,profile=profile,mode="LOCAL_ADVISORY",
  is_trained_model=false,external_llm_used=false}
end
return M
