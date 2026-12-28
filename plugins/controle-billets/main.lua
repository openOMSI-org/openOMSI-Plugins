-- Ticket inspection
--
-- Some passengers get on without a valid ticket. The driver can start a check while the bus
-- stands still: everybody on board is checked, and a fare dodger pays a fine or refuses to.
-- An inspector may also get on now and then and report the fare dodgers the driver has not
-- seen.
--
-- Ctrl+B shows or hides the cash desk, Ctrl+K starts a check. The buttons of the cash desk
-- take a click directly. It is in the pause menu (Esc) too.

local fmt, ui = omsi.fmt, omsi.ui

local PANEL = "caisse"
local TAG_FRAUD = "cb_fraude"
local TAG_OK = "cb_ok"

local settings = omsi.plugin.settings({
  { key = "fraude_pct", type = "number", label = "Passengers without a ticket (%)", default = 8, min = 0, max = 50, step = 1 },
  { key = "amende", type = "number", label = "Amount of the fine", default = 50, min = 0, max = 200, step = 5 },
  { key = "refus_pct", type = "number", label = "Fare dodgers who refuse to pay (%)", default = 15, min = 0, max = 100, step = 5 },
  { key = "duree", type = "number", label = "Seconds for each passenger checked", default = 3, min = 1, max = 10, step = 1 },
  { key = "inspecteur", type = "bool", label = "An inspector gets on now and then", default = true },
  { key = "inspecteur_pct", type = "number", label = "Chance of an inspector at each stop (%)", default = 5, min = 1, max = 50, step = 1 },
  { key = "devise", type = "choice", label = "Currency", choices = { "€", "CHF", "zł", "£", "$" }, default = "€" },
}, "Ticket inspection")

omsi.on("setting", function(key, value) settings[key] = value end)

-- What the plugin knows of the passengers: id -> { fraud, checked }
local known = {}
local aboard = {}        -- id -> true, when last looked
local aboard_count = 0

local function new_session()
  return {
    tickets = 0, takings = 0,       -- tickets sold and takings
    checked = 0,                    -- passengers checked
    caught = 0, fines = 0,          -- fines paid and their amount
    refused = 0,                    -- fare dodgers who refused to pay
    missed = 0,                     -- fare dodgers who got off unseen
    inspector = 0,                  -- fare dodgers found by an inspector
    frauds = 0,                     -- fare dodgers who got on (the driver does not see it)
  }
end

local session = new_session()
local totals = omsi.storage.get("totals") or { duties = 0, takings = 0, fines = 0, caught = 0, missed = 0, inspector = 0 }

local control = nil       -- the check under way: { queue, index, found }
local inspector_on = false

local function money(x) return fmt.money(x, settings.devise) end

local function vigilance()
  local seen = session.caught + session.refused
  local all = seen + session.missed + session.inspector
  if all == 0 then return nil end
  return math.floor(seen * 100 / all + 0.5)
end

local function unchecked_aboard()
  local n = 0
  for id in pairs(aboard) do
    local k = known[id]
    if not (k and k.checked) then n = n + 1 end
  end
  return n
end

-- The cash desk ---------------------------------------------------------------------------

local function line(label, value, id, color)
  return { type = "row", align = "between", children = {
    { type = "text", text = label, color = "#C8C8C8" },
    { type = "text", id = id, text = value, weight = "bold", color = color },
  } }
end

