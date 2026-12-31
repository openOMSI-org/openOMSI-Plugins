-- Reversing camera and parking sensors for any bus: a monitor over the windscreen with the
-- picture of a camera on the bus's rear, guide lines, three distance sensors and their beeps.
if not (omsi.texture and omsi.texture.camera) then
  omsi.message("The reversing camera needs openOMSI 0.3.67 or later")
  return
end

local shape, place = require("shape"), require("place")

local REACH, TOUCHING = 3.0, 0.35
local FOV, DOWN, HIGHEST = 86, 55, 2.9
local STEPS = { 0.6, 1.2, 2.0, REACH }
local RED, ORANGE, YELLOW, GREEN = { 1, 0.04, 0.03 }, { 1, 0.35, 0.003 }, { 1, 0.67, 0.003 }, { 0.034, 0.63, 0.1 }
local COLOURS = { RED, ORANGE, YELLOW, GREEN }
local FRONT = shape.HALF[3]

local settings = omsi.plugin.settings({
  { key = "volume", type = "number", label = "Volume of the beeps (%)", default = 100, min = 0, max = 200, step = 10 },
  { key = "old", type = "bool", label = "Also in old buses (from before the low floor)", default = false },
  { key = "key", type = "text", label = "Key that switches it on and off", default = "Alt+KeyR" },
  { key = "side", type = "number", label = "Move the monitor to the side (cm)", default = 0, min = -60, max = 60, step = 1 },
  { key = "up", type = "number", label = "Move the monitor up (cm)", default = 0, min = -60, max = 60, step = 1 },
  { key = "away", type = "number", label = "Move the monitor away (cm)", default = 0, min = -40, max = 40, step = 1 },
}, "Reversing camera")

local on = true
local bus, search, pose      -- the bus's rear, the place looked for, the monitor's axes
local live, looked = false, nil
local turned_gear = {}       -- selectors seen in another position than reverse
local clock, measured, checked = 0, 0, 0
local distances, shown = {}, {}
local steady, wait = nil, 0
local pressed, hotkey = false, nil

local function put(id, m, colour, more)
  if m.n == 0 then
    omsi.mesh.remove(id)
    return
  end
  local mesh = {
    positions = m.positions, normals = m.normals, uvs = m.uvs, indices = m.indices,
    color = colour, frame = "bus", two_sided = false,
  }
  for k, v in pairs(more or {}) do mesh[k] = v end
  omsi.mesh.set(id, mesh)
end

local function on_screen(id, m, colour, more)
  more = more or {}
  more.glow = true
  put(id, shape.place(m, pose), colour, more)
end

-- the rear of the last section: its bumper, its camera and its frame
local function rear()
  local section = omsi.bus.trailers() or 0
  local b = omsi.bus.body(section)
  if not b then return nil end
  local back = b.turned and 1 or -1
  local from = b.y + back * (b.length / 2 + 3)
  local function skin(z)
    local d = omsi.bus.raycast({ b.x, from, z }, { 0, -back, 0 }, b.length / 2 + 3, { section = section, glass = true })
    return d and from - back * d
  end
  local bumper
  for _, z in ipairs({ 0.5, 0.8, 1.1 }) do
    local y = skin(z)
    if y and (not bumper or (y - bumper) * back > 0) then bumper = y end
  end
  bumper = bumper or b.y + back * b.length / 2
  local z = math.min(b.z + b.height / 2 - 0.3, HIGHEST)
  local y = (skin(z) or b.y + back * b.length / 2) + back * 0.06
  return {
    section = section, back = back, bumper = bumper, half = b.width / 2, x = b.x,
    camera = { b.x, y, z }, behind = (y - bumper) * back,
  }
end

local function camera(rate)
  local c = bus.camera
  omsi.texture.camera("rear", 640, 360, {
    x = c[1], y = c[2], z = c[3], section = bus.section, yaw = bus.back < 0 and 180 or 0,
    pitch = -DOWN, fov = FOV, rate = rate, light = 0.35,
  })
end

local function kneels()
  for _, name in ipairs(omsi.vars()) do
    if name:lower():find("kneel", 1, true) then return true end
  end
  return false
end

