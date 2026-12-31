-- Coach de conduite Stalium 1.2
-- Panneau de conduite, jauge de souplesse, conseils avant les arrêts et les feux, alertes,
-- objectifs, médailles, progrès et bilan de fin de trajet pour Open OMSI.
-- N'envoie rien sur internet et ne change rien au bus, aux feuilles de route ni à la paie.
--
-- La note de conduite en direct suit la règle du jeu (omsi-career) :
--   secousse avec voyageurs à bord : 10 % du chemin vers 0 ; choc : vitesse / 18 km/h ;
--   pédales alternées plus de 4 fois en 4 s : 5 % ; 1 km parcouru rend 100/30 points.
-- Les notes du bilan sont celles du jeu lui-même (événement trip_done).

local ui, fmt = omsi.ui, omsi.fmt

local BLEU, NUIT = "#0769CF", "#0B2A58EE"
local BLANC, GRIS = "#FFFFFF", "#B9C9E0"
local VERT, ORANGE, ROUGE = "#34B26E", "#F2A03D", "#E5484D"

local COINS = {
  ["Haut gauche"] = "top_left", ["Haut droite"] = "top_right",
  ["Bas gauche"] = "bottom_left", ["Bas droite"] = "bottom_right",
}
local TOUCHES = { "Ctrl+F7", "Ctrl+F8", "Ctrl+F9", "Ctrl+F10" }

local reglages = omsi.plugin.settings({
  { key = "visible", type = "bool", label = "Afficher le panneau", default = true },
  { key = "compact", type = "bool", label = "Petit panneau", default = false },
  { key = "anticipation", type = "bool", label = "Conseils avant les arrêts et les feux", default = true },
  { key = "alertes", type = "bool", label = "Afficher les alertes", default = true },
  { key = "son", type = "bool", label = "Bip à chaque alerte", default = false },
  { key = "bilan", type = "bool", label = "Afficher le bilan en fin de trajet", default = true },
  { key = "coin", type = "choice", label = "Place du panneau",
    choices = { "Haut gauche", "Haut droite", "Bas gauche", "Bas droite" }, default = "Haut gauche" },
  { key = "touche", type = "choice", label = "Touche pour cacher / afficher",
    choices = TOUCHES, default = TOUCHES[1] },
}, "Coach de conduite Stalium")

local historique = omsi.storage.get("trajets") or {}
local HISTORIQUE_MAX = 100

