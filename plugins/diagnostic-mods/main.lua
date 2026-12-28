-- Mod checker
--
-- Checks what the game has loaded and reports what is wrong: a bus without scripts,
-- destinations or tickets, a HOF that does not go with the map, termini of the timetable
-- missing from the HOF, a map without start points or timetable. While driving it also notes
-- the tiles where the frames per second drop, crashes at a standstill (often a bad collision
-- mesh) and driving outside the traffic lanes.
--
-- The report shows in the game (Ctrl+G or the pause menu) and can be written to a text file
-- to attach to a bug report. Nothing is sent anywhere.

local fmt, ui = omsi.fmt, omsi.ui
local PANEL = "diagnostic"

local settings = omsi.plugin.settings({
  { key = "auto", type = "bool", label = "Check when you get into a bus", default = true },
  { key = "fps_min", type = "number", label = "Report tiles under (frames per second)", default = 30, min = 10, max = 120, step = 5 },
  { key = "hors_voie", type = "bool", label = "Report driving outside the lanes", default = true },
  { key = "alerte", type = "bool", label = "Notify when a problem is found", default = true },
}, "Mod checker")

omsi.on("setting", function(key, value) settings[key] = value end)

local findings = {}      -- { level, area, text, hint }
local last_run = nil
local page = 1
local PER_PAGE = 7

-- Noted while driving
local tile_fps = {}      -- "x,y" -> { sum, n, file }
local stand_crashes = {} -- list of { tile, kj }
local off_lane = {}      -- "x,y" -> seconds outside the lanes
local off_lane_run = 0

local LEVELS = { error = 1, warn = 2, info = 3, ok = 4 }
local COLORS = { error = "#FF5F57", warn = "#F4B400", info = "#3D8BFF", ok = "#34B26E" }
local ICONS = { error = "error", warn = "warning", info = "info", ok = "check_circle" }
local NAMES = { error = "PROBLEM", warn = "WARNING", info = "INFO", ok = "OK" }