local function selected(name, others)
  local v = omsi.var(name)
  if not v then return false end
  if math.abs(v) > 0.5 then turned_gear[name] = true end
  return others and turned_gear[name] and math.abs(v) < 0.5
end

local automatic
-- Scripts keep reverse under different names: the lamp, the gear in, the selector.
local function reversing()
  local power = omsi.var("elec_busbar_main")
  if power and power < 0.5 then return false end
  if (omsi.var("lights_rueckfahr") or 0) > 0.1 then return true end
  for _, name in ipairs({ "antrieb_getr_aktugang", "antrieb_getr_gang", "gear" }) do
    local gear = omsi.var(name)
    if gear then
      if gear < -0.5 then return true end
      break
    end
  end
  if selected("C2_Getriebe_Gangvorwahl", automatic) or selected("antrieb_getr_gangwahl", automatic) then
    return true
  end
  return (omsi.speed() or 0) < -1
end

-- where a place on the road behind the bus is on the screen (metres of the monitor)
local function on_picture(right, away)
  local s, c = math.sin(math.rad(DOWN)), math.cos(math.rad(DOWN))
  local far, high = away - bus.behind, bus.camera[3]
  local depth = far * c + high * s
  if depth < 0.05 then return nil end
  local k = shape.PICTURE[2] / (depth * math.tan(math.rad(FOV / 2)))
  return right * k, shape.PICTURE_Y + (far * s - high * c) * k
end

-- a line cut at the picture's edges
local function guide(m, x1, y1, x2, y2)
  local w, h, y0 = shape.PICTURE[1], shape.PICTURE[2], shape.PICTURE_Y
  local dx, dy, from, to = x2 - x1, y2 - y1, 0, 1
  for _, e in ipairs({ { -dx, x1 + w }, { dx, w - x1 }, { -dy, y1 - y0 + h }, { dy, y0 + h - y1 } }) do
    if e[1] == 0 then
      if e[2] < 0 then return end
    elseif e[1] < 0 then from = math.max(from, e[2] / e[1])
    else to = math.min(to, e[2] / e[1]) end
  end
  if from < to then
    shape.line(m, x1 + dx * from, y1 + dy * from, x1 + dx * to, y1 + dy * to, 0.0018, FRONT + 0.0013)
  end
end

local function guides()
  local from = 0.15
  for k, to in ipairs(STEPS) do
    local m = shape.new()
    for _, side in ipairs({ -1, 1 }) do
      local ax, ay = on_picture(side * bus.half, from)
      local bx, by = on_picture(side * bus.half, to)
      local cx, cy = on_picture(side * bus.half * 0.72, to)
      if ax and bx and cx then
        guide(m, ax, ay, bx, by)
        guide(m, bx, by, cx, cy)
      end
    end
    on_screen("guide" .. k, m, COLOURS[k])
    from = to
  end
end

local BOX = { 0.0632, 0.0318, 0.0148, 0.0192 }  -- the sensors' corner of the picture
local SEGMENTS = {
  ["0"] = "abcdef", ["1"] = "bc", ["2"] = "abged", ["3"] = "abgcd", ["4"] = "fgbc",
  ["5"] = "afgcd", ["6"] = "afgedc", ["7"] = "abc", ["8"] = "abcdefg", ["9"] = "abcdfg",
}

local function digits(m, text, middle, y)
  local w, h, gap = 0.0030, 0.0056, 0.0018
  local wide = 0
  for c in text:gmatch(".") do wide = wide + (c == "." and gap or w + gap) end
  local x, z = middle - (wide - gap) / 2, FRONT + 0.0017
  for c in text:gmatch(".") do
    if c == "." then
      shape.line(m, x - gap * 0.6, y - h / 2, x - gap * 0.6 + 0.0008, y - h / 2, 0.0008, z)
    else
      local l, r, t, b = x, x + w, y + h / 2, y - h / 2
      local ends = {
        a = { l, t, r, t }, b = { r, t, r, y }, c = { r, y, r, b }, d = { l, b, r, b },
        e = { l, y, l, b }, f = { l, t, l, y }, g = { l, y, r, y },
      }
      for s in SEGMENTS[c]:gmatch(".") do
        local e = ends[s]
        shape.line(m, e[1], e[2], e[3], e[4], 0.0008, z)
      end
      x = x + w
    end
    x = x + gap
  end