local trajet            -- le trajet en cours
local service = {}      -- les trajets finis du service en cours
local alerte            -- { texte, couleur, fin }
local bilan             -- le bilan affiché
local confort           -- dernière note de confort donnée par le jeu
local portes_signalees = false
local douceur, lisse_long, lisse_travers = 0, 0, 0   -- jauge de souplesse : 1 = une secousse
local sans_faute = 0                                 -- km depuis la dernière erreur
local record = omsi.storage.get("record_sans_faute") or 0
local progres, onglet = false, 1                     -- la fenêtre des progrès : ouverte, onglet
local objectif                                       -- l'objectif du trajet en cours
local conseil                                        -- { texte, icone, fin } : avant un arrêt ou un feu
local totaux = omsi.storage.get("totaux")
if not totaux then                                   -- première fois : on repart de l'historique gardé
  totaux = { trajets = #historique, km = 0, objectifs = 0 }
  for _, t in ipairs(historique) do totaux.km = totaux.km + (t.km or 0) end
end
local medailles = omsi.storage.get("medailles") or {}
local pedale, bascules, dernier_choc = 0, {}, nil

local function nouveau_trajet()
  trajet = { malus = 0, km = 0, freinages = 0, accelerations = 0, virages = 0,
    pedales = 0, portes = 0, chocs = 0, pietons = 0, avances = 0, retards = 0, arrets = 0 }
  pedale, bascules, dernier_choc, portes_signalees = 0, {}, nil, false
end
nouveau_trajet()

local function penaliser(poids)
  trajet.malus = trajet.malus + (1 - trajet.malus) * math.max(0, math.min(1, poids))
end

local function note_conduite()
  return 100 * (1 - trajet.malus)
end

local function alerter(texte, couleur)
  alerte = { texte = texte, couleur = couleur or ORANGE, fin = omsi.time() + 5 }
  if sans_faute > record then
    record = sans_faute
    omsi.storage.set("record_sans_faute", record)
  end
  sans_faute = 0
  if reglages.son and reglages.alertes then omsi.audio.play("bip.wav", { volume = 0.6 }) end
end

local function couleur_note(n)
  return n >= 90 and VERT or n >= 50 and ORANGE or ROUGE
end

local function pourcent(n)
  return n and string.format("%.0f %%", n) or "–"
end

local function texte_retard(s)
  if not s then return "–" end
  if math.abs(s) < 60 then return "À l'heure" end
  return fmt.delay(s) .. (s > 0 and " de retard" or " d'avance")
end

local function couleur_retard(s)
  if not s then return GRIS end
  return (s > 180 or s < -120) and ORANGE or VERT
end

local function ligne(nom, valeur, couleur)
  return { type = "row", align = "between", children = {
    { type = "text", text = nom, color = GRIS, grow = true },
    { type = "text", text = valeur, color = couleur or BLANC, weight = "bold" },
  } }
end

local function titre(texte, icone)
  return { type = "row", children = {
    { type = "icon", name = icone, color = BLANC, size = 18 },
    { type = "text", text = texte, color = BLANC, weight = "bold", grow = true },
  } }
end

local function km_texte(km)
  return (string.format("%.1f km", km):gsub("%.", ","))
end

-- Les erreurs suivies : nom affiché, clé, conseil donné au bilan
local ERREURS = {
  { "Freinages trop forts", "freinages", "Lâche l'accélérateur plus tôt et freine doucement, bien avant l'arrêt." },
  { "Accélérations trop fortes", "accelerations", "Appuie sur l'accélérateur petit à petit, surtout au départ." },
  { "Virages trop rapides", "virages", "Ralentis avant le virage, pas dedans." },
  { "Pédales alternées trop vite", "pedales", "Laisse rouler le bus un instant entre l'accélérateur et le frein." },
  { "Départs portes ouvertes", "portes", "Attends la fermeture complète des portes avant de partir." },
  { "Départs trop tôt", "avances", "Attends l'heure de départ affichée avant de quitter l'arrêt." },
  { "Chocs", "chocs", "Garde plus de distance et prends les virages plus larges." },
  { "Piétons touchés", "pietons", "Ralentis près des arrêts et des passages piétons." },
}

local function pire_erreur(liste)
  local pire, nombre = nil, 0
  for _, e in ipairs(ERREURS) do
    local n = 0
    for _, t in ipairs(liste) do n = n + (t[e[2]] or 0) end
    if n > nombre then pire, nombre = e, n end
  end
  return pire, nombre
end

-- ------------------------------------------------------------------ objectif du trajet
-- Il vient de l'erreur la plus fréquente des 5 derniers trajets : en faire un peu moins.
local function objectif_actuel()
  if objectif then return objectif end
  local derniers = {}
  for i = math.max(1, #historique - 4), #historique do derniers[#derniers + 1] = historique[i] end
  local pire, nombre = pire_erreur(derniers)
  if pire then
    local maxi = math.max(0, math.ceil(nombre / #derniers) - 1)
    objectif = { cle = pire[2], maxi = maxi, texte = string.format("%s : %s", pire[1],
      maxi == 0 and "zéro" or maxi .. " au plus") }
  else
    objectif = { note = 90, texte = "Conduite : 90 % ou plus" }
  end
  return objectif
end

local function objectif_tenu(t, conduite)
  local o = objectif_actuel()
  if o.note then return conduite >= o.note end
  return (t[o.cle] or 0) <= o.maxi
end

-- ------------------------------------------------------------------ médailles
local MEDAILLES = {
  { "premier", "Premier trajet", "Terminer un trajet", function() return totaux.trajets >= 1 end },
  { "parfait", "Trajet parfait", "Un trajet de 3 km ou plus sans erreur", function(t) return t and t.km >= 3 and not pire_erreur({ t }) end },
  { "ponctuel", "À l'heure", "Moins de 1 min d'écart moyen, sur 5 arrêts ou plus", function(t)
    return t and (t.arrets or 0) >= 5 and math.abs(t.retard or 999) < 60 end },
  { "douceur", "Tout en douceur", "10 km de suite sans erreur", function() return math.max(record, sans_faute) >= 10 end },
  { "objectifs", "Bon élève", "Réussir 5 objectifs", function() return totaux.objectifs >= 5 end },
  { "habitue", "Habitué", "Terminer 25 trajets", function() return totaux.trajets >= 25 end },
  { "route", "Grand rouleur", "Rouler 250 km notés", function() return totaux.km >= 250 end },
  { "expert", "Expert", "10 trajets de suite à 95 % ou plus", function()
    if #historique < 10 then return false end
    for i = #historique - 9, #historique do if (historique[i].conduite or 0) < 95 then return false end end
    return true
  end },
}

local function verifier_medailles(t)
  for _, m in ipairs(MEDAILLES) do
    if not medailles[m[1]] and m[4](t) then
      medailles[m[1]] = true
      omsi.storage.set("medailles", medailles)
      ui.toast(m[3], { title = "Médaille : " .. m[2], icon = "military_tech", color = VERT, seconds = 8 })
    end
  end
end

-- ------------------------------------------------------------------ anticipation
-- Le freinage nécessaire pour s'arrêter à temps : v² / 2d. Au-dessus de 0,7 m/s² on conseille de
-- lâcher l'accélérateur, au-dessus de 1,3 de freiner. Le jeu compte une secousse à 5 m/s².
local function conseiller(distance, nom, icone)
  local v = math.abs(omsi.speed() or 0) / 3.6
  if v < 4 or distance < 3 then return end
  local s = omsi.bus.state()
  local besoin = v * v / (2 * distance)
  local texte
  if besoin > 1.3 and -lisse_long < besoin * 0.7 then
    texte = "freine doucement"
  elseif besoin > 0.7 and s and (s.throttle or 0) > 0.05 then
    texte = "lâche l'accélérateur"
  end
  if not texte then return end
  conseil = { texte = string.format("%s à %d m : %s", nom, math.floor(distance / 10 + 0.5) * 10, texte),
    icone = icone, fin = omsi.time() + 1.5 }
  return true
end

local function anticiper()
  if conseil and omsi.time() >= conseil.fin then conseil = nil end
  if not reglages.anticipation or not omsi.has_vehicle() then return end
  local feu = omsi.traffic.light_ahead(120)
  if feu and feu.distance and (feu.aspect == "red" or feu.aspect == "yellow") then
    -- un feu qui aura changé avant qu'on y arrive ne demande pas de freiner
    local v = math.abs(omsi.speed() or 0) / 3.6
    local attente = feu.change_in or -1
    local passera = feu.aspect == "red" and attente >= 0 and v * attente < feu.distance * 0.8
    if not passera and conseiller(feu.distance - 5, feu.aspect == "red" and "Feu rouge" or "Feu orange", "traffic") then return end
  end
  local i = omsi.info()
  if not i.line or i.trip_done or i.at_stop or not i.next_stop then return end
  local distance = i.next_stop_distance_nav or i.next_stop_distance
  if not distance or distance > 150 then return end
  -- personne ne descend et personne n'attend : l'arrêt n'est pas forcément à faire
  local s = omsi.bus.state()
  local attendu = i.next_stop_id and omsi.people.waiting(i.next_stop_id) or 0
  if s and s.stop_request == false and attendu == 0 and i.next_stop_number ~= i.stops then return end
  conseiller(distance - 5, "Arrêt", "directions_bus")
end
omsi.every(0.25, anticiper)

-- Secondes à attendre avant l'heure de départ, quand le bus est à l'arrêt desservi
local function attente_depart()
  local i = omsi.info()
  if not i.at_stop or i.trip_done or not i.next_stop_departure or math.abs(omsi.speed() or 0) > 1 then return end
  local reste = (i.next_stop_departure - (omsi.world.time() or 0) + 43200) % 86400 - 43200
  if reste > 0 and reste < 3600 then return reste end
end

-- ------------------------------------------------------------------ place du panneau
-- Le joueur fait glisser le panneau ; sa place est gardée d'une partie à l'autre.
local place = omsi.storage.get("place") or { dx = 0, dy = 0 }
local place_gardee = { dx = place.dx, dy = place.dy }
local deplacement

local function garder_place(retrait)
  local dx, dy = ui.moved("coach")
  if not dx then return end
  local total = { dx = place.dx + dx, dy = place.dy + dy }
  if total.dx ~= place_gardee.dx or total.dy ~= place_gardee.dy then
    place_gardee = { dx = total.dx, dy = total.dy }
    omsi.storage.set("place", place_gardee)
    omsi.storage.save()
  end
  if retrait then place = total end
end

local function retirer_panneau()
  garder_place(true)
  ui.remove("coach")
end

local function commencer_deplacement()
  local dx, dy = ui.moved("coach")
  deplacement = { dx = dx, dy = dy, debut = omsi.time() }
  ui.focus(true)
  omsi.message("Fais glisser le panneau. La souris revient au jeu quand tu le lâches.", 4)
end

omsi.every(0.2, function()
  local d = deplacement
  if not d then return end
  if not ui.focused() then deplacement = nil; garder_place(false); return end
  local dx, dy = ui.moved("coach")
  if dx ~= d.dx or dy ~= d.dy then d.dx, d.dy, d.change = dx, dy, omsi.time() end
  local _, _, appui = omsi.input.mouse()
  if (d.change and not appui and omsi.time() - d.change > 0.3) or (not d.change and omsi.time() - d.debut > 15) then
    deplacement = nil
    ui.focus(false)
    garder_place(false)
  end
end)

-- ------------------------------------------------------------------ panneau
local panneau_mis = false
local function couleur_douceur()
  return douceur >= 1 and ROUGE or douceur >= 0.65 and ORANGE or VERT
end

local function montrer_panneau()
  if not reglages.visible or not omsi.has_vehicle() then
    if panneau_mis then retirer_panneau() end
    panneau_mis = false
    return
  end
  panneau_mis = true
  local retard = omsi.duty.delay()
  local note = note_conduite()
  local attente = attente_depart()
  local limite, vitesse = omsi.map.speed_limit(), math.abs(omsi.speed() or 0)
  local horaire = attente and ligne("Départ dans", string.format("%d:%02d", math.floor(attente / 60), math.floor(attente % 60)), ORANGE)
    or ligne("Horaire", omsi.duty.active() and texte_retard(retard) or "Pas de service",
      omsi.duty.active() and couleur_retard(retard) or GRIS)
  local compact = reglages.compact
  local entete = { type = "row", gap = 6, children = {
    { type = "icon", name = "directions_bus", color = BLANC, size = 18 },
    { type = "text", text = compact and ("Coach  " .. pourcent(note)) or "STALIUM · Coach",
      color = compact and couleur_note(note) or BLANC, weight = "bold", grow = true, wrap = false },
    { type = "button", id = "deplacer", icon = "open_with", text = "" },
    { type = "button", id = "taille", icon = compact and "expand_more" or "expand_less", text = "" },
  } }
  local jauge = { type = "bar", id = "douceur", value = math.min(1, douceur), color = couleur_douceur(), background = "#FFFFFF22" }
  local enfants
  if compact then
    enfants = { entete, jauge }
    if attente then enfants[3] = horaire end
  else
    enfants = {
      entete,
      ligne("Conduite (estimée)", pourcent(note), couleur_note(note)),
      { type = "bar", value = note / 100, color = couleur_note(note), background = "#FFFFFF22" },
      { type = "text", text = "Souplesse : reste dans le vert", color = GRIS, size = 12 },
      jauge,
      ligne("Sans erreur depuis", km_texte(sans_faute), sans_faute >= record and record > 0 and VERT or BLANC),
      ligne("Confort (dernier trajet)", pourcent(confort), confort and couleur_note(confort) or GRIS),
      ligne("Vitesse", limite and string.format("%.0f / %.0f km/h", vitesse, limite) or string.format("%.0f km/h", vitesse),
        limite and vitesse > limite + 3 and ORANGE or BLANC),
      horaire,
      { type = "text", text = "Objectif · " .. objectif_actuel().texte, color = "#8CC4F5", size = 12 },
      { type = "button", id = "progres", text = "Mes progrès", icon = "trending_up", color = BLEU },
    }
  end
  if alerte and omsi.time() >= alerte.fin then alerte = nil end
  if alerte and reglages.alertes then
    enfants[#enfants + 1] = { type = "box", color = alerte.couleur, children = {
      { type = "row", children = {
        { type = "icon", name = "warning", color = alerte.couleur, size = 18 },
        { type = "text", text = alerte.texte, color = BLANC, weight = "bold", grow = true },
      } },
    } }
  elseif conseil then
    enfants[#enfants + 1] = { type = "box", color = "#5AA9F2", children = {
      { type = "row", children = {
        { type = "icon", name = conseil.icone, color = "#5AA9F2", size = 18 },
        { type = "text", text = conseil.texte, color = BLANC, weight = "bold", grow = true },
      } },
    } }
  end
  -- x et y vont vers le milieu de l'écran : à droite et en bas, le sens s'inverse
  local coin = COINS[reglages.coin] or "top_left"
  local x = 16 + (coin:find("right") and -place.dx or place.dx)
  local y = 60 + (coin:find("bottom") and -place.dy or place.dy)
  ui.set("coach", { anchor = coin, x = x, y = y, width = compact and 230 or 290,
    background = NUIT, accent = BLEU, draggable = true, grab = true, children = enfants })
end

-- ------------------------------------------------------------------ bilan
local function moyenne(liste, cle)
  local somme, n = 0, 0
  for _, t in ipairs(liste) do
    if t[cle] then somme, n = somme + t[cle], n + 1 end
  end
  return n > 0 and somme / n or nil
end

local function ecart(valeur, reference)
  if not valeur or not reference then return "Premier trajet noté", GRIS end
  local d = math.floor(valeur + 0.5) - math.floor(reference + 0.5)
  if d == 0 then return "Comme d'habitude", GRIS end
  return string.format("%+d points", d), d > 0 and VERT or ORANGE
end

local function montrer_bilan()
  if not bilan or omsi.time() >= bilan.fin then
    bilan = nil
    ui.remove("bilan")
    return
  end
  local b = bilan
  local enfants = {
    titre(b.titre, "emoji_events"),
    ligne("Conduite", pourcent(b.conduite), couleur_note(b.conduite)),
    ligne("Confort", pourcent(b.confort), couleur_note(b.confort)),
    ligne("Retard moyen", texte_retard(b.retard), couleur_retard(b.retard)),
    ligne("Distance", km_texte(b.km)),
    { type = "divider", color = "#FFFFFF33" },
  }
  local fautes = 0
  for _, f in ipairs(ERREURS) do
    local n = b[f[2]] or 0
    if n > 0 then
      fautes = fautes + 1
      enfants[#enfants + 1] = ligne(f[1], tostring(math.floor(n)), ORANGE)
    end
  end
  if fautes == 0 then enfants[#enfants + 1] = ligne("Erreurs", "Aucune, bravo !", VERT) end
  if b.objectif then
    enfants[#enfants + 1] = { type = "row", children = {
      { type = "icon", name = b.objectif.tenu and "check_circle" or "flag", color = b.objectif.tenu and VERT or ORANGE, size = 18 },
      { type = "text", text = (b.objectif.tenu and "Objectif réussi · " or "Objectif manqué · ") .. b.objectif.texte,
        color = BLANC, size = 13, grow = true },
    } }
  end
  local pire = pire_erreur({ b })
  if pire then
    enfants[#enfants + 1] = { type = "box", color = BLEU, children = {
      { type = "text", text = "Conseil : " .. pire[3], color = BLANC, size = 13 },
    } }
  end
  enfants[#enfants + 1] = { type = "divider", color = "#FFFFFF33" }
  local c, cc = ecart(b.conduite, b.avant_conduite)
  local d, cd = ecart(b.confort, b.avant_confort)
  enfants[#enfants + 1] = ligne("Conduite, par rapport à avant", c, cc)
  enfants[#enfants + 1] = ligne("Confort, par rapport à avant", d, cd)
  enfants[#enfants + 1] = { type = "text", size = 11, color = GRIS,
    text = "Bilan indicatif : il ne change ni la feuille de route ni la paie." }
  enfants[#enfants + 1] = { type = "button", id = "fermer", text = "Fermer", icon = "close", color = BLEU }
  ui.set("bilan", { anchor = "right", x = 16, y = 0, width = 340, background = NUIT, accent = BLEU,
    grab = true, draggable = true, children = enfants })
end

local function preparer_bilan(nom, liste, objectif_fini)
  local b = { titre = nom, objectif = objectif_fini, fin = omsi.time() + 60, km = 0 }
  for _, t in ipairs(liste) do
    b.km = b.km + (t.km or 0)
    for _, e in ipairs(ERREURS) do b[e[2]] = (b[e[2]] or 0) + (t[e[2]] or 0) end
  end
  b.conduite, b.confort, b.retard = moyenne(liste, "conduite"), moyenne(liste, "confort"), moyenne(liste, "retard")
  -- la comparaison se fait avec les 10 trajets d'avant ceux du bilan
  local avant = {}
  for i = math.max(1, #historique - #liste - 9), #historique - #liste do avant[#avant + 1] = historique[i] end
  b.avant_conduite, b.avant_confort = moyenne(avant, "conduite"), moyenne(avant, "confort")
  bilan = b
  montrer_bilan()
end

-- ------------------------------------------------------------------ progrès
local function garder_record()
  if sans_faute > record then
    record = sans_faute
    omsi.storage.set("record_sans_faute", record)
  end
end

local function montrer_progres()
  if not progres then ui.remove("progres"); return end
  local enfants = { titre("Mes progrès", "trending_up"),
    { type = "tabs", id = "onglet", tabs = { "Résumé", "Médailles" }, selected = onglet } }
  local n = #historique
  if onglet == 2 then
    local gagnees = 0
    for _, m in ipairs(MEDAILLES) do
      local ok = medailles[m[1]]
      if ok then gagnees = gagnees + 1 end
      enfants[#enfants + 1] = { type = "row", children = {
        { type = "icon", name = ok and "military_tech" or "lock", color = ok and "#F2C94C" or GRIS, size = 20 },
        { type = "text", text = m[2], color = ok and BLANC or GRIS, weight = "bold" },
        { type = "text", text = m[3], color = GRIS, size = 12, grow = true, align = "right" },
      } }
    end
    enfants[#enfants + 1] = ligne("Médailles gagnées", string.format("%d / %d", gagnees, #MEDAILLES), VERT)
  elseif n == 0 then
    enfants[#enfants + 1] = { type = "text", text = "Termine un trajet pour voir tes progrès ici.", color = GRIS }
  else
    local dix, avant, notes, conforts = {}, {}, {}, {}
    local meilleur = 0
    for i, t in ipairs(historique) do
      if i > n - 10 then dix[#dix + 1] = t elseif i > n - 20 then avant[#avant + 1] = t end
      if i > n - 30 then notes[#notes + 1] = t.conduite; conforts[#conforts + 1] = t.confort end
      meilleur = math.max(meilleur, t.conduite)
    end
    local function courbe(nom, valeurs, couleur)
      if #valeurs < 2 then return end
      enfants[#enfants + 1] = { type = "text", text = nom .. " : tes " .. #valeurs .. " derniers trajets", color = GRIS, size = 12 }
      enfants[#enfants + 1] = { type = "chart", values = valeurs, min = 0, max = 100, height = 44, color = couleur, fill = true }
    end
    courbe("Conduite", notes, "#5AA9F2")
    courbe("Confort", conforts, VERT)
    local c, f = moyenne(dix, "conduite"), moyenne(dix, "confort")
    enfants[#enfants + 1] = ligne("Conduite moyenne (10 derniers)", pourcent(c), couleur_note(c))
    enfants[#enfants + 1] = ligne("Confort moyen (10 derniers)", pourcent(f), couleur_note(f))
    if #avant > 0 then
      local texte, couleur = ecart(c, moyenne(avant, "conduite"))
      enfants[#enfants + 1] = ligne("Conduite, par rapport aux 10 d'avant", texte, couleur)
    end
    enfants[#enfants + 1] = ligne("Meilleure conduite", pourcent(meilleur), VERT)
    enfants[#enfants + 1] = ligne("Distance notée", km_texte(totaux.km))
    enfants[#enfants + 1] = ligne("Objectifs réussis", tostring(math.floor(totaux.objectifs)))
    local pire, nombre = pire_erreur(dix)
    if pire then
      enfants[#enfants + 1] = { type = "box", color = ORANGE, children = {
        { type = "text", text = string.format("À travailler : %s (%d fois sur %d trajet%s)",
          pire[1]:lower(), math.floor(nombre), #dix, #dix > 1 and "s" or ""), color = BLANC, weight = "bold", size = 13 },
        { type = "text", text = pire[3], color = GRIS, size = 13 },
      } }
    end
  end
  if onglet == 1 then
    enfants[#enfants + 1] = ligne("Record sans erreur", km_texte(math.max(record, sans_faute)), VERT)
  end
  enfants[#enfants + 1] = { type = "button", id = "fermer", text = "Fermer", icon = "close", color = BLEU }
  ui.set("progres", { anchor = "center", x = 0, y = 0, width = 400, background = NUIT, accent = BLEU,
    grab = true, draggable = true, children = enfants })
end

omsi.on("trip_done", function(numero, fin, conduite, note_confort)
  local fini = trajet
  nouveau_trajet()
  if fin ~= "arrived" then return end
  confort = note_confort
  fini.conduite, fini.confort = conduite, note_confort
  fini.retard = fini.arrets > 0 and fini.retards / fini.arrets or nil
  fini.malus, fini.retards = nil, nil
  -- un trajet trop court ne compte pas pour l'objectif
  local objectif_fini
  if fini.km >= 0.5 then
    objectif_fini = { texte = objectif_actuel().texte, tenu = objectif_tenu(fini, conduite) }
    if objectif_fini.tenu then totaux.objectifs = totaux.objectifs + 1 end
    objectif = nil
  end
  totaux.trajets, totaux.km = totaux.trajets + 1, totaux.km + fini.km
  omsi.storage.set("totaux", totaux)
  service[#service + 1] = fini
  historique[#historique + 1] = fini
  while #historique > HISTORIQUE_MAX do table.remove(historique, 1) end
  omsi.storage.set("trajets", historique)
  garder_record()
  verifier_medailles(fini)
  omsi.storage.save()
  montrer_progres()
  if not reglages.bilan then return end
  local dernier = numero >= #omsi.duty.trips()
  if dernier and #service > 1 then
    preparer_bilan(string.format("Bilan du service (%d trajets)", #service), service, objectif_fini)
  else
    preparer_bilan("Bilan du trajet", { fini }, objectif_fini)
  end
end)

omsi.on("duty_start", function() service = {}; objectif = nil; nouveau_trajet() end)

omsi.on("stop_depart", function(_, _, _, retard)
  -- le jeu compte un départ trop tôt à plus de 2 minutes d'avance
  if retard and retard < -120 then
    trajet.avances = trajet.avances + 1
    alerter("Parti trop tôt")
  end
end)

omsi.on("ui_change", function(panneau, element, valeur)
  if panneau == "progres" and element == "onglet" then
    onglet = valeur
    montrer_progres()
  end
end)

omsi.on("stop_arrive", function(_, _, _, retard)
  if retard then
    trajet.retards, trajet.arrets = trajet.retards + retard, trajet.arrets + 1
  end
end)

-- ------------------------------------------------------------------ erreurs
omsi.on("jolt", function(long, travers)
  penaliser(0.1)
  -- mêmes seuils que le jeu : 5 m/s² en long, 3 m/s² en travers
  if math.abs(travers) / 3 > math.abs(long) / 5 then
    trajet.virages = trajet.virages + 1
    alerter("Virage trop rapide")
  elseif long < 0 then
    trajet.freinages = trajet.freinages + 1
    alerter("Freinage trop fort")
  else
    trajet.accelerations = trajet.accelerations + 1
    alerter("Accélération trop forte")
  end
end)

omsi.on("crash", function(_, vitesse)
  penaliser(math.abs(vitesse or 0) / 18)
  -- un bus qui frotte un mur envoie un choc par image : on n'en compte qu'un
  local t = omsi.time()
  if not dernier_choc or t - dernier_choc > 2 then
    trajet.chocs = trajet.chocs + 1
    alerter("Choc !", ROUGE)
  end
  dernier_choc = t
end)

omsi.on("pedestrian", function(nombre)
  trajet.pietons = trajet.pietons + (nombre or 1)
  alerter("Piéton touché !", ROUGE)
end)

omsi.on("frame", function(dt)
  local s = omsi.bus.state()
  if not s then return end
  local vitesse = math.abs(s.speed or 0)
  local km = vitesse * dt / 3600
  trajet.km = trajet.km + km
  trajet.malus = math.max(0, trajet.malus - km / 30)
  sans_faute = sans_faute + km

  -- La jauge lisse les accélérations comme le jeu, puis redescend doucement pour rester lisible.
  local travers, long = omsi.bus.acceleration()
  if travers and long then
    local poids, k = math.min(1, vitesse / 3.6), math.min(0.5, 10 * dt)
    lisse_long = lisse_long + (long * poids - lisse_long) * k
    lisse_travers = lisse_travers + (travers * poids - lisse_travers) * k
    douceur = math.max(math.abs(lisse_long) / 5, math.abs(lisse_travers) / 3, douceur - dt * 0.8)
  end

  if s.doors_open and vitesse > 3.6 then
    if not portes_signalees then
      portes_signalees = true
      trajet.portes = trajet.portes + 1
      alerter("Portes ouvertes en roulant", ROUGE)
    end
  elseif not s.doors_open or vitesse < 1 then
    portes_signalees = false
  end

  local t = omsi.time()
  local p = (s.throttle or 0) > 0.2 and 1 or (s.brake or 0) > 0.2 and -1 or pedale
  if p ~= pedale and pedale ~= 0 then bascules[#bascules + 1] = t end
  pedale = p
  while bascules[1] and t - bascules[1] > 4 do table.remove(bascules, 1) end
  if #bascules > 4 then
    bascules = {}
    penaliser(0.05)
    trajet.pedales = trajet.pedales + 1
    alerter("Va plus doucement sur les pédales")
  end
end)

-- ------------------------------------------------------------------ commandes
local function basculer()
  reglages.visible = not reglages.visible
  omsi.plugin.set_setting("visible", reglages.visible)
  montrer_panneau()
end

local raccourci
local function poser_touche()
  if raccourci then omsi.cancel(raccourci) end
  raccourci = omsi.input.hotkey(reglages.touche, basculer)
end
poser_touche()

omsi.on("setting", function(cle, valeur)
  reglages[cle] = valeur
  if cle == "touche" then poser_touche() end
  if cle == "coin" then       -- un nouveau coin : on repart de sa place normale
    ui.remove("coach")
    place, place_gardee = { dx = 0, dy = 0 }, { dx = 0, dy = 0 }
    omsi.storage.set("place", place_gardee)
  end
  if cle == "bilan" and not valeur then bilan = nil; ui.remove("bilan") end
  montrer_panneau()
end)

omsi.on("ui_click", function(panneau, bouton)
  if panneau == "bilan" and bouton == "fermer" then
    bilan = nil
    ui.remove("bilan")
  elseif panneau == "progres" and bouton == "fermer" then
    progres = false
    montrer_progres()
  elseif panneau == "coach" and bouton == "progres" then
    progres = not progres
    montrer_progres()
  elseif panneau == "coach" and bouton == "deplacer" then
    commencer_deplacement()
  elseif panneau == "coach" and bouton == "taille" then
    reglages.compact = not reglages.compact
    omsi.plugin.set_setting("compact", reglages.compact)
    montrer_panneau()
  end
end)

if omsi.game.has("ui.set_menu_item") then
  ui.set_menu_item("reglages", "Coach Stalium : réglages", "settings")
  ui.set_menu_item("progres", "Coach Stalium : mes progrès", "trending_up")
  omsi.on("menu_item", function(id)
    if id == "progres" then progres = true; montrer_progres() end
    if id == "reglages" then
      omsi.plugin.show_settings(true)
      ui.focus(true)
    end
  end)
end

omsi.on("vehicle", function() pedale, bascules = 0, {}; montrer_panneau() end)
omsi.every(0.5, montrer_panneau)
omsi.every(1, function() if bilan then montrer_bilan() end end)
omsi.every(5, function() garder_place(false) end)
omsi.every(0.1, function()
  if panneau_mis then ui.update("coach", "douceur", { value = math.min(1, douceur), color = couleur_douceur() }) end
end)
omsi.on("stop", function()
  garder_place(false)
  garder_record()
  omsi.storage.save()
end)
