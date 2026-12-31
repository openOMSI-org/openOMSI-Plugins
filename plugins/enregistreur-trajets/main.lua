-- Enregistreur de trajets
--
-- Enregistre chaque course : la position, la vitesse, le retard et les passagers à
-- intervalles réguliers, et les événements (arrêts, chocs, feux rouges, freinages brusques).
-- Chaque trajet est gardé dans le dossier de données du plugin, en JSON (pour d'autres
-- outils) et en résumé texte (à partager). Un trajet enregistré peut être redessiné sur la
-- carte comme une trace colorée selon la vitesse.
--
-- Ctrl+R lance ou arrête un enregistrement libre, Ctrl+T ouvre le panneau des trajets.
-- Le panneau est aussi dans le menu pause (Échap).

local fmt, ui, json = omsi.fmt, omsi.ui, omsi.json
local PANEL = "trajets"
local MAX_SAMPLES = 5000
local MAX_EVENTS = 5000
local MAX_RECORDS = 5000
local MAX_TRACE_POINTS = 3000

-- Déplacer la fenêtre ------------------------------------------------------------------
-- Le bouton aux 4 flèches donne la souris à la fenêtre : on la fait glisser, et la souris
-- revient au jeu dès qu'on la lâche. Sa place est gardée d'une partie à l'autre.

local place = omsi.storage.get("place") or { dx = 0, dy = 0 }
local place_saved = { dx = place.dx, dy = place.dy }
local function place_x(x) return x + place.dx end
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
  { key = "auto", type = "bool", label = "Enregistrer chaque course d'un service", default = true },
  { key = "intervalle", type = "number", label = "Un point toutes les (s)", default = 2, min = 0.5, max = 10, step = 0.5 },
  { key = "garder", type = "number", label = "Trajets gardés", default = 50, min = 5, max = 500, step = 5 },
  { key = "ecart_direct", type = "bool", label = "Montrer l'écart avec le record pendant la course", default = true },
  { key = "trace_direct", type = "bool", label = "Dessiner la trace pendant l'enregistrement", default = false },
  { key = "hauteur_trace", type = "number", label = "Hauteur de la trace (m)", default = 0.6, min = 0, max = 5, step = 0.1 },
}, "Enregistreur de trajets")

omsi.on("setting", function(key, value) settings[key] = value end)

local index = omsi.storage.get("index") or {}      -- les trajets gardés, le plus récent en premier
-- Meilleur temps par course : clé -> { t = secondes, d = mètres, p = { temps à 0 %, 1 %, ... 100 % } }.
-- La clé contient la carte : avant la 1.1, la même ligne sur deux cartes mélangeait ses records.
local records = omsi.storage.get("records2") or {}

local rec = nil          -- l'enregistrement en cours
local selected = 1       -- le trajet choisi dans l'historique
local loaded = nil       -- le trajet choisi, lu depuis son fichier
local tab = 1
local trace_cables = 0

-- Outils ---------------------------------------------------------------------------------

local function now_id()
  return os.date("%Y%m%d-%H%M%S")   -- l'heure de l'ordinateur
end

local function real_date()
  return os.date("%d/%m/%Y %H:%M")
end

