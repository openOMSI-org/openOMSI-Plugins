-- Trip recorder
--
-- Records every trip: the position, the speed, the delay and the passengers at regular
-- intervals, and the events (stops, crashes, red lights, hard braking).
-- Each trip is kept in the plugin's data folder, as JSON (for other tools) and as a text
-- summary (to share). A recorded trip can be drawn on the map again as a line coloured by
-- speed.
--
-- Ctrl+R starts or stops a free recording, Ctrl+T opens the panel of the trips.
-- The panel is in the pause menu (Esc) too.

local fmt, ui, json = omsi.fmt, omsi.ui, omsi.json
local PANEL = "trajets"
local MAX_SAMPLES = 5000
local MAX_EVENTS = 5000
local MAX_RECORDS = 5000
local MAX_TRACE_POINTS = 3000

local settings = omsi.plugin.settings({
  { key = "auto", type = "bool", label = "Record every trip of a duty", default = true },
  { key = "intervalle", type = "number", label = "One point every (s)", default = 2, min = 0.5, max = 10, step = 0.5 },
  { key = "garder", type = "number", label = "Trips kept", default = 50, min = 5, max = 500, step = 5 },
  { key = "trace_direct", type = "bool", label = "Draw the trace while recording", default = false },
  { key = "hauteur_trace", type = "number", label = "Height of the trace (m)", default = 0.6, min = 0, max = 5, step = 0.1 },
}, "Trip recorder")

omsi.on("setting", function(key, value) settings[key] = value end)

local index = omsi.storage.get("index") or {}      -- the trips kept, the latest first
local records = omsi.storage.get("records") or {}  -- best time of each trip: key -> seconds

local rec = nil          -- the recording under way
local selected = 1       -- the trip chosen in the history
local loaded = nil       -- the trip chosen, read from its file
local tab = 1
local trace_cables = 0

-- Tools -----------------------------------------------------------------------------------

local function now_id()
  local d = omsi.util.date()
  return string.format("%04d%02d%02d-%02d%02d%02d", d.year, d.month, d.day, d.hour, d.minute, d.second)
end

local function real_date()
  local d = omsi.util.date()
  return string.format("%04d-%02d-%02d %02d:%02d UTC", d.year, d.month, d.day, d.hour, d.minute)
end

