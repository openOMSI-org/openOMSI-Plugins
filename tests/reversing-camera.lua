-- lua5.4 tests/reversing-camera.lua: looks for the monitor's place in a cab made of a few planes.
package.path = "plugins/reversing-camera/?.lua;" .. package.path
local place = require("place")

for file, read in pairs({
  ["Model\\GPM\\Schedule.o3d"] = true, ["Generic/Linienliste.o3d"] = true, ["Dashboard/IBIS_2.o3d"] = true,
  ["Model/Windscreen.o3d"] = false, ["Display/Decke1.o3d"] = false,
}) do assert(place.to_read(file) == read, file) end

-- The roof 0.75 m over the eye, the front 1.3 m before it, open to the road below 0.45 m.
local function search(eye, meshes, sheet)
  omsi = { bus = {
    meshes = function() return meshes end,
    mesh_get = function(i) return i == 1 and { positions = sheet } or nil end,
    raycast = function(from, d, reach)
      local best, nz
      local function hit(t, z) if t > 0 and t <= reach and (not best or t < best) then best, nz = t, z end end
      if d[3] > 0 then hit((eye[3] + 0.75 - from[3]) / d[3], -1) end
      if d[2] > 0 then
        local t = (eye[2] + 1.3 - from[2]) / d[2]
        if from[3] + d[3] * t > eye[3] + 0.45 then hit(t, 0) end
      end
      if best then return best, 0, 0, nz == 0 and -1 or 0, nz end
    end,
  } }
  local at
  local job = place.search(eye, { 0, 0, 0 }, function(p) at = p end)
  while coroutine.status(job) ~= "dead" do assert(place.step(job, 1)) end
  return assert(at, "no place")
end

local function angles(eye, p)
  local x, y, z = p[1] - eye[1], p[2] - eye[2], p[3] - eye[3]
  return math.deg(math.atan(x, y)), math.deg(math.atan(z, math.sqrt(x * x + y * y)))
end

for _, x in ipairs({ -0.7, 0.7 }) do
  local eye = { x, 4.6, 1.85 }
  local roof = { index = 0, file = "roof.o3d" }
  local before = search(eye, { roof }, {})
  -- a sheet, hidden from the rays, right behind the place chosen without it
  local sheet = {}
  for _, c in ipairs({ { -0.12, -0.1 }, { 0.12, -0.1 }, { 0.12, 0.1 }, { -0.12, 0.1 } }) do
    for _, v in ipairs({ before[1] + c[1], before[2] + 0.1, before[3] + c[2] }) do sheet[#sheet + 1] = v end
  end
  local after = search(eye, { roof, { index = 1, file = "GPM/Schedule.o3d" } }, sheet)
  local a, b = angles(eye, before)
  local c, d = angles(eye, after)
  local far = math.sqrt((after[1] - x) ^ 2 + (after[2] - 4.6) ^ 2 + (after[3] - 1.85) ^ 2)
  local wide = math.deg(math.atan(0.092 / far)) + math.deg(math.atan(0.12 / (before[2] + 0.1 - 4.6)))
  assert(math.abs(a - c) >= wide - 1 or math.abs(b - d) > 12, ("still over the timetable: %.0f %.0f, %.0f %.0f"):format(a, b, c, d))
  local other = search(eye, { roof, { index = 1, file = "GPM/Lamp.o3d" } }, sheet)
  assert(other[1] == before[1] and other[3] == before[3], "a mesh that is not read changes nothing")
end
print("reversing-camera: all right")
