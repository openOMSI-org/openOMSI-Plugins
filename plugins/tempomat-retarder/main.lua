-- plugins/tempomat.lua
-- Tempomat mit openOMSI-Einstellungen, lesbaren Hotkey-Labels & Vollgas-Modus

local cruise_on = false
local set_kmh = 0
local ret_on = false
local current_brake = 0
local current_throttle = 0
local last_speed = 0
local full_throttle_mode = false

local cfg = omsi.plugin.settings({
    { key = "key_toggle",   type = "text", label = "Taste: Tempomat Ein/Aus",    default = "KeyC" },
    { key = "key_kickdown", type = "text", label = "Taste: Vollgas-Modus (100%)", default = "KeyV" },
    { key = "key_plus",     type = "text", label = "Taste: +1 km/h",             default = "NumpadAdd" },
    { key = "key_minus",    type = "text", label = "Taste: -1 km/h",             default = "NumpadSubtract" },
    { key = "key_z10",      type = "text", label = "Taste: Zone 10 km/h",        default = "Digit1" },
    { key = "key_z20",      type = "text", label = "Taste: Zone 20 km/h",        default = "Digit2" },
    { key = "key_z30",      type = "text", label = "Taste: Zone 30 km/h",        default = "Digit3" },
    { key = "key_z50",      type = "text", label = "Taste: Zone 50 km/h",        default = "Digit5" },
    { key = "key_z60",      type = "text", label = "Taste: Zone 60 km/h",        default = "Digit6" },
    { key = "key_zmax",     type = "text", label = "Taste: Max-Tempo",           default = "Digit9" },
}, "Tempomat & Retarder")

omsi.on("setting", function(key, value)
    cfg[key] = value
end)

local function short_key(k)
    if not k or k == "" then return "-" end
    k = tostring(k)
    k = k:gsub("^Digit", "")
    k = k:gsub("^Key", "")
    k = k:gsub("^NumpadAdd$", "N+")
    k = k:gsub("^NumpadSubtract$", "N-")
    k = k:gsub("^Numpad", "N")
    return k
end

local function get_bus_max_speed()
    local vars = omsi.bus.get_vars({ "max_speed", "antrieb_vmax", "vmax", "speed_limit" })
    if vars then
        local v = vars.max_speed or vars.antrieb_vmax or vars.vmax or vars.speed_limit
        if v and v >= 60 and v <= 140 then
            return math.floor(v + 0.5)
        end
    end
    return 85
end

local bus_stop_vars = {
    "bremse_halte",
    "bremse_halte_sw",
    "door_freigabe",
    "door_20h_sw",
    "haltewunschlampe"
}

local function suppress_bus_stop_brake()
    local vars = omsi.bus.get_vars(bus_stop_vars)
    if not vars then return end
    for name, val in pairs(vars) do
        if name ~= "haltewunschlampe" and val and val ~= 0 then
            omsi.set_var(name, 0)
        end
    end
end

local function detect_retarder()
    local vars = omsi.bus.get_vars({ "antrieb_retarder_sw", "antrieb_retarder_stufe", "retarder_stufe", "retarder_active" })
    if not vars then return nil end
    if vars.antrieb_retarder_sw ~= nil then return "antrieb_retarder_sw", 1 end
    if vars.antrieb_retarder_stufe ~= nil then return "antrieb_retarder_stufe", 3 end
    if vars.retarder_stufe ~= nil then return "retarder_stufe", 3 end
    if vars.retarder_active ~= nil then return "retarder_active", 1 end
    return nil
end

local function switch_retarder(enable)
    local var_name, target_val = detect_retarder()
    if not var_name then return false end
    if enable and not ret_on then
        omsi.set_var(var_name, target_val)
        ret_on = true
    elseif not enable and ret_on then
        omsi.set_var(var_name, 0)
        ret_on = false
    end
    return true
end

-- Sauberes Nullsetzen ohne Nachlaufen beim Abschalten
local function stop_cruise(msg)
    if not cruise_on then return end
    cruise_on = false
    current_brake = 0
    current_throttle = 0
    omsi.bus.hold_controls({ throttle = 0, brake = 0 }, 0.01)
    omsi.bus.release_controls()
    switch_retarder(false)
    if msg then omsi.message(msg, 2) end
end

local function toggle_cruise()
    if not omsi.has_vehicle() then return end
    if cruise_on then
        stop_cruise("Tempomat AUS")
    else
        local v = omsi.var("Velocity") or 0
        if v >= 5 then
            set_kmh = math.floor(v + 0.5)
            current_brake = 0
            current_throttle = 0
            last_speed = v
            cruise_on = true
            omsi.message("Tempomat AN: " .. set_kmh .. " km/h", 2)
        else
            omsi.message("Bitte erst anrollen (ab 5 km/h)", 2)
        end
    end
