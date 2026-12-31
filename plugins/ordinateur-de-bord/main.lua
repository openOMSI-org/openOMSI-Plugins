-- Ordinateur de bord (anciennement « Gestion du carburant »)
--
-- L'ordinateur de bord du bus : carburant, kilométrage et aides à la conduite :
--   * le réservoir en litres et en %, la consommation instantanée (L/100 km en roulant, L/h
--     au ralenti), la moyenne du trajet et du service, l'autonomie en km et en temps ;
--   * ce qu'il faut pour finir le service (distance restante de la ligne), avec une alerte
--     quand le réservoir ne suffira pas ;
--   * les alertes de réserve et de panne sèche, le ralenti trop long au terminus ;
--   * les pleins (détectés tout seuls), leur coût, la moyenne entre deux pleins ;
--   * une note d'éco-conduite (accélérations brutales, ralenti, pied au plancher) ;
--   * les statistiques de chaque bus (consommation moyenne, capacité du réservoir apprise) ;
--   * un réglage de réalisme qui fait consommer plus (ou moins) que le bus d'origine ;
--   * le compteur kilométrique de chaque bus, gardé d'une partie à l'autre (total, jour,
--     partiels A et B, entretien, heures moteur) ;
--   * un limiteur et un régulateur de vitesse (Ctrl+L, Ctrl+Maj+R, Ctrl+Page haut / bas ; touches au choix).
-- Ctrl et + montre ou cache la fenêtre, le bouton en haut passe en version compacte.

local fmt, ui = omsi.fmt, omsi.ui
local PANEL = "carburant"
local ORANGE, GREEN, RED, YELLOW, GREY, LIGHT, BLUE = "#F2A03D", "#34B26E", "#E5484D", "#F2A03D", "#B9C9E0", "#FFFFFF", "#5AA9F2"

local function money(x) return (string.format("%.2f €", x or 0):gsub("%.", ",")) end

