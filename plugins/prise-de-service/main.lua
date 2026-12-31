-- Prise de service réaliste
--
-- Avant de partir, le chauffeur suit une checklist comme dans un vrai dépôt : frein de
-- stationnement, électricité, moteur, montée en pression de l'air, feux, essai des
-- clignotants et du klaxon, girouette, portes, tour du véhicule. Le plugin coche tout seul ce
-- qu'il peut lire sur le bus. À la fin du service, une checklist de remisage suit.
--
-- La checklist s'ouvre quand on monte dans un bus froid ou qu'on prend un service.
-- Ctrl+J l'ouvre ou la ferme ; elle est aussi dans le menu pause (Échap).

local fmt, ui = omsi.fmt, omsi.ui
local PANEL = "checklist"

-- Déplacer la fenêtre ------------------------------------------------------------------
-- Le bouton aux 4 flèches donne la souris à la fenêtre : on la fait glisser, et la souris
-- revient au jeu dès qu'on la lâche. Sa place est gardée d'une partie à l'autre.

local place = omsi.storage.get("place") or { dx = 0, dy = 0 }
local place_saved = { dx = place.dx, dy = place.dy }
local function place_x(x) return x - place.dx end
local function place_y(y) return y + place.dy end

-- `removing` : la fenêtre va être retirée, la prochaine sera posée à sa nouvelle place.
local function remember_place(removing)
  local dx, dy = ui.moved(PANEL)
  if not dx then return end
  local total = { dx = place.dx + dx, dy = place.dy + dy }
  if total.dx ~= place_saved.dx or total.dy ~= place_saved.dy then
    place_saved = { dx = total.dx, dy = total.dy }
    omsi.storage.set("place", place_saved)
    omsi.storage.save()
  end
  if removing then place = total end
end

local moving
local function start_moving()
  local dx, dy = ui.moved(PANEL)
  moving = { dx = dx, dy = dy, since = omsi.time() }
  ui.focus(true)
  omsi.message("Faites glisser la fenêtre : la souris revient au jeu quand vous la lâchez.", 4)
end
omsi.every(0.2, function()
  local m = moving
  if not m then return end
  if not ui.focused() then moving = nil; remember_place(false); return end
  local dx, dy = ui.moved(PANEL)
  if dx ~= m.dx or dy ~= m.dy then m.dx, m.dy, m.changed = dx, dy, omsi.time() end
  local _, _, left = omsi.input.mouse()
  if (m.changed and not left and omsi.time() - m.changed > 0.3) or (not m.changed and omsi.time() - m.since > 15) then
    moving = nil
    ui.focus(false)
    remember_place(false)
  end
end)
omsi.every(5, function() remember_place(false) end)
omsi.on("stop", function() remember_place(false) end)

local settings = omsi.plugin.settings({
  { key = "auto", type = "bool", label = "Ouvrir la checklist en montant dans un bus froid", default = true },
  { key = "feux", type = "choice", label = "Feux de croisement exigés", choices = { "toujours", "la nuit", "jamais" }, default = "toujours" },
  { key = "attente_air", type = "number", label = "Montée en pression de l'air (s)", default = 30, min = 0, max = 180, step = 5 },
  { key = "var_pression", type = "text", label = "Variable de pression du bus (vide : minuterie)", default = "" },
  { key = "seuil_pression", type = "number", label = "Pression minimale (unité du bus)", default = 7, min = 0, max = 20, step = 0.5 },
  { key = "carburant", type = "number", label = "Carburant minimum au départ (L, 0 : pas exigé)", default = 40, min = 0, max = 300, step = 10 },
  { key = "fin_service", type = "bool", label = "Checklist de remisage en fin de service", default = true },
}, "Prise de service")

omsi.on("setting", function(key, value) settings[key] = value end)

local stats = omsi.storage.get("stats") or { done = 0, early = 0, best = nil, total_time = 0, parked = 0 }
stats.series, stats.best_series = stats.series or 0, stats.best_series or 0   -- prises de service sans départ trop tôt
local STATS = "chiffres"

-- État de la checklist en cours
local list = nil          -- { kind = "start" | "end", items, started, done_at, warned }
local seen = {}           -- ce qui s'est passé depuis l'ouverture : clignotants, klaxon
local engine_since = nil  -- temps de jeu où le moteur a démarré

local function is_night()
  local alt = omsi.sys("SunAlt")
  return alt ~= nil and alt < 0
