-- Traffic offences: speeding, red lights, stop signs, turns without the indicator and
-- driving at night without headlights, each with a fine (the amounts of the French code).
if not (omsi.bus and omsi.bus.lane and omsi.ui.set_trip_summary) then
  omsi.message("Traffic offences needs openOMSI 0.3.67 or later")
  return
end

local TEXTS = require("texts")
local tr, settings

local KINDS = {
  { key = "speeding", camera = true },
  { key = "red_light", fine = 135, camera = true },
  { key = "stop_sign", fine = 135 },
  { key = "indicator", fine = 35 },
  { key = "headlights", fine = 135 },
}

-- The game's own thin glass, grey ink and the orange of a delay.
local GLASS, WHITE, GREY, ORANGE = "#0C0D0FA3", "#FFFFFF", "#D4D4D9", "#FFB35C"

local function set_up()
  tr = TEXTS[omsi.game.settings().ui_language] or TEXTS.en
  local schema = {
    { key = "tolerance", type = "number", label = tr.tolerance, default = 5, min = 0, max = 30, step = 1 },
    { key = "only_on_duty", type = "bool", label = tr.only_on_duty, default = false },
    { key = "pause", type = "number", label = tr.pause, default = 10, min = 0, max = 60, step = 1 },
    { key = "flash", type = "bool", label = tr.flash, default = true },
    { key = "flash_strength", type = "number", label = tr.flash_strength, default = 30, min = 5, max = 100, step = 5 },
  }
  for _, k in ipairs(KINDS) do
    schema[#schema + 1] = { key = k.key, type = "bool", label = tr[k.key], default = true }
  end
  settings = omsi.plugin.settings(schema, tr.title)
  omsi.ui.set_menu_item("record", tr.title, "receipt_long")
end
set_up()
omsi.after(0, set_up)         -- the game tells its language only once it runs
omsi.on("setting", function(key, value) settings[key] = value end)

local record, total = {}, 0
local trip = {}               -- the same since the last trip's end

local function show_record()
  local rows = { { type = "text", text = tr.title, size = 15, weight = "bold", color = WHITE } }
  for _, k in ipairs(KINDS) do
    local r = record[k.key]
    if r then
      rows[#rows + 1] = { type = "row", gap = 10, children = {
        { type = "image", src = "signs/" .. r.sign .. ".png", width = 28, height = 28 },
        { type = "text", text = tr[k.key], color = WHITE, grow = true, wrap = false },
        { type = "text", text = "× " .. r.count, size = 13, color = GREY },
        { type = "text", text = r.fines .. " €", weight = "bold", color = WHITE },
      } }
    end
  end
  rows[#rows + 1] = { type = "divider", color = "#FFFFFF2E" }
  rows[#rows + 1] = total == 0 and { type = "text", text = tr.none, size = 13, color = GREY }
    or { type = "row", children = {
      { type = "text", text = tr.total, size = 13, color = GREY, grow = true },
      { type = "text", text = total .. " €", size = 18, weight = "bold", color = ORANGE },
    } }
  omsi.ui.set("record", {
    anchor = "top_left", x = 16, y = 60, width = 320, padding = 14, gap = 8, radius = 10,
    background = GLASS, clickable = true, grab = true, children = rows,
  })
end

local open = false
local function show(on)
  open = on
  if on then show_record() else omsi.ui.remove("record") end
end
omsi.on("menu_item", function(id) if id == "record" then show(not open) end end)
omsi.on("ui_click", function(panel) if panel == "record" then show(false) end end)

local WIDTH, HEIGHT, SIGN, PAD, TOP = 290, 62, 44, 9, 76
local function draw_card(card, y)
  local function line(...)
    return { type = "row", gap = 0, children = { { type = "space", size = SIGN + 11 }, ... } }
  end
  local fine = { type = "text", text = card.fine .. " €", size = 15, weight = "bold", color = ORANGE }
  omsi.ui.set("card", {
    anchor = "top", y = y, width = WIDTH, padding = PAD, gap = 0, radius = 10, background = GLASS,
    children = card.speed and {
      line({ type = "text", text = card.title, size = 11.5, color = GREY, grow = true, wrap = false }),
      line({ type = "text", text = card.speed, size = 22, weight = "bold", color = WHITE, grow = true, wrap = false }, fine),
    } or {
      { type = "space", size = 4 },
      line({ type = "text", text = card.title, size = 15, weight = "bold", color = WHITE, grow = true, wrap = false }, fine),
      line({ type = "text", text = card.text, size = 11.5, color = GREY, grow = true, wrap = false }),
      { type = "space", size = 4 },
    },
  })
  -- (a panel of its own: a row has no room for two lines beside a picture)
  omsi.ui.set("sign", {
    anchor = "top", x = PAD + (SIGN - WIDTH) / 2, y = y + (HEIGHT - SIGN) / 2, width = SIGN,
    padding = 0, radius = SIGN / 2, background = "#00000000",
    children = { { type = "image", src = "signs/" .. card.sign .. ".png", width = SIGN, height = SIGN } },
  })
end

local cards = {}
local function next_card()
  local card = cards[1]
  if not card then return end
  local age, timer = 0, nil
  draw_card(card, TOP - 24)
  timer = omsi.every(0.03, function()
    age = age + 0.03
    if age < 0.3 then return draw_card(card, TOP - 24 * math.max(0, 1 - age / 0.24) ^ 2) end
    if age < (cards[2] and 3 or 7) then return end
    omsi.cancel(timer)
    omsi.ui.remove("sign")
    omsi.ui.remove("card")
    table.remove(cards, 1)
    next_card()
  end)
end

local flash
local function camera_flash()
  if flash then omsi.cancel(flash) end
  local width, height = omsi.ui.screen()
  if not width then return end
  local rows = {}
  for top = 0, height, 1000 do rows[#rows + 1] = { type = "space", size = math.min(1000, height - top) } end
  local light = 1
  local function draw()
    omsi.ui.set("flash", {
      anchor = "top_left", x = 0, y = 0, width = width, padding = 0, gap = 0, radius = 0,
      background = ("#FFFFFF%02X"):format(math.floor(light * 255 * settings.flash_strength / 100)), children = rows,
    })
  end
  draw()
  flash = omsi.every(0.03, function()
    light = light - 0.08
    if light > 0 then return draw() end
    omsi.cancel(flash)
    flash = nil
    omsi.ui.remove("flash")
  end)
end

local clock, fined = 0, {}    -- seconds, and when each kind was last fined
local function offence(kind, sign, card)
  if not settings[kind.key] or (settings.only_on_duty and not omsi.duty.active()) then return end
  if fined[kind.key] and clock - fined[kind.key] < settings.pause * 60 then return end
  fined[kind.key] = clock
  card.sign, card.title, card.fine = sign, tr[kind.key], card.fine or kind.fine
  for _, list in ipairs({ record, trip }) do
    local r = list[kind.key] or { count = 0, fines = 0 }
    list[kind.key] = r
    r.count, r.fines, r.sign = r.count + 1, r.fines + card.fine, sign
  end
  total = total + card.fine
  cards[#cards + 1] = card
  if #cards == 1 then next_card() end
  if kind.camera and settings.flash then camera_flash() end
  if open then show_record() end
end
local SPEEDING, RED_LIGHT, STOP_SIGN, INDICATOR, HEADLIGHTS = table.unpack(KINDS)

local odometer, last         -- metres driven, and where the bus was
local halted                 -- the odometer where it last stood still
local lit                    -- the same where each indicator was last on
local over, limit, limit_at, caught
local stop, before, way, dark  -- before: the lane of the last step

local function reset()
  odometer, last, halted, lit = 0, nil, nil, {}
  over, limit, limit_at, caught = 0, nil, 0, nil
  stop, before, way, dark = nil, nil, nil, 0
end
reset()

local function has(...)
  for _, name in ipairs({ ... }) do
    if omsi.var(name) then return true end
  end
end

local function speeding(lane, speed, dt)
  -- (a limit on a junction's paths is how fast the AI takes the bend, not a sign)
  if not lane or lane.junction then return end
  if lane.speed_limit ~= limit then
    limit_at = limit and lane.speed_limit < limit and 0 or limit_at
    limit = lane.speed_limit
  end
  limit_at = limit_at + dt
  if speed <= limit then caught = nil end
  over = speed > limit + settings.tolerance and over + dt or 0
  if over < 3 or limit_at < 6 or (caught and odometer - caught < 1000) then return end
  caught = odometer
  local by = speed - limit
  local signed = limit % 5 == 0 and limit >= 10 and limit <= 130
  offence(SPEEDING, signed and ("limit_%d"):format(limit) or "limit", {
    speed = ("%.0f km/h"):format(speed), fine = by >= 50 and 1500 or by < 20 and limit > 50 and 68 or 135,
  })
end

-- The bus's position is its middle: it stands at the line some metres before the lane begins.
local function stop_sign(lane)
  local signed = lane and lane.stop_sign and not lane.traffic_light
  local from = before
  before = lane
  -- (a bus that takes a bend wide gets onto the middle of the opposite side's path, not its start)
  local from_line = signed and (lane.s < 3 or lane.s < 8 and from and from.lane_length - from.s < 3)
  if from_line and not stop then stop = { at = odometer } end
  if not stop then return end
  if not stop.judged and lane and not signed and from and from.stop_sign and from.lane_length - from.s > 3 then
    stop = nil
    return
  end
  if not stop.judged and odometer - stop.at >= 8 then
    stop.judged = true
    if not halted or halted < stop.at - 20 then offence(STOP_SIGN, "stop_sign", { text = tr.stop_sign_text }) end
  elseif stop.judged and lane and not signed then
    stop = nil
  end
end

local function turning(lane, heading, moved)
  if not lane then return end
  if lane.junction then
    way = way or { at = odometer, heading = heading, left = 0, right = 0 }
    if lane.turn then way[lane.turn] = way[lane.turn] + moved end
    return
  end
  if way then
    local turned = (heading - way.heading + 540) % 360 - 180
    local side = turned < 0 and "left" or "right"
    -- (the map marks the paths where drivers indicate; the bus also swings over the others)
    if math.abs(turned) > 35 and way[side] * 3 > odometer - way.at
      and (lit[side] or -math.huge) < way.at - 60
      and has("lights_sw_blinker", "lights_blinker_l", "lights_blinker_r") then
      offence(INDICATOR, "indicator_" .. side, { text = tr["indicator_" .. side] })
    end
    way = nil
  end
end

local function headlights(speed, dt)
  local sun = omsi.world.sun_altitude()
  if not sun or sun > -3 or (omsi.bus.headlights() or 2) >= 2 or not has("lights_abbl", "lights_main", "lights_fern") then
    dark = 0
  elseif speed > 10 then
    local before = dark
    dark = dark + dt
    if before < 10 and dark >= 10 then offence(HEADLIGHTS, "headlights", { text = tr.headlights_text }) end
  end
end

local STEP = 0.1
omsi.every(STEP, function()
  clock = clock + STEP
  local x, y, _, heading = omsi.position()
  local velocity = omsi.var("Velocity") or 0
  if not x or velocity < -1 or omsi.bus.track() then return reset() end
  local moved = last and math.sqrt((x - last[1]) ^ 2 + (y - last[2]) ^ 2) or 0
  if moved > 30 then return reset() end
  last = { x, y }
  odometer = odometer + moved
  if velocity < 1 then halted = odometer end
  local indicator = omsi.bus.indicator()
  if indicator == "left" or indicator == "right" then lit[indicator] = odometer end

  local lane = omsi.bus.lane()
  speeding(lane, velocity, STEP)
  stop_sign(lane)
  turning(lane, heading, moved)
  headlights(velocity, STEP)
end)

omsi.on("red_light", function()
  if not omsi.bus.track() then offence(RED_LIGHT, "red_light", { text = tr.red_light_text }) end
end)
omsi.on("vehicle", reset)

omsi.on("duty_start", function()
  record, trip, total, fined = {}, {}, 0, {}
  if open then show_record() end
end)
omsi.on("trip_done", function()
  local rows, count, fines = {}, 0, 0
  for _, k in ipairs(KINDS) do
    local r = trip[k.key]
    if r then
      rows[#rows + 1] = { ("%s × %d"):format(tr[k.key], r.count), r.fines .. " €" }
      count, fines = count + r.count, fines + r.fines
    end
  end
  table.insert(rows, 1, { count > 0 and tr.in_all:format(count) or tr.none, fines .. " €" })
  omsi.ui.set_trip_summary(tr.title, rows)
  trip = {}
end)
