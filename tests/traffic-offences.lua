-- lua5.4 tests/traffic-offences.lua: drives the plugin with a game made of a few tables.
package.path = "plugins/traffic-offences/?.lua;" .. package.path
local tick, handlers, game, seen, timers, panels, language, first_frame

local function start()
  handlers, seen, timers, panels, language = {}, {}, {}, {}, nil
  game = { x = 0, heading = 0, speed = 0, sun = 40, lights = 0, indicator = "off", lane = nil,
    vars = { lights_sw_blinker = 0, lights_abbl = 0 } }
  omsi = {
    message = error,
    plugin = { settings = function(schema)
      local s = {}
      for _, e in ipairs(schema) do s[e.key] = e.default end
      return s
    end },
    on = function(e, fn) handlers[e] = fn end,
    every = function(_, fn) timers[#timers + 1] = fn return #timers end,
    cancel = function(id) timers[id] = false end,
    position = function() return game.x, 0, 0, game.heading end,
    var = function(n) if n == "Velocity" then return game.speed end return game.vars[n] end,
    duty = { active = function() return false end },
    after = function(_, fn) first_frame = fn end,
    game = { settings = function() return { ui_language = language } end },
    world = { sun_altitude = function() return game.sun end },
    bus = { lane = function() return game.lane end, track = function() end,
      indicator = function() return game.indicator end, headlights = function() return game.lights end },
    ui = { set_menu_item = function() end,
      set_trip_summary = function(_, rows)
        panels.summary = {}
        for i, r in ipairs(rows) do panels.summary[i] = r[1] .. ": " .. r[2] end
      end,
      set = function(id, p)
        if id == "card" and not panels.card then seen[#seen + 1] = p end
        for _, c in ipairs(id == "sign" and p.children or {}) do
          assert(io.open("plugins/traffic-offences/" .. c.src), c.src)
        end
        panels[id] = p
      end, remove = function(id) panels[id] = nil end,
      screen = function() return 1920, 1080, 1 end },
  }
  package.loaded.texts = nil
  dofile("plugins/traffic-offences/main.lua")
  tick = timers[1]
end

local function drive(metres, speed, lane)
  game.speed = speed
  local s, step = 0, speed / 36
  while s < metres do
    s, game.x = s + step, game.x + step
    if lane then lane.s = s end
    game.lane = lane
    tick()
  end
end
local function road(limit) return { speed_limit = limit or 50, junction = false, lane_length = 1000 } end
local function path(t) t.speed_limit, t.junction, t.lane_length = 25, true, t.lane_length or 20 return t end
local function wait(minutes) game.speed = 0 for _ = 1, minutes * 600 do tick() end end
local function stand() game.speed = 0 tick() end
-- Lets the cards and the flash run their time, one card after the other.
local function pass()
  for _ = 1, 1000 do
    for i = 2, #timers do if timers[i] then timers[i]() end end
  end
end
local function title(e)
  if e.type == "text" then return e.text end
  for _, c in ipairs(e.children or {}) do
    local t = title(c)
    if t then return t end
  end
end
local function expect(name, ...)
  pass()
  assert(not panels.card and not panels.sign and not panels.flash, name .. ": something stays on the screen")
  local got = {}
  for i, p in ipairs(seen) do got[i] = title(p) end
  local want = table.concat({ ... }, ", ")
  got = table.concat(got, ", ")
  assert(want == got, name .. ": wanted [" .. want .. "], got [" .. got .. "]")
end

start() drive(500, 54, road()) expect("inside the tolerance")
start() drive(500, 70, road()) expect("too fast", "Speeding")
start() drive(9000, 70, road()) expect("still too fast, within ten minutes", "Speeding")
start() drive(13000, 70, road()) expect("still too fast after ten minutes", "Speeding", "Speeding")
start() handlers.setting("pause", 0) drive(1500, 70, road()) expect("no pause: again a kilometre on", "Speeding", "Speeding")
start() handlers.red_light(30) drive(500, 70, road()) expect("another kind has its own pause", "Red light", "Speeding")
start() handlers.red_light(30) handlers.duty_start() handlers.red_light(30) expect("a new duty", "Red light", "Red light")
start() drive(200, 50, road()) drive(60, 50, road(30)) drive(200, 30, road(30)) expect("braking for a lower limit")
start() drive(200, 50, road()) drive(200, 50, road(30)) expect("not braking for it", "Speeding")
start() drive(100, 45, path({})) expect("a junction's limit is no sign")

start() drive(50, 30, road()) drive(20, 20, path({ stop_sign = true })) expect("rolls over a stop sign", "Stop sign")
start() drive(50, 30, road()) stand() drive(6, 10, road()) drive(20, 20, path({ stop_sign = true })) expect("halts at it")
start() drive(50, 30, road()) stand() drive(40, 30, road()) drive(20, 20, path({ stop_sign = true })) expect("halts too early", "Stop sign")
start() drive(20, 20, path({ stop_sign = true, traffic_light = true })) expect("a light goes before the sign")
start() for _ = 1, 2 do drive(20, 20, path({ stop_sign = true })) drive(50, 30, road()) wait(10) drive(50, 30, road()) end expect("two signs", "Stop sign", "Stop sign")

local function on(lane, from, to)
  game.speed = 20
  for s = from, to, 0.5 do lane.s, game.x, game.lane = s, game.x + 0.5, lane tick() end
end
start() on(road(), 900, 950) on(path({}), 0, 9) on(path({ stop_sign = true }), 4, 15) on(road(), 0, 30) expect("wide, over the middle of a path with a stop sign")
start() on(path({}), 0, 9) on(path({ stop_sign = true }), 2, 6) on(path({}), 12, 20) on(road(), 0, 30) expect("wide, only touching its start")
start() on(road(), 900, 999) on(path({ stop_sign = true }), 5, 20) expect("the road reaches past the line", "Stop sign")
start() on(road(), 900, 999) on(path({ stop_sign = true, lane_length = 6 }), 0, 6) on(road(), 0, 30) expect("a short path", "Stop sign")

local function turn(side, to, blinker)
  start()
  game.heading = 10
  drive(60, 30, road())
  game.indicator = blinker or "off"
  drive(20, 20, path({ turn = side }))
  game.heading = to
  drive(5, 20, road())
end
turn("left", 290) expect("left without indicating", "No indicator")
turn("right", 90) expect("right without indicating", "No indicator")
turn("left", 290, "left") expect("left, indicated")
turn("left", 290, "right") expect("left, indicated right", "No indicator")
turn("left", 5) expect("a marked path driven straight on")
turn(nil, 90) expect("a bend the map does not mark")

start() game.sun = -10 drive(200, 40, road()) expect("no lights at night", "No headlights")
start() game.sun, game.lights = -10, 2 drive(200, 40, road()) expect("lights at night")
start() game.sun, game.vars = -10, {} drive(200, 40, road()) expect("a bus without those variables")

start() handlers.red_light(30) expect("red light", "Red light")
start() drive(100, 40, road()) game.x = game.x + 500 drive(20, 20, road()) expect("moved by the game")
start() handlers.red_light(30) assert(panels.flash.background == "#FFFFFF4C", "a camera flashes") expect("and goes out", "Red light")
start() handlers.setting("flash_strength", 100) handlers.red_light(30) assert(panels.flash.background == "#FFFFFFFF", "full strength")
turn("left", 290) assert(not panels.flash, "no camera for the indicator")
start() drive(500, 57, road(47)) assert(panels.sign.children[1].src == "signs/limit.png", "a limit without a sign of its own")
start() handlers.menu_item("record") handlers.red_light(30) assert(panels.record, "the record is open")
start() handlers.red_light(30) wait(10) handlers.red_light(30) drive(500, 70, road()) handlers.trip_done()
assert(table.concat(panels.summary, ", ") == "Offences in all: 3: 405 €, Speeding × 1: 135 €, Red light × 2: 270 €")
handlers.trip_done() assert(table.concat(panels.summary, ", ") == "No offence: 0 €", "the next trip starts from nothing")
handlers.menu_item("record") assert(panels.record, "the record of the duty stays")
start() language = "fr" first_frame() handlers.red_light(30) handlers.trip_done()
assert(panels.summary[2] == "Feu rouge grillé × 1: 135 €", "the game's language: " .. panels.summary[2])
print("traffic-offences: all right")