end

local function lights_needed()
  if settings.feux == "toujours" then return true end
  if settings.feux == "la nuit" then return is_night() end
  return false
end

-- Chaque point : id, label, check() -> true / false / nil (nil : le bus ne le dit pas),
-- sticky (une fois fait, il reste fait), manual (le chauffeur le coche).

local function start_items()
  return {
    { id = "handbrake", label = "Frein de stationnement serré", sticky = true,
      check = function() return omsi.bus.handbrake() end },
    { id = "electrics", label = "Batterie et électricité", sticky = true,
      check = function() return omsi.bus.electrics() end },
    { id = "engine", label = "Moteur démarré", sticky = true,
      check = function() return omsi.bus.engine_running() end },
    { id = "air", label = "Pression d'air", sticky = true,
      check = function(item)
        local name = fmt.trim(settings.var_pression or "")
        if name ~= "" then
          local p = omsi.var(name)
          if p ~= nil then
            item.detail = string.format("%.1f / %.1f", p, settings.seuil_pression)
            return p >= settings.seuil_pression
          end
        end
        if not engine_since then
          item.detail = "moteur arrêté"
          return false
        end
        local left = settings.attente_air - (omsi.time() - engine_since)
        item.detail = left > 0 and string.format("encore %d s", math.ceil(left)) or nil
        return left <= 0
      end },
    { id = "lights", label = "Feux de croisement",
      check = function(item)
        if not lights_needed() then item.detail = "pas exigés"; return true end
        local h = omsi.bus.headlights()
        if h == nil then return nil end
        item.detail = nil
        return h >= 2
      end },
    { id = "indicators", label = "Essai des clignotants gauche et droit", sticky = true,
      check = function(item)
        if omsi.bus.indicator() == nil then return nil end
        item.detail = "G " .. (seen.left and "ok" or "-") .. "  D " .. (seen.right and "ok" or "-")
        return seen.left == true and seen.right == true
      end },
    { id = "horn", label = "Essai du klaxon", sticky = true,
      check = function() return seen.horn == true end },
    { id = "destination", label = "Girouette réglée", sticky = true,
      check = function(item)
        local name = omsi.bus.destination()
        if #omsi.bus.destinations() == 0 then return nil end
        item.detail = name
        return name ~= nil and name ~= ""
      end },
    { id = "doors", label = "Portes fermées",
      check = function()
        local open = omsi.bus.doors_open()
        if open == nil then return nil end
        return not open
      end },
    { id = "fuel", label = "Carburant suffisant",
      check = function(item)
        local litres = omsi.bus.fuel()
        if settings.carburant <= 0 or litres == nil then return nil end
        item.detail = string.format("%.0f / %.0f L", litres, settings.carburant)
        return litres >= settings.carburant
      end },
    { id = "walk", label = "Tour du véhicule (cliquer)", manual = true },
  }
end

local function end_items()
  return {
    { id = "stopped", label = "Bus à l'arrêt", check = function() return math.abs(omsi.speed()) < 1 end },
    { id = "empty", label = "Plus aucun passager à bord", check = function()
        local n = omsi.bus.passengers()
        if n == nil then return nil end
        return n == 0
      end },
    { id = "handbrake", label = "Frein de stationnement serré", check = function() return omsi.bus.handbrake() end },
    { id = "doors", label = "Portes fermées", check = function()
        local open = omsi.bus.doors_open()
        if open == nil then return nil end
        return not open
      end },
    { id = "lights", label = "Feux éteints", check = function()
        local h = omsi.bus.headlights()
        if h == nil then return nil end
        return h == 0
      end },
    { id = "engine", label = "Moteur coupé", check = function()
        local r = omsi.bus.engine_running()
        if r == nil then return nil end
        return not r
      end },
    { id = "electrics", label = "Électricité coupée", check = function()
        local e = omsi.bus.electrics()
        if e == nil then return nil end
        return not e
      end },
  }
end