end

local function toggle_full_throttle()
    full_throttle_mode = not full_throttle_mode
    local info = full_throttle_mode and "Vollgas-Modus AN (100%)" or "Normal-Modus (70% Gas)"
    omsi.message(info, 2)
end

local function set_target_speed(kmh)
    if not omsi.has_vehicle() then return end
    local max_v = get_bus_max_speed()
    set_kmh = math.max(5, math.min(max_v, kmh))
    cruise_on = true
    omsi.message("Tempomat: " .. set_kmh .. " km/h", 1.5)
end

local function step_speed(delta)
    if not omsi.has_vehicle() then return end
    local v = omsi.var("Velocity") or 0
    local max_v = get_bus_max_speed()
    if not cruise_on then
        if v < 5 then return end
        set_kmh = math.floor(v + 0.5) + delta
        cruise_on = true
    else
        set_kmh = set_kmh + delta
    end
    set_kmh = math.max(5, math.min(max_v, set_kmh))
    if cruise_on then
        suppress_bus_stop_brake()
    end
    omsi.message("Ziel: " .. set_kmh .. " km/h", 1.5)
end
local function draw_panel()
    if not omsi.has_vehicle() then
        omsi.ui.remove("cruise_panel")
        return
    end
    local max_v = get_bus_max_speed()
    local title_txt = cruise_on and ("AKTIV: " .. set_kmh .. " km/h") or ("AUS [" .. short_key(cfg.key_toggle) .. "]")
    local sub_txt = detect_retarder() and "Bus-Retarder + Bergbremse" or "Brems-Retarder aktiv"

    local gas_pct = math.floor(current_throttle * 100 + 0.5)
    local brk_pct = math.floor(current_brake * 100 + 0.5)
    local telemetry_txt = string.format("Gas: %d%%   |   Bremse: %d%%", gas_pct, brk_pct)

    local kick_txt = full_throttle_mode
        and ("Vollgas (100%): AN [" .. short_key(cfg.key_kickdown) .. "]")
        or  ("Vollgas (100%): AUS [" .. short_key(cfg.key_kickdown) .. "]")

    omsi.ui.set("cruise_panel", {
        anchor = "top_left",
        x = 16,
        y = 70,
        width = 310,
        accent = "#F47F30",
        children = {
            {
                type = "row",
                gap = 4,
                children = {
                    { type = "text", text = "TEMPOMAT", size = 12, grow = true },
                    { type = "button", id = "btn_settings", text = "Tasten" }
                }
            },
            { type = "text", text = title_txt, size = 20, weight = "bold" },
            { type = "text", text = sub_txt, size = 11 },
            { type = "text", text = telemetry_txt, size = 12, weight = "bold" },
            {
                type = "row",
                gap = 4,
                children = {
                    { type = "button", id = "btn_m5", text = "-5", grow = true },
                    { type = "button", id = "btn_m1", text = "-1 [" .. short_key(cfg.key_minus) .. "]", grow = true },
                    { type = "button", id = "btn_p1", text = "+1 [" .. short_key(cfg.key_plus) .. "]", grow = true },
                    { type = "button", id = "btn_p5", text = "+5", grow = true },
                }
            },
            {
                type = "row",
                gap = 4,
                children = {
                    { type = "button", id = "btn_z10", text = "10 [" .. short_key(cfg.key_z10) .. "]", grow = true },
                    { type = "button", id = "btn_z20", text = "20 [" .. short_key(cfg.key_z20) .. "]", grow = true },
                    { type = "button", id = "btn_z30", text = "30 [" .. short_key(cfg.key_z30) .. "]", grow = true },
                }
            },
            {
                type = "row",
                gap = 4,
                children = {
                    { type = "button", id = "btn_z50",  text = "50 [" .. short_key(cfg.key_z50) .. "]", grow = true },
                    { type = "button", id = "btn_z60",  text = "60 [" .. short_key(cfg.key_z60) .. "]", grow = true },
                    { type = "button", id = "btn_zmax", text = max_v .. " [" .. short_key(cfg.key_zmax) .. "]", grow = true },
                }
            },
            { type = "button", id = "btn_kickdown", text = kick_txt },
            { type = "button", id = "btn_toggle", text = cruise_on and ("Ausschalten [" .. short_key(cfg.key_toggle) .. "]") or ("Einschalten [" .. short_key(cfg.key_toggle) .. "]") }
        }
    })
