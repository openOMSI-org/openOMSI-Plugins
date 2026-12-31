-- Contrôle des titres de transport
--
-- Certains passagers montent sans titre valable (des fraudeurs). Le chauffeur peut lancer un
-- contrôle quand le bus est à l'arrêt : chaque passager à bord est vérifié, un fraudeur paie
-- une amende ou refuse de payer. Un contrôleur peut aussi monter de temps en temps et relever
-- les fraudeurs que le chauffeur n'a pas vus.
--
-- Ctrl+B montre ou cache la caisse, Ctrl+K lance un contrôle. Les boutons de la caisse
-- répondent au clic directement. La caisse est aussi dans le menu pause (Échap).

local fmt, ui = omsi.fmt, omsi.ui

local PANEL = "caisse"
local TAG_FRAUD = "cb_fraude"
local TAG_OK = "cb_ok"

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
  { key = "fraude_pct", type = "number", label = "Part de fraudeurs (%)", default = 8, min = 0, max = 50, step = 1 },
  { key = "realiste", type = "bool", label = "Fraude selon l'heure et la ligne", default = true },
  { key = "amende", type = "number", label = "Montant de l'amende", default = 50, min = 0, max = 200, step = 5 },
  { key = "refus_pct", type = "number", label = "Fraudeurs qui refusent de payer (%)", default = 15, min = 0, max = 100, step = 5 },
  { key = "duree", type = "number", label = "Secondes par passager contrôlé", default = 3, min = 1, max = 10, step = 1 },
  { key = "decider", type = "bool", label = "Choisir soi-même : amende ou avertissement", default = true },
  { key = "inspecteur", type = "bool", label = "Un contrôleur monte parfois", default = true },
  { key = "inspecteur_pct", type = "number", label = "Chance d'un contrôleur à chaque arrêt (%)", default = 5, min = 1, max = 50, step = 1 },
  { key = "devise", type = "choice", label = "Devise", choices = { "€", "CHF", "zł", "£", "$" }, default = "€" },
}, "Contrôle des titres")

omsi.on("setting", function(key, value) settings[key] = value end)

-- Ce que le plugin sait des passagers : id -> { fraud, checked }
local known = {}
local aboard = {}        -- id -> true, au dernier relevé
local aboard_count = 0

local function new_session()
  return {
    tickets = 0, takings = 0,       -- billets vendus et recette
    checked = 0,                    -- passagers contrôlés
    caught = 0, fines = 0,          -- amendes payées et leur montant
    refused = 0,                    -- fraudeurs qui ont refusé de payer
    missed = 0,                     -- fraudeurs descendus sans être vus
    inspector = 0,                  -- fraudeurs trouvés par un contrôleur
    warned = 0,                     -- fraudeurs laissés avec un avertissement
    frauds = 0,                     -- fraudeurs montés (le chauffeur ne le voit pas)
  }
end

local session = new_session()
local totals = omsi.storage.get("totals") or {}
for _, k in ipairs({ "duties", "tickets", "takings", "checked", "fines", "caught", "refused", "warned", "missed", "inspector", "best" }) do
  totals[k] = totals[k] or 0
end

local control = nil       -- contrôle en cours : { queue, index, found, choice }
local inspector_on = nil  -- le contrôleur à bord (une table neuve à chaque passage)
local tab = 1             -- 1 : le service, 2 : les totaux
local duty_name = {}      -- la ligne et le service en cours

local function money(x) return (fmt.money(x, settings.devise):gsub("%.", ",")) end

local function vigilance(s)
  s = s or session
  local seen = s.caught + s.refused + s.warned
  local all = seen + s.missed + s.inspector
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

-- La caisse -------------------------------------------------------------------------------

local function line(label, value, id, color)
  return { type = "row", align = "between", children = {
    { type = "text", text = label, color = "#C8C8C8" },
    { type = "text", id = id, text = value, weight = "bold", color = color },
  } }
end

