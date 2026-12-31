-- Where the monitor hangs: over the windscreen towards the middle of the bus, where it hides
-- neither the road nor a switch, a mirror, a timetable or a screen, and near something to fix its arm to.
local shape = require("shape")
local P = {}

local function add(a, b, k) return { a[1] + b[1] * k, a[2] + b[2] * k, a[3] + b[3] * k } end
local function sub(a, b) return { a[1] - b[1], a[2] - b[2], a[3] - b[3] } end
local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function cross(a, b)
  return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
end
local function unit(a)
  local l = math.sqrt(dot(a, a))
  return l > 1e-9 and { a[1] / l, a[2] / l, a[3] / l } or { 0, 0, 1 }
end

-- the monitor's axes with its middle at `at`: turned half way to the eye
function P.pose(at, eye)
  local z = unit({ (eye[1] - at[1]) * 0.5, eye[2] - at[2], eye[3] - at[3] })
  local x = unit(cross({ 0, 0, 1 }, z))
  return { x, cross(z, x), z, at }
end

local function joint(pose)
  return add(add(pose[4], pose[2], -0.015), pose[3], -shape.HALF[3])
end

-- axes with z along `z`
local function along(z, at)
  local x = unit(cross(math.abs(z[3]) < 0.9 and { 0, 0, 1 } or { 1, 0, 0 }, z))
  return { x, cross(z, x), z, at }
end

function P.fixing(pose, foot, out)
  local j = joint(pose)
  local way = sub(j, foot)
  return along(out, foot), along(unit(way), foot), math.sqrt(dot(way, way))
end

-- a ray in the cab: how far, what (a switch or a mirror is `needed`), the way it faces
local function look(from, dir, reach)
  local d, mesh, nx, ny, nz = omsi.bus.raycast(from, dir, reach, { inside = true })
  P.rays = P.rays + 1
  if os.clock() > P.stop then coroutine.yield() end
  if d then return d, P.needed[mesh] or false, { nx, ny, nz }, mesh end
end

-- the shortest arm from a monitor at `at`: its length, its foot and the way that faces
function P.hold(at, eye)
  local from = joint(P.pose(at, eye))
  local away = unit({ at[1] - eye[1], at[2] - eye[2], 0 })
  local aside = cross(away, { 0, 0, 1 })
  local best
  for _, w in ipairs({
    { 0, 0, -1 }, { 1, 0, -1 }, { 1, 0, -0.35 }, { 1, 1, -1 }, { 1, -1, -1 },
    { 0, 0, 1 }, { 1, 0, 1 }, { 1, 0, 0.35 },
  }) do
    local dir = unit(add(add({ 0, 0, w[3] }, away, w[1]), aside, w[2]))
    local d, needed, out = look(from, dir, 0.5)
    if d and d > 0.015 and not needed and (not best or d < best[1]) then
      best = { d, add(from, dir, d), out }
    end
  end
  return best
end

local STEP = 3
local TO_READ = {
  "schedule", "fahrplan", "linienliste", "timetable", "horaire", "rozklad", "display", "screen", "ecran",
  "monitor", "ibis", "tft", "ticket", "printer", "drucker",
}