-- Secondes avant le départ du trajet (négatif : l'heure est passée), pendant un service.
local function time_left()
  local d = omsi.duty.get()
  local now = omsi.world.time()
  if not d or not d.departure or not now then return nil end
  local left = (d.departure - now + 43200) % 86400 - 43200
  if left < -1800 or left > 7200 then return nil end
  return left
end

-- Le panneau -----------------------------------------------------------------------------

local function count_done()
  local done = 0
  for _, item in ipairs(list.items) do
    if item.ok then done = done + 1 end
  end
  return done
end

local function show_panel()
  if not list then
    remember_place(true)
    ui.remove(PANEL)
    return
  end
  local done, total = count_done(), #list.items
  local title = list.kind == "start" and "Prise de service" or "Remisage du bus"
  local children = {
    { type = "row", children = {
      { type = "icon", name = list.kind == "start" and "departure_board" or "garage", color = "#F47F30" },
      { type = "text", text = title, size = 16, weight = "bold", grow = true },
      { type = "badge", text = string.format("%d / %d", done, total), color = done == total and "#2E7D32" or "#F47F30" },
      { type = "button", id = "move", icon = "open_with", text = "" },
    } },
    { type = "bar", value = total > 0 and done / total or 0, color = done == total and "#34B26E" or "#F47F30" },
  }
  local left = list.kind == "start" and time_left() or nil
  if left then
    children[#children + 1] = { type = "row", align = "between", children = {
      { type = "text", text = left >= 0 and "Départ dans" or "Départ dépassé de", color = "#C8C8C8", grow = true },
      { type = "text", text = fmt.duration(math.abs(left)), weight = "bold", size = 18,
        color = left < 0 and "#FF5F57" or left < 120 and "#F4B400" or "#34B26E" },
    } }
  end
  for _, item in ipairs(list.items) do
    local color = item.ok and "#E8EAED" or "#9AA0A6"
    local row = { type = "row", id = item.manual and ("item_" .. item.id) or nil, clickable = item.manual or nil, children = {
      { type = "icon", name = item.ok and "check_circle" or "stop_circle", size = 18,
        color = item.ok and "#34B26E" or (item.na and "#5F6368" or "#9AA0A6") },
      { type = "text", text = item.label .. (item.na and " (non disponible)" or ""), color = color, grow = true, wrap = false },
    } }
    if item.detail and not item.ok then
      row.children[#row.children + 1] = { type = "text", text = item.detail, size = 12, color = "#F4B400" }
    end
    children[#children + 1] = row
  end
  if list.kind == "start" and list.warned then
    children[#children + 1] = { type = "box", color = "#FF5F57", children = {
      { type = "text", text = "Départ avant la fin de la checklist !", size = 13 },
    } }
  end
  children[#children + 1] = { type = "row", children = {
    { type = "text", text = "Durée : " .. fmt.duration(omsi.time() - list.started), size = 12, color = "#9AA0A6", grow = true },
    { type = "button", id = "stats", text = "Mes chiffres" },
    { type = "button", id = "close", text = "Fermer", icon = "close" },
  } }
  ui.set(PANEL, {
    anchor = "top_right", x = place_x(16), y = place_y(120), width = 340, accent = "#F47F30",
    draggable = true, grab = true, children = children,
  })
end

-- Les chiffres du chauffeur ---------------------------------------------------------------

local stats_open = false
local function show_stats()
  if not stats_open then ui.remove(STATS) return end
  local function line(label, value, color)
    return { type = "row", align = "between", children = {
      { type = "text", text = label, color = "#C8C8C8", grow = true },
      { type = "text", text = value, weight = "bold", color = color },
    } }
  end
  ui.set(STATS, { anchor = "center", x = 0, y = 0, width = 340, accent = "#F47F30", grab = true, draggable = true, children = {
    { type = "row", children = {
      { type = "icon", name = "departure_board", color = "#F47F30" },
      { type = "text", text = "Mes prises de service", size = 16, weight = "bold", grow = true },
    } },
    { type = "divider" },
    line("Checklists terminées", tostring(math.floor(stats.done))),
    line("Meilleur temps", stats.best and fmt.duration(stats.best) or "-", "#34B26E"),
    line("Temps moyen", stats.done > 0 and fmt.duration(stats.total_time / stats.done) or "-"),
    line("Départs trop tôt", tostring(math.floor(stats.early)), stats.early > 0 and "#FF8A65" or "#34B26E"),
    line("Série en cours sans départ trop tôt", tostring(math.floor(stats.series)), "#34B26E"),
    line("Meilleure série", tostring(math.floor(stats.best_series))),
    line("Bus remisés", tostring(math.floor(stats.parked))),
    { type = "button", id = "close", text = "Fermer", icon = "close" },
  } })
end