local function pc(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, a, b, c, d = pcall(fn, ...)
  if ok then return a, b, c, d end
  return nil
end

-- Déplacer la fenêtre (comme les autres plugins Stalium) --------------------------------

local place = omsi.storage.get("place2") or { dx = 0, dy = 0 }
local place_saved = { dx = place.dx, dy = place.dy }
local function place_x(x) return x - place.dx end
local function place_y(y) return y - place.dy end   -- la fenêtre est accrochée en bas à droite

local function remember_place(removing)
  local ok, dx, dy = pcall(ui.moved, PANEL)
  if not ok or type(dx) ~= "number" or type(dy) ~= "number" then return end
  local total = { dx = place.dx + dx, dy = place.dy + dy }
  if total.dx ~= place_saved.dx or total.dy ~= place_saved.dy then
    place_saved = { dx = total.dx, dy = total.dy }
    omsi.storage.set("place2", place_saved)
    omsi.storage.save()
  end
  if removing then place = total end
end

local moving = nil
local function stop_moving(text)
  if not moving then return end
  moving = nil
  if ui.focused() then ui.focus(false) end
  remember_place(false)
  if text then omsi.message(text, 2) end
end
local function start_moving()
  local ok, dx, dy = pcall(ui.moved, PANEL)
  if not ok or type(dx) ~= "number" then dx, dy = 0, 0 end
  moving = { since = omsi.time(), dx = dx, dy = dy }
  ui.focus(true)
  omsi.message("Faites glisser la fenêtre : la souris revient au jeu dès que vous la lâchez.", 4)
end
omsi.every(0.2, function()
  if not moving then return end
  if not ui.focused() then moving = nil return end
  local ok, dx, dy = pcall(ui.moved, PANEL)
  if ok and type(dx) == "number" and (dx ~= moving.dx or dy ~= moving.dy) then
    moving.dx, moving.dy, moving.changed = dx, dy, omsi.time()
  end
  local _, _, left = omsi.input.mouse()
  if moving.changed and not left and omsi.time() - moving.changed > 0.3 then
    stop_moving("Fenêtre placée.")
  elseif not moving.changed and omsi.time() - moving.since > 15 then
    stop_moving()
  end
end)
omsi.every(5, function() remember_place(false) end)

-- Réglages -------------------------------------------------------------------------------

local settings = omsi.plugin.settings({
  { key = "montrer", type = "bool", label = "Montrer la fenêtre en montant dans un bus", default = true },
  { key = "compact", type = "bool", label = "Commencer en version compacte", default = false },
  { key = "unite", type = "choice", label = "Unité de consommation", choices = { "L/100 km", "km/L" }, default = "L/100 km" },
  { key = "prix", type = "number", label = "Prix du gazole (€/L)", default = 1.75, min = 0, max = 5, step = 0.05 },
  { key = "reserve", type = "number", label = "Alerte de réserve (% du réservoir)", default = 15, min = 5, max = 50, step = 5 },
  { key = "capacite", type = "number", label = "Capacité du réservoir (L, 0 : apprise)", default = 0, min = 0, max = 1000, step = 10 },
  { key = "multiplicateur", type = "number", label = "Réalisme : consommation × (1 = celle du bus)", default = 1, min = 0.25, max = 4, step = 0.25 },
  { key = "ralenti", type = "number", label = "Alerte de ralenti à l'arrêt (min, 0 : jamais)", default = 5, min = 0, max = 30, step = 1 },
  { key = "entretien", type = "number", label = "Entretien (vidange) tous les ... km", default = 15000, min = 1000, max = 100000, step = 1000 },
  { key = "limiteur", type = "number", label = "Limiteur : vitesse par défaut (km/h)", default = 50, min = 10, max = 120, step = 5 },
  { key = "pas", type = "number", label = "Limiteur et régulateur : pas des boutons + et - (km/h)", default = 5, min = 1, max = 10, step = 1 },
  { key = "tolerance", type = "number", label = "Limiteur intelligent : marge sur la limite de la route (km/h)", default = 0, min = 0, max = 15, step = 1 },
  { key = "bip", type = "bool", label = "Bip quand on dépasse le limiteur", default = true },
  { key = "conso_defaut", type = "number", label = "Consommation supposée tant qu'on ne sait pas (L/100 km)", default = 42, min = 10, max = 120, step = 1 },
}, "Ordinateur de bord")
omsi.on("setting", function(key, value) settings[key] = value end)

-- Données gardées ----------------------------------------------------------------------------

local fleet = omsi.storage.get("flotte") or {}       -- par bus : label, km, litres, cap, idle_l, refuels
local refuels = omsi.storage.get("pleins") or {}     -- les derniers pleins
local services = omsi.storage.get("services") or {}  -- les derniers services
local function save()
  omsi.storage.set("flotte", fleet)
  omsi.storage.set("pleins", refuels)
  omsi.storage.set("services", services)
  omsi.storage.save()
end

local function bus_key()
  local n = pc(omsi.bus.number)
  if n and n ~= "" then return "n" .. n end
  local f = pc(omsi.bus.file)
  if f and f ~= "" then return "f" .. f end
  return "bus"
end
local function bus_label()
  local n = pc(omsi.bus.number)
  if n and n ~= "" then return "Bus n° " .. n end
  local f = pc(omsi.bus.file)
  if f then return (f:match("([^/\\]+)%.bus$") or f) end
  return "Bus"
end
local function bus_stats()
  local k = bus_key()
  fleet[k] = fleet[k] or { label = bus_label(), km = 0, litres = 0, cap = nil, idle_l = 0, max_seen = 0 }
  return fleet[k]
end

local function clock() return pc(omsi.info_value, "clock") or 0 end

-- Le compteur kilométrique ----------------------------------------------------------------
-- Chaque bus a son compteur gardé d'une partie à l'autre : total, par jour, deux
-- partiels remis à zéro à la main, et l'entretien (vidange) tous les N km.

local function day_key()
  local y = pc(omsi.info_value, "year") or 0
  local d = pc(omsi.info_value, "day") or 0
  return string.format("%04d-%03d", y, d)
end

local function odo(b)
  if not b.odo then
    -- La première fois : le compteur part de celui du bus, s'il en a un.
    local o = pc(omsi.bus.odometer)
    local base = (type(o) == "number" and o > 0) and o or 0
    b.odo = { base = base, km = 0, days = {}, a = 0, b = 0, entretien = base,
      first = day_key(), max_speed = 0, hours = 0 }
  end
  return b.odo
end

local function odo_total(o) return (o.base or 0) + (o.km or 0) end

local function km_text(x, decimals)
  local n = math.floor(x * 10 ^ (decimals or 0) + 0.5) / 10 ^ (decimals or 0)
  local whole = math.floor(n)
  local str = tostring(whole):reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")
  if decimals and decimals > 0 then
    str = str .. string.format(",%0" .. decimals .. "d", math.floor((n - whole) * 10 ^ decimals + 0.5))
  end
  return str .. " km"
end

-- Mesures -----------------------------------------------------------------------------------

local function new_counter()
  return { km = 0, litres = 0, idle_s = 0, idle_l = 0, start = omsi.time(), start_clock = clock(), refuel_l = 0, cost = 0,
    jolts = 0, floor_s = 0, eco_penalty = 0 }
end

local trip = new_counter()      -- depuis qu'on est monté dans le bus
local duty = nil                -- le service en cours (ligne prise)
local last_fuel = nil
local window = {}               -- dernières secondes : { km, litres, t }
local chart = {}                -- L/100 km par tranche de 250 m
local slice = { km = 0, litres = 0 }
local inst = { l100 = nil, lh = nil }
local alerts = { reserve = false, critique = false, manque = false, idle = false }
local idle_since = nil
local remaining = nil           -- { km, at } : la distance qu'il reste à faire dans le service
local shown, compact, tab = true, false, 1

local function capacity()
  if settings.capacite and settings.capacite > 0 then return settings.capacite end
  local b = bus_stats()
  if b.cap then return b.cap end
  local f = pc(omsi.bus.fuel)
  return math.max(b.max_seen or 0, f or 0, 250) -- pas encore de plein complet : 250 L, ou plus si on a vu plus
end

local function avg_l100(c)
  if c and c.km > 2 then return c.litres / c.km * 100 end
  local b = bus_stats()
  if b.km > 10 then return b.litres / b.km * 100 end
  return nil
end

local function best_avg()
  return avg_l100(duty) or avg_l100(trip) or settings.conso_defaut
end

local function conso_text(l100)
  if not l100 or l100 <= 0 then return "-" end
  if settings.unite == "km/L" then return (string.format("%.2f km/L", 100 / l100):gsub("%.", ",")) end
  return (string.format("%.1f L/100", l100):gsub("%.", ","))
end

local function add_use(litres, km, idle, dt)
  for _, c in ipairs({ trip, duty }) do
    if c then
      c.litres = c.litres + litres
      c.km = c.km + km
      if idle then c.idle_s = c.idle_s + dt; c.idle_l = c.idle_l + litres end
    end
  end
  local b = bus_stats()
  b.litres = b.litres + litres
  b.km = b.km + km
  if idle then b.idle_l = (b.idle_l or 0) + litres end
end

local function on_refuel(litres, f)
  if litres < 1 then return end
  local b = bus_stats()
  local cost = litres * settings.prix
  for _, c in ipairs({ trip, duty }) do
    if c then c.refuel_l = c.refuel_l + litres; c.cost = c.cost + cost end
  end
  -- Les km et litres depuis le plein précédent de ce bus.
  local since_km = b.km - (b.last_refuel_km or 0)
  local since_l = b.litres - (b.last_refuel_l or 0)
  b.last_refuel_km, b.last_refuel_l = b.km, b.litres
  table.insert(refuels, 1, { when = fmt.clock(clock()), bus = b.label, litres = math.floor(litres + 0.5), cost = cost,
    km = math.floor(since_km + 0.5), l100 = since_km > 5 and (since_l / since_km * 100) or nil })
  while #refuels > 30 do table.remove(refuels) end
  b.refuel_started = f
  alerts.reserve, alerts.critique, alerts.manque = false, false, false
  ui.toast(string.format("Plein : %d L, %s", math.floor(litres + 0.5), money(cost)),
    { title = "Carburant", icon = "local_gas_station", color = GREEN, seconds = 5 })
  save()
end

omsi.every(0.5, function()
  if not pc(omsi.has_vehicle) then return end
  local v = math.abs(pc(omsi.speed) or 0)
  local o = odo(bus_stats())
  if pc(omsi.bus.engine_running) then o.hours = (o.hours or 0) + 0.5 / 3600 end
  if v < 0.5 or v > 250 then return end
  local km = v * 0.5 / 3600
  o.km = o.km + km
  o.a, o.b = (o.a or 0) + km, (o.b or 0) + km
  local k = day_key()
  o.days[k] = (o.days[k] or 0) + km
  if v > (o.max_speed or 0) then o.max_speed = v end
  local due = (o.entretien or 0) + settings.entretien
  if odo_total(o) >= due and not o.warned_due then
    o.warned_due = true
    pc(omsi.game.notify, string.format("%s : entretien dépassé (%s). Passez à l'atelier.", bus_label(), km_text(due)), "warning", 8)
  end
end)

-- On ne garde que les 14 derniers jours de chaque bus.
local function trim_days(o)
  local keys = {}
  for k in pairs(o.days) do keys[#keys + 1] = k end
  table.sort(keys)
  for i = 1, #keys - 14 do o.days[keys[i]] = nil end
end

-- La capacité : quand le plein s'arrête (le réservoir ne monte plus), c'est le maximum.
local filling = nil

omsi.every(0.5, function()
  if not pc(omsi.has_vehicle) then return end
  local f = pc(omsi.bus.fuel)
  if f == nil then return end
  local b = bus_stats()
  if f > (b.max_seen or 0) then b.max_seen = f end
  local dt = 0.5
  local v = math.abs(pc(omsi.speed) or 0)
  local km = v * dt / 3600
  local running = pc(omsi.bus.engine_running)

  if last_fuel == nil then last_fuel = f return end
  local d = last_fuel - f
  if d < -0.3 then
    -- Le réservoir monte : on fait le plein.
    filling = filling or { from = last_fuel, last = omsi.time() }
    filling.to, filling.last = f, omsi.time()
    last_fuel = f
    return
  end
  if filling and omsi.time() - filling.last > 3 then
    local litres = (filling.to or f) - filling.from
    if litres > 0.9 * (capacity() - filling.from) and litres > 20 then
      b.cap = math.max(b.cap or 0, math.floor((filling.to or f) + 0.5)) -- plein complet : c'est la capacité
    end
    on_refuel(litres, f)
    filling = nil
  end
  if filling then return end

  -- Le réalisme : le bus consomme `multiplicateur` fois ce que ses scripts consomment.
  if d > 0 and settings.multiplicateur ~= 1 then
    local extra = d * (settings.multiplicateur - 1)
    local target = math.max(0, f - extra)
    if pc(omsi.set_var, "engine_tank_content", target) then
      f = target
      d = last_fuel - f
    end
  end
  if d < 0 then d = 0 end
  last_fuel = f

  local idle = running and v < 1
  add_use(d, km, idle, dt)

  -- Fenêtre glissante de 20 s pour l'instantané.
  table.insert(window, { km = km, l = d, t = omsi.time() })
  while #window > 0 and omsi.time() - window[1].t > 20 do table.remove(window, 1) end
  local wkm, wl, wt = 0, 0, 0
  for _, w in ipairs(window) do wkm, wl = wkm + w.km, wl + w.l end
  if #window > 1 then wt = window[#window].t - window[1].t + dt end
  if wkm > 0.05 then inst.l100 = wl / wkm * 100 else inst.l100 = nil end
  if wt > 0 then inst.lh = wl / wt * 3600 end

  -- Le graphique : une valeur tous les 250 m.
  slice.km, slice.litres = slice.km + km, slice.litres + d
  if slice.km >= 0.25 then
    chart[#chart + 1] = math.min(150, slice.litres / slice.km * 100)
    while #chart > 80 do table.remove(chart, 1) end
    slice = { km = 0, litres = 0 }
  end

  -- Éco-conduite : pied au plancher à basse vitesse.
  local throttle = pc(omsi.bus.controls)
  for _, c in ipairs({ trip, duty }) do
    if c and type(throttle) == "number" and throttle > 0.95 and v < 40 then c.floor_s = c.floor_s + dt end
  end

  -- Le ralenti à l'arrêt.
  if idle then idle_since = idle_since or omsi.time() else idle_since = nil; alerts.idle = false end
  if idle_since and settings.ralenti > 0 and not alerts.idle and omsi.time() - idle_since > settings.ralenti * 60 then
    alerts.idle = true
    pc(omsi.game.notify, string.format("Moteur au ralenti depuis %d min : coupez-le au terminus (%.1f L/h).",
      settings.ralenti, inst.lh or 3), "info", 6)
  end

  -- La réserve.
  local pct = f / capacity() * 100
  if pct < 5 and not alerts.critique then
    alerts.critique = true
    pc(omsi.game.notify, string.format("Panne sèche imminente : %.0f L ! Rentrez faire le plein.", f), "alert", 8)
  elseif pct < settings.reserve and not alerts.reserve then
    alerts.reserve = true
    pc(omsi.game.notify, string.format("Réserve : %.0f L (%d %%), environ %d km d'autonomie.", f, math.floor(pct),
      math.floor(f / best_avg() * 100)), "warning", 6)
  end
end)

-- Ce qu'il reste à rouler dans le service : les arrêts restants, à vol d'oiseau × 1,3.
local function dist(a, b)
  if not (a and b and a.x and b.x and a.y and b.y) then return 0 end
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

local function compute_remaining()
  local d = pc(omsi.duty.get)
  if type(d) ~= "table" then remaining = nil return end
  local metres, prev = 0, nil
  for _, s in ipairs(pc(omsi.duty.stops) or {}) do
    if not s.passed then
      if prev then metres = metres + dist(prev, s) end
      prev = s
    end
  end
  for t = (d.trip or 1) + 1, (d.trips or 0) do
    local p2 = nil
    for _, s in ipairs(pc(omsi.duty.trip_stops, t) or {}) do
      if p2 then metres = metres + dist(p2, s) end
      p2 = s
    end
  end
  remaining = { km = metres * 1.3 / 1000, trips = math.max(0, (d.trips or 1) - (d.trip or 1)) }
  local f = pc(omsi.bus.fuel)
  if f and remaining.km > 0 then
    local need = remaining.km * best_avg() / 100
    remaining.need = need
    if need > f - capacity() * 0.05 and not alerts.manque then
      alerts.manque = true
      pc(omsi.game.notify, string.format("Il faut environ %.0f L pour finir le service et il en reste %.0f : prévoyez un plein.", need, f), "warning", 8)
    end
  end
end
omsi.every(30, compute_remaining)

-- Éco-conduite ---------------------------------------------------------------------------------

local function eco(c)
  if not c then return nil end
  local s = 100
  s = s - math.min(30, c.jolts * 2)
  s = s - math.min(25, math.floor(c.floor_s / 10))
  local idle_min = c.idle_s / 60
  s = s - math.min(25, math.max(0, math.floor(idle_min - 3)))
  local b = bus_stats()
  local mine = avg_l100(c)
  if mine and b.km > 30 then
    local ref = b.litres / b.km * 100
    if mine < ref * 0.92 then s = s + 5 elseif mine > ref * 1.1 then s = s - 10 end
  end
  return math.max(0, math.min(100, s))
end

local function eco_color(s)
  if not s then return GREY end
  if s >= 85 then return GREEN end
  if s >= 65 then return YELLOW end
  return RED
end

omsi.on("jolt", function(along)
  if type(along) == "number" and along > 0 then
    for _, c in ipairs({ trip, duty }) do if c then c.jolts = c.jolts + 1 end end
  end
end)

local function txt(t, color, size, weight)
  return { type = "text", text = t, color = color or LIGHT, size = size or 13, weight = weight }
end

-- Régulateur et limiteur de vitesse ----------------------------------------------------------
-- Le régulateur est celui du jeu (omsi.bus.set_cruise, openOMSI 0.3.55 ou plus) : il tient
-- l'accélérateur et le frein. Le jeu n'a pas de limiteur : le plugin réduit lui-même la force
-- du moteur à l'approche de la vitesse choisie. Avant la 1.5, le plugin attendait un limiteur
-- et un état du régulateur que le jeu n'a pas : le limiteur ne faisait rien et le régulateur
-- ne se coupait plus.

local function has_cruise() return pc(omsi.game.has, "bus.set_cruise") == true end

local function lane_limit() return pc(omsi.map.speed_limit) end

local assist = { lim_on = false, lim_kmh = nil, cr_on = false, cr_kmh = nil, last_cr = nil, smart = false,
  lane = nil, over_since = nil, last_beep = -100, cr_since = 0 }

local function lim_target()
  if assist.smart and assist.lane and assist.lane > 0 then return math.floor(assist.lane + settings.tolerance + 0.5) end
  return math.floor((assist.lim_kmh or settings.limiteur) + 0.5)
end

local function cr_target()
  local t = assist.cr_kmh or 0
  if assist.lim_on then t = math.min(t, lim_target()) end
  return math.floor(t + 0.5)
end

local function apply_assist()
  if not has_cruise() then return true end
  -- pour couper, le jeu veut « rien » : un zéro est refusé
  if not assist.cr_on then return omsi.bus.set_cruise(nil) end
  assist.cr_since = omsi.time()
  return omsi.bus.set_cruise(cr_target())
end

local function cruise_off(why)
  if not assist.cr_on then return end
  assist.cr_on = false
  apply_assist()
  if why then omsi.message("Régulateur coupé : " .. why .. ".", 3) end
end

local function cruise_on(kmh)
  local v = math.abs(pc(omsi.speed) or 0)
  kmh = kmh or v
  if kmh < 20 then omsi.message("Le régulateur se met à partir de 20 km/h.", 3) return end
  if pc(omsi.bus.doors_open) then omsi.message("Fermez les portes d'abord.", 3) return end
  assist.cr_kmh = math.floor(kmh + 0.5)
  assist.last_cr = assist.cr_kmh
  assist.cr_on = true
  if apply_assist() == false then
    assist.cr_on = false
    omsi.message("Le jeu refuse le régulateur à cette vitesse.", 3)
    return
  end
  omsi.message(string.format("Régulateur : %d km/h%s", cr_target(), has_cruise() and "" or " (aide : suivez l'indication)"), 3)
end

local function limiter_toggle()
  assist.lim_on = not assist.lim_on
  if assist.lim_on and not assist.lim_kmh then assist.lim_kmh = settings.limiteur end
  apply_assist()
  omsi.message(assist.lim_on and string.format("Limiteur : %d km/h", lim_target()) or "Limiteur coupé.", 3)
end

local function cruise_toggle()
  if assist.cr_on then cruise_off("à la demande") else cruise_on() end
end

local function bump(delta)
  if assist.cr_on then
    assist.cr_kmh = math.max(20, math.min(130, (assist.cr_kmh or 30) + delta))
    assist.last_cr = assist.cr_kmh
    omsi.message(string.format("Régulateur : %d km/h", cr_target()), 2)
  else
    assist.lim_kmh = math.max(10, math.min(130, (assist.lim_kmh or settings.limiteur) + delta))
    if assist.smart then assist.smart = false end
    omsi.message(string.format("Limiteur : %d km/h%s", assist.lim_kmh, assist.lim_on and "" or " (éteint)"), 2)
  end
  apply_assist()
end

omsi.on("speed_limit", function(kmh)
  assist.lane = type(kmh) == "number" and kmh or nil
  if assist.smart then apply_assist() end
end)

local function beep()
  if not settings.bip then return end
  if omsi.time() - assist.last_beep < 1.2 then return end
  assist.last_beep = omsi.time()
  if not pc(omsi.audio.play, "bip.wav", { volume = 0.6 }) then omsi.message("Limiteur dépassé !", 1) end
end

omsi.every(0.2, function()
  if not pc(omsi.has_vehicle) then return end
  local v = math.abs(pc(omsi.speed) or 0)
  local lane = lane_limit()
  if lane and lane ~= assist.lane then
    assist.lane = lane
    if assist.smart then apply_assist() end
  end
  -- Le régulateur se coupe aux portes, au frein de stationnement, au frein (le jeu le dit).
  if assist.cr_on then
    if pc(omsi.bus.doors_open) then cruise_off("portes ouvertes")
    elseif pc(omsi.bus.handbrake) then cruise_off("frein de stationnement")
    elseif has_cruise() then
      -- le frein (ou la touche du jeu) l'a coupé : l'affichage suit
      if omsi.bus.cruise() == nil and omsi.time() - assist.cr_since > 0.5 then
        assist.cr_on = false
        omsi.message("Régulateur coupé.", 3)
      end
    else
      local _, brake = pc(omsi.bus.controls)
      if type(brake) == "number" and brake > 0.05 then cruise_off("frein") end
    end
  end
  -- Mis avec la touche du jeu (0 du pavé numérique) : le panneau le montre aussi.
  if not assist.cr_on and has_cruise() then
    local kmh = omsi.bus.cruise()
    if kmh then
      assist.cr_on, assist.cr_since = true, omsi.time()
      assist.cr_kmh = math.floor(kmh + 0.5)
      assist.last_cr = assist.cr_kmh
      if assist.lim_on and assist.cr_kmh > lim_target() then apply_assist() end
    end
  end
  -- Le limiteur dépassé : un bip.
  if assist.lim_on and v > lim_target() + 2 then
    assist.over_since = assist.over_since or omsi.time()
    if v > lim_target() + 5 then beep() end
  else
    assist.over_since = nil
  end
end)

-- Le limiteur qui bloque : après les scripts du bus, le plugin
-- réduit la force motrice qu'ils ont calculée (M_Wheel) à l'approche de la vitesse, et en
-- descente ajoute un peu de freinage (Brakeforce, en newtons). La physique du bus lit ces
-- deux valeurs à l'image suivante.
omsi.on("frame", function(dt)
  if not assist.lim_on then assist.blocking = false return end
  local v = omsi.bus.velocity()
  if type(v) ~= "number" or v <= 0 then assist.blocking = false return end
  local target = lim_target()
  local blocking = false
  local m = pc(omsi.var, "M_Wheel")
  if type(m) == "number" and m > 0 then
    local f = math.max(0, math.min(1, (target - v) / 3))
    if f < 1 then
      pc(omsi.set_var, "M_Wheel", m * f)
      blocking = true
    end
  end
  if v > target + 1.5 then
    local mass = pc(omsi.bus.mass) or 15000
    local b = pc(omsi.var, "Brakeforce")
    if type(b) == "number" then
      local want = mass * math.min(1.2, 0.25 * (v - target - 1.5)) -- jusqu'à 1,2 m/s²
      if want > b then pc(omsi.set_var, "Brakeforce", want) end
      blocking = true
    end
  end
  assist.blocking = blocking
end)

-- Le panneau --------------------------------------------------------------------------------
-- Le style des plugins Stalium : fond bleu nuit, bleu Stalium, texte blanc. L'orange et le
-- rouge sont réservés à ce qui demande l'attention.

local NIGHT, STALIUM, CARD, TRACK = "#0B2A58F2", "#0769CF", "#8FB8EA", "#FFFFFF22"

local function text(t, size, color, weight, extra)
  local e = { type = "text", text = t, size = size or 13, color = color or LIGHT, weight = weight, wrap = false }
  for k, v in pairs(extra or {}) do e[k] = v end
  return e
end
local function icon(name, color, size) return { type = "icon", name = name, color = color or LIGHT, size = size or 18 } end
local function row(children, gap, align) return { type = "row", gap = gap, align = align, children = children } end
local function card(children, color, gap) return { type = "box", color = color or CARD, gap = gap or 6, children = children } end
local function space() return { type = "space", grow = true } end
local function badge(t, color) return { type = "badge", text = t, color = color, text_color = "#FFFFFF", weight = "bold" } end
local function bar(v, color, height)
  return { type = "bar", value = math.max(0, math.min(1, v)), color = color, background = TRACK, height = height or 6 }
end
local function line(name, val, color)
  return row({ text(name, 13, GREY, nil, { grow = true }), text(val, 13, color, "bold") })
end
-- Une petite case : le nom au-dessus, la valeur en gros dessous.
local function tile(name, val, color)
  return { type = "box", color = CARD, grow = true, gap = 2, children = {
    text(name, 11, GREY), text(val, 17, color, "bold") } }
end
local function comma(f, x) return (string.format(f, x):gsub("%.", ",")) end

local function fuel_state()
  local f = pc(omsi.bus.fuel)
  if type(f) ~= "number" then return nil end   -- bus électrique, ou sans jauge lisible
  local cap = capacity()
  local pct = math.max(0, math.min(1, f / cap))
  return { f = f, cap = cap, pct = pct, km = f / best_avg() * 100,
    color = pct * 100 < 5 and RED or pct * 100 < settings.reserve and ORANGE or GREEN }
end

local function now_text()
  if math.abs(pc(omsi.speed) or 0) > 3 then return conso_text(inst.l100) end
  return inst.lh and comma("%.1f L/h", inst.lh) or "-"
end

local function tip()
  if idle_since and omsi.time() - idle_since > 120 then return "Au terminus, coupez le moteur." end
  local c = duty or trip
  if c.floor_s > 60 then return "Accélérez plus doucement : à fond, le bus consomme beaucoup plus." end
  if c.jolts > 5 then return "Accélérations trop fortes : appuyez petit à petit." end
end

-- Route : la vitesse, le limiteur et le régulateur ------------------------------------------

local function aid_card(o)
  return card({
    row({ icon(o.icon, o.on and o.color or GREY, 20), text(o.name, 14, LIGHT, "bold"),
      o.on and badge(o.state or "MARCHE", o.color) or nil, space(),
      text(o.kmh, 20, o.on and LIGHT or GREY, "bold"), text("km/h", 11, GREY) }),
    text(o.note, 12, o.note_color or GREY),
    row(o.buttons),
  }, o.on and o.color or CARD)
end

local function road_page(children, fuel)
  local v = math.abs(pc(omsi.speed) or 0)
  local lane = assist.lane
  local over_lane = lane and v > lane + 3
  local over_lim = assist.lim_on and v > lim_target() + 4
  local color = over_lim and RED or over_lane and ORANGE or BLUE
  children[#children + 1] = card({
    row({ text(string.format("%.0f", v), 44, over_lim and RED or over_lane and ORANGE or LIGHT, "bold"),
      text("km/h", 14, GREY), space(),
      lane and text("limite", 12, GREY) or nil,
      lane and { type = "badge", text = string.format(" %.0f ", lane), color = "#FFFFFF", text_color = "#D92D20", weight = "bold" } or nil }),
    bar(v / math.max(60, (lane or 50) * 1.5), color, 8),
  }, color)
  children[#children + 1] = row({
    tile("Carburant", fuel and string.format("%.0f L", fuel.f) or "-", fuel and fuel.color ~= GREEN and fuel.color or nil),
    tile("Autonomie", fuel and string.format("%.0f km", fuel.km) or "-"),
    tile("Consommation", fuel and now_text() or "-", BLUE),
  }, 6)

  children[#children + 1] = aid_card({ icon = "speed", name = "Limiteur", on = assist.lim_on, color = over_lim and RED or ORANGE,
    state = assist.smart and "AUTO" or nil, kmh = tostring(lim_target()),
    note = pc(omsi.var, "M_Wheel") == nil and "Ce bus ne se laisse pas brider : bip seulement."
      or not assist.lim_on and "Le bus ne dépasse pas cette vitesse." or over_lim and "Vitesse dépassée : freinez."
      or assist.blocking and "Il retient le bus." or assist.smart and "Il suit la limite de la route." or "Prêt.",
    note_color = over_lim and RED or nil,
    buttons = {
      { type = "button", id = "lim_toggle", text = assist.lim_on and "Couper" or "Activer", icon = "power_settings_new", color = assist.lim_on and "#8A5A16" or STALIUM, grow = true },
      { type = "button", id = "lim_smart", text = assist.smart and "Limite route : oui" or "Limite route : non", color = assist.smart and STALIUM or "#2B5A9B" },
    } })

  local note = "À partir de 20 km/h. Le frein le coupe."
  if assist.cr_on then
    note = "Il garde la vitesse. Le frein le coupe."
    if not has_cruise() then
      local t = cr_target()
      note = v < t - 2 and "Accélérez." or v > t + 2 and "Relâchez l'accélérateur." or "Gardez cette allure."
    end
  end
  children[#children + 1] = aid_card({ icon = "autorenew", name = "Régulateur", on = assist.cr_on, color = GREEN,
    kmh = assist.cr_on and tostring(cr_target()) or assist.last_cr and tostring(assist.last_cr) or "–", note = note,
    buttons = {
      { type = "button", id = "cr_toggle", text = assist.cr_on and "Couper" or "Activer", icon = "power_settings_new", color = assist.cr_on and "#1F7A4A" or STALIUM, grow = true },
      { type = "button", id = "cr_resume", text = "Reprendre", icon = "play_arrow", color = "#2B5A9B" },
    } })
  children[#children + 1] = row({
    { type = "button", id = "moins", text = string.format("%d km/h", settings.pas), icon = "remove", color = "#2B5A9B", grow = true },
    { type = "button", id = "plus", text = string.format("%d km/h", settings.pas), icon = "add", color = "#2B5A9B", grow = true },
  })