local function status_text()
  if control and control.choice then return "Fraudeur ! Que faites-vous ?" end
  if control then
    return string.format("Contrôle en cours : %d / %d", control.index - 1, #control.queue)
  end
  if inspector_on then return "Un contrôleur est à bord" end
  return "Prêt"
end

local fraud_rate   -- plus bas
local function risk_line()
  local rate, base = fraud_rate(), settings.fraude_pct
  if not settings.realiste or base <= 0 then return nil end
  local f = rate / base
  return line("Risque de fraude", f >= 1.5 and "Élevé" or f >= 0.9 and "Moyen" or "Faible", nil,
    f >= 1.5 and "#FF5F57" or f >= 0.9 and "#F4B400" or "#34B26E")
end

local function vigilance_line(v)
  return line("Vigilance", v and (v .. " %") or "-", "vigilance", v and (v >= 70 and "#34B26E" or "#FF5F57") or nil)
end

local function duty_children()
  local out = {
    line("Billets vendus", string.format("%d (%s)", session.tickets, money(session.takings)), "tickets"),
    line("Passagers contrôlés", tostring(session.checked), "checked"),
    line("Amendes payées", string.format("%d (%s)", session.caught, money(session.fines)), "fines"),
    line("Avertissements", tostring(session.warned), "warned"),
    line("Refus de payer", tostring(session.refused), "refused", session.refused > 0 and "#FF8A65" or nil),
    line("Non contrôlés à bord", tostring(unchecked_aboard()), "unchecked"),
    vigilance_line(vigilance()),
  }
  local risk = risk_line()
  if risk then table.insert(out, 1, risk) end
  if control and control.choice then
    out[#out + 1] = { type = "row", children = {
      { type = "button", id = "fine", text = "Amende " .. money(settings.amende), color = "#B26A00", grow = true },
      { type = "button", id = "warn", text = "Avertir", grow = true },
    } }
  end
  return out
end

local function total_children()
  if totals.duties == 0 then
    return { { type = "text", text = "Terminez un service pour voir vos totaux.", color = "#9AA0A6" } }
  end
  return {
    line("Services terminés", tostring(math.floor(totals.duties))),
    line("Billets vendus", string.format("%d (%s)", totals.tickets, money(totals.takings))),
    line("Meilleure recette", money(totals.best)),
    line("Passagers contrôlés", tostring(math.floor(totals.checked))),
    line("Amendes payées", string.format("%d (%s)", totals.caught, money(totals.fines))),
    line("Avertissements", tostring(math.floor(totals.warned))),
    line("Refus de payer", tostring(math.floor(totals.refused))),
    line("Fraudeurs manqués", tostring(math.floor(totals.missed + totals.inspector))),
    vigilance_line(vigilance(totals)),
  }
end

local function show_panel()
  local body = tab == 2 and total_children() or duty_children()
  ui.set(PANEL, {
    anchor = "top_left", x = place_x(16), y = place_y(430), width = 310, accent = "#3D8BFF", draggable = true, grab = true,
    visible = omsi.data.panel_visible ~= false,
    children = {
      { type = "row", children = {
        { type = "icon", name = "confirmation_number", color = "#3D8BFF" },
        { type = "text", text = "Contrôle des titres", size = 16, weight = "bold", grow = true },
        { type = "badge", id = "takings", text = money(session.takings + session.fines), color = "#2E7D32" },
        { type = "button", id = "move", icon = "open_with", text = "" },
      } },
      { type = "tabs", id = "tab", tabs = { "Service", "Totaux" }, selected = tab },
      { type = "text", id = "status", text = status_text(), color = control and "#F4B400" or "#9AA0A6" },
      { type = "divider" },
      { type = "box", color = "#3D8BFF", children = body },
      { type = "row", children = {
        { type = "button", id = "control", text = control and "Arrêter" or "Contrôler", icon = "badge", grow = true },
        { type = "button", id = "hide", text = "Cacher", icon = "close" },
      } },
    },
  })
end

local function set_visible(on)
  omsi.data.panel_visible = on
  ui.show(PANEL, on)
end

-- Le risque de fraude ---------------------------------------------------------------------
-- La part de fraudeurs des réglages est une moyenne. Elle monte la nuit et aux heures de
-- pointe du soir, baisse le matin, et chaque ligne a sa réputation, toujours la même.

function fraud_rate()
  local rate = settings.fraude_pct
  if not settings.realiste then return rate end
  local hour = (omsi.world.time() or 43200) / 3600 % 24
  if hour >= 21 or hour < 5 then rate = rate * 2
  elseif hour >= 16 and hour < 19 then rate = rate * 1.3
  elseif hour < 9 then rate = rate * 0.7 end
  local d = omsi.duty.get()
  if d and d.line then
    local h = 0
    for _, b in ipairs({ tostring(d.line):byte(1, -1) }) do h = (h * 31 + b) % 1009 end
    rate = rate * (0.6 + (h % 11) / 10)
  end
  return math.min(60, rate)