end

local function nearest()
  local best
  for k = 1, 3 do
    if distances[k] and (not best or distances[k] < best) then best = distances[k] end
  end
  return best
end

local function sensors()
  local lit, dim = {}, shape.new()
  for k = 1, 4 do lit[k] = shape.new() end
  local key = ""
  for zone = 1, 3 do
    local level
    for k = 4, 1, -1 do
      if distances[zone] and distances[zone] <= STEPS[k] then level = k end
    end
    key = key .. (level or "-")
    for k = 1, 4 do
      local x, y = BOX[1] + (zone - 2) * 0.0074, BOX[2] + 0.0082 - k * 0.0037
      local lean = (zone - 2) * 0.0011
      local m = level and k >= level and lit[level] or dim
      shape.line(m, x - 0.0025, y + lean, x + 0.0025, y - lean, 0.0018, FRONT + 0.0017)
    end
  end
  local d = nearest()
  local text = d and string.format("%.1f", d) or ""
  if shown.sensors == key .. text then return end
  shown.sensors = key .. text
  for k = 1, 4 do on_screen("lit" .. k, lit[k], COLOURS[k]) end
  on_screen("dim", dim, { 0.05, 0.06, 0.07 })
  local m = shape.new()
  digits(m, text, BOX[1], BOX[2] - 0.0134)
  on_screen("digits", m, { 1, 1, 1 })
end

local function button()
  on_screen("power", shape.power(), on and GREEN or RED)
end

local function show(what)
  if shown.live == what then return end
  shown.live, shown.sensors = what, nil
  camera(what and 12 or 0)
  if not what then
    for _, id in ipairs({ "picture", "corner", "bus", "dim", "digits" }) do omsi.mesh.remove(id) end
    for k = 1, 4 do
      omsi.mesh.remove("guide" .. k)
      omsi.mesh.remove("lit" .. k)
    end
    return
  end
  on_screen("picture", shape.picture(FRONT + 0.0006), { 1, 1, 1 }, { texture = "rear" })
  local corner, own = shape.new(), shape.new()
  shape.face(corner, BOX[1], BOX[2], FRONT + 0.0013, BOX[3], BOX[4], 0.0016, 1)
  on_screen("corner", corner, { 0.003, 0.004, 0.006 })
  shape.face(own, BOX[1], BOX[2] + 0.0130, FRONT + 0.0016, 0.0082, 0.0038, 0.0014, 1)
  on_screen("bus", own, { 0.5, 0.55, 0.62 })
  guides()
end

local function hang(at, foot, out)
  local eye = bus.eye
  pose = place.pose(at, eye)
  shown = {}
  local case = shape.place(shape.case(), pose)
  local base, arm, long = place.fixing(pose, foot, out)
  shape.place(shape.foot(), base, case)
  shape.place(shape.arm(long), arm, case)
  put("case", case, { 0.018, 0.018, 0.02 })
  put("glass", shape.place(shape.glass(), pose), { 0.005, 0.005, 0.007 })
  put("cap", shape.place(shape.cap(), pose), { 0.012, 0.012, 0.014 })
  button()
  omsi.log(string.format("monitor at %.2f %.2f %.2f, arm %.2f m, %d rays", at[1], at[2], at[3], long, place.rays))
end

local function quiet()
  if steady then omsi.audio.stop(steady) end
  steady, wait = nil, 0
end

local function clear()
  omsi.mesh.clear()
  omsi.texture.remove("rear")
  quiet()
  bus, search, pose, live, shown, distances = nil, nil, nil, false, {}, {}
end

-- a new bus, another section behind it, or other settings: everything looked for again
local function look_at_bus()
  local file = omsi.bus.file()
  local key = file and table.concat({
    file, omsi.bus.trailers() or 0, tostring(settings.old), settings.side, settings.up, settings.away,
  }, "|")
  if key == looked then return end
  looked = key
  clear()
  if not key then return end
  turned_gear, automatic = {}, false
  for _, name in ipairs(omsi.bus.triggers()) do
    if name == "automatic_R" then automatic = true end
  end
  if not settings.old and not kneels() then
    omsi.log("nothing in " .. file .. ", an old bus")
    return
  end
  local body, found = omsi.bus.body(), rear()
  if not (found and body and body.eye) then return end
  bus = found
  bus.eye = { body.eye.x, body.eye.y, body.eye.z }
  omsi.log(string.format("camera %.2f %.2f, bumper %.2f, section %d", bus.camera[2], bus.camera[3], bus.bumper, bus.section))
  search = place.search(bus.eye, { settings.side / 100, settings.away / 100, settings.up / 100 }, hang)
