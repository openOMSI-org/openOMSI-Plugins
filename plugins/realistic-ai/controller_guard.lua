-- Final validation gate for experimental longitudinal controller commands.
-- Invalid or unsafe commands are rejected so the caller can hand control back to OMSI.
local M={}
local function finite(v)
 local n=tonumber(v)
 return n and n==n and n~=math.huge and n~=-math.huge and n or nil
end
function M.validate(command,observation,plan,cfg)
 cfg=cfg or {}
 if type(command)~="table" or type(observation)~="table"
  or type(observation.vehicle)~="table" then
  return nil,"missing_command_or_observation"
 end
 local v=observation.vehicle
 local speed=finite(v.speed)
 local max_speed=finite(v.max_speed)
 local target=finite(command.target_speed)
 local throttle=finite(command.throttle)
 local brake=finite(command.brake)
 if speed==nil or max_speed==nil or target==nil or throttle==nil or brake==nil then
  return nil,"non_finite_or_missing_value"
 end
 if speed<0 or max_speed<=0 or target<0 or target>max_speed then
  return nil,"target_or_speed_out_of_range"
 end
 local max_throttle=finite(cfg.maximum_throttle) or 0.35
 local max_brake=finite(cfg.maximum_brake) or 0.65
 local epsilon=finite(cfg.mutual_exclusion_epsilon) or 0.001
 if throttle<0 or throttle>max_throttle or brake<0 or brake>max_brake then
  return nil,"actuator_output_out_of_range"
 end
 if throttle>epsilon and brake>epsilon then
  return nil,"throttle_and_brake_overlap"
 end
 local state=type(plan)=="table" and plan.state or nil
 local hard_stop=state=="EMERGENCY_BRAKE" or state=="STOPPING" or state=="YIELDING"
 if hard_stop and target>(finite(cfg.hard_stop_target_tolerance_kmh) or 0.05) then
  return nil,"hard_stop_target_not_zero"
 end
 local safety_state=hard_stop or state=="ANTICIPATING" or state=="CAUTIOUS"
 if safety_state and target>speed+epsilon then
  return nil,"safety_plan_must_not_accelerate"
 end
 return {target_speed=target,throttle=throttle,brake=brake},nil
end
return M