end

-- Le contrôle ----------------------------------------------------------------------------

local function stopped()
  return math.abs(omsi.speed() or 0) < 1
end

local function finish_control(reason)
  if not control then return end
  local c = control
  control = nil
  if c.choice then session.missed = session.missed + 1 end   -- parti sans que rien soit décidé
  if reason == "" then
    -- on a quitté le bus : rien à dire
  elseif reason then
    ui.toast(reason, { title = "Contrôle interrompu", icon = "warning", color = "#F4B400" })
  else
    ui.toast(string.format("%d passager(s) contrôlé(s), %d en fraude", c.index - 1, c.found),
      { title = "Contrôle terminé", icon = "check_circle", color = "#34B26E" })
  end
  show_panel()
end

local check_next
-- Le passager suivant, plus tard. La minuterie d'un contrôle arrêté ne fait plus rien : sinon,
-- arrêté puis relancé aussitôt, le contrôle avançait deux fois plus vite.
local function check_later(seconds)
  local mine = control
  omsi.after(seconds, function()
    if control == mine and not mine.choice then check_next() end
  end)
end

local function fine_or_refusal()
  if omsi.util.random() * 100 < settings.refus_pct then
    session.refused = session.refused + 1
    ui.toast("Le passager refuse de payer. Signalement enregistré.",
      { title = "Fraude", icon = "error", color = "#FF5F57" })
  else
    session.caught = session.caught + 1
    session.fines = session.fines + settings.amende
    ui.toast("Amende de " .. money(settings.amende) .. " encaissée.",
      { title = "Fraude", icon = "payments", color = "#F4B400" })
  end
end

-- Le choix du chauffeur ; sans réponse après 12 s, c'est l'amende.
local function decide(what)
  if not (control and control.choice) then return end
  control.choice = nil
  if what == "warn" then
    session.warned = session.warned + 1
    ui.toast("Le passager repart avec un avertissement.", { title = "Fraude", icon = "badge", color = "#3D8BFF" })
  else
    fine_or_refusal()
  end
  show_panel()
  check_later(settings.duree)
end

function check_next()
  if not control then return end
  if not stopped() then
    finish_control("Le bus roule : le contrôle se fait à l'arrêt.")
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
      if settings.decider then
        local choice = {}
        control.choice, tab = choice, 1
        set_visible(true)
        show_panel()
        omsi.after(12, function()
          if control and control.choice == choice then decide("fine") end
        end)
        return
      end
      fine_or_refusal()
    end
  end
  show_panel()
  check_later(settings.duree)
end