end

local function measure()
  local x, y, z, rx, ry, rz, fx, fy, fz, ux, uy, uz = omsi.body_frame(bus.section)
  if not x then return end
  local heading = math.deg(math.atan(fx * bus.back, fy * bus.back))
  local strip = { width = bus.half * 2 / 3, height = 1.95 }
  for zone = 1, 3 do
    local mx = bus.x - bus.back * (zone - 2) * strip.width
    local my, mz = bus.bumper, 0.25
    distances[zone] = omsi.scene.clearance({
      x + rx * mx + fx * my + ux * mz, y + ry * mx + fy * my + uy * mz, z + rz * mx + fz * my + uz * mz,
    }, heading, REACH, strip)
  end
end

local function beeps(dt)
  local loud, inside = settings.volume / 100, omsi.camera.in_cab()
  local d = nearest()
  local gain = inside and 0.16 * loud or 0
  if d and d < TOUCHING then
    if steady and omsi.audio.playing(steady) then omsi.audio.set(steady, { volume = gain })
    else steady = omsi.audio.play("steady.wav", { on_bus = true, loop = true, volume = gain }) end
  else
    if steady then omsi.audio.stop(steady) end
    steady = nil
    if d then
      local every = 0.16 + 0.64 * math.min(1, (d - TOUCHING) / (REACH - TOUCHING))
      wait = math.min(wait - dt, every)
      if wait <= 0 then
        omsi.audio.play("beep.wav", { on_bus = true, volume = gain })
        wait = every
      end
    else
      wait = 0
    end
  end
end

local function switch()
  if not pose then return end
  on = not on
  button()
  omsi.message(on and "Reversing camera on" or "Reversing camera off", 3)
end

local function on_map(p)
  local x, y, z, rx, ry, rz, fx, fy, fz, ux, uy, uz = omsi.body_frame()
  return x + rx * p[1] + fx * p[2] + ux * p[3], y + ry * p[1] + fy * p[2] + uy * p[3], z + rz * p[1] + fz * p[2] + uz * p[3]
end

-- the power button under the mouse
local function mouse()
  local mx, my, left = omsi.input.mouse()
  local down = left and not pressed
  pressed = left
  if not (down and omsi.camera.in_cab()) or omsi.game.menu_open() then return end
  local function at(dx)
    local p = {}
    for i = 1, 3 do
      p[i] = pose[4][i] + pose[1][i] * (shape.BUTTON[1] + dx) + pose[2][i] * shape.BUTTON[2] + pose[3][i] * FRONT
    end
    return omsi.camera.project(on_map(p))
  end
  local x, y = at(0)
  local ex, ey = at(shape.BUTTON_R * 1.9)
  if x and ex and (mx - x) ^ 2 + (my - y) ^ 2 < (ex - x) ^ 2 + (ey - y) ^ 2 then switch() end
end

local function bind()
  if hotkey then omsi.cancel(hotkey) end
  hotkey = settings.key ~= "" and omsi.input.hotkey(settings.key, switch) or nil
end

omsi.on("setting", function(key, value)
  settings[key] = value
  if key == "key" then bind() end
end)

function on_frame(dt)
  dt = dt or 0
  clock = clock + dt
  if clock - checked >= 0.1 or clock < checked then
    checked = clock
    look_at_bus()
    if bus then live = on and reversing() end
  end
  if not bus then return end
  if search then
    local fine, why = place.step(search, 0.002)
    if not fine then error(why) end
    if coroutine.status(search) == "dead" then search = nil end
    return
  end
  if not pose then return end
  mouse()
  if omsi.world.paused() then
    quiet()
    return
  end
  show(live)
  if not live then
    distances = {}
    quiet()
    return
  end
  if clock - measured >= 1 / 15 or clock < measured then
    measured = clock
    measure()
    sensors()
  end
  beeps(dt)
end

function on_stop() clear() end
bind()