end

-- Carburant ---------------------------------------------------------------------------------

local function fuel_page(children, fuel)
  if not fuel then
    children[#children + 1] = card({ row({ icon("bolt", BLUE), text("Pas de jauge de carburant sur ce bus", 13, LIGHT, "bold") }),
      text("Bus électrique, ou jauge que le jeu ne sait pas lire.", 12, GREY) })
    return
  end
  local learnt = bus_stats().cap or settings.capacite > 0
  children[#children + 1] = card({
    row({ icon("local_gas_station", fuel.color, 24), text(string.format("%.0f L", fuel.f), 28, LIGHT, "bold"),
      text(string.format("sur %s%.0f L", learnt and "" or "environ ", fuel.cap), 12, GREY), space(),
      text(string.format("%.0f %%", fuel.pct * 100), 20, fuel.color, "bold") }),
    bar(fuel.pct, fuel.color, 10),
  }, fuel.color)
  children[#children + 1] = row({
    tile("Autonomie", string.format("%.0f km", fuel.km)),
    tile("En ce moment", now_text(), BLUE),
    tile("Moyenne", conso_text(avg_l100(trip))),
  }, 6)
  if remaining and remaining.km > 0 then
    local need = remaining.need or 0
    local ok = need <= fuel.f - fuel.cap * 0.05
    children[#children + 1] = card({ row({ icon(ok and "check_circle" or "warning", ok and GREEN or RED),
      text(ok and string.format("Assez pour finir le service (environ %.0f L)", need)
        or string.format("Pas assez pour finir : il faut environ %.0f L", need), 13, LIGHT, "bold", { grow = true, wrap = true }) }) }, ok and GREEN or RED)
  end
  if #chart > 1 then
    children[#children + 1] = text("Consommation sur les derniers kilomètres (L/100 km)", 12, GREY)
    children[#children + 1] = { type = "chart", values = chart, min = 0, height = 44, color = BLUE, fill = true }
  end
  if #refuels > 0 then
    local rows, cost = {}, 0
    for i, p in ipairs(refuels) do
      cost = cost + (p.cost or 0)
      if i <= 4 then rows[i] = { p.when or "-", tostring(p.bus or "-"), string.format("%.0f L", p.litres or 0), money(p.cost) } end
    end
    children[#children + 1] = { type = "table", columns = { "Heure", "Bus", "Plein", "Coût" }, rows = rows,
      widths = { 1, 1.6, 1, 1.2 }, aligns = { "left", "left", "right", "right" }, size = 12 }
    children[#children + 1] = line("Total dépensé", money(cost))
  end
  children[#children + 1] = { type = "button", id = "plein", text = "Faire le plein", icon = "local_gas_station", color = STALIUM }
end

-- Service -----------------------------------------------------------------------------------

local function counter_card(c, title)
  local s = eco(c) or 0
  local color = s >= 85 and GREEN or s >= 65 and ORANGE or RED
  return card({
    row({ text(title, 14, LIGHT, "bold", { grow = true }), text("Éco", 12, GREY), text(string.format("%.0f / 100", s), 16, color, "bold") }),
    bar(s / 100, color),
    line("Distance", comma("%.1f km", c.km)),
    line("Carburant", comma("%.1f L", c.litres) .. "  ·  " .. money(c.litres * settings.prix)),
    line("Moyenne", conso_text(avg_l100(c))),
    line("Moteur au ralenti", fmt.duration(c.idle_s), c.idle_s > 600 and ORANGE or nil),
    line("Accélérations fortes", tostring(math.floor(c.jolts)), c.jolts > 5 and ORANGE or nil),
    line("Accélérateur à fond", fmt.duration(c.floor_s), c.floor_s > 60 and ORANGE or nil),
  }, color, 5)
end

local function duty_page(children)
  if duty then
    children[#children + 1] = counter_card(duty, "Service, ligne " .. tostring(duty.line or "?"))
  else
    children[#children + 1] = text("Prenez un service pour le suivre ici.", 13, GREY)
  end
  children[#children + 1] = counter_card(trip, "Depuis la montée dans le bus")
  local t = tip()
  if t then children[#children + 1] = card({ row({ icon("info", BLUE), text(t, 13, LIGHT, nil, { grow = true, wrap = true }) }) }, BLUE) end
  if #services > 0 then
    local rows = {}
    for i = 1, math.min(4, #services) do
      local p = services[i]
      rows[i] = { tostring(p.line or "-"), comma("%.1f km", p.km or 0), conso_text(p.l100), string.format("%.0f", p.eco or 0) }
    end
    children[#children + 1] = text("Derniers services", 12, GREY)
    children[#children + 1] = { type = "table", columns = { "Ligne", "Distance", "Moyenne", "Éco" }, rows = rows,
      widths = { 1, 1.2, 1.4, 0.7 }, aligns = { "left", "right", "right", "right" }, size = 12 }
  end
end

-- Bus : le compteur, l'entretien et les autres bus --------------------------------------------

local function bus_page(children)
  local o = odo(bus_stats())
  trim_days(o)
  children[#children + 1] = card({
    row({ text("Compteur total", 12, GREY, nil, { grow = true }), text(bus_label(), 12, GREY) }),
    text(km_text(odo_total(o)), 28, LIGHT, "bold"),
  }, BLUE, 2)
  children[#children + 1] = row({
    tile("Aujourd'hui", km_text(o.days[day_key()] or 0, 1)),
    tile("Heures moteur", string.format("%d h %02d", math.floor(o.hours or 0), math.floor(((o.hours or 0) % 1) * 60))),
    tile("Vitesse max", string.format("%.0f km/h", o.max_speed or 0)),
  }, 6)
  children[#children + 1] = card({
    row({ text("Partiel A", 13, GREY), text(km_text(o.a or 0, 1), 15, LIGHT, "bold", { grow = true }),
      { type = "button", id = "raz_a", text = "Remettre à 0", icon = "restart_alt", color = "#2B5A9B" } }),
    row({ text("Partiel B", 13, GREY), text(km_text(o.b or 0, 1), 15, LIGHT, "bold", { grow = true }),
      { type = "button", id = "raz_b", text = "Remettre à 0", icon = "restart_alt", color = "#2B5A9B" } }),
  })
  local left = (o.entretien or 0) + settings.entretien - odo_total(o)
  local color = left < 0 and RED or left < 1000 and ORANGE or GREEN
  children[#children + 1] = card({
    row({ icon("build", color), text("Entretien", 14, LIGHT, "bold", { grow = true }),
      text(left >= 0 and "dans " .. km_text(left) or "dépassé de " .. km_text(-left), 13, color, "bold") }),
    bar(1 - left / settings.entretien, color),
    { type = "button", id = "entretien", text = "Entretien fait", icon = "check", color = "#2B5A9B" },
  }, color)
  local keys = {}
  for k in pairs(fleet) do keys[#keys + 1] = k end
  if #keys > 1 then
    local function total(b) return b.odo and odo_total(b.odo) or b.km or 0 end
    table.sort(keys, function(a, b)
      local ta, tb = total(fleet[a]), total(fleet[b])
      if ta ~= tb then return ta > tb end
      return a < b
    end)
    local rows = {}
    for i = 1, math.min(5, #keys) do
      local b = fleet[keys[i]]
      rows[i] = { { text = tostring(b.label or keys[i]), color = keys[i] == bus_key() and BLUE or LIGHT }, km_text(total(b)),
        (b.km or 0) > 2 and conso_text(b.litres / b.km * 100) or "-" }
    end
    children[#children + 1] = text(string.format("Mes bus (%d)", #keys), 12, GREY)
    children[#children + 1] = { type = "table", columns = { "Bus", "Compteur", "Moyenne" }, rows = rows,
      widths = { 1.5, 1, 1.1 }, aligns = { "left", "right", "right" }, size = 12 }
  end
  children[#children + 1] = text("Ordinateur de bord 1.6.0", 11, GREY, nil, { align = "center" })
end

-- Touches : les raccourcis, au clavier et au volant --------------------------------------------
-- Chaque action a une touche et, si on veut, un bouton de volant ou de manette. Les deux se
-- changent ici : on clique sur « Changer », puis on appuie sur ce qu'on veut.

local ACTIONS = {   -- nom, texte, touche au départ
  { "limiteur", "Limiteur : activer / couper", "Ctrl+KeyL" },
  { "route", "Suivre la limite de la route", "Ctrl+Shift+KeyL" },
  { "regulateur", "Régulateur : activer / couper", "Ctrl+Shift+KeyR" },
  { "reprendre", "Régulateur : reprendre", "Ctrl+Shift+KeyT" },
  { "plus", "Plus vite", "Ctrl+PageUp" },
  { "moins", "Moins vite", "Ctrl+PageDown" },
  { "fenetre", "Montrer / cacher la fenêtre", "Ctrl+Equal" },
  { "petit", "Petite / grande fenêtre", "Ctrl+Shift+KeyB" },
  { "page", "Page suivante", "Ctrl+Shift+KeyN" },
}
local keys = omsi.storage.get("touches") or {}      -- action -> touche choisie ("" : aucune)
local wheel = omsi.storage.get("volant") or {}      -- action -> { volant, bouton }
local learning                                      -- { action, depuis } : on attend un appui

local function key_of(a) return keys[a[1]] or a[3] end

-- Le jeu nomme les touches selon leur place sur un clavier anglais.
local AZERTY = { A = "Q", Q = "A", Z = "W", W = "Z", M = "," }
local NAMES = { Equal = "+", NumpadAdd = "+ (pavé)", PageUp = "Page haut", PageDown = "Page bas", Shift = "Maj", Semicolon = "M",
  ArrowUp = "Haut", ArrowDown = "Bas", ArrowLeft = "Gauche", ArrowRight = "Droite", Space = "Espace", Home = "Début", End = "Fin",
  Insert = "Inser", Delete = "Suppr" }
local function key_text(combo)
  if combo == "" then return "aucune" end
  local s = pc(omsi.game.settings)
  local french = type(s) == "table" and tostring(s.language):lower():find("^fr") ~= nil
  local out = {}
  for part in combo:gmatch("[^+]+") do
    local letter = part:match("^Key(%u)$")
    if letter then part = french and AZERTY[letter] or letter
    elseif part:match("^Digit") then part = part:sub(6)
    elseif part:match("^Numpad%d") then part = part:sub(7) .. " (pavé)"
    elseif part == "Semicolon" and not french then part = ";"
    else part = NAMES[part] or part end
    out[#out + 1] = part
  end
  return table.concat(out, " + ")
end

local function keys_page(children)
  children[#children + 1] = text(learning and "Appuyez sur la touche ou le bouton du volant…" or "Au clavier ou au volant : cliquez, puis appuyez.", 12,
    learning and ORANGE or GREY, learning and "bold" or nil)
  local rows = {}
  for _, a in ipairs(ACTIONS) do
    local mine = learning and learning.action == a[1]
    local w = wheel[a[1]]
    rows[#rows + 1] = row({
      { type = "text", text = a[2], size = 13, color = mine and ORANGE or LIGHT, grow = true, wrap = false },
      text(key_text(key_of(a)) .. (w and string.format("  ·  volant %d", w[2]) or ""), 12, BLUE, "bold"),
      { type = "button", id = "touche_" .. a[1], text = "", icon = mine and "close" or "edit", color = mine and "#8A5A16" or "#2B5A9B" },
    }, 6)
  end
  children[#children + 1] = card(rows, nil, 4)
  children[#children + 1] = { type = "button", id = "touches_defaut", text = "Remettre les touches du départ", icon = "restart_alt", color = "#2B5A9B" }
end

-- Les éléments facultatifs laissés vides sont retirés avant l'envoi.
local function pack(list)
  local out, n = {}, 0
  for k in pairs(list) do if type(k) == "number" and k > n then n = k end end
  for i = 1, n do
    local e = list[i]
    if e then
      if e.children then e.children = pack(e.children) end
      out[#out + 1] = e
    end
  end
  return out
end

local function show_panel()
  if not shown or not pc(omsi.has_vehicle) then
    remember_place(true)
    ui.remove(PANEL)
    return
  end
  local fuel = fuel_state()
  local aid = assist.cr_on and badge("R " .. cr_target(), GREEN) or assist.lim_on and badge("L " .. lim_target(), ORANGE) or nil
  local children
  if compact then
    children = { row({
      text(string.format("%.0f", math.abs(pc(omsi.speed) or 0)), 22, LIGHT, "bold"), text("km/h", 11, GREY),
      aid,
      icon("local_gas_station", fuel and fuel.color or GREY),
      text(fuel and string.format("%.0f L", fuel.f) or "-", 14, LIGHT, "bold"),
      { type = "bar", value = fuel and fuel.pct or 0, color = fuel and fuel.color or GREY, background = TRACK, height = 6, grow = true },
      { type = "button", id = "compact", icon = "expand_less", text = "", color = "#1D4275" },
      { type = "button", id = "move", icon = "open_with", text = "", color = "#1D4275" },
    }) }
  else
    children = {
      row({ icon("directions_bus", LIGHT, 20), text("STALIUM · Bord", 15, LIGHT, "bold", { grow = true }), aid,
        { type = "button", id = "compact", icon = "expand_more", text = "", color = "#1D4275" },
        { type = "button", id = "move", icon = "open_with", text = "", color = "#1D4275" },
        { type = "button", id = "hide", icon = "close", text = "", color = "#1D4275" } }, 6),
      { type = "tabs", id = "tabs", tabs = { "Route", "Carburant", "Service", "Bus", "Touches" }, selected = tab, color = STALIUM },
    }
    if tab == 2 then fuel_page(children, fuel)
    elseif tab == 3 then duty_page(children)
    elseif tab == 4 then bus_page(children)
    elseif tab == 5 then keys_page(children)
    else road_page(children, fuel) end
  end
  ui.set(PANEL, { anchor = "bottom_right", x = place_x(16), y = place_y(16), width = compact and 360 or 380, gap = 8,
    background = NIGHT, accent = STALIUM, draggable = true, grab = true, children = pack(children) })
end

-- La vitesse doit suivre : quatre fois par seconde sur la page Route et en petit, sinon une.
omsi.every(0.25, function() if compact or tab == 1 then show_panel() end end)
omsi.every(1, function() if not compact and tab ~= 1 then show_panel() end end)

-- Les services --------------------------------------------------------------------------------

local function close_duty()
  if not duty then return end
  if duty.km > 0.5 then
    table.insert(services, 1, { when = fmt.clock(duty.start_clock), line = duty.line, bus = bus_label(),
      km = math.floor(duty.km * 10 + 0.5) / 10, litres = math.floor(duty.litres * 10 + 0.5) / 10,
      l100 = avg_l100(duty), eco = eco(duty) })
    while #services > 15 do table.remove(services) end
    ui.toast(string.format("Service ligne %s : %.1f km, %.1f L (%s), éco %d/100", tostring(duty.line or "?"), duty.km, duty.litres,
      conso_text(avg_l100(duty)), eco(duty) or 0), { title = "Ordinateur de bord", icon = "local_gas_station", color = BLUE, seconds = 8 })
  end
  duty = nil
  save()
end

omsi.on("duty_start", function(line)
  close_duty()
  duty = new_counter()
  duty.line = line
  alerts.manque = false
  omsi.after(2, compute_remaining)
end)
omsi.on("duty_end", close_duty)

omsi.on("vehicle", function(name)
  save()
  assist.cr_on, assist.lim_on, assist.lane = false, false, name and lane_limit() or nil
  if has_cruise() then omsi.bus.set_cruise(nil) end
  last_fuel, filling, window, chart, slice = nil, nil, {}, {}, { km = 0, litres = 0 }
  alerts = { reserve = false, critique = false, manque = false, idle = false }
  idle_since = nil
  trip = new_counter()
  if name then
    bus_stats().label = bus_label()
    shown = settings.montrer
    compact = settings.compact
    omsi.after(2, compute_remaining)
  end
  show_panel()
end)

omsi.on("service", function(kind, by, amount)
  -- Le plein est aussi mesuré par le réservoir ; l'événement sert quand la jauge saute d'un coup.
  if kind == "refuel" and type(amount) == "number" and amount > 0 and not filling then
    local f = pc(omsi.bus.fuel) or 0
    if last_fuel and f - last_fuel > 0.5 then
      last_fuel = f
      bus_stats().cap = math.floor(f + 0.5)   -- la commande du jeu remplit à ras bord
      on_refuel(amount, f)
    end
  end
end)

local do_action, keep_keys   -- plus bas, avec les touches
omsi.on("ui_change", function(panel, element, value)
  if panel == PANEL and element == "tabs" then tab = value; show_panel() end
end)

omsi.on("ui_click", function(panel, element)
  if panel ~= PANEL then return end
  if element == "move" then start_moving() return end
  local wanted = element and element:match("^touche_(.+)$")
  if wanted then
    if learning and learning.action == wanted then learning = nil
    else learning = { action = wanted, since = omsi.time() } end
    show_panel()
    return
  end
  if element == "touches_defaut" then keys, wheel, learning = {}, {}, nil; keep_keys() return end
  if element == "hide" then shown = false; show_panel() return end
  if element == "compact" then compact = not compact; show_panel() return end
  if element == "lim_toggle" then limiter_toggle(); show_panel() return end
  if element == "lim_smart" then do_action("route") return end
  if element == "cr_toggle" then cruise_toggle(); show_panel() return end
  if element == "cr_resume" then do_action("reprendre") return end
  if element == "plus" then bump(settings.pas); show_panel() return end
  if element == "moins" then bump(-settings.pas); show_panel() return end
  if element == "raz_a" or element == "raz_b" then
    local o = odo(bus_stats())
    o[element == "raz_a" and "a" or "b"] = 0
    save()
    show_panel()
    return
  end
  if element == "entretien" then
    local o = odo(bus_stats())
    o.entretien = odo_total(o)
    o.warned_due = false
    save()
    ui.toast(string.format("Entretien noté à %s. Prochain dans %s.", km_text(o.entretien), km_text(settings.entretien)),
      { title = bus_label(), icon = "build", color = GREEN, seconds = 6 })
    show_panel()
    return
  end
  if element == "plein" then
    if math.abs(pc(omsi.speed) or 0) > 1 then omsi.message("Arrêtez-vous d'abord à la pompe.", 3) return end
    if not pc(omsi.command, "refuel") then omsi.message("Le plein n'est pas possible ici.", 3) end
  end
end)

local function toggle_smart()
  assist.smart = not assist.smart
  if assist.smart and not assist.lane then omsi.message("Pas de limite connue ici : le limiteur garde sa vitesse.", 3)
  else omsi.message(assist.smart and "Le limiteur suit la limite de la route." or "Le limiteur garde sa vitesse.", 3) end
  apply_assist()
end
local function resume()
  if assist.last_cr then cruise_on(assist.last_cr) else omsi.message("Pas de vitesse à reprendre.", 2) end
end

local RUN = {
  limiteur = limiter_toggle, route = toggle_smart, regulateur = cruise_toggle, reprendre = resume,
  plus = function() bump(settings.pas) end, moins = function() bump(-settings.pas) end,
  fenetre = function() shown = not shown end,
  petit = function() compact = not compact; shown = true end,
  page = function() shown, compact, tab = true, false, tab % 5 + 1 end,
}
function do_action(name)
  if not pc(omsi.has_vehicle) then return end
  RUN[name]()
  show_panel()
end

local set_keys = {}
local function bind_keys()
  for _, id in ipairs(set_keys) do omsi.cancel(id) end
  set_keys = {}
  local function bind(combo, name)
    local ok, id = pcall(omsi.input.hotkey, combo, function()
      if not learning then do_action(name) end
    end)
    if ok and id then set_keys[#set_keys + 1] = id end
  end
  for _, a in ipairs(ACTIONS) do
    local combo = key_of(a)
    if combo ~= "" then bind(combo, a[1]) end
    -- Ctrl et « + » : aussi la touche du pavé numérique, et avec Maj
    if combo == "Ctrl+Equal" then bind("Ctrl+NumpadAdd", a[1]); bind("Ctrl+Shift+Equal", a[1]) end
  end
end
bind_keys()

function keep_keys()
  omsi.storage.set("touches", keys)
  omsi.storage.set("volant", wheel)
  omsi.storage.save()
  bind_keys()
  show_panel()
end

local function action_text(name)
  for _, a in ipairs(ACTIONS) do if a[1] == name then return a[2] end end
end

omsi.on("key", function(key, down, combo)
  if not learning or not down then return end
  if key:match("^Control") or key:match("^Shift") or key:match("^Alt") or key:match("^Super") then return end
  combo = combo or key
  -- une touche seule sert déjà au bus : il faut Ctrl, Maj ou Alt, ou une touche F
  if not combo:find("+", 1, true) and not combo:match("^F%d+$") then
    omsi.message("Prenez une touche F, ou Ctrl, Maj ou Alt avec une autre touche.", 4)
    return
  end
  local name = learning.action
  for _, a in ipairs(ACTIONS) do
    if a[1] ~= name and key_of(a) == combo then
      keys[a[1]] = ""
      omsi.message("Cette touche servait à : " .. a[2] .. ".", 4)
    end
  end
  keys[name] = combo
  -- la touche qu'on vient d'apprendre ne doit pas lancer l'action tout de suite
  omsi.after(0.3, function() learning = nil; keep_keys() end)
  learning.action, learning.done = name, true
  ui.toast(action_text(name) .. " : " .. key_text(combo), { title = "Touche changée", icon = "keyboard", color = GREEN })
end)

omsi.on("controller_button", function(device, button, down)
  if not down then return end
  if learning and not learning.done then
    for name, w in pairs(wheel) do
      if w[1] == device and w[2] == button then wheel[name] = nil end
    end
    wheel[learning.action] = { device, button }
    ui.toast(string.format("%s : bouton %d du volant", action_text(learning.action), button), { title = "Bouton changé", icon = "gamepad", color = GREEN })
    learning = nil
    keep_keys()
    return
  end
  for name, w in pairs(wheel) do
    if w[1] == device and w[2] == button then do_action(name) return end
  end
end)

-- Personne n'appuie : on arrête d'attendre.
omsi.every(1, function()
  if learning and not learning.done and omsi.time() - learning.since > 15 then learning = nil; show_panel() end
end)

ui.set_menu_item("carburant", "Ordinateur de bord", "local_gas_station")
omsi.on("menu_item", function(id)
  if id == "carburant" then shown = true; compact = false; show_panel() end
end)
-- Le jeu a rechargé le plugin pendant qu'on est déjà dans un bus.
if pc(omsi.has_vehicle) then
  assist.lane = lane_limit()
  shown, compact = settings.montrer, settings.compact
  local d = pc(omsi.duty.get)
  if type(d) == "table" and d.line then duty = new_counter(); duty.line = d.line end
end
omsi.on("stop", function()
  remember_place(false)
  save()
  -- Le plugin s'arrête : le régulateur et le limiteur aussi.
  if has_cruise() then omsi.bus.set_cruise(nil) end
end)
omsi.every(60, save)