local function status_text()
  if control then
    return string.format("Checking: %d / %d", control.index - 1, #control.queue)
  end
  if inspector_on then return "An inspector is on board" end
  return "Ready"
end

local function show_panel()
  local v = vigilance()
  ui.set(PANEL, {
    anchor = "top_left", x = 16, y = 120, width = 300, accent = "#3D8BFF", draggable = true, grab = true,
    visible = omsi.data.panel_visible ~= false,
    children = {
      { type = "row", children = {
        { type = "icon", name = "confirmation_number", color = "#3D8BFF" },
        { type = "text", text = "Ticket inspection", size = 16, weight = "bold", grow = true },
        { type = "badge", id = "takings", text = money(session.takings + session.fines), color = "#2E7D32" },
      } },
      { type = "text", id = "status", text = status_text(), color = control and "#F4B400" or "#9AA0A6" },
      { type = "divider" },
      line("Tickets sold", string.format("%d (%s)", session.tickets, money(session.takings)), "tickets"),
      line("Passengers checked", tostring(session.checked), "checked"),
      line("Fines paid", string.format("%d (%s)", session.caught, money(session.fines)), "fines"),
      line("Refused to pay", tostring(session.refused), "refused", session.refused > 0 and "#FF8A65" or nil),
      line("On board, not checked", tostring(unchecked_aboard()), "unchecked"),
      line("Vigilance", v and (v .. " %") or "-", "vigilance", v and (v >= 70 and "#34B26E" or "#FF5F57") or nil),
      { type = "row", children = {
        { type = "button", id = "control", text = control and "Stop" or "Check", icon = "badge", grow = true },
        { type = "button", id = "hide", text = "Hide", icon = "close" },
      } },
    },
  })
end

local function set_visible(on)
  omsi.data.panel_visible = on
  ui.show(PANEL, on)
end

-- The check -------------------------------------------------------------------------------

local function stopped()
  return math.abs(omsi.speed() or 0) < 1
end

local function finish_control(reason)
  if not control then return end
  local c = control
  control = nil
  if reason then
    ui.toast(reason, { title = "Check interrupted", icon = "warning", color = "#F4B400" })
  else
    ui.toast(string.format("%d passenger(s) checked, %d without a ticket", c.index - 1, c.found),
      { title = "Check finished", icon = "check_circle", color = "#34B26E" })
  end
  show_panel()
end

local function check_next()
  if not control then return end
  if not stopped() then
    finish_control("The bus is moving: tickets are checked at a standstill.")
    return
  end
  local id = control.queue[control.index]
  if not id then
    finish_control()
    return
  end
  control.index = control.index + 1
  local k = known[id]
  if k and aboard[id] and not k.checked then
    k.checked = true
    session.checked = session.checked + 1
    if k.fraud then
      control.found = control.found + 1
      if omsi.util.random() * 100 < settings.refus_pct then
        session.refused = session.refused + 1
        ui.toast("The passenger refuses to pay. Report filed.",
          { title = "No ticket", icon = "error", color = "#FF5F57" })
      else
        session.caught = session.caught + 1
        session.fines = session.fines + settings.amende
        ui.toast("Fine of " .. money(settings.amende) .. " collected.",
          { title = "No ticket", icon = "payments", color = "#F4B400" })
      end
    end
  end
  show_panel()
  omsi.after(settings.duree, check_next)
end

local function start_control()
  if control then
    finish_control("Stopped by the driver.")
    return
  end
  if not omsi.has_vehicle() then return end
  if not stopped() then
    omsi.message("Stop the bus to check the tickets.", 3)
    return
  end
  local queue = {}
  for id in pairs(aboard) do
    local k = known[id]
    if k and not k.checked then queue[#queue + 1] = id end
  end
  if #queue == 0 then
    omsi.message("Everybody on board has been checked already.", 3)
    return
  end
  control = { queue = queue, index = 1, found = 0 }
  ui.toast(string.format("%d passenger(s) to check, about %s.", #queue, fmt.duration(#queue * settings.duree)),
    { title = "Ticket inspection", icon = "badge" })
  show_panel()
  omsi.after(settings.duree, check_next)
end

-- The inspector ---------------------------------------------------------------------------

local function inspector_check()
  inspector_on = false
  local found = 0
  for id in pairs(aboard) do
    local k = known[id]
    if k and k.fraud and not k.checked then
      k.checked = true
      found = found + 1
    end
  end
  session.inspector = session.inspector + found
  if found > 0 then
    ui.toast(string.format("The inspector found %d fare dodger(s) you had not checked.", found),
      { title = "Inspector's report", icon = "badge", color = "#FF8A65", seconds = 8 })
  else
    ui.toast("Everybody had a ticket. Good work!",
      { title = "Inspector's report", icon = "emoji_events", color = "#34B26E", seconds = 6 })
  end
  show_panel()
end

omsi.on("stop_arrive", function()
  if not settings.inspecteur or inspector_on then return end
  if omsi.util.random() * 100 < settings.inspecteur_pct then
    inspector_on = true
    ui.toast("An inspector gets on.", { title = "Inspection", icon = "badge", seconds = 5 })
    show_panel()
    omsi.after(45, inspector_check)
  end
end)

-- The passengers --------------------------------------------------------------------------

omsi.on("passenger_ticket", function(p)
  local fraud = false
  if (p.kind == "buy" or p.kind == "stamp") and omsi.util.random() * 100 < settings.fraude_pct then
    -- They get on as if they had a pass, but they have none.
    fraud = omsi.people.set_ticket(p.id, { kind = "none", tag = TAG_FRAUD }) == true
  end
  if not fraud then omsi.people.set_ticket(p.id, { tag = TAG_OK }) end
  known[p.id] = { fraud = fraud, checked = false }
  if fraud then session.frauds = session.frauds + 1 end
end)

omsi.on("ticket_sold", function(_, price)
  session.tickets = session.tickets + 1
  session.takings = session.takings + (price or 0)
  show_panel()
end)

-- Who is on board: looked at every second, to see who gets off without having been checked.
omsi.every(1, function()
  if not omsi.has_vehicle() then return end
  local now, count = {}, 0
  for _, p in ipairs(omsi.people.list(40)) do
    if p.aboard then
      now[p.id] = true
      count = count + 1
      if not known[p.id] then
        known[p.id] = { fraud = p.tag == TAG_FRAUD, checked = false }
      end
    end
  end
  for id in pairs(aboard) do
    if not now[id] then
      local k = known[id]
      if k and k.fraud and not k.checked then session.missed = session.missed + 1 end
      known[id] = nil
    end
  end
  aboard = now
  if count ~= aboard_count then
    aboard_count = count
    ui.update(PANEL, "unchecked", { text = tostring(unchecked_aboard()) })
  end
end)

-- End of duty: summary and history --------------------------------------------------------

-- Quote CSV fields and neutralize spreadsheet formula prefixes.
local function csv_cell(value)
  local text = tostring(value or "-")
  if text:match("^%s*[=+%-@]") or text:match("^[\t\r\n]") then
    text = "'" .. text
  end
  return '"' .. text:gsub('"', '""') .. '"'
end

local function save_history(line_name, tour)
  totals.duties = totals.duties + 1
  totals.takings = totals.takings + session.takings
  totals.fines = totals.fines + session.fines
  totals.caught = totals.caught + session.caught
  totals.missed = totals.missed + session.missed
  totals.inspector = totals.inspector + session.inspector
  omsi.storage.set("totals", totals)
  omsi.storage.save()

  if not omsi.files.exists("history.csv") then
    omsi.files.write("history.csv", "date;line;tour;tickets;takings;checked;fines;fines_amount;refused;missed;inspector\n")
  end
  local d = omsi.util.date()
  omsi.files.append("history.csv", string.format("%04d-%02d-%02d %02d:%02d;%s;%s;%d;%.2f;%d;%d;%.2f;%d;%d;%d\n",
    d.year, d.month, d.day, d.hour, d.minute, csv_cell(line_name), csv_cell(tour),
    session.tickets, session.takings, session.checked, session.caught, session.fines,
    session.refused, session.missed, session.inspector))
end

omsi.on("duty_end", function(line_name, tour)
  if session.tickets + session.checked + session.missed > 0 then
    save_history(line_name, tour)
    local v = vigilance()
    ui.toast(string.format("Takings %s, fines %s, %d fare dodger(s) missed. Vigilance: %s.",
      money(session.takings), money(session.fines), session.missed + session.inspector, v and (v .. " %") or "-"),
      { title = "Duty summary", icon = "receipt_long", seconds = 12 })
  end
  session = new_session()
  show_panel()
end)

-- Keys, menu, panel -----------------------------------------------------------------------

omsi.input.hotkey("Ctrl+KeyB", function() omsi.data.panel_visible = ui.toggle(PANEL) end)
omsi.input.hotkey("Ctrl+KeyK", start_control)

ui.set_menu_item("caisse", "Cash desk and ticket inspection", "confirmation_number")
omsi.on("menu_item", function(id)
  if id == "caisse" then
    set_visible(true)
  end
end)

omsi.on("ui_click", function(panel, element)
  if panel ~= PANEL then return end
  if element == "control" then start_control()
  elseif element == "hide" then set_visible(false) end
end)

omsi.on("vehicle", function()
  known, aboard, aboard_count = {}, {}, 0
  control = nil
  show_panel()
end)

show_panel()