-- (by the file's name: a timetable is often hidden until a duty starts, and no ray meets it then)
function P.to_read(file)
  local name = file:lower():match("[^/\\]*$"):gsub("windscreen", "")
  for _, word in ipairs(TO_READ) do
    if name:find(word, 1, true) then return true end
  end
  return false
end
local SIDE, UP = { -5, 20 }, { 2, 15 }

local function turned(side, up, eye)
  if eye[1] > 0.05 then side = -side end
  local s, u = math.rad(side), math.rad(up)
  return { math.sin(s) * math.cos(u), math.cos(s) * math.cos(u), math.sin(u) }
end

-- the directions, in steps, that a mesh takes up for the eye
local function covers(eye, index, mark)
  local m = omsi.bus.mesh_get(index)
  local s1, s2, u1, u2
  local p = m and m.positions or {}
  for i = 1, #p, 3 do
    local d = sub({ p[i], p[i + 1], p[i + 2] }, eye)
    if d[2] > 0 and dot(d, d) < 1.9 ^ 2 then
      local side = math.deg(math.atan(d[1], d[2])) / STEP
      local up = math.deg(math.asin(d[3] / math.sqrt(dot(d, d)))) / STEP
      if eye[1] > 0.05 then side = -side end
      s1, s2 = math.min(s1 or side, side), math.max(s2 or side, side)
      u1, u2 = math.min(u1 or up, up), math.max(u2 or up, up)
    end
  end
  if not s1 then return end
  for up = math.max(UP[1], math.floor(u1)), math.min(UP[2], math.ceil(u2)) do
    for side = math.max(SIDE[1], math.floor(s1)), math.min(SIDE[2], math.ceil(s2)) do mark[up][side] = true end
  end
end

function P.find(eye)
  local seen, reads = {}, {}
  for up = UP[1], UP[2] do reads[up] = {} end
  for _, index in ipairs(P.reads) do
    covers(eye, index, reads)
    if os.clock() > P.stop then coroutine.yield() end
  end
  for up = UP[1], UP[2] do
    seen[up] = {}
    for side = SIDE[1], SIDE[2] do
      local d, needed, _, mesh = look(eye, turned(side * STEP, up * STEP, eye), 1.9)
      seen[up][side] = d and { d, needed, mesh } or false
    end
  end
  local places = {}
  for _, far in ipairs({ 0.6, 0.7, 0.8, 0.9, 1.0, 1.1 }) do
    local w = math.ceil(math.deg(math.atan((shape.HALF[1] + 0.008) / far)) / STEP)
    local h = math.ceil(math.deg(math.atan((shape.HALF[2] + 0.008) / far)) / STEP)
    for up = UP[1] + h, UP[2] - h do
      for side = SIDE[1] + w, SIDE[2] - w do
        local cost, n, free, parts, over = 0, 0, true, 0, {}
        for u = up - h, up + h do
          for s = side - w, side + w do
            local hit = seen[u][s]
            n = n + 1
            if not hit then cost = cost + 2.5
            elseif hit[1] < far + 0.05 then free = false
            elseif hit[2] then cost = cost + 10 end
            if reads[u][s] then cost = cost + 30 end
            if hit and not over[hit[3]] then over[hit[3]], parts = true, parts + 1 end
          end
        end
        if free then
          local a, b = side * STEP, up * STEP
          places[#places + 1] = {
            cost / n + parts * 0.35 + math.abs(a - 22) * 0.03 + b * 0.05,
            add(eye, turned(a, b, eye), far),
          }
        end
      end
    end
  end
  table.sort(places, function(a, b) return a[1] < b[1] end)
  local best
  for i = 1, math.min(#places, 120) do
    local cost, at = places[i][1], places[i][2]
    if best and cost >= best[1] then break end
    local held = P.hold(at, eye)
    if held and (not best or cost + 5 * held[1] < best[1]) then best = { cost + 5 * held[1], at } end
  end
  return best and best[2] or add(eye, turned(22, 20, eye), 0.75)
end

-- Runs in a coroutine, a little every frame: `done(at, foot, out)`, or nothing without a cab.
function P.search(eye, moved, done)
  P.needed, P.reads, P.rays = {}, {}, 0
  for _, m in ipairs(omsi.bus.meshes()) do
    local read = P.to_read(m.file)
    P.needed[m.index] = m.clickable or m.mirror or read
    if read then P.reads[#P.reads + 1] = m.index end
  end
  return coroutine.create(function()
    local at = P.find(eye)
    local side = eye[1] > 0.05 and -1 or 1
    at = { at[1] + moved[1] * side, at[2] + moved[2], at[3] + moved[3] }
    local held = P.hold(at, eye)
    if held then done(at, held[2], held[3]) end
  end)
end

function P.step(search, seconds)
  P.stop = os.clock() + seconds
  return coroutine.resume(search)
end

return P