local function start_control()
  if control then
    finish_control("Arrêté par le chauffeur.")
    return
  end
  if not omsi.has_vehicle() then return end
  if not stopped() then
    omsi.message("Arrêtez le bus pour contrôler les titres.", 3)
    return
  end
  local queue = {}
  for id in pairs(aboard) do
    local k = known[id]
    if k and not k.checked then queue[#queue + 1] = id end
  end
  if #queue == 0 then
    omsi.message("Tous les passagers à bord ont déjà été contrôlés.", 3)
    return
  end
  control = { queue = queue, index = 1, found = 0 }
  ui.toast(string.format("%d passager(s) à contrôler, environ %s.", #queue, fmt.duration(#queue * settings.duree)),
    { title = "Contrôle des titres", icon = "badge" })
  show_panel()
  check_later(settings.duree)
end

-- Le contrôleur --------------------------------------------------------------------------

local function inspector_check(who)
  -- le chauffeur a quitté ce bus entre-temps : ce contrôleur n'est plus là
  if inspector_on ~= who then return end
  inspector_on = nil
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
    ui.toast(string.format("Le contrôleur a trouvé %d fraudeur(s) que vous n'aviez pas contrôlé(s).", found),
      { title = "Rapport du contrôleur", icon = "badge", color = "#FF8A65", seconds = 8 })
  else
    ui.toast("Aucune fraude trouvée. Bon travail !",
      { title = "Rapport du contrôleur", icon = "emoji_events", color = "#34B26E", seconds = 6 })
  end
  show_panel()
end

omsi.on("stop_arrive", function()
  if not settings.inspecteur or inspector_on then return end
  if omsi.util.random() * 100 < settings.inspecteur_pct then
    local who = {}
    inspector_on = who
    ui.toast("Un contrôleur monte à bord.", { title = "Contrôle", icon = "badge", seconds = 5 })
    show_panel()
    omsi.after(45, function() inspector_check(who) end)
  end
end)

-- Les passagers --------------------------------------------------------------------------

omsi.on("passenger_ticket", function(p)
  local fraud = false
  if (p.kind == "buy" or p.kind == "stamp") and omsi.util.random() * 100 < fraud_rate() then
    -- Il monte comme s'il avait un abonnement, mais il n'en a pas.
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

-- Qui est à bord : relevé chaque seconde, pour voir qui descend sans avoir été contrôlé.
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

-- Le risque change avec l'heure : l'affichage suit.
omsi.every(60, function() if not control then show_panel() end end)

-- Fin de service : bilan et historique ----------------------------------------------------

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
  for _, k in ipairs({ "tickets", "takings", "checked", "fines", "caught", "refused", "warned", "missed", "inspector" }) do
    totals[k] = totals[k] + session[k]
  end
  totals.best = math.max(totals.best, session.takings)
  omsi.storage.set("totals", totals)
  omsi.storage.save()

  if not omsi.files.exists("historique.csv") then
    omsi.files.write("historique.csv", "date;ligne;service;billets;recette;controles;amendes;montant_amendes;refus;manques;controleur\n")
  end
  local d = os.date("*t")   -- l'heure de l'ordinateur
  omsi.files.append("historique.csv", string.format("%04d-%02d-%02d %02d:%02d;%s;%s;%d;%.2f;%d;%d;%.2f;%d;%d;%d\n",
    d.year, d.month, d.day, d.hour, d.min, csv_cell(line_name), csv_cell(tour),
    session.tickets, session.takings, session.checked, session.caught, session.fines,
    session.refused, session.missed, session.inspector))
end

local function anything_done()
  return session.tickets + session.checked + session.missed > 0
end

-- Le service en cours est gardé de temps en temps : si le jeu se ferme avant la fin du service,
-- sa recette n'est pas perdue. Elle est comptée au prochain lancement.
local function keep_session()
  session.line, session.tour = duty_name[1], duty_name[2]
  omsi.storage.set("en_cours", anything_done() and session or nil)
end
omsi.every(30, keep_session)
omsi.on("stop", function() keep_session(); omsi.storage.save() end)

omsi.on("duty_start", function(line_name, tour) duty_name = { line_name, tour } end)

omsi.on("duty_end", function(line_name, tour)
  if anything_done() then
    save_history(line_name, tour)
    local v = vigilance()
    ui.toast(string.format("Recette %s, amendes %s, %d fraudeur(s) non vu(s). Vigilance : %s.",
      money(session.takings), money(session.fines), session.missed + session.inspector, v and (v .. " %") or "-"),
      { title = "Bilan du service", icon = "receipt_long", seconds = 12 })
  end
  session, duty_name = new_session(), {}
  keep_session()
  show_panel()
end)

-- Touches, menu, panneau ------------------------------------------------------------------

omsi.input.hotkey("Ctrl+KeyB", function() omsi.data.panel_visible = ui.toggle(PANEL) end)
omsi.input.hotkey("Ctrl+KeyK", start_control)

ui.set_menu_item("caisse", "Caisse et contrôle des titres", "confirmation_number")
omsi.on("menu_item", function(id)
  if id == "caisse" then
    set_visible(true)
  end
end)

omsi.on("ui_click", function(panel, element)
  if panel ~= PANEL then return end
  if element == "move" then start_moving()
  elseif element == "fine" or element == "warn" then decide(element)
  elseif element == "control" then start_control()
  elseif element == "hide" then set_visible(false) end
end)

omsi.on("ui_change", function(panel, element, value)
  if panel == PANEL and element == "tab" then
    tab = value
    show_panel()
  end
end)

omsi.on("vehicle", function()
  known, aboard, aboard_count = {}, {}, 0
  if control then finish_control("") end
  inspector_on = nil
  show_panel()
end)

-- Un service resté ouvert : on le reprend si on roule encore, sinon on le compte.
local kept = omsi.storage.get("en_cours")
if kept then
  for k, v in pairs(kept) do session[k] = v end
  duty_name = { kept.line, kept.tour }
  if not omsi.duty.active() then
    save_history(kept.line, kept.tour)
    session, duty_name = new_session(), {}
    keep_session()
  end
end

show_panel()
