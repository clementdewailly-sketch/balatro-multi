-- Interfaces du mod, construites avec le système d'UI de Balatro
-- pour garder exactement le style du jeu.
local B = BMULTI
local ui = {}
ui.current = nil -- écran ouvert : menu | host | join | connecting | lobby | scores | end

local TEAM_NAMES = { "Rouge", "Bleue", "Verte", "Dorée" }
local function team_colour(t)
    return ({ G.C.RED, G.C.BLUE, G.C.GREEN, G.C.GOLD })[t] or G.C.GREY
end

local function fmt(n)
    if number_format then return number_format(n) end
    return tostring(math.floor(n or 0))
end

-- ---------- petites briques ----------

local function T(text, scale, colour)
    return { n = G.UIT.T, config = { text = text, scale = scale or 0.4, colour = colour or G.C.UI.TEXT_LIGHT, shadow = true } }
end

local function R(nodes, cfg)
    cfg = cfg or {}
    cfg.align = cfg.align or "cm"
    return { n = G.UIT.R, config = cfg, nodes = nodes }
end

local function C(nodes, cfg)
    cfg = cfg or {}
    cfg.align = cfg.align or "cm"
    return { n = G.UIT.C, config = cfg, nodes = nodes }
end

local function title(text)
    return R({ { n = G.UIT.O, config = { object = DynaText({
        string = { text }, colours = { G.C.WHITE }, shadow = true, bump = true,
        scale = 0.75, pop_in = 0.1, silent = true,
    }) } } }, { padding = 0.1 })
end

local function button(label, func, colour, w)
    return C({ UIBox_button({
        label = { label }, button = func, colour = colour or G.C.RED,
        minw = w or 3.2, minh = 0.7, scale = 0.45,
    }) }, { padding = 0.05 })
end

local function panel(rows, minw)
    return R({ C(rows, { r = 0.1, colour = G.C.BLACK, padding = 0.15, emboss = 0.05, minw = minw or 8 }) }, { padding = 0.05 })
end

local function input(id, ref, prompt, w, max)
    return create_text_input({
        id = id, w = w or 4, max_length = max or 16, prompt_text = prompt,
        ref_table = B.cfg, ref_value = ref, extended_corpus = true, keyboard_offset = 1,
    })
end

local function badge(colour)
    return C({}, { minw = 0.28, minh = 0.42, r = 0.06, colour = colour })
end

local function open(name, contents, back)
    ui.current = name
    G.FUNCS.overlay_menu({
        definition = create_UIBox_generic_options({ back_func = back or "bmulti_close", contents = contents }),
    })
end

-- ---------- bouton du menu principal ----------

function ui.remove_menu_button()
    if G.BMULTI_BTN then
        G.BMULTI_BTN:remove()
        G.BMULTI_BTN = nil
    end
end

function ui.add_menu_button()
    ui.remove_menu_button()
    G.BMULTI_BTN = UIBox({
        definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
            UIBox_button({ label = { "MULTIJOUEUR" }, button = "bmulti_open", colour = G.C.RED,
                           minw = 3.4, minh = 0.9, scale = 0.55 }),
        } },
        config = { align = "tri", offset = { x = -0.3, y = 0.3 }, major = G.ROOM_ATTACH, bond = "Weak" },
    })
end

-- ---------- écran : menu multijoueur ----------

function ui.open_menu(err)
    if B.cfg.name == nil or B.cfg.name == "" then B.cfg.name = B.player_name() end
    local rows = {
        R({ T("Ton pseudo", 0.4) }, { padding = 0.05 }),
        R({ input("bmulti_name", "name", "Pseudo", 4, 16) }, { padding = 0.05 }),
    }
    local contents = {
        title("MULTIJOUEUR"),
        panel(rows),
        R({ button("Héberger", "bmulti_goto_host", G.C.ORANGE), button("Rejoindre", "bmulti_goto_join", G.C.BLUE) }, { padding = 0.1 }),
    }
    if err then
        table.insert(contents, R({ T(err, 0.35, G.C.RED) }, { padding = 0.1 }))
    end
    open("menu", contents)
end

-- ---------- écran : héberger ----------