end

omsi.on("ui_click", function(panel, element)
    if panel ~= "cruise_panel" then return end
    if element == "btn_settings" then
        if omsi.plugin and omsi.plugin.show_settings then
            omsi.plugin.show_settings()
        end
    elseif element == "btn_m5" then step_speed(-5)
    elseif element == "btn_m1" then step_speed(-1)
    elseif element == "btn_p1" then step_speed(1)
    elseif element == "btn_p5" then step_speed(5)
    elseif element == "btn_z10" then set_target_speed(10)
    elseif element == "btn_z20" then set_target_speed(20)
    elseif element == "btn_z30" then set_target_speed(30)
    elseif element == "btn_z50" then set_target_speed(50)
    elseif element == "btn_z60" then set_target_speed(60)
    elseif element == "btn_zmax" then set_target_speed(get_bus_max_speed())
    elseif element == "btn_kickdown" then toggle_full_throttle()
    elseif element == "btn_toggle" then toggle_cruise()
    end
    draw_panel()
end)

omsi.on("key", function(key, down)
    if not down then return end

    if key == "F10" then
        omsi.ui.focus(not omsi.ui.focused())
    elseif key == cfg.key_toggle then
        toggle_cruise()
        draw_panel()
    elseif key == cfg.key_kickdown then
        toggle_full_throttle()
        draw_panel()
    elseif key == cfg.key_plus or key == "PageUp" then
        step_speed(1)
        draw_panel()
    elseif key == cfg.key_minus or key == "PageDown" then
        step_speed(-1)
        draw_panel()
    elseif key == cfg.key_z10 then
        set_target_speed(10)
        draw_panel()
    elseif key == cfg.key_z20 then
        set_target_speed(20)
        draw_panel()
    elseif key == cfg.key_z30 then
        set_target_speed(30)
        draw_panel()
    elseif key == cfg.key_z50 then
        set_target_speed(50)
        draw_panel()
    elseif key == cfg.key_z60 then
        set_target_speed(60)
        draw_panel()
    elseif key == cfg.key_zmax then
        set_target_speed(get_bus_max_speed())
        draw_panel()
    elseif cruise_on and (key == "KeyS" or key == "Numpad2" or key == "ArrowDown") then
        stop_cruise("Tempomat durch Bremse AUS")
        draw_panel()
    end
end)

omsi.every(0.05, function()
    if not omsi.has_vehicle() then
        cruise_on = false
        ret_on = false
        current_brake = 0
        current_throttle = 0
        return
    end
    if not cruise_on then return end

    suppress_bus_stop_brake()

    if omsi.input and omsi.input.action and omsi.input.action("brake") then
        stop_cruise("Tempomat durch Bremse AUS")
        draw_panel()
        return
    end

    local v = omsi.var("Velocity") or 0
    local accel = (v - last_speed) / 0.05
    last_speed = v

    local diff = set_kmh - v
    local target_gas = 0
    local target_brake = 0

    if diff > 0.1 then
        switch_retarder(false)
        target_brake = 0

        local manual_gas = (omsi.input and omsi.input.action and omsi.input.action("throttle"))
        local is_uphill = (current_throttle > 0.45 and accel < 1.2 and diff > 1.5)
        local max_gas = (full_throttle_mode or is_uphill or manual_gas) and 1.0 or 0.70

        if full_throttle_mode or manual_gas then
            target_gas = 1.0
        else
            target_gas = math.min(max_gas, 0.15 + diff * 0.11)
        end
    elseif diff < -0.2 then
        target_gas = 0
        local over = math.abs(diff)
        switch_retarder(true)

        if over > 6.0 then
            target_brake = 0.26
        else
            target_brake = math.min(0.42, 0.08 + over * 0.08)
        end
    else
        switch_retarder(false)
        target_gas = 0
        target_brake = 0
    end

    local gas_step = full_throttle_mode and 0.06 or 0.025
    if current_throttle < target_gas then
        current_throttle = math.min(target_gas, current_throttle + gas_step)
    else
        current_throttle = math.max(target_gas, current_throttle - 0.05)
    end

    if current_brake < target_brake then
        current_brake = math.min(target_brake, current_brake + 0.012)
    else
        current_brake = math.max(target_brake, current_brake - 0.025)
    end

    -- Kürzere Haltezeit (0.08s statt 0.15s) verhindert Überschneidung beim Bremsen
    omsi.bus.hold_controls({ throttle = current_throttle, brake = current_brake }, 0.08)
end)

omsi.every(0.1, draw_panel)