local function open(kind)
  seen = {}
  list = { kind = kind, items = kind == "start" and start_items() or end_items(), started = omsi.time() }
  show_panel()
end

local function close()
  list = nil
  show_panel()
end

local function complete()
  local took = omsi.time() - list.started
  if list.kind == "start" then
    stats.done = stats.done + 1
    stats.total_time = stats.total_time + took
    local record = not list.warned and (stats.best == nil or took < stats.best)
    if record then stats.best = took end
    if not list.warned then
      stats.series = stats.series + 1
      stats.best_series = math.max(stats.best_series, stats.series)
    end
    ui.toast(string.format("Checklist validée en %s%s. Bonne route !", fmt.duration(took), record and " (record)" or ""),
      { title = "Prise de service", icon = "check_circle", color = "#34B26E", seconds = 6 })
  else
    stats.parked = stats.parked + 1
    ui.toast("Le bus est remisé correctement. Fin de service !",
      { title = "Remisage", icon = "garage", color = "#34B26E", seconds = 6 })
  end
  omsi.storage.set("stats", stats)
  omsi.storage.save()
  list.done_at = omsi.time()
  show_panel()
  show_stats()
  local mine = list
  omsi.after(4, function()
    if list == mine then close() end
  end)
end

-- Mise à jour ----------------------------------------------------------------------------


omsi.every(0.5, function()
  if not list or list.done_at then return end
  if not omsi.has_vehicle() then close() return end

  for _, item in ipairs(list.items) do
    if not item.manual and not (item.sticky and item.ok) then
      local ok, result = pcall(item.check, item)
      if not ok then
        result = nil
      end
      if result == nil then
        item.ok, item.na = true, true   -- le bus ne le montre pas : on ne bloque pas dessus
      else
        item.ok, item.na = result == true, false
      end
    end
  end

  -- Un départ avant la fin de la checklist
  if list.kind == "start" and math.abs(omsi.speed()) > 3 and count_done() < #list.items then
    if not list.warned then
      list.warned = true
      stats.early = stats.early + 1
      stats.series = 0
      omsi.storage.set("stats", stats)
      omsi.game.notify("Vous partez avant d'avoir terminé la checklist de prise de service.", "warning", 6)
    end
  end

  if count_done() == #list.items then
    complete()
  else
    show_panel()
  end
end)

-- Ce que le plugin doit voir passer ----------------------------------------------------------

omsi.on("indicator", function(new)
  if new == "left" then seen.left = true end
  if new == "right" then seen.right = true end
end)
omsi.on("horn", function(down) if down then seen.horn = true end end)
omsi.on("engine_start", function() engine_since = omsi.time() end)
omsi.on("engine_stop", function() engine_since = nil end)

omsi.on("vehicle", function(name)
  engine_since = omsi.bus.engine_running() and omsi.time() - 3600 or nil
  if not name then close() return end
  if settings.auto and omsi.bus.engine_running() == false then open("start") end
end)

omsi.on("duty_start", function()
  -- un service enchaîné : la liste de remisage du précédent laisse la place à celle du départ
  if settings.auto and (not list or list.kind == "end") then open("start") end
end)

omsi.on("duty_end", function()
  if settings.fin_service and omsi.has_vehicle() then open("end") end
end)

omsi.on("ui_click", function(panel, element)
  if panel == STATS and element == "close" then stats_open = false; show_stats() return end
  if panel ~= PANEL or not list then return end
  if element == "move" then start_moving() return end
  if element == "stats" then stats_open = not stats_open; show_stats() return end
  if element == "close" then close() return end
  for _, item in ipairs(list.items) do
    if item.manual and element == "item_" .. item.id then
      item.ok = not item.ok
      show_panel()
    end
  end
end)

local function toggle()
  if list then close() else open("start") end
end

omsi.input.hotkey("Ctrl+KeyJ", toggle)
ui.set_menu_item("checklist", "Checklist de prise de service", "departure_board")
ui.set_menu_item("remisage", "Checklist de remisage", "garage")
ui.set_menu_item("chiffres", "Mes prises de service", "history")
omsi.on("menu_item", function(id)
  if id == "chiffres" then stats_open = true; show_stats() end
  if id == "checklist" then open("start") end
  if id == "remisage" then open("end") end
end)

-- Au chargement, le joueur est peut-être déjà dans un bus.
if omsi.has_vehicle() and omsi.bus.engine_running() then engine_since = omsi.time() - 3600 end