function ui.open_host(err)
    local ip = B.net.local_ip()
    local rows = {
        R({ T("Le serveur va se lancer sur ton PC.", 0.38) }, { padding = 0.04 }),
        R({ T("Port :", 0.4), C({ input("bmulti_port", "port", "7777", 2, 5) }, { padding = 0.05 }) }, { padding = 0.04 }),
        R({ T("Tes amis se connectent à : ", 0.38), T(ip .. ":" .. tostring(B.cfg.port), 0.42, G.C.GOLD) }, { padding = 0.04 }),
        R({ T("Par Internet : Radmin VPN, ZeroTier, Tailscale,", 0.3, G.C.UI.TEXT_INACTIVE) }),
        R({ T("ou ouvre ce port (TCP) sur ta box.", 0.3, G.C.UI.TEXT_INACTIVE) }),
    }
    local contents = {
        title("HÉBERGER"),
        panel(rows),
        R({
            button("Lancer et entrer", "bmulti_host_start", G.C.GREEN, 3.6),
            button("Serveur déjà lancé", "bmulti_host_existing", G.C.BLUE, 3.6),
        }, { padding = 0.1 }),
        R({ button(B.cfg.solo and "Mode test 1 joueur : OUI" or "Mode test 1 joueur : NON",
                   "bmulti_toggle_solo", B.cfg.solo and (G.C.PURPLE or G.C.BLUE) or G.C.GREY, 5) }),
    }
    if err then table.insert(contents, R({ T(err, 0.35, G.C.RED) }, { padding = 0.1 })) end
    open("host", contents, "bmulti_open")
end

-- ---------- écran : rejoindre ----------

function ui.open_join(err)
    local rows = {
        R({ T("Adresse IP de l'hôte", 0.4) }, { padding = 0.04 }),
        R({
            C({ input("bmulti_ip", "ip", "IP", 4.5, 40) }, { padding = 0.05 }),
            button("Coller", "bmulti_paste_ip", G.C.ORANGE, 1.6),
        }, { padding = 0.04 }),
        R({ T("Port :", 0.4), C({ input("bmulti_port", "port", "7777", 2, 5) }, { padding = 0.05 }) }, { padding = 0.04 }),
    }
    local contents = {
        title("REJOINDRE"),
        panel(rows),
        R({ button("Se connecter", "bmulti_join_start", G.C.GREEN, 4) }, { padding = 0.1 }),
    }
    if err then table.insert(contents, R({ T(err, 0.35, G.C.RED) }, { padding = 0.1 })) end
    open("join", contents, "bmulti_open")
end

-- ---------- écran : connexion en cours ----------

function ui.open_connecting(ip, port)
    open("connecting", {
        title("CONNEXION"),
        panel({ R({ T("Connexion à " .. tostring(ip) .. ":" .. tostring(port) .. "...", 0.42) }, { padding = 0.1 }) }),
        R({ button("Annuler", "bmulti_leave", G.C.RED) }, { padding = 0.1 }),
    }, "bmulti_leave")
end

-- ---------- lignes de joueurs ----------