-- Réduit une liste à n valeurs au plus, en prenant des points espacés régulièrement.
local function thin(values, n)
  if #values <= n then return values end
  local out = {}
  for i = 1, n do
    out[i] = values[math.floor((i - 1) * (#values - 1) / (n - 1)) + 1]
  end
  return out
end

local function speed_color(kmh, top)
  -- du bleu (lent) au vert puis au rouge (rapide)
  local f = math.max(0, math.min(1, kmh / math.max(top, 1)))
  if f < 0.5 then
    return { 0.2, 0.4 + f * 1.0, 1.0 - f * 1.6 }
  end
  return { 0.2 + (f - 0.5) * 1.6, 0.9 - (f - 0.5) * 1.4, 0.2 }
end

-- La trace sur la carte ------------------------------------------------------------------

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

-- Les records ----------------------------------------------------------------------------

local function record_key(r)
  if r.kind ~= "course" or not r.trip_name then return nil end
  return table.concat({ tostring(r.map), tostring(r.line), tostring(r.trip_name) }, "|")
end

-- Le temps passé à chaque centième du trajet, pour comparer deux courses au même endroit.
local function profile(r)
  local samples = r.samples or {}
  if #samples < 2 then return nil end
  local dist, total = { 0 }, 0
  for i = 2, #samples do
    local a, b = samples[i - 1], samples[i]
    total = total + math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
    dist[i] = total
  end
  if total < 100 then return nil end
  local p, i = {}, 1
  for k = 0, 100 do
    local goal = total * k / 100
    while i < #samples - 1 and dist[i + 1] < goal do i = i + 1 end
    local span = dist[i + 1] - dist[i]
    local f = span > 0 and math.max(0, math.min(1, (goal - dist[i]) / span)) or 0
    p[k + 1] = math.floor((samples[i].t + (samples[i + 1].t - samples[i].t) * f) * 10 + 0.5) / 10
  end
  return { t = r.duration, d = total, p = p }
end

-- Le temps du record à cette distance (mètres depuis le départ).
local function record_time(best, metres)
  local at = math.max(0, math.min(100, metres / best.d * 100))
  local k = math.min(99, math.floor(at))
  return best.p[k + 1] + (best.p[k + 2] - best.p[k + 1]) * (at - k)
end

local function better(r)
  local key = record_key(r)
  if not key then return false end
  local best = records[key]
  if best and r.duration >= best.t then return false end
  if not best then
    local count = 0
    for _ in pairs(records) do count = count + 1 end
    if count >= MAX_RECORDS then return false end
  end
  local new = profile(r)
  if not new then return false end
  records[key] = new
  omsi.storage.set("records2", records)
  return best ~= nil
end

-- L'écart avec le record, en secondes (négatif : en avance sur lui).
local function live_gap()
  if not rec then return nil end
  local key = record_key(rec)
  local best = key and records[key]
  if not best or rec.distance < 50 then return nil end
  return rec.samples[#rec.samples].t - record_time(best, rec.distance)
end

local function gap_text(s)
  if math.abs(s) < 1 then return "0 s" end
  return (s < 0 and "-" or "+") .. fmt.duration(math.abs(s))
end

-- L'enregistrement -----------------------------------------------------------------------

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
    trip_title = string.format("Ligne %s, service %s, course %d vers %s", d.line, d.tour, d.trip, tostring(d.terminus))
  end
  rec = {
    id = now_id(),
    kind = kind,                         -- "course" ou "libre"
    title = trip_title or ("Trajet libre sur " .. (omsi.map.name() or "?")),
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
  ui.toast(rec.title, { title = "Enregistrement lancé", icon = "videocam", seconds = 4 })
end

local function summary_text(r)
  local lines = {
    "Trajet openOMSI : " .. r.title,
    "Date : " .. r.date,
    "Carte : " .. tostring(r.map),
    "Bus : " .. tostring(r.bus) .. (r.bus_number and (" n° " .. r.bus_number) or ""),
    "Départ (heure du jeu) : " .. (r.clock_start and fmt.clock(r.clock_start) or "-"),
    "Durée : " .. fmt.duration(r.duration or 0),
    "Distance : " .. fmt.distance(r.distance),
    string.format("Vitesse moyenne : %s, maximale : %s",
      fmt.speed((r.duration or 0) > 0 and r.distance / r.duration * 3.6 or 0), fmt.speed(r.top_speed)),
    "Retard à l'arrivée : " .. (r.delay_end and fmt.delay(r.delay_end) or "-"),
    string.format("Arrêts desservis : %d   Montées : %d   Descentes : %d   Billets : %d",
      r.stops, r.boarded, r.alighted, r.tickets),
    string.format("Chocs : %d   Feux rouges grillés : %d   Freinages ou virages brusques : %d",
      r.crashes, r.red_lights, r.jolts),
  }
  if r.rating then
    lines[#lines + 1] = string.format("Notes du jeu : conduite %d %%, confort %d %%, billetterie %d %%",
      r.rating.driving or 0, r.rating.comfort or 0, r.rating.tickets or 0)
  end
  if r.gap then lines[#lines + 1] = "Écart avec le record : " .. gap_text(r.gap) end
  if r.record then lines[#lines + 1] = "Nouveau record sur cette course !" end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Arrêts :"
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
    ui.toast("Trop court, rien n'est gardé.", { title = "Enregistrement arrêté", icon = "stop_circle" })
    return
  end

  -- Record sur cette course (seulement une course arrivée au terminus)
  if r.kind == "course" and how == "arrived" then
    local key = record_key(r)
    local best = key and records[key]
    if best then r.gap = r.duration - best.t end
    r.record = better(r) or nil
  end

  omsi.files.mkdir("trajets")
  local ok, why = omsi.files.write("trajets/" .. r.id .. ".json", json.encode(r))
  if not ok then
    omsi.warn("Impossible d'écrire le trajet : " .. tostring(why))
    ui.toast("Le trajet n'a pas pu être écrit : " .. tostring(why), { title = "Enregistreur", icon = "error", color = "#FF5F57" })
    return
  end
  omsi.files.write("trajets/" .. r.id .. ".txt", summary_text(r))
  table.insert(index, 1, {
    id = r.id, title = r.title, date = r.date, duration = r.duration, distance = r.distance,
    delay_end = r.delay_end, map = r.map, record = r.record, gap = r.gap,
  })
  forget_old()
  omsi.storage.set("index", index)
  omsi.storage.save()
  selected, loaded = 1, nil
  ui.toast(string.format("%s, %s%s", fmt.duration(r.duration), fmt.distance(r.distance), r.record and " - record !" or (r.gap and " (record " .. gap_text(r.gap) .. ")") or ""),
    { title = "Trajet enregistré", icon = "save", color = "#34B26E", seconds = 6 })
end

omsi.every(0.5, function()
  if not rec then return end
  local last = rec.samples[#rec.samples]
  if not last or omsi.time() - rec.t0 - last.t >= settings.intervalle then sample() end
end)

-- Les records des trajets déjà gardés sont relus une fois, un fichier à la fois pour ne pas
-- ralentir le jeu.
local old = nil
if not omsi.storage.get("records_relus") then
  old = {}
  for _, e in ipairs(index) do old[#old + 1] = e.id end
end
omsi.every(2, function()
  if not old or rec then return end
  local id = table.remove(old)
  if not id then
    old = nil
    omsi.storage.set("records_relus", true)
    omsi.storage.save()
    return
  end
  local text = omsi.files.read("trajets/" .. id .. ".json")
  local ok, r = pcall(json.decode, text or "")
  if ok and type(r) == "table" and r.end_how == "arrived" and r.duration then better(r) end
end)

-- La liste des trajets, pour un tableur -----------------------------------------------------

local function csv_cell(value)
  local text = tostring(value or "")
  if text:match("^%s*[=+%-@]") or text:match("^[\t\r\n]") then text = "'" .. text end
  return '"' .. text:gsub('"', '""') .. '"'
end

local function export()
  local out = { "date;carte;trajet;duree_s;distance_km;retard_s;ecart_record_s;record" }
  for _, e in ipairs(index) do
    out[#out + 1] = table.concat({ csv_cell(e.date), csv_cell(e.map), csv_cell(e.title),
      string.format("%.0f", e.duration or 0), (string.format("%.2f", (e.distance or 0) / 1000):gsub("%.", ",")),
      e.delay_end and string.format("%.0f", e.delay_end) or "", e.gap and string.format("%.0f", e.gap) or "",
      e.record and "oui" or "" }, ";")
  end
  -- la marque du début dit au tableur que le texte a des accents
  local ok, why = omsi.files.write("mes-trajets.csv", "\239\187\191" .. table.concat(out, "\r\n") .. "\r\n")
  ui.toast(ok and omsi.files.dir() .. "/mes-trajets.csv" or tostring(why),
    { title = ok and "Liste écrite" or "Écriture impossible", icon = ok and "save" or "error", seconds = 10 })
end

-- Trace en direct
omsi.every(10, function()
  if rec and settings.trace_direct then
    clear_trace()
    trace_cables = draw_trace(rec.samples, "live")
  end
end)

-- Événements de la course ----------------------------------------------------------------

omsi.on("stop_arrive", function(name, _, number, delay)
  if not rec then return end
  rec.stops = rec.stops + 1
  event("arret", string.format("%d. %s (%s)", number or 0, tostring(name), fmt.delay(delay or 0)))
end)
omsi.on("crash", function(kj, kmh)
  if not rec then return end
  rec.crashes = rec.crashes + 1
  event("choc", string.format("%.0f kJ à %.0f km/h", kj or 0, kmh or 0))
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

-- Comparer deux trajets -------------------------------------------------------------------

local reference = nil    -- le trajet choisi pour comparer

-- La vitesse et le temps à chaque centième du trajet : deux trajets se comparent au même endroit.
local function by_distance(r)
  local p = profile(r)
  if not p then return nil end
  local out = { t = p.p, d = p.d, v = {} }
  for k = 1, 100 do
    local dt = p.p[k + 1] - p.p[k]
    -- entre deux points de la même mesure, l'écart de temps est trop petit : on borne la vitesse
    out.v[k] = dt > 0 and math.min(r.top_speed or 120, p.d / 100 / dt * 3.6) or (out.v[k - 1] or 0)
  end
  return out
end

local function compare_children()
  if not reference then
    return { { type = "button", id = "reference", text = "Comparer ce trajet à un autre", icon = "history" } }
  end
  local out = { { type = "divider" } }
  local a, b = reference, loaded
  if a.id == b.id then
    out[2] = { type = "text", text = "Choisissez l'autre trajet avec Précédent et Suivant.", color = "#F4B400", size = 13 }
  else
    local function mean(r) return (r.duration or 0) > 0 and fmt.speed(r.distance / r.duration * 3.6) or "-" end
    local function delay(r) return r.delay_end and fmt.delay(r.delay_end) or "-" end
    out[2] = { type = "table", columns = { "", "Ce trajet", "Comparé à" }, widths = { 1.3, 1, 1 }, aligns = { "left", "right", "right" }, rows = {
      { "Date", b.date or "-", a.date or "-" },
      { "Durée", fmt.duration(b.duration or 0), fmt.duration(a.duration or 0) },
      { "Moyenne", mean(b), mean(a) },
      { "Retard", delay(b), delay(a) },
      { "Secousses", tostring(b.jolts or 0), tostring(a.jolts or 0) },
    } }
    local pa, pb = a.by, loaded.by
    if pa and pb then
      local top = 10
      for k = 1, 100 do top = math.max(top, pa.v[k], pb.v[k]) end
      out[#out + 1] = { type = "text", text = "Vitesse le long du trajet : celui-ci", size = 12, color = "#F47F30" }
      out[#out + 1] = { type = "chart", values = pb.v, min = 0, max = top, height = 36, color = "#F47F30" }
      out[#out + 1] = { type = "text", text = "et le trajet comparé", size = 12, color = "#3D8BFF" }
      out[#out + 1] = { type = "chart", values = pa.v, min = 0, max = top, height = 36, color = "#3D8BFF" }
      -- où l'on gagne ou perd du temps n'a de sens que sur le même parcours
      if math.abs(pa.d - pb.d) < 0.05 * pa.d then
        local worst, at = 0, 1
        for k = 1, 91, 10 do
          local lost = (pb.t[k + 10] - pb.t[k]) - (pa.t[k + 10] - pa.t[k])
          if math.abs(lost) > math.abs(worst) then worst, at = lost, k end
        end
        if math.abs(worst) >= 1 then
          out[#out + 1] = { type = "text", size = 13, text = string.format("Plus gros écart : %s entre %s et %s du départ.",
            gap_text(worst), fmt.distance(pb.d * (at - 1) / 100), fmt.distance(pb.d * (at + 9) / 100)) }
        end
      else
        out[#out + 1] = { type = "text", text = "Ces trajets n'ont pas la même longueur : ce n'est pas le même parcours.", size = 12, color = "#9AA0A6" }
      end
    end
  end
  out[#out + 1] = { type = "button", id = "unreference", text = "Arrêter la comparaison", icon = "close" }
  return out
end

-- Le panneau -----------------------------------------------------------------------------

local function load_selected()
  local entry = index[selected]
  if not entry then loaded = nil return end
  if loaded and loaded.id == entry.id then return end
  local text = omsi.files.read("trajets/" .. entry.id .. ".json")
  loaded = text and json.decode(text) or nil
  if loaded then
    loaded.id = entry.id
    loaded.by = by_distance(loaded)
  end
end

local function current_children()
  if not rec then
    return {
      { type = "text", text = "Aucun enregistrement en cours.", color = "#9AA0A6" },
      { type = "text", text = settings.auto and "Chaque course d'un service est enregistrée toute seule." or
          "L'enregistrement automatique est désactivé dans les réglages.", size = 12, color = "#9AA0A6" },
      { type = "button", id = "rec", text = "Lancer un trajet libre", icon = "videocam" },
    }
  end
  local speeds = {}
  local from = math.max(1, #rec.samples - 119)
  for i = from, #rec.samples do speeds[#speeds + 1] = rec.samples[i].v end
  local dur = omsi.time() - rec.t0
  local gap = settings.ecart_direct and live_gap() or nil
  return {
    { type = "row", children = {
      { type = "icon", name = "videocam", color = "#FF5F57" },
      { type = "text", text = rec.title, weight = "medium", grow = true },
    } },
    { type = "table", columns = { "Durée", "Distance", "Arrêts", "Chocs" }, rows = {
      { fmt.duration(dur), fmt.distance(rec.distance), tostring(rec.stops), tostring(rec.crashes) },
    } },
    { type = "row", visible = gap ~= nil, children = {
      { type = "text", text = "Écart avec ton record", grow = true },
      { type = "text", text = gap and gap_text(gap) or "", weight = "bold", size = 18,
        color = gap and (gap <= 0 and "#34B26E" or "#FF8A65") or nil },
    } },
    { type = "text", text = "Vitesse (dernières minutes)", size = 12, color = "#9AA0A6" },
    { type = "chart", values = #speeds > 1 and speeds or { 0, 0 }, min = 0, height = 40, fill = true },
    { type = "button", id = "rec", text = "Arrêter et garder", icon = "stop_circle" },
  }
end

local function history_children()
  if #index == 0 then
    return { { type = "text", text = "Aucun trajet enregistré pour l'instant.", color = "#9AA0A6" } }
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
    { type = "table", columns = { "Trajet", "Durée", "Retard" }, widths = { 4, 1.4, 1 }, aligns = { "left", "right", "right" }, rows = rows },
    { type = "row", children = {
      { type = "button", id = "prev", icon = "expand_less", text = "Précédent", grow = true },
      { type = "button", id = "next", icon = "expand_more", text = "Suivant", grow = true },
    } },
  }
  if loaded then
    local speeds, delays = {}, {}
    for _, s in ipairs(loaded.samples or {}) do
      speeds[#speeds + 1] = s.v or 0
      if s.d then delays[#delays + 1] = s.d end
    end
    children[#children + 1] = { type = "text", size = 12, color = "#9AA0A6", text = string.format(
      "%s · %s · %s · %d arrêts · %d chocs%s%s", loaded.date or "", fmt.distance(loaded.distance or 0),
      tostring(loaded.bus or "?"), loaded.stops or 0, loaded.crashes or 0, loaded.record and " · record" or "",
      loaded.gap and " · écart " .. gap_text(loaded.gap) or "") }
    if not reference then
    children[#children + 1] = { type = "text", text = "Vitesse", size = 12, color = "#9AA0A6" }
    children[#children + 1] = { type = "chart", values = thin(#speeds > 1 and speeds or { 0, 0 }, 300), min = 0, height = 40, fill = true }
    if #delays > 1 then
      children[#children + 1] = { type = "text", text = "Retard (s)", size = 12, color = "#9AA0A6" }
      children[#children + 1] = { type = "chart", values = thin(delays, 300), height = 32, style = "line" }
    end
    end
    for _, c in ipairs(compare_children()) do children[#children + 1] = c end
  else
    children[#children + 1] = { type = "text", text = "Le fichier de ce trajet est introuvable.", color = "#FF5F57" }
  end
  children[#children + 1] = { type = "row", children = {
    { type = "button", id = "trace", text = "Trace sur la carte", icon = "route", grow = true },
    { type = "button", id = "untrace", text = "Effacer", icon = "delete" },
  } }
  children[#children + 1] = { type = "button", id = "export", text = "Exporter la liste (tableur)", icon = "download" }
  children[#children + 1] = { type = "button", id = "delete", text = "Supprimer ce trajet", icon = "delete", color = "#8B2D2D" }
  return children
end

local function show_panel()
  if omsi.data.panel_visible ~= true then
    remember_place(true)
    ui.remove(PANEL)
    return
  end
  local children = {
    { type = "row", children = {
      { type = "icon", name = "route", color = "#F47F30" },
      { type = "text", text = "Mes trajets", size = 16, weight = "bold", grow = true },
      { type = "badge", text = rec and "REC" or (#index .. " gardés"), color = rec and "#C62828" or "#5F6368" },
      { type = "button", id = "move", icon = "open_with", text = "" },
    } },
    { type = "tabs", id = "tab", tabs = { "En cours", "Historique" }, selected = tab },
  }
  local body = tab == 1 and current_children() or history_children()
  for _, c in ipairs(body) do children[#children + 1] = c end
  children[#children + 1] = { type = "row", children = {
    { type = "text", text = "Fichiers : dossier de données du plugin, sous trajets/", size = 11, color = "#7A7F85", grow = true },
    { type = "button", id = "close", icon = "close", text = "" },
  } }
  ui.set(PANEL, { anchor = "top_left", x = place_x(330), y = place_y(60), width = 380, accent = "#F47F30", draggable = true, grab = true, children = children })
end

local function set_visible(on)
  omsi.data.panel_visible = on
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
  elseif element == "move" then start_moving()
  elseif element == "export" then export()
  elseif element == "reference" then
    load_selected()
    reference = loaded
  elseif element == "unreference" then reference = nil
  elseif element == "rec" then
    if rec then stop("manual") else start("libre") end
  elseif element == "prev" then selected = math.max(1, selected - 1)
  elseif element == "next" then selected = math.min(#index, selected + 1)
  elseif element == "trace" then
    load_selected()
    if loaded then
      if loaded.map and loaded.map ~= omsi.map.name() then
        ui.toast("Ce trajet a été fait sur la carte " .. loaded.map .. ".", { title = "Trace", icon = "map" })
      else
        clear_trace()
        trace_cables = draw_trace(loaded.samples or {}, "trace")
        ui.toast(trace_cables > 0 and "La trace est dessinée sur la route (bleu lent, rouge rapide)." or "Pas assez de points.",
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
ui.set_menu_item("trajets", "Mes trajets enregistrés", "route")
omsi.on("menu_item", function(id)
  if id == "trajets" then set_visible(true) end
end)

omsi.on("stop", function()
  -- Le jeu se ferme ou le plugin est rechargé : on garde ce qui a été enregistré.
  if rec then stop("closed") end
end)

show_panel()