-- Cuts a list down to n values at most, taking points at regular distances.
local function thin(values, n)
  if #values <= n then return values end
  local out = {}
  for i = 1, n do
    out[i] = values[math.floor((i - 1) * (#values - 1) / (n - 1)) + 1]
  end
  return out
end

local function speed_color(kmh, top)
  -- from blue (slow) to green, then to red (fast)
  local f = math.max(0, math.min(1, kmh / math.max(top, 1)))
  if f < 0.5 then
    return { 0.2, 0.4 + f * 1.0, 1.0 - f * 1.6 }
  end
  return { 0.2 + (f - 0.5) * 1.6, 0.9 - (f - 0.5) * 1.4, 0.2 }
end

-- The trace on the map --------------------------------------------------------------------

local function clear_trace()
  omsi.cable.clear()
  trace_cables = 0
end

local function draw_trace(samples, prefix)
  local pts = {}
  for _, s in ipairs(samples) do
    if s.x then pts[#pts + 1] = s end
  end
  pts = thin(pts, MAX_TRACE_POINTS)
  if #pts < 2 then return 0 end
  local top = 0
  for _, s in ipairs(pts) do top = math.max(top, s.v or 0) end
  local lift = settings.hauteur_trace
  local chunk, n = 20, 0
  local i = 1
  while i < #pts do
    local last = math.min(i + chunk, #pts)
    local flat, sum = {}, 0
    for j = i, last do
      local s = pts[j]
      flat[#flat + 1] = s.x
      flat[#flat + 1] = s.y
      flat[#flat + 1] = (s.z or omsi.map.ground(s.x, s.y) or 0) + lift
      sum = sum + (s.v or 0)
    end
    n = n + 1
    omsi.cable.set(prefix .. n, flat, { radius = 0.12, color = speed_color(sum / (last - i + 1), top) })
    i = last
  end
  return n
end

-- The recording ---------------------------------------------------------------------------

local function event(kind, text)
  if not rec or #rec.events >= MAX_EVENTS then return end
  local x, y = omsi.position()
  rec.events[#rec.events + 1] = { t = math.floor((omsi.time() - rec.t0) * 10) / 10, kind = kind, text = text, x = x, y = y }
end

local function sample()
  if not rec or #rec.samples >= MAX_SAMPLES then return end
  local x, y, z = omsi.position()
  if not x then return end
  local s = {
    t = math.floor((omsi.time() - rec.t0) * 10) / 10,
    x = math.floor(x * 10) / 10, y = math.floor(y * 10) / 10, z = math.floor(z * 10) / 10,
    v = math.floor((omsi.speed() or 0) * 10) / 10,
    d = omsi.duty.delay(),
    p = (omsi.bus.passengers()),
  }
  local last = rec.samples[#rec.samples]
  if last then
    local dx, dy = s.x - last.x, s.y - last.y
    rec.distance = rec.distance + math.sqrt(dx * dx + dy * dy)
  end
  rec.top_speed = math.max(rec.top_speed, s.v)
  rec.samples[#rec.samples + 1] = s
end

local function start(kind)
  if rec then return end
  local d = omsi.duty.get()
  local trip_title
  if d then
    trip_title = string.format("Line %s, tour %s, trip %d to %s", d.line, d.tour, d.trip, tostring(d.terminus))
  end
  rec = {
    id = now_id(),
    kind = kind,                         -- "course" (a trip of a duty) or "libre" (a free drive)
    title = trip_title or ("Free drive on " .. (omsi.map.name() or "?")),
    date = real_date(),
    map = omsi.map.name(),
    bus = omsi.vehicle(),
    bus_number = omsi.bus.number(),
    line = d and d.line, tour = d and d.tour, trip = d and d.trip,
    trip_name = d and d.trip_name, terminus = d and d.terminus,
    clock_start = omsi.info_value("clock"),
    t0 = omsi.time(),
    samples = {}, events = {},
    distance = 0, top_speed = 0,
    stops = 0, crashes = 0, red_lights = 0, jolts = 0, boarded = 0, alighted = 0, tickets = 0,
  }
  sample()
  ui.toast(rec.title, { title = "Recording started", icon = "videocam", seconds = 4 })
end

local function summary_text(r)
  local lines = {
    "openOMSI trip: " .. r.title,
    "Date: " .. r.date,
    "Map: " .. tostring(r.map),
    "Bus: " .. tostring(r.bus) .. (r.bus_number and (" no. " .. r.bus_number) or ""),
    "Start (game time): " .. (r.clock_start and fmt.clock(r.clock_start) or "-"),
    "Duration: " .. fmt.duration(r.duration or 0),
    "Distance: " .. fmt.distance(r.distance),
    string.format("Average speed: %s, highest: %s",
      fmt.speed((r.duration or 0) > 0 and r.distance / r.duration * 3.6 or 0), fmt.speed(r.top_speed)),
    "Delay on arrival: " .. (r.delay_end and fmt.delay(r.delay_end) or "-"),
    string.format("Stops served: %d   Got on: %d   Got off: %d   Tickets: %d",
      r.stops, r.boarded, r.alighted, r.tickets),
    string.format("Crashes: %d   Red lights run: %d   Hard braking or bends: %d",
      r.crashes, r.red_lights, r.jolts),
  }
  if r.rating then
    lines[#lines + 1] = string.format("The game's marks: driving %d %%, comfort %d %%, tickets %d %%",
      r.rating.driving or 0, r.rating.comfort or 0, r.rating.tickets or 0)
  end
  if r.record then lines[#lines + 1] = "New best time on this trip!" end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Stops:"
  for _, e in ipairs(r.events) do
    if e.kind == "arret" then lines[#lines + 1] = "  " .. fmt.duration(e.t) .. "  " .. e.text end
  end
  return table.concat(lines, "\n") .. "\n"
end

local function forget_old()
  while #index > settings.garder do
    local old = table.remove(index)
    omsi.files.delete("trajets/" .. old.id .. ".json")
    omsi.files.delete("trajets/" .. old.id .. ".txt")
  end
end

local function stop(how)
  if not rec then return end
  local r = rec
  rec = nil
  r.duration = omsi.time() - r.t0
  r.delay_end = omsi.duty.delay()
  r.end_how = how
  if r.duration < 10 or #r.samples < 2 then
    ui.toast("Too short, nothing is kept.", { title = "Recording stopped", icon = "stop_circle" })
    return
  end

  -- Best time on this trip (only for one that reached its terminus)
  if r.kind == "course" and how == "arrived" and r.trip_name then
    local key = tostring(r.line) .. "|" .. r.trip_name
    local count = 0
    for _ in pairs(records) do count = count + 1 end
    if (records[key] and r.duration < records[key]) or (not records[key] and count < MAX_RECORDS) then
      if records[key] then r.record = true end
      records[key] = r.duration
      omsi.storage.set("records", records)
    end
  end

  omsi.files.mkdir("trajets")
  local ok, why = omsi.files.write("trajets/" .. r.id .. ".json", json.encode(r))
  if not ok then
    omsi.warn("The trip cannot be written: " .. tostring(why))
    ui.toast("The trip could not be written: " .. tostring(why), { title = "Trip recorder", icon = "error", color = "#FF5F57" })
    return
  end
  omsi.files.write("trajets/" .. r.id .. ".txt", summary_text(r))
  table.insert(index, 1, {
    id = r.id, title = r.title, date = r.date, duration = r.duration, distance = r.distance,
    delay_end = r.delay_end, map = r.map, record = r.record,
  })
  forget_old()
  omsi.storage.set("index", index)
  omsi.storage.save()
  selected, loaded = 1, nil
  ui.toast(string.format("%s, %s%s", fmt.duration(r.duration), fmt.distance(r.distance), r.record and " - best time!" or ""),
    { title = "Trip saved", icon = "save", color = "#34B26E", seconds = 6 })
end

omsi.every(0.5, function()
  if not rec then return end
  local last = rec.samples[#rec.samples]
  if not last or omsi.time() - rec.t0 - last.t >= settings.intervalle then sample() end
end)

-- Trace while recording
omsi.every(10, function()
  if rec and settings.trace_direct then
    clear_trace()
    trace_cables = draw_trace(rec.samples, "live")
  end
end)

-- Events of the trip ----------------------------------------------------------------------

omsi.on("stop_arrive", function(name, _, number, delay)
  if not rec then return end
  rec.stops = rec.stops + 1
  event("arret", string.format("%d. %s (%s)", number or 0, tostring(name), fmt.delay(delay or 0)))
end)
omsi.on("crash", function(kj, kmh)
  if not rec then return end
  rec.crashes = rec.crashes + 1
  event("choc", string.format("%.0f kJ at %.0f km/h", kj or 0, kmh or 0))
end)
omsi.on("red_light", function(kmh)
  if not rec then return end
  rec.red_lights = rec.red_lights + 1
  event("feu_rouge", string.format("%.0f km/h", kmh or 0))
end)
omsi.on("jolt", function(along, across)
  if not rec then return end
  rec.jolts = rec.jolts + 1
  event("secousse", string.format("%.1f / %.1f m/s²", along or 0, across or 0))
end)
omsi.on("pedestrian", function(count)
  if rec then event("pieton", tostring(count)) end
end)
omsi.on("passenger_board", function(count) if rec then rec.boarded = rec.boarded + (count or 0) end end)
omsi.on("passenger_alight", function(count) if rec then rec.alighted = rec.alighted + (count or 0) end end)
omsi.on("ticket_sold", function() if rec then rec.tickets = rec.tickets + 1 end end)

omsi.on("trip_start", function()
  if settings.auto and not rec then start("course") end
end)
omsi.on("duty_start", function()
  if settings.auto and not rec then start("course") end
end)
omsi.on("trip_done", function(_, how, driving, comfort, tickets)
  if rec and rec.kind == "course" then
    rec.rating = { driving = driving, comfort = comfort, tickets = tickets }
    stop(how)
  end
end)
omsi.on("duty_end", function()
  if rec and rec.kind == "course" then stop("given_up") end
end)
omsi.on("vehicle", function(name)
  if not name and rec then stop("left") end
end)

-- The panel -------------------------------------------------------------------------------

local function load_selected()
  local entry = index[selected]
  if not entry then loaded = nil return end
  if loaded and loaded.id == entry.id then return end
  local text = omsi.files.read("trajets/" .. entry.id .. ".json")
  loaded = text and json.decode(text) or nil
  if loaded then loaded.id = entry.id end
end

local function current_children()
  if not rec then
    return {
      { type = "text", text = "Nothing is being recorded.", color = "#9AA0A6" },
      { type = "text", text = settings.auto and "Every trip of a duty is recorded by itself." or
          "Automatic recording is off in the settings.", size = 12, color = "#9AA0A6" },
      { type = "button", id = "rec", text = "Record a free drive", icon = "videocam" },
    }
  end
  local speeds = {}
  local from = math.max(1, #rec.samples - 119)
  for i = from, #rec.samples do speeds[#speeds + 1] = rec.samples[i].v end
  local dur = omsi.time() - rec.t0
  return {
    { type = "row", children = {
      { type = "icon", name = "videocam", color = "#FF5F57" },
      { type = "text", text = rec.title, weight = "medium", grow = true },
    } },
    { type = "table", columns = { "Duration", "Distance", "Stops", "Crashes" }, rows = {
      { fmt.duration(dur), fmt.distance(rec.distance), tostring(rec.stops), tostring(rec.crashes) },
    } },
    { type = "text", text = "Speed (last minutes)", size = 12, color = "#9AA0A6" },
    { type = "chart", values = #speeds > 1 and speeds or { 0, 0 }, min = 0, height = 40, fill = true },
    { type = "button", id = "rec", text = "Stop and keep", icon = "stop_circle" },
  }
end

local function history_children()
  if #index == 0 then
    return { { type = "text", text = "No trip recorded yet.", color = "#9AA0A6" } }
  end
  selected = math.max(1, math.min(selected, #index))
  load_selected()
  local rows = {}
  local first = math.max(1, math.min(selected - 2, #index - 4))
  for i = first, math.min(#index, first + 4) do
    local e = index[i]
    local mark = i == selected and "> " or ""
    rows[#rows + 1] = {
      { text = mark .. e.title, color = i == selected and "#F47F30" or nil },
      fmt.duration(e.duration or 0),
      { text = e.delay_end and fmt.delay(e.delay_end) or "-",
        color = e.delay_end and (e.delay_end > 120 and "#FF5F57" or "#34B26E") or nil },
    }
  end
  local children = {
    { type = "table", columns = { "Trip", "Duration", "Delay" }, widths = { 4, 1.4, 1 }, aligns = { "left", "right", "right" }, rows = rows },
    { type = "row", children = {
      { type = "button", id = "prev", icon = "expand_less", text = "Previous", grow = true },
      { type = "button", id = "next", icon = "expand_more", text = "Next", grow = true },
    } },
  }
  if loaded then
    local speeds, delays = {}, {}
    for _, s in ipairs(loaded.samples or {}) do
      speeds[#speeds + 1] = s.v or 0
      if s.d then delays[#delays + 1] = s.d end
    end
    children[#children + 1] = { type = "text", size = 12, color = "#9AA0A6", text = string.format(
      "%s · %s · %s · %d stops · %d crashes%s", loaded.date or "", fmt.distance(loaded.distance or 0),
      tostring(loaded.bus or "?"), loaded.stops or 0, loaded.crashes or 0, loaded.record and " · best time" or "") }
    children[#children + 1] = { type = "text", text = "Speed", size = 12, color = "#9AA0A6" }
    children[#children + 1] = { type = "chart", values = thin(#speeds > 1 and speeds or { 0, 0 }, 300), min = 0, height = 40, fill = true }
    if #delays > 1 then
      children[#children + 1] = { type = "text", text = "Delay (s)", size = 12, color = "#9AA0A6" }
      children[#children + 1] = { type = "chart", values = thin(delays, 300), height = 32, style = "line" }
    end
  else
    children[#children + 1] = { type = "text", text = "The file of this trip cannot be found.", color = "#FF5F57" }
  end
  children[#children + 1] = { type = "row", children = {
    { type = "button", id = "trace", text = "Draw on the map", icon = "route", grow = true },
    { type = "button", id = "untrace", text = "Clear", icon = "delete" },
  } }
  children[#children + 1] = { type = "button", id = "delete", text = "Delete this trip", icon = "delete", color = "#8B2D2D" }
  return children
end

local function show_panel()
  if omsi.data.panel_visible ~= true then
    ui.remove(PANEL)
    return
  end
  local children = {
    { type = "row", children = {
      { type = "icon", name = "route", color = "#F47F30" },
      { type = "text", text = "My trips", size = 16, weight = "bold", grow = true },
      { type = "badge", text = rec and "REC" or (#index .. " kept"), color = rec and "#C62828" or "#5F6368" },
    } },
    { type = "tabs", id = "tab", tabs = { "Now", "History" }, selected = tab },
  }
  local body = tab == 1 and current_children() or history_children()
  for _, c in ipairs(body) do children[#children + 1] = c end
  children[#children + 1] = { type = "row", children = {
    { type = "text", text = "Files: the plugin's data folder, in trajets/", size = 11, color = "#7A7F85", grow = true },
    { type = "button", id = "close", icon = "close", text = "" },
  } }
  ui.set(PANEL, { anchor = "top_left", x = 16, y = 120, width = 380, accent = "#F47F30", draggable = true, children = children })
end

local function set_visible(on)
  omsi.data.panel_visible = on
  if on then ui.focus(true) end
  show_panel()
end

omsi.every(1, function()
  if omsi.data.panel_visible == true then show_panel() end
end)

omsi.on("ui_change", function(panel, element, value)
  if panel == PANEL and element == "tab" then
    tab = value
    show_panel()
  end
end)

omsi.on("ui_click", function(panel, element)
  if panel ~= PANEL then return end
  if element == "close" then set_visible(false)
  elseif element == "rec" then
    if rec then stop("manual") else start("libre") end
  elseif element == "prev" then selected = math.max(1, selected - 1)
  elseif element == "next" then selected = math.min(#index, selected + 1)
  elseif element == "trace" then
    load_selected()
    if loaded then
      if loaded.map and loaded.map ~= omsi.map.name() then
        ui.toast("This trip was driven on the map " .. loaded.map .. ".", { title = "Trace", icon = "map" })
      else
        clear_trace()
        trace_cables = draw_trace(loaded.samples or {}, "trace")
        ui.toast(trace_cables > 0 and "The trace is drawn on the road (blue is slow, red is fast)." or "Not enough points.",
          { title = "Trace", icon = "route" })
      end
    end
  elseif element == "untrace" then clear_trace()
  elseif element == "delete" then
    local e = table.remove(index, selected)
    if e then
      omsi.files.delete("trajets/" .. e.id .. ".json")
      omsi.files.delete("trajets/" .. e.id .. ".txt")
      omsi.storage.set("index", index)
      loaded = nil
    end
  end
  show_panel()
end)

omsi.input.hotkey("Ctrl+KeyR", function()
  if rec then stop("manual") else start("libre") end
  show_panel()
end)
omsi.input.hotkey("Ctrl+KeyT", function() set_visible(omsi.data.panel_visible ~= true) end)
ui.set_menu_item("trajets", "My recorded trips", "route")
omsi.on("menu_item", function(id)
  if id == "trajets" then set_visible(true) end
end)

omsi.on("stop", function()
  -- The game closes or the plugin is reloaded: what was recorded is kept.
  if rec then stop("closed") end
end)

show_panel()