local function sorted_players(for_scores)
    local list = {}
    for _, p in ipairs(B.state.players) do list[#list + 1] = p end
    table.sort(list, function(a, b)
        if for_scores then
            if a.alive ~= b.alive then return a.alive end
            if a.lives ~= b.lives then return a.lives > b.lives end
            if a.ante ~= b.ante then return a.ante > b.ante end
        end
        if B.state.mode == "teams" and a.team ~= b.team then return a.team < b.team end
        return a.id < b.id
    end)
    return list
end

local function player_row(p, show_game)
    local st = B.state
    local name_colour = (p.id == st.id) and G.C.GOLD or G.C.UI.TEXT_LIGHT
    local cells = {
        badge(st.mode == "teams" and team_colour(p.team) or G.C.L_BLACK),
        C({ T(p.name .. (p.id == st.host and "  (hôte)" or ""), 0.4, name_colour) }, { align = "cl", minw = 3.6, padding = 0.05 }),
    }
    if show_game then
        cells[#cells + 1] = C({ T("Vies " .. tostring(p.lives), 0.38, p.lives > 1 and G.C.GREEN or G.C.RED) }, { minw = 1.2 })
        cells[#cells + 1] = C({ T("Ante " .. tostring(p.ante), 0.38) }, { minw = 1.2 })
        cells[#cells + 1] = C({ T("Boss " .. fmt(p.last_score), 0.38, G.C.CHIPS) }, { align = "cl", minw = 2.4 })
        cells[#cells + 1] = C({ p.alive and T("EN JEU", 0.36, G.C.GREEN) or T("ÉLIMINÉ", 0.36, G.C.RED) }, { minw = 1.4 })
    else
        local ready = p.ready or p.id == st.host
        cells[#cells + 1] = C({ ready and T("PRÊT", 0.38, G.C.GREEN) or T("en attente", 0.36, G.C.UI.TEXT_INACTIVE) }, { minw = 1.6 })
    end
    return R(cells, { padding = 0.04, r = 0.08, colour = G.C.L_BLACK, minw = show_game and 10.5 or 6.5 })
end

local function players_panel(show_game)
    local rows = {}
    for _, p in ipairs(sorted_players(show_game)) do
        rows[#rows + 1] = R({ player_row(p, show_game) }, { padding = 0.03 })
    end
    if #rows == 0 then rows[1] = R({ T("Personne pour l'instant...", 0.38, G.C.UI.TEXT_INACTIVE) }) end
    return panel(rows, show_game and 11 or 7)
end

local function log_rows()
    local rows = {}
    for _, line in ipairs(B.state.log) do
        rows[#rows + 1] = R({ T(line, 0.3, G.C.UI.TEXT_INACTIVE) })
    end
    return rows
end

-- ---------- écran : lobby ----------

function ui.open_lobby()
    local st = B.state
    if st.id == nil then return end
    local host = B.is_host()
    local me = B.me() or {}
    local mode_text = st.mode == "teams" and "En équipe" or "Chacun pour soi"

    local contents = { title(st.phase == "in_game" and "PARTIE EN COURS" or "LOBBY") }

    contents[#contents + 1] = R({
        T("Mode : ", 0.42), T(mode_text, 0.45, G.C.GOLD),
        T("     Vies : ", 0.42), T(tostring(st.lives), 0.45, G.C.RED),
    }, { padding = 0.05 })

    contents[#contents + 1] = players_panel(st.phase == "in_game")

    if st.phase == "lobby" then
        if host then
            contents[#contents + 1] = R({
                button("Mode : " .. mode_text, "bmulti_cycle_mode", G.C.ORANGE, 4),
                button("Vies -", "bmulti_lives_down", G.C.L_BLACK, 1.6),
                button("Vies +", "bmulti_lives_up", G.C.L_BLACK, 1.6),
            }, { padding = 0.05 })
        end
        local actions = {}
        if st.mode == "teams" then
            actions[#actions + 1] = button("Équipe " .. (TEAM_NAMES[me.team] or "?"), "bmulti_cycle_team", team_colour(me.team), 3)
        end
        if host then
            actions[#actions + 1] = button("Lancer la partie", "bmulti_start", G.C.GREEN, 3.6)
        else
            actions[#actions + 1] = button(me.ready and "Pas prêt" or "Prêt !", "bmulti_toggle_ready",
                me.ready and G.C.RED or G.C.GREEN, 3)
        end
        contents[#contents + 1] = R(actions, { padding = 0.05 })
        if host then
            contents[#contents + 1] = R({
                T("Tes amis se connectent à : ", 0.32, G.C.UI.TEXT_INACTIVE),
                T(B.net.local_ip() .. ":" .. tostring(B.cfg.port), 0.34, G.C.GOLD),
            })
        end
    else
        contents[#contents + 1] = R({ T("Attends la fin de la partie pour rejouer.", 0.35, G.C.UI.TEXT_INACTIVE) }, { padding = 0.05 })
    end

    for _, row in ipairs(log_rows()) do contents[#contents + 1] = row end
    open("lobby", contents, "bmulti_leave")
end

-- ---------- écran : scores (TAB en jeu) ----------

function ui.open_scores()
    local st = B.state
    local contents = {
        title("SCORES"),
        R({ T(st.mode == "teams" and "En équipe" or "Chacun pour soi", 0.4, G.C.GOLD),
            T("  -  le plus petit score au Boss perd une vie", 0.32, G.C.UI.TEXT_INACTIVE) }),
        players_panel(true),
    }
    for _, row in ipairs(log_rows()) do contents[#contents + 1] = row end
    open("scores", contents)
end

-- ---------- écran : fin de partie ----------

function ui.open_end()
    local st = B.state
    open("end", {
        title("FIN DE PARTIE"),
        R({ T(st.end_text or "", 0.6, G.C.GOLD) }, { padding = 0.15 }),
        players_panel(true),
        R({ button("Retour au lobby", "bmulti_back_to_lobby", G.C.GREEN, 4) }, { padding = 0.1 }),
    }, "bmulti_back_to_lobby")
end

-- ---------- actions des boutons ----------

G.FUNCS.bmulti_close = function()
    ui.current = nil
    G.FUNCS.exit_overlay_menu()
end

G.FUNCS.bmulti_open = function()
    if B.net.status == "online" and B.state.id then ui.open_lobby() else ui.open_menu() end
end

G.FUNCS.bmulti_goto_host = function() B.save_config(); ui.open_host() end
G.FUNCS.bmulti_goto_join = function() B.save_config(); ui.open_join() end

G.FUNCS.bmulti_toggle_solo = function()
    B.cfg.solo = not B.cfg.solo
    ui.open_host()
end

local function valid_port()
    local port = tonumber(B.cfg.port)
    if port and port >= 1 and port <= 65535 then return math.floor(port) end
end

G.FUNCS.bmulti_host_start = function()
    local port = valid_port()
    if not port then return ui.open_host("Port invalide (1 à 65535).") end
    local ok, err = B.launch_server(port, B.cfg.solo)
    if not ok then return ui.open_host(err) end
    B.connect("127.0.0.1", port, 15) -- on réessaie le temps que le serveur démarre
end

G.FUNCS.bmulti_host_existing = function()
    local port = valid_port()
    if not port then return ui.open_host("Port invalide (1 à 65535).") end
    B.connect("127.0.0.1", port, 1)
end

G.FUNCS.bmulti_paste_ip = function()
    local clip = love.system.getClipboardText() or ""
    local ip, port = clip:match("^%s*([%w%.%-]+):(%d+)")
    ip = ip or clip:match("^%s*([%w%.%-]+)")
    if ip then B.cfg.ip = ip end
    if port then B.cfg.port = port end
    ui.open_join()
end

G.FUNCS.bmulti_join_start = function()
    local port = valid_port()
    if not port then return ui.open_join("Port invalide (1 à 65535).") end
    if not B.cfg.ip or B.cfg.ip == "" then return ui.open_join("Entre l'adresse IP de l'hôte.") end
    B.connect(B.cfg.ip, port, 1)
end

G.FUNCS.bmulti_leave = function()
    B.leave()
    ui.open_menu()
end

G.FUNCS.bmulti_toggle_ready = function()
    local me = B.me()
    if me then B.net.send({ type = "set_ready", ready = not me.ready }) end
end

G.FUNCS.bmulti_cycle_team = function()
    local me = B.me()
    if me then B.net.send({ type = "set_team", team = (me.team % 4) + 1 }) end
end

G.FUNCS.bmulti_cycle_mode = function()
    B.net.send({ type = "set_mode", mode = B.state.mode == "ffa" and "teams" or "ffa" })
end

G.FUNCS.bmulti_lives_down = function() B.net.send({ type = "set_lives", lives = B.state.lives - 1 }) end
G.FUNCS.bmulti_lives_up = function() B.net.send({ type = "set_lives", lives = B.state.lives + 1 }) end

G.FUNCS.bmulti_start = function() B.net.send({ type = "start" }) end

G.FUNCS.bmulti_back_to_lobby = function()
    if G.STAGE == G.STAGES.RUN then
        ui.current = nil
        G.FUNCS.go_to_menu() -- le hook du menu principal rouvre le lobby
    elseif B.net.status == "online" then
        ui.open_lobby()
    else
        ui.open_menu()
    end
end

return ui