local function add(level, area, text, hint)
  findings[#findings + 1] = { level = level, area = area, text = text, hint = hint }
end

local function count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

-- Keep installation paths out of shareable reports and logs.
local function basename(path)
  return tostring(path or "?"):match("([^/\\]+)$") or "?"
end

local function tile_files()
  local files = {}
  for _, t in ipairs(omsi.map.tiles()) do files[t.x .. "," .. t.y] = basename(t.file) end
  return files
end

-- The checks ------------------------------------------------------------------------------

local function check_game()
  local s = omsi.game.settings()
  add("info", "Game", string.format("openOMSI %s on %s, graphics \"%s\", language %s",
    omsi.game.version(), omsi.game.platform(), tostring(s.graphics), tostring(s.language)))
  local plugins = omsi.plugin.list()
  add("info", "Plugins", #plugins .. " plugin(s) loaded: " .. table.concat(plugins, ", "))
end

local function check_map()
  local info = omsi.map.info()
  if not info then
    add("error", "Map", "No map is loaded, or its global.cfg was not read.")
    return
  end
  add("info", "Map", string.format("%s (%s)", tostring(info.friendly_name or info.name), basename(info.path)))

  local tiles = omsi.map.tiles()
  if #tiles == 0 then
    add("error", "Map", "The map has no tiles.", "Check the [map] section of global.cfg.")
  else
    add("ok", "Map", #tiles .. " tile(s) declared.")
  end

  if #omsi.map.entrypoints() == 0 then
    add("warn", "Map", "No start point (entrypoint).", "The player cannot choose where to start.")
  end

  local lines = omsi.timetable.lines()
  if #lines == 0 then
    add("warn", "Timetable", "The map has no timetable lines.", "TTData folder missing or empty: no duty is possible.")
  else
    local driveable, today = 0, 0
    for _, l in ipairs(lines) do
      if l.user_allowed then driveable = driveable + 1 end
      for _, t in ipairs(l.tours or {}) do
        if t.today then today = today + 1 end
      end
    end
    add("ok", "Timetable", string.format("%d line(s), %d playable, %d tour(s) today.", #lines, driveable, today))
    if driveable == 0 then
      add("warn", "Timetable", "No line is open to the player.", "All lines are for the AI traffic only.")
    end
    if today == 0 then
      add("warn", "Timetable", "No tour runs on the game's date.", "Change the date, or check the days of the tours.")
    end
  end
end

local function check_bus()
  if not omsi.has_vehicle() then
    add("info", "Bus", "You are not in a vehicle: the checks of the bus are skipped.")
    return
  end
  local file = basename(omsi.bus.file())
  add("info", "Bus", string.format("%s (%s)", tostring(omsi.vehicle()), file))

  if not omsi.vehicle_manufacturer() or not omsi.vehicle_model() then
    add("warn", "Bus", "The bus's name is incomplete.", "The [friendlyname] section of the .bus file is missing or not filled in properly.")
  end

  local vars = omsi.vars()
  if #vars == 0 then
    add("error", "Bus", "The bus has no script variables.", "Its .osc files are not loaded: check [script] in the .bus file.")
  else
    add("ok", "Bus", #vars .. " script variables.")
    if omsi.var("Velocity") == nil then
      add("warn", "Bus", "The variable \"Velocity\" is missing.", "Many plugins and displays use it.")
    end
  end

  if omsi.bus.engine_running() == nil then
    add("warn", "Bus", "The state of the engine cannot be read.", "The engine script does not give the usual variables.")
  end
  if omsi.bus.door_count() == 0 then
    add("warn", "Bus", "No door is linked to the keys.", "Passengers will not be able to get on.")
  end
  local mass = omsi.bus.mass()
  if not mass or mass <= 0 then
    add("error", "Bus", "The bus's mass is zero or unknown.", "Check the [mass] section of the .bus file.")
  end
  if #omsi.bus.wheels() == 0 then
    add("error", "Bus", "The bus has no wheels.", "Check the [axis] sections of the .bus file.")
  end

  local dests = omsi.bus.destinations()
  if #dests == 0 then
    add("warn", "Destination sign", "The bus knows no destinations.", "No HOF file is loaded for this bus or this map.")
  else
    add("ok", "Destination sign", #dests .. " destination(s) in the HOF.")
  end

  local tickets = omsi.bus.tickets()
  if #tickets == 0 then
    add("warn", "Tickets", "The map sells no tickets.", "A ticket pack (TicketPacks) for this map is missing.")
  else
    add("ok", "Tickets", #tickets .. " ticket(s) on sale.")
  end

  local hof = omsi.hof.get()
  if not hof then
    add("warn", "HOF", "No HOF file loaded.", "Copy the map's HOF into the bus's folder, or choose it at the start.")
  else
    add("ok", "HOF", string.format("%s: %d termini, %d stops.", tostring(hof.name or basename(hof.path)), #(hof.termini or {}), #(hof.bus_stops or {})))
    if #(hof.termini or {}) == 0 then
      add("error", "HOF", "The HOF has no termini.", "The file is empty or malformed.")
    end
  end
end

local function check_duty()
  if not omsi.duty.active() then return end
  local tour = omsi.duty.tour()
  if not tour then return end
  local missing, seen = {}, {}
  for _, trip in ipairs(tour.trips or {}) do
    local t = trip.terminus
    if t and not seen[t] then
      seen[t] = true
      if not omsi.hof.terminus(t) then missing[#missing + 1] = t end
    end
  end
  if #missing > 0 then
    add("error", "Duty", string.format("%d terminus/termini of the timetable missing from the HOF: %s",
      #missing, table.concat(missing, ", ", 1, math.min(#missing, 6))),
      "The bus's HOF is not the one of this map, or it is too old. The sign and the IBIS will not follow.")
  else
    add("ok", "Duty", string.format("Line %s / %s: all termini are in the HOF.", tostring(tour.line), tostring(tour.number)))
  end

  local unplaced = 0
  for _, s in ipairs(omsi.duty.stops()) do
    if s.stops and not s.x then unplaced = unplaced + 1 end
  end
  if unplaced > 0 then
    add("info", "Duty", unplaced .. " stop(s) of the trip without a known place.",
      "Their tile may not be loaded yet. If some are still left far from the start, the stop is missing on the map.")
  end
end

local function check_driving()
  local files = tile_files()
  local slow = {}
  for key, t in pairs(tile_fps) do
    local avg = t.sum / t.n
    if t.n >= 10 and avg < settings.fps_min then
      slow[#slow + 1] = { key = key, avg = avg, file = files[key] }
    end
  end
  table.sort(slow, function(a, b) return a.avg < b.avg end)
  for i = 1, math.min(#slow, 5) do
    local s = slow[i]
    add("warn", "Performance", string.format("Tile %s: %.0f fps on average (%s)", s.key, s.avg, tostring(s.file or "?")),
      "Too many objects, heavy textures or trees on this tile.")
  end
  if count(tile_fps) > 0 and #slow == 0 then
    add("ok", "Performance", string.format("No tile under %d fps on the %d tile(s) driven.", settings.fps_min, count(tile_fps)))
  end

  for i = 1, math.min(#stand_crashes, 5) do
    local c = stand_crashes[i]
    add("warn", "Collision", string.format("Crash almost at a standstill (%.0f kJ) on tile %s (%s)", c.kj, c.tile, tostring(files[c.tile] or "?")),
      "Often a collision mesh of an object or a bus in the wrong place.")
  end

  if settings.hors_voie then
    local list = {}
    for key, secs in pairs(off_lane) do
      if secs >= 10 then list[#list + 1] = { key = key, secs = secs } end
    end
    table.sort(list, function(a, b) return a.secs > b.secs end)
    for i = 1, math.min(#list, 3) do
      local o = list[i]
      add("info", "Lanes", string.format("%s outside the traffic lanes on tile %s (%s)",
        fmt.duration(o.secs), o.key, tostring(files[o.key] or "?")),
        "If you were on a road, a spline probably has no lane: AI traffic and speed limits do not work there.")
    end
  end
end

local function run()
  findings = {}
  local t0 = omsi.util.ms()
  for _, step in ipairs({ check_game, check_map, check_bus, check_duty, check_driving }) do
    local ok, err = pcall(step)
    if not ok then add("warn", "Checker", "A check failed: " .. tostring(err)) end
  end
  table.sort(findings, function(a, b)
    if LEVELS[a.level] ~= LEVELS[b.level] then return LEVELS[a.level] < LEVELS[b.level] end
    return a.area < b.area
  end)
  last_run = { clock = omsi.info_value("clock"), ms = omsi.util.ms() - t0, date = omsi.util.date() }
  page = 1
end

local function totals()
  local n = { error = 0, warn = 0, info = 0, ok = 0 }
  for _, f in ipairs(findings) do n[f.level] = n[f.level] + 1 end
  return n
end

-- The report ------------------------------------------------------------------------------

local function write_report()
  if not last_run then run() end
  local d = last_run.date
  local name = string.format("report-%04d%02d%02d-%02d%02d%02d.txt", d.year, d.month, d.day, d.hour, d.minute, d.second)
  local n = totals()
  local out = {
    "openOMSI mod check report",
    string.format("Date: %04d-%02d-%02d %02d:%02d UTC", d.year, d.month, d.day, d.hour, d.minute),
    string.format("Result: %d problem(s), %d warning(s), %d info, %d OK", n.error, n.warn, n.info, n.ok),
    "",
  }
  for _, f in ipairs(findings) do
    out[#out + 1] = string.format("[%s] %s: %s", NAMES[f.level], f.area, f.text)
    if f.hint then out[#out + 1] = "    -> " .. f.hint end
  end
  local ok, why = omsi.files.write(name, table.concat(out, "\n") .. "\n")
  if ok then
    omsi.files.write(name:gsub("%.txt$", ".json"), omsi.json.encode({ findings = findings, totals = n }, true))
    ui.toast(omsi.files.dir() .. "/" .. name, { title = "Report written", icon = "description", seconds = 10 })
    omsi.log("Mod check report: " .. name)
  else
    ui.toast("Cannot write: " .. tostring(why), { title = "Report", icon = "error", color = "#FF5F57" })
  end
end

-- The panel -------------------------------------------------------------------------------

local function show_panel()
  if omsi.data.panel_visible ~= true then
    ui.remove(PANEL)
    return
  end
  local n = totals()
  local pages = math.max(1, math.ceil(#findings / PER_PAGE))
  page = math.max(1, math.min(page, pages))
  local children = {
    { type = "row", children = {
      { type = "icon", name = "build", color = "#3D8BFF" },
      { type = "text", text = "Mod checker", size = 16, weight = "bold", grow = true },
      { type = "badge", text = n.error .. " problem(s)", color = n.error > 0 and "#C62828" or "#2E7D32" },
      { type = "badge", text = n.warn .. " warning(s)", color = n.warn > 0 and "#B26A00" or "#5F6368" },
    } },
  }
  if #findings == 0 then
    children[#children + 1] = { type = "text", text = "Run a check.", color = "#9AA0A6" }
  end
  for i = (page - 1) * PER_PAGE + 1, math.min(#findings, page * PER_PAGE) do
    local f = findings[i]
    local box = { type = "box", color = COLORS[f.level], children = {
      { type = "row", children = {
        { type = "icon", name = ICONS[f.level], size = 16, color = COLORS[f.level] },
        { type = "text", text = f.area, size = 12, weight = "bold", color = COLORS[f.level], grow = true },
      } },
      { type = "text", text = f.text, size = 13 },
    } }
    if f.hint then box.children[#box.children + 1] = { type = "text", text = f.hint, size = 12, color = "#9AA0A6" } end
    children[#children + 1] = box
  end
  if pages > 1 then
    children[#children + 1] = { type = "row", children = {
      { type = "button", id = "prev", icon = "chevron_left", text = "" },
      { type = "text", text = string.format("Page %d / %d", page, pages), align = "center", grow = true },
      { type = "button", id = "next", icon = "chevron_right", text = "" },
    } }
  end
  children[#children + 1] = { type = "row", children = {
    { type = "button", id = "run", text = "Check", icon = "refresh", grow = true },
    { type = "button", id = "report", text = "Write the report", icon = "description", grow = true },
    { type = "button", id = "close", icon = "close", text = "" },
  } }
  if last_run then
    children[#children + 1] = { type = "text", size = 11, color = "#7A7F85",
      text = string.format("Checked at %s (game time), %d ms", last_run.clock and fmt.clock(last_run.clock) or "?", math.floor(last_run.ms)) }
  end
  ui.set(PANEL, { anchor = "top_right", x = 16, y = 120, width = 420, accent = "#3D8BFF", draggable = true, children = children })
end

local function set_visible(on)
  omsi.data.panel_visible = on
  if on then
    if not last_run then run() end
    ui.focus(true)
  end
  show_panel()
end

local function auto_run()
  run()
  local n = totals()
  if settings.alerte and n.error + n.warn > 0 then
    ui.toast(string.format("%d problem(s) and %d warning(s). They are in the pause menu, or press Ctrl+G.", n.error, n.warn),
      { title = "Mod checker", icon = n.error > 0 and "error" or "warning",
        color = n.error > 0 and "#FF5F57" or "#F4B400", seconds = 8 })
  end
  show_panel()
end

-- Noted while driving ---------------------------------------------------------------------

omsi.every(1, function()
  if not omsi.has_vehicle() or omsi.world.paused() then return end
  local tx, ty = omsi.map.tile()
  if not tx then return end
  local key = tx .. "," .. ty
  local fps = omsi.game.fps()
  if fps and fps > 0 then
    local t = tile_fps[key] or { sum = 0, n = 0 }
    t.sum, t.n = t.sum + fps, t.n + 1
    tile_fps[key] = t
  end
  if settings.hors_voie and math.abs(omsi.speed()) > 10 then
    if omsi.map.speed_limit() == nil then
      off_lane_run = off_lane_run + 1
      if off_lane_run >= 3 then off_lane[key] = (off_lane[key] or 0) + 1 end
    else
      off_lane_run = 0
    end
  end
end)

omsi.on("crash", function(kj, kmh)
  if (kmh or 99) < 3 and #stand_crashes < 20 then
    local tx, ty = omsi.map.tile()
    stand_crashes[#stand_crashes + 1] = { tile = tx and (tx .. "," .. ty) or "?", kj = kj or 0 }
  end
end)

omsi.on("vehicle", function(name)
  if name and settings.auto then omsi.after(5, auto_run) end
end)
omsi.on("duty_start", function()
  if settings.auto then omsi.after(3, auto_run) end
end)

omsi.on("ui_click", function(panel, element)
  if panel ~= PANEL then return end
  if element == "close" then set_visible(false) return end
  if element == "run" then run()
  elseif element == "report" then write_report()
  elseif element == "prev" then page = page - 1
  elseif element == "next" then page = page + 1 end
  show_panel()
end)

omsi.input.hotkey("Ctrl+KeyG", function() set_visible(omsi.data.panel_visible ~= true) end)
ui.set_menu_item("diagnostic", "Mod checker", "build")
omsi.on("menu_item", function(id)
  if id == "diagnostic" then set_visible(true) end
end)

show_panel()
