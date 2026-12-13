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

local refreshing = false -- vrai quand on met à jour un écran déjà ouvert
local compact = 0        -- 0 : complet ; 1 : sans descriptions des réglages ni journal ; 2 : deck décrit en texte court

local function title(text)
    return R({ { n = G.UIT.O, config = { object = DynaText({
        string = { text }, colours = { G.C.WHITE }, shadow = true, bump = not refreshing,
        scale = compact > 0 and 0.55 or 0.7, pop_in = (not refreshing) and 0.1 or nil, silent = true,
    }) } } }, { padding = compact > 0 and 0.02 or 0.06 })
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

-- Ouvre un écran. Si c'est le même écran qu'avant, on remplace son contenu en place :
-- G.FUNCS.overlay_menu fait trembler tout l'écran et glisser la fenêtre à chaque appel,
-- et empile un niveau de focus qu'une seule fermeture ne retire pas.
local function open(name, contents, back)
    local definition = create_UIBox_generic_options({ back_func = back or "bmulti_close", contents = contents })
    if ui.current == name and G.OVERLAY_MENU then
        G.OVERLAY_MENU:remove()
        G.OVERLAY_MENU = UIBox({
            definition = definition,
            config = { align = "cm", offset = { x = 0, y = 0 }, major = G.ROOM_ATTACH, bond = "Weak" },
        })
        G.OVERLAY_MENU:align_to_major()
    else
        ui.current = name
        G.FUNCS.overlay_menu({ definition = definition })
    end
end

-- La fenêtre ouverte tient-elle dans l'écran ?
local function fits()
    if not (G.OVERLAY_MENU and G.OVERLAY_MENU.T and G.ROOM and G.ROOM.T) then return true end
    return G.OVERLAY_MENU.T.h <= G.ROOM.T.h - 0.3
end

-- Ouvre un écran en le compactant tant qu'il dépasse de l'écran.
local function open_fitting(name, build, back)
    for level = 0, 2 do
        compact = level
        open(name, build(), back)
        if fits() then break end
    end
    compact = 0
end

-- Construit l'écran en mode "mise à jour" (titre sans animation d'apparition).
function ui.refresh(fn)
    refreshing = true
    local ok, err = pcall(fn)
    refreshing = false
    if not ok then error(err) end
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
        R({ T("Un code de salon est créé automatiquement :", 0.36, G.C.GREEN) }, { padding = 0.02 }),
        R({ T("copie-le dans le lobby et envoie-le à tes amis. Rien à ouvrir sur la box.", 0.36, G.C.GREEN) }, { padding = 0.02 }),
        R({ T("Si Windows demande l'autorisation pour le serveur, clique sur Autoriser.", 0.3, G.C.GOLD) }, { padding = 0.04 }),
        R({ T("Même Wi-Fi seulement : ", 0.3, G.C.UI.TEXT_INACTIVE), T(ip .. ":" .. tostring(B.cfg.port), 0.32, G.C.UI.TEXT_LIGHT) }),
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
        R({ T("Code du salon donné par l'hôte", 0.4) }, { padding = 0.04 }),
        R({ T("Copie-le, puis clique sur Coller (exemple : NHA6-HPBE-3BPN-JKVY)", 0.3, G.C.UI.TEXT_INACTIVE) }),
        R({ T("Même Wi-Fi : l'adresse IP de l'hôte marche aussi.", 0.28, G.C.UI.TEXT_INACTIVE) }),
        R({
            C({ input("bmulti_ip", "ip", "Code ou IP", 5.5, 40) }, { padding = 0.05 }),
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

function ui.open_connecting(label)
    open("connecting", {
        title("CONNEXION"),
        panel({ R({ T("Connexion au " .. tostring(label) .. "...", 0.42) }, { padding = 0.1 }) }),
        R({ button("Annuler", "bmulti_leave", G.C.RED) }, { padding = 0.1 }),
    }, "bmulti_leave")
end

-- ---------- lignes de joueurs ----------

local HUD_MAX = 8
local NOTIF_COLOURS = { life_lost = "RED", eliminated = "L_BLACK", info = "BLUE" }

-- Coupe un texte trop long pour une largeur donnée (estimation large, pour ne jamais déborder).
local function fit(text, width, scale)
    local max = math.max(math.floor(width / (scale * 0.55)), 4)
    text = tostring(text)
    if #text <= max then return text end
    return text:sub(1, max - 3) .. "..."
end

-- Découpe un texte en lignes qui tiennent dans la largeur.
local function wrap(text, width, scale)
    local max = math.max(math.floor(width / (scale * 0.55)), 8)
    local lines, line = {}, ""
    for word in tostring(text):gmatch("%S+") do
        if line ~= "" and #line + 1 + #word > max then
            lines[#lines + 1] = line
            line = word
        else
            line = (line == "") and word or (line .. " " .. word)
        end
    end
    if line ~= "" then lines[#lines + 1] = line end
    return lines
end

local function small_button(label, func, colour, w)
    return C({ UIBox_button({
        label = { label }, button = func, colour = colour or G.C.L_BLACK,
        minw = w or 0.6, minh = 0.5, scale = 0.38,
    }) }, { padding = 0.02 })
end

local function pill(text, colour, scale, minw)
    return C({ T(text, scale or 0.36, G.C.WHITE) }, { colour = colour, r = 0.08, minw = minw or 0.5, minh = 0.42, padding = 0.05 })
end

local function sorted_players(for_scores)
    local list = {}
    for _, p in ipairs(B.state.players) do list[#list + 1] = p end
    table.sort(list, function(a, b)
        if for_scores then
            if a.alive ~= b.alive then return a.alive end
            if a.lives ~= b.lives then return a.lives > b.lives end
            if a.ante ~= b.ante then return a.ante > b.ante end
        end
        if B.state.mode ~= "ffa" and a.team ~= b.team then return a.team < b.team end
        return a.id < b.id
    end)
    return list
end

-- Ce que fait un joueur, en une ligne.
local function live_text(p)
    local l = B.state.live[p.id]
    if not p.alive then return "ÉLIMINÉ", G.C.RED end
    if not l or not l.phase then return "Ante " .. tostring(p.ante), G.C.UI.TEXT_INACTIVE end
    local head = "Ante " .. tostring(l.ante) .. " - "
    if (l.waiting or 0) > 0 then return head .. "attend le Boss", G.C.GOLD end
    if l.phase == "En combat" then
        return head .. tostring(l.blind) .. " : " .. fmt(l.chips) .. " / " .. fmt(l.target), G.C.UI.TEXT_LIGHT
    end
    if l.blind and l.blind ~= "" then return head .. l.phase .. " (" .. l.blind .. ")", G.C.UI.TEXT_INACTIVE end
    return head .. l.phase, G.C.UI.TEXT_INACTIVE
end

local function name_cell(p, scale, minw)
    local st = B.state
    local colour = (p.id == st.id) and G.C.GOLD or G.C.UI.TEXT_LIGHT
    return C({ T(p.name .. (p.id == st.host and " (hôte)" or ""), scale, colour) }, { align = "cl", minw = minw, padding = 0.04 })
end

local function team_badge(p)
    return badge(B.state.mode ~= "ffa" and team_colour(p.team) or G.C.L_BLACK)
end

local function lobby_row(p)
    return R({
        team_badge(p),
        name_cell(p, 0.4, 3.2),
        C({ T(B.deck_name(p.deck), 0.32, G.C.UI.TEXT_INACTIVE) }, { align = "cl", minw = 2.6 }),
        p.ready and pill("PRÊT", G.C.GREEN, 0.34, 1.5) or pill("en attente", G.C.L_BLACK, 0.3, 1.5),
    }, { padding = 0.04, r = 0.08, colour = G.C.L_BLACK })
end

local function watch_button(p)
    local st = B.state
    if p.id == st.id or st.phase ~= "in_game" then return C({}, { minw = 1.1 }) end
    local func = "bmulti_watch_" .. p.id
    G.FUNCS[func] = function() B.spectate.watch(p.id) end
    return small_button("Voir", func, G.C.BLUE, 1)
end

local function score_row(p)
    local l = B.state.live[p.id] or {}
    local text, colour = live_text(p)
    return R({
        watch_button(p),
        team_badge(p),
        name_cell(p, 0.38, 2.8),
        pill(tostring(p.lives), p.alive and G.C.RED or G.C.L_BLACK, 0.34, 0.5),
        C({ T(fit(text, 5.6, 0.34), 0.34, colour) }, { align = "cl", minw = 5.6, padding = 0.05 }),
        C({ T(l.hands and ("Mains " .. l.hands .. "  Déf. " .. l.discards) or "", 0.3, G.C.CHIPS) }, { minw = 2.4 }),
        C({ T(l.dollars and ("$" .. fmt(l.dollars)) or "", 0.32, G.C.MONEY or G.C.GOLD) }, { minw = 1.0 }),
        C({ T("Boss " .. fmt(p.last_score), 0.3, G.C.UI.TEXT_INACTIVE) }, { align = "cl", minw = 2.6 }),
    }, { padding = 0.04, r = 0.08, colour = G.C.L_BLACK })
end

local function list_panel(header, rows, minw)
    local all = { R({ T(header, 0.38, G.C.GOLD) }, { padding = 0.04 }) }
    for _, r in ipairs(rows) do all[#all + 1] = R({ r }, { padding = 0.03 }) end
    if #rows == 0 then all[#all + 1] = R({ T("Personne pour l'instant...", 0.36, G.C.UI.TEXT_INACTIVE) }) end
    return panel(all, minw)
end

local function score_table()
    local rows = {}
    for _, p in ipairs(sorted_players(true)) do rows[#rows + 1] = score_row(p) end
    return list_panel("JOUEURS  -  Voir : regarder son jeu en spectateur", rows, 18)
end

-- Les 3 derniers événements, coupés pour que la fenêtre ne s'élargisse jamais.
local function log_rows()
    local rows, log = {}, B.state.log
    for i = math.max(#log - 2, 1), #log do
        rows[#rows + 1] = R({ T(fit(log[i], 12, 0.3), 0.3, G.C.UI.TEXT_INACTIVE) })
    end
    return rows
end

-- ---------- écran : lobby ----------

-- Une ligne de réglage : tout le monde la voit, seul l'hôte a les flèches.
local function setting_row(label, value, colour, desc, prev_func, next_func)
    local host = B.is_host()
    local cells = { C({ T(label, 0.38, G.C.UI.TEXT_INACTIVE) }, { align = "cl", minw = 2.3 }) }
    if host then cells[#cells + 1] = small_button("<", prev_func) end
    cells[#cells + 1] = pill(value, colour, 0.38, 2.8)
    if host then cells[#cells + 1] = small_button(">", next_func) end
    local rows = { R(cells, { padding = 0.02 }) }
    if desc and compact == 0 then rows[#rows + 1] = R({ T(desc, 0.26, G.C.UI.TEXT_INACTIVE) }) end
    return R({ C(rows) }, { padding = 0.02 })
end

-- Description du deck : le texte du jeu lui-même (dans la langue du joueur), sinon un résumé en français.
local function deck_description(key)
    if compact >= 2 then
        -- Version courte (une ou deux lignes) quand la place manque.
        local rows = {}
        for _, line in ipairs(wrap(B.deck_info(key).desc, 8, 0.3)) do
            rows[#rows + 1] = R({ T(line, 0.3, G.C.UI.TEXT_LIGHT) })
        end
        return R({ C(rows, { padding = 0.04 }) })
    end
    local ok, node = pcall(function()
        local center = G.P_CENTERS[key]
        -- On montre l'effet même si le deck n'est pas encore débloqué sur ce profil.
        local shown = setmetatable({ unlocked = true, discovered = true }, { __index = center })
        local box = UIBox({ definition = Back(center):generate_UI(shown), config = { offset = { x = 0, y = 0 } } })
        return { n = G.UIT.O, config = { object = box } }
    end)
    if ok and node then return R({ node }, { minh = 1.2 }) end
    local rows = {}
    for _, line in ipairs(wrap(B.deck_info(key).desc, 6, 0.34)) do
        rows[#rows + 1] = R({ T(line, 0.34, G.C.UI.TEXT_DARK or G.C.BLACK) })
    end
    return R({ C(rows, { r = 0.1, colour = G.C.WHITE, padding = 0.1, minw = 6, minh = 1.2 }) })
end

local function deck_panel(me)
    local key = me.deck or "b_red"
    local rows = {
        R({
            C({ T("TON DECK", 0.36, G.C.GOLD) }, { align = "cl", minw = 2 }),
            small_button("<", "bmulti_deck_prev", G.C.BLUE),
            pill(B.deck_name(key), G.C.BLUE, 0.38, 4),
            small_button(">", "bmulti_deck_next", G.C.BLUE),
        }, { padding = 0.02 }),
    }
    rows[#rows + 1] = deck_description(key) -- toujours affichée : c'est elle qui aide à choisir
    return panel(rows, 8.6)
end

-- Derniers événements, dans une zone de hauteur fixe : la fenêtre ne grandit jamais.
local function log_panel(minw)
    local rows = log_rows()
    if #rows == 0 then rows[1] = R({ T("Aucun événement pour l'instant", 0.28, G.C.UI.TEXT_INACTIVE) }) end
    return R({ C(rows, { align = "tl", r = 0.08, colour = G.C.L_BLACK, padding = 0.06, minw = minw, minh = 0.9 }) }, { padding = 0.03 })
end

local function settings_panel()
    local st = B.state
    local diff = B.difficulty(st.difficulty)
    local rows = {
        R({ T("PARAMÈTRES", 0.38, G.C.GOLD) }, { padding = 0.04 }),
        setting_row("Mode", B.mode_name(st.mode), G.C.ORANGE, B.mode_desc(st.mode),
            "bmulti_cycle_mode", "bmulti_cycle_mode"),
        setting_row("Vies", tostring(st.lives), G.C.RED, nil, "bmulti_lives_down", "bmulti_lives_up"),
        setting_row("Difficulté", diff.name, G.C.PURPLE or G.C.BLUE, diff.desc, "bmulti_diff_prev", "bmulti_diff_next"),
        setting_row("Synchro Boss", st.sync_boss and "Oui" or "Non", G.C.BLUE,
            st.sync_boss and "Chacun attend les autres avant le Boss" or "Chacun va à son rythme",
            "bmulti_toggle_sync", "bmulti_toggle_sync"),
        setting_row("Échanges", st.trades ~= false and "Oui" or "Non", G.C.GREEN,
            st.trades ~= false and "Échange 1 contre 1 ou don, toujours avec accord" or "Aucun échange de cartes",
            "bmulti_toggle_trades", "bmulti_toggle_trades"),
    }
    if st.mode ~= "ffa" then
        table.insert(rows, #rows, setting_row("Jokers d'équipe", st.team_jokers ~= false and "Oui" or "Non", G.C.GREEN,
            st.team_jokers ~= false and "Les jokers des coéquipiers comptent dans ton score" or "Chacun ne compte que ses jokers",
            "bmulti_toggle_team_jokers", "bmulti_toggle_team_jokers"))
    end
    if not B.is_host() then
        rows[#rows + 1] = R({ T("Seul l'hôte peut modifier les paramètres", 0.26, G.C.UI.TEXT_INACTIVE) }, { padding = 0.03 })
    end
    return panel(rows, 7.5)
end

-- Code du salon, visible par tous pour inviter d'autres joueurs.
local function address_row()
    local st = B.state
    if st.salon then
        return R({ C({
            R({
                T("Code du salon : ", 0.4, G.C.UI.TEXT_LIGHT),
                pill(st.salon, G.C.GREEN, 0.45, 4.6),
                small_button("Copier", "bmulti_copy_addr", G.C.ORANGE, 1.4),
            }),
        }) }, { padding = 0.04 })
    end
    if st.net_state == "failed" then
        local rows = {}
        for _, line in ipairs(wrap(st.net_detail or "", 13, 0.3)) do
            rows[#rows + 1] = R({ T(line, 0.3, G.C.RED) })
        end
        local help = B.is_host()
            and { "Vérifie ta connexion Internet et que le pare-feu laisse passer bmulti-server.",
                  "Le salon s'ouvrira tout seul dès que le réseau répond." }
            or { "L'hôte n'a pas pu ouvrir son salon. Demande-lui de vérifier son lobby." }
        for _, line in ipairs(help) do rows[#rows + 1] = R({ T(line, 0.28, G.C.UI.TEXT_LIGHT) }) end
        return R({ C(rows, { r = 0.1, colour = G.C.L_BLACK, padding = 0.08 }) }, { padding = 0.06 })
    end
    if st.net_state == "searching" then
        return R({ T("Ouverture du salon...", 0.34, G.C.GOLD) }, { padding = 0.06 })
    end
    return R({ T("Salon désactivé : jeu en réseau local seulement.", 0.3, G.C.UI.TEXT_INACTIVE) }, { padding = 0.06 })
end

function ui.open_lobby()
    local st = B.state
    if st.id == nil then return end

    if st.phase == "in_game" then
        return open_fitting("lobby", function()
            local contents = { title("PARTIE EN COURS"), score_table() }
            if st.resume_pending then
                -- Revenu après une déconnexion, depuis le menu principal.
                contents[#contents + 1] = R({ T("Ta place t'attend : ferme cette fenêtre et clique sur Continuer pour reprendre ta run.", 0.32, G.C.GOLD) }, { padding = 0.05 })
                contents[#contents + 1] = R({ button("Abandonner ma partie", "bmulti_forfeit", G.C.RED, 4) }, { padding = 0.05 })
            else
                contents[#contents + 1] = R({ T("Attends la fin de la partie pour rejouer.", 0.35, G.C.UI.TEXT_INACTIVE) }, { padding = 0.05 })
            end
            if compact == 0 then contents[#contents + 1] = log_panel(19) end
            return contents
        end, "bmulti_leave")
    end
    open_fitting("lobby", ui.lobby_contents, "bmulti_leave")
end

function ui.lobby_contents()
    local st = B.state
    local host = B.is_host()
    local me = B.me() or {}
    local rows, ready_count = {}, 0
    for _, p in ipairs(sorted_players(false)) do
        rows[#rows + 1] = lobby_row(p)
        if p.ready then ready_count = ready_count + 1 end
    end
    local total = #st.players

    local actions = {}
    if st.mode ~= "ffa" then
        actions[#actions + 1] = button("Équipe " .. (TEAM_NAMES[me.team] or "?"), "bmulti_cycle_team", team_colour(me.team), 2.8)
    end
    actions[#actions + 1] = button(me.ready and "Pas prêt" or "Prêt !", "bmulti_toggle_ready", me.ready and G.C.RED or G.C.GREEN, 2.6)
    if host then
        local all_ready = total > 0 and ready_count == total
        actions[#actions + 1] = button(all_ready and "Lancer la partie" or ("Prêts : " .. ready_count .. "/" .. total),
            "bmulti_start", all_ready and G.C.GREEN or G.C.L_BLACK, 3.6)
    end

    -- Deux colonnes équilibrées : joueurs + deck à gauche, paramètres + journal à droite.
    local left = { list_panel("JOUEURS  " .. total .. "/8", rows, 8.6), deck_panel(me) }
    local right = { settings_panel() }
    if compact == 0 then right[#right + 1] = log_panel(7.5) end

    local contents = {
        title("LOBBY"),
        R({ C(left, { align = "tm" }), C(right, { align = "tm" }) }, { align = "tm" }),
        R(actions, { padding = 0.05 }),
        address_row(),
    }
    if host and compact == 0 then
        contents[#contents + 1] = R({ T("Même Wi-Fi : " .. B.net.local_ip() .. ":" .. tostring(B.cfg.port), 0.26, G.C.UI.TEXT_INACTIVE) })
    end
    return contents
end

-- ---------- écran : scores (TAB en jeu) ----------

function ui.open_scores()
    local st = B.state
    local diff = B.difficulty(st.difficulty)
    local contents = {
        title("SCORES"),
        R({
            T(B.mode_name(st.mode), 0.4, G.C.GOLD),
            T("   Difficulté : " .. diff.name, 0.36, G.C.UI.TEXT_LIGHT),
            T(st.sync_boss and "   Synchro Boss" or "", 0.36, G.C.UI.TEXT_LIGHT),
        }),
        score_table(),
    }
    for _, row in ipairs(log_rows()) do contents[#contents + 1] = row end
    open("scores", contents)
end

-- ---------- écran : attente du Boss ----------

function ui.open_waiting()
    local st = B.state
    local ante = st.waiting_boss or 0
    local rows, arrived, total = {}, 0, 0
    for _, p in ipairs(sorted_players(false)) do
        if p.alive then
            total = total + 1
            local l = st.live[p.id]
            local here = p.id == st.id or (l and l.waiting == ante) or false
            if here then arrived = arrived + 1 end
            local text, colour = live_text(p)
            rows[#rows + 1] = R({
                team_badge(p),
                name_cell(p, 0.4, 3.2),
                here and pill("ARRIVÉ", G.C.GREEN, 0.34, 1.6) or C({ T(text, 0.32, colour) }, { align = "cl", minw = 5.5 }),
            }, { padding = 0.04, r = 0.08, colour = G.C.L_BLACK })
        end
    end
    open("waiting", {
        title("EN ATTENTE DU BOSS"),
        R({ T("Le Boss de l'ante " .. ante .. " commence quand tout le monde est arrivé.", 0.38) }, { padding = 0.05 }),
        list_panel(arrived .. " / " .. total .. " joueurs arrivés", rows, 9),
        R({ button("Patienter en jeu", "bmulti_wait_hide", G.C.ORANGE, 4) }, { padding = 0.08 }),
        R({ T("Le Boss se lancera tout seul si tu restes sur cet écran.", 0.28, G.C.UI.TEXT_INACTIVE) }),
    }, "bmulti_wait_hide")
end

-- ---------- écran : Coop, attente du total de l'équipe ----------

function ui.open_team_wait()
    local st = B.state
    local me = B.me() or {}
    local rows = {}
    for _, p in ipairs(sorted_players(false)) do
        if p.alive and p.team == me.team then
            local text, colour = live_text(p)
            rows[#rows + 1] = R({
                team_badge(p),
                name_cell(p, 0.4, 3.2),
                C({ T(fit(text, 5.5, 0.32), 0.32, colour) }, { align = "cl", minw = 5.5 }),
            }, { padding = 0.04, r = 0.08, colour = G.C.L_BLACK })
        end
    end
    open("team_wait", {
        title("SCORE D'ÉQUIPE"),
        R({ T("Tu n'as pas battu le Boss seul : on additionne les scores de ton équipe.", 0.36) }, { padding = 0.05 }),
        list_panel("TON ÉQUIPE", rows, 9),
        R({ T("Le résultat tombe dès que toute l'équipe a fini son Boss.", 0.3, G.C.UI.TEXT_INACTIVE) }, { padding = 0.05 }),
        R({ button("Patienter en jeu", "bmulti_close", G.C.ORANGE, 4) }, { padding = 0.08 }),
    })
end

-- ---------- écrans : échanges ----------

-- Aperçu d'une carte reçue, dessinée par le jeu lui-même (survol = description).
local function card_preview(packed)
    local ok, node = pcall(function()
        local data = B.trade.unpack(packed)
        if not data then error("carte illisible") end
        local area = CardArea(0, 0, G.CARD_W * 1.2, G.CARD_H * 1.1, { card_limit = 1, type = "title", highlight_limit = 0 })
        local card = Card(0, 0, G.CARD_W, G.CARD_H, G.P_CARDS.empty, G.P_CENTERS.c_base)
        card:load(data)
        area:emplace(card)
        return { n = G.UIT.O, config = { object = area } }
    end)
    return ok and node or nil
end

function ui.open_trade_send()
    local st = B.state
    local card = B.trade.selected()
    if not card then return end
    local name = B.trade.card_name(card)
    local buttons = {}
    for _, p in ipairs(sorted_players(false)) do
        if p.id ~= st.id and p.alive then
            local func = "bmulti_trade_to_" .. p.id
            G.FUNCS[func] = function()
                local c = B.trade.selected()
                if c then B.trade.offer(c, p.id) end
                G.FUNCS.bmulti_close()
            end
            local colour = st.mode ~= "ffa" and team_colour(p.team) or G.C.BLUE
            buttons[#buttons + 1] = R({ button(fit(p.name, 3.6, 0.45), func, colour, 4) })
        end
    end
    if #buttons == 0 then
        buttons[1] = R({ T("Personne ne peut recevoir de carte pour l'instant.", 0.34, G.C.UI.TEXT_INACTIVE) })
    end
    local contents = {
        title("ENVOYER UNE CARTE"),
        R({ T("Envoyer ", 0.42), T(fit(name, 6, 0.42), 0.42, G.C.GOLD), T(" à :", 0.42) }, { padding = 0.05 }),
        panel(buttons, 6),
        R({ T("Le joueur choisi peut accepter ou refuser.", 0.3, G.C.UI.TEXT_INACTIVE) }, { padding = 0.05 }),
    }
    open("trade_send", contents)
end

function ui.open_trade_offer()
    local st = B.state
    local offer = st.offers_in and st.offers_in[1]
    if not offer then return G.FUNCS.bmulti_close() end
    local data = B.trade.unpack(offer.card)
    local room = B.trade.has_room(offer.kind, data)
    local contents = {
        title("OFFRE D'ÉCHANGE"),
        R({ T(fit(offer.from_name, 4, 0.42), 0.42, G.C.GOLD), T(" te propose :", 0.42) }, { padding = 0.05 }),
    }
    local preview = card_preview(offer.card)
    contents[#contents + 1] = preview and R({ preview }, { padding = 0.1 })
        or R({ T(fit(offer.name, 8, 0.5), 0.5, G.C.WHITE) }, { padding = 0.1 })
    contents[#contents + 1] = R({ T(fit(offer.name, 8, 0.4), 0.4, G.C.WHITE) })
    if not room then
        contents[#contents + 1] = R({ T(offer.kind == "joker" and "Pas de place : vends un joker pour pouvoir accepter"
            or "Pas de place : utilise ou vends un consommable pour pouvoir accepter", 0.32, G.C.RED) }, { padding = 0.05 })
    end
    contents[#contents + 1] = R({
        button("Proposer une carte en retour", "bmulti_trade_open_pick", G.C.BLUE, 5),
    }, { padding = 0.06 })
    contents[#contents + 1] = R({
        button("Accepter en cadeau", "bmulti_trade_accept", room and G.C.GREEN or G.C.L_BLACK, 3.6),
        button("Refuser", "bmulti_trade_refuse", G.C.RED, 2.6),
    }, { padding = 0.06 })
    if #st.offers_in > 1 then
        contents[#contents + 1] = R({ T("+ " .. (#st.offers_in - 1) .. " autre(s) offre(s) en attente", 0.28, G.C.UI.TEXT_INACTIVE) })
    end
    open("trade_offer", contents)
end

-- Choisir sa carte à proposer en retour.
function ui.open_trade_pick()
    local offer = B.state.offers_in and B.state.offers_in[1]
    if not offer then return G.FUNCS.bmulti_close() end
    local rows = {}
    for _, card in ipairs(B.trade.my_cards()) do
        local func = "bmulti_counter_with_" .. tostring(card.sort_id)
        G.FUNCS[func] = function()
            local o = B.state.offers_in[1]
            if o then B.trade.counter(o, card) end
            G.FUNCS.bmulti_close()
        end
        local kind = B.trade.kind_of(card) == "joker" and "Joker" or "Consommable"
        rows[#rows + 1] = R({ button(fit(B.trade.card_name(card), 4, 0.45), func, G.C.BLUE, 4.4),
            C({ T(kind, 0.3, G.C.UI.TEXT_INACTIVE) }, { minw = 1.8 }) })
    end
    if #rows == 0 then rows[1] = R({ T("Tu n'as aucune carte à proposer.", 0.34, G.C.UI.TEXT_INACTIVE) }) end
    open("trade_pick", {
        title("TA CONTREPARTIE"),
        R({ T("Contre ", 0.4), T(fit(offer.name, 5, 0.4), 0.4, G.C.GOLD), T(", tu proposes :", 0.4) }, { padding = 0.05 }),
        panel(rows, 7),
        R({ T(fit(offer.from_name, 4, 0.3) .. " devra accepter l'échange.", 0.3, G.C.UI.TEXT_INACTIVE) }, { padding = 0.05 }),
    }, "bmulti_trade_open_offer")
end

-- L'expéditeur voit la contre-offre et accepte (ou non) l'échange 1 contre 1.
function ui.open_trade_counter()
    local st = B.state
    local counter = st.counters_in and st.counters_in[1]
    if not counter then return G.FUNCS.bmulti_close() end
    local mine = st.offer_out
    local room = B.trade.room_for_swap(counter.kind, B.trade.unpack(counter.card), mine and mine.kind)
    local contents = {
        title("PROPOSITION D'ÉCHANGE"),
        R({ T(fit(counter.from_name, 4, 0.42), 0.42, G.C.GOLD), T(" te propose en échange :", 0.42) }, { padding = 0.05 }),
    }
    local preview = card_preview(counter.card)
    contents[#contents + 1] = preview and R({ preview }, { padding = 0.1 }) or R({ T(fit(counter.name, 8, 0.5), 0.5) })
    contents[#contents + 1] = R({ T(fit(counter.name, 6, 0.4), 0.4, G.C.WHITE),
        T("   contre ta carte ", 0.36, G.C.UI.TEXT_INACTIVE), T(fit(mine and mine.name or "?", 5, 0.4), 0.4, G.C.GOLD) })
    if not room then
        contents[#contents + 1] = R({ T("Pas de place pour cette carte : fais de la place pour accepter", 0.32, G.C.RED) }, { padding = 0.05 })
    end
    contents[#contents + 1] = R({
        button("Accepter l'échange", "bmulti_counter_accept", room and G.C.GREEN or G.C.L_BLACK, 3.8),
        button("Refuser", "bmulti_counter_refuse", G.C.RED, 2.6),
    }, { padding = 0.08 })
    open("trade_counter", contents)
end

-- ---------- écran : spectateur ----------

-- Une rangée de cartes dessinées par le jeu (survol = description).
local function cards_node(list, scale, width)
    if not list or #list == 0 then
        return R({ T("(aucune)", 0.3, G.C.UI.TEXT_INACTIVE) }, { minh = 0.6 })
    end
    local ok, node = pcall(function()
        local area = CardArea(0, 0, width, G.CARD_H * scale, {
            card_limit = #list, type = "title", highlight_limit = 0, card_w = G.CARD_W * scale,
        })
        for _, packed in ipairs(list) do
            local data = B.trade.unpack(packed)
            if data then
                pcall(function()
                    local card = Card(0, 0, G.CARD_W * scale, G.CARD_H * scale, G.P_CARDS.empty, G.P_CENTERS.c_base)
                    card:load(data)
                    card.T.w, card.T.h = G.CARD_W * scale, G.CARD_H * scale
                    area:emplace(card)
                end)
            end
        end
        return { n = G.UIT.O, config = { object = area } }
    end)
    if ok then return R({ node }) end
    return R({ T(#list .. " carte(s)", 0.3, G.C.UI.TEXT_INACTIVE) })
end

function ui.open_spectate()
    local st = B.state
    local p
    for _, x in ipairs(st.players) do
        if x.id == st.watching then p = x end
    end
    if not p then return G.FUNCS.bmulti_spectate_stop() end
    local l = st.live[p.id] or {}
    local b = st.boards[p.id]
    local text, colour = live_text(p)
    local contents = {
        -- Bandeau bien visible : on regarde le jeu de quelqu'un d'autre.
        R({ C({ R({ T("SPECTATEUR", 0.55, G.C.WHITE) }) }, { colour = G.C.RED, r = 0.1, padding = 0.08 }),
            C({ R({ T("  Tu regardes ", 0.45, G.C.UI.TEXT_LIGHT), T(fit(p.name, 4, 0.5), 0.5, G.C.GOLD) }) }) }, { padding = 0.06 }),
        R({ T(text, 0.36, colour) }),
        R({ T(string.format("Vies %d    Mains %s    Défausses %s    $%s    Deck %s", p.lives or 0, tostring(l.hands or "?"),
            tostring(l.discards or "?"), l.dollars and fmt(l.dollars) or "?", b and tostring(b.deck) or "?"), 0.32, G.C.UI.TEXT_INACTIVE) }),
    }
    if not b then
        contents[#contents + 1] = panel({ R({ T("En attente de son plateau...", 0.38, G.C.UI.TEXT_INACTIVE) }, { padding = 0.2 }) }, 14)
    else
        contents[#contents + 1] = panel({
            R({ T(string.format("JOKERS  %d/%d", #b.jokers, b.joker_limit or 5), 0.34, G.C.GOLD) }),
            cards_node(b.jokers, 0.6, 13),
            R({ T(string.format("CONSOMMABLES  %d/%d", #b.consumables, b.consumable_limit or 2), 0.34, G.C.GOLD) }),
            cards_node(b.consumables, 0.5, 6),
            R({ T("MAIN  " .. #b.hand, 0.34, G.C.GOLD) }),
            cards_node(b.hand, 0.55, 13),
        }, 14)
    end
    contents[#contents + 1] = R({
        button("< Précédent", "bmulti_spectate_prev", G.C.BLUE, 2.6),
        button("Arrêter de regarder", "bmulti_spectate_stop", G.C.RED, 3.6),
        button("Suivant >", "bmulti_spectate_next", G.C.BLUE, 2.6),
    }, { padding = 0.06 })
    open("spectate", contents, "bmulti_spectate_stop")
end

-- ---------- panneau des joueurs en jeu ----------

local hud_timer = 0

function ui.remove_hud()
    if G.BMULTI_HUD then
        G.BMULTI_HUD:remove()
        G.BMULTI_HUD = nil
    end
end

-- Place libre sous les consommables, au-dessus du deck : le panneau ne sort jamais de là.
local function hud_space()
    local c, d = G.consumeables, G.deck
    if not (c and c.T and d and d.T) then return end
    return c.T.w, d.T.y - (c.T.y + c.T.h) - 0.5 - (B.team and B.team.height() or 0)
end

local function hud_definition(n_players, width)
    local st = B.state
    local inner = width - 0.3
    local rows = { R({
        C({ T("JOUEURS", 0.32, G.C.GOLD) }, { align = "cl", minw = inner - 1.6 }),
        small_button("TAB", "bmulti_open_scores", G.C.BLUE, 0.8),
        small_button(st.hud_collapsed and "+" or "-", "bmulti_toggle_hud", G.C.L_BLACK, 0.5),
    }, { align = "cm" }) }
    -- Actions importantes en haut du panneau.
    if st.connection_lost then
        rows[#rows + 1] = R({ T("Connexion perdue", 0.28, G.C.RED) })
        rows[#rows + 1] = R({ small_button("Reconnecter", "bmulti_reconnect", G.C.RED, inner) })
    elseif st.boss_launchable then
        rows[#rows + 1] = R({ small_button("LANCER LE BOSS", "bmulti_launch_boss", G.C.RED, inner) })
    elseif st.waiting_boss and not st.boss_auto then
        rows[#rows + 1] = R({ T("Boss : en attente des autres...", 0.26, G.C.GOLD) })
    end
    -- Indicateur : quelqu'un regarde notre jeu.
    if st.watchers and #st.watchers > 0 then
        rows[#rows + 1] = R({ C({ R({ T(fit("Regardé par " .. table.concat(st.watchers, ", "), inner - 0.2, 0.26), 0.26, G.C.WHITE) }) },
            { colour = G.C.RED, r = 0.06, padding = 0.04, minw = inner }) })
    end
    -- Échanges : offre reçue, offre envoyée, carte sélectionnée à envoyer.
    if B.trade and not st.connection_lost then
        local counter = st.counters_in and st.counters_in[1]
        if counter then
            rows[#rows + 1] = R({ small_button(fit("ÉCHANGE : " .. counter.name, inner - 0.2, 0.38), "bmulti_trade_open_counter", G.C.GREEN, inner) })
        end
        local offer = st.offers_in and st.offers_in[1]
        if offer then
            rows[#rows + 1] = R({ small_button(fit("OFFRE : " .. offer.name, inner - 0.2, 0.38), "bmulti_trade_open_offer", G.C.GREEN, inner) })
        end
        local pending = st.offer_out or st.counter_out
        if pending then
            local text = pending.confirmed and "Accepté : la carte part dès la boutique"
                or (st.counter_out and ("Contre-offre à " .. (pending.to_name or "...") .. " en attente")
                or ("Offre à " .. (pending.to_name or "...") .. " en attente"))
            rows[#rows + 1] = R({ T(fit(text, inner, 0.24), 0.24, G.C.GOLD) })
        else
            local card = B.trade.selected()
            local can, why = false, nil
            if card then can, why = B.trade.can_send(card) end
            if can then
                rows[#rows + 1] = R({ small_button(fit("ENVOYER " .. B.trade.card_name(card), inner - 0.2, 0.38), "bmulti_trade_open_send", G.C.ORANGE, inner) })
            elseif card and why then
                rows[#rows + 1] = R({ T(fit(why, inner, 0.24), 0.24, G.C.UI.TEXT_INACTIVE) })
            end
        end
    end
    if st.flash then
        local lines = {}
        for _, line in ipairs(wrap(st.flash.text, inner - 0.2, 0.26)) do
            lines[#lines + 1] = R({ T(line, 0.26, G.C.WHITE) }, { align = "cl" })
        end
        rows[#rows + 1] = R({ C(lines, { align = "cl", minw = inner, padding = 0.05, r = 0.06,
            colour = G.C[NOTIF_COLOURS[st.flash.kind] or "BLUE"] }) }, { padding = 0.02 })
    end
    local list = sorted_players(true)
    for i = 1, math.min(n_players, #list) do
        local p = list[i]
        local text, colour = live_text(p)
        rows[#rows + 1] = R({
            team_badge(p),
            C({
                R({ T(fit(p.name, inner - 1.0, 0.3), 0.3, p.id == st.id and G.C.GOLD or G.C.UI.TEXT_LIGHT) }, { align = "cl" }),
                R({ T(fit(text, inner - 1.0, 0.24), 0.24, colour) }, { align = "cl" }),
            }, { align = "cl", minw = inner - 0.9, padding = 0.03 }),
            pill(tostring(p.lives), p.alive and G.C.RED or G.C.L_BLACK, 0.28, 0.4),
        }, { padding = 0.03, r = 0.06, colour = G.C.L_BLACK })
    end
    if B.team and B.team.count() > 0 then
        rows[#rows + 1] = R({ T("Jokers d'équipe en jeu : " .. B.team.count(), 0.24, G.C.GREEN) })
    end
    if not st.hud_collapsed and n_players < #list then
        rows[#rows + 1] = R({ T("+ " .. (#list - n_players) .. " autres (TAB)", 0.24, G.C.UI.TEXT_INACTIVE) })
    end
    local bg = { G.C.BLACK[1], G.C.BLACK[2], G.C.BLACK[3], 0.85 }
    return { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
        C(rows, { r = 0.1, colour = bg, padding = 0.08, emboss = 0.05, minw = width }),
    } }
end

function ui.update_hud(dt)
    local st = B.state
    local visible = st.in_game and G.STAGE == G.STAGES.RUN
        and (B.net.status == "online" or st.connection_lost)
    if not visible then
        if G.BMULTI_HUD then ui.remove_hud() end
        return
    end
    hud_timer = hud_timer - (dt or 0)
    if G.BMULTI_HUD and (not st.hud_dirty or hud_timer > 0) then return end
    local width, height = hud_space()
    if not width then return end
    hud_timer, st.hud_dirty = 0.4, false

    -- On retire des joueurs tant que le panneau est plus haut que la place disponible.
    local n = st.hud_collapsed and 0 or math.min(#st.players, HUD_MAX)
    while true do
        ui.remove_hud()
        G.BMULTI_HUD = UIBox({
            definition = hud_definition(n, width),
            config = { align = "bm", offset = { x = 0, y = 0.2 }, major = G.consumeables, bond = "Weak" },
        })
        if n == 0 or G.BMULTI_HUD.T.h <= height then break end
        n = n - 1
    end
end

-- ---------- écran : fin de partie ----------

function ui.open_end()
    local st = B.state
    open("end", {
        title("FIN DE PARTIE"),
        R({ T(st.end_text or "", 0.6, G.C.GOLD) }, { padding = 0.15 }),
        score_table(),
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
    if B.salon_code(clip) then
        B.cfg.ip = clip:match("^%s*(.-)%s*$")
        return ui.open_join()
    end
    local ip, port = clip:match("^%s*([%w%.%-]+):(%d+)")
    ip = ip or clip:match("^%s*([%w%.%-]+)")
    if ip then B.cfg.ip = ip end
    if port then B.cfg.port = port end
    ui.open_join()
end

G.FUNCS.bmulti_copy_addr = function()
    if B.state.salon then
        love.system.setClipboardText(B.state.salon)
        B.notify("Code copié : envoie-le à tes amis !", "info")
        ui.open_lobby()
    end
end

G.FUNCS.bmulti_join_start = function()
    local code = B.salon_code(B.cfg.ip)
    if code then
        B.cfg.name = B.player_name()
        B.save_config()
        local ok, err = B.join_salon(code)
        if not ok then ui.open_join(err) end
        return
    end
    -- Sinon : adresse IP directe (même Wi-Fi ou VPN), "adresse:port" accepté d'un bloc.
    local host, p = tostring(B.cfg.ip or ""):match("^%s*([%w%.%-]+):(%d+)%s*$")
    if host then B.cfg.ip, B.cfg.port = host, p end
    local port = valid_port()
    if not port then return ui.open_join("Port invalide (1 à 65535).") end
    if not B.cfg.ip or B.cfg.ip == "" then return ui.open_join("Colle le code du salon donné par l'hôte.") end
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
    local next_mode = { ffa = "teams", teams = "coop", coop = "ffa" }
    B.net.send({ type = "set_mode", mode = next_mode[B.state.mode] or "ffa" })
end

G.FUNCS.bmulti_lives_down = function() B.net.send({ type = "set_lives", lives = B.state.lives - 1 }) end
G.FUNCS.bmulti_lives_up = function() B.net.send({ type = "set_lives", lives = B.state.lives + 1 }) end

G.FUNCS.bmulti_start = function() B.net.send({ type = "start" }) end

local function cycle(list, current, step)
    local idx = 1
    for i, item in ipairs(list) do
        if item.key == current then idx = i end
    end
    return list[(idx - 1 + step) % #list + 1].key
end

G.FUNCS.bmulti_deck_prev = function()
    local me = B.me()
    if me then B.net.send({ type = "set_deck", deck = cycle(B.DECKS, me.deck, -1) }) end
end
G.FUNCS.bmulti_deck_next = function()
    local me = B.me()
    if me then B.net.send({ type = "set_deck", deck = cycle(B.DECKS, me.deck, 1) }) end
end
G.FUNCS.bmulti_diff_prev = function()
    B.net.send({ type = "set_difficulty", difficulty = cycle(B.DIFFICULTIES, B.state.difficulty, -1) })
end
G.FUNCS.bmulti_diff_next = function()
    B.net.send({ type = "set_difficulty", difficulty = cycle(B.DIFFICULTIES, B.state.difficulty, 1) })
end
G.FUNCS.bmulti_toggle_sync = function() B.net.send({ type = "set_sync", sync = not B.state.sync_boss }) end

G.FUNCS.bmulti_open_scores = function() ui.open_scores() end
G.FUNCS.bmulti_toggle_hud = function()
    B.state.hud_collapsed = not B.state.hud_collapsed
    B.state.hud_dirty = true
end
G.FUNCS.bmulti_wait_hide = function()
    B.state.boss_auto = false -- le joueur relancera le Boss lui-même (bouton du panneau)
    B.state.hud_dirty = true
    G.FUNCS.bmulti_close()
end

G.FUNCS.bmulti_launch_boss = function() B.launch_boss() end
G.FUNCS.bmulti_spectate_stop = function()
    B.spectate.stop()
    if B.state.in_game and G.STAGE == G.STAGES.RUN then
        G.FUNCS.bmulti_close()
    elseif B.net.status == "online" then
        ui.open_lobby()
    else
        G.FUNCS.bmulti_close()
    end
end
G.FUNCS.bmulti_spectate_next = function() B.spectate.cycle(1) end
G.FUNCS.bmulti_spectate_prev = function() B.spectate.cycle(-1) end
G.FUNCS.bmulti_toggle_team_jokers = function() B.net.send({ type = "set_team_jokers", on = B.state.team_jokers == false }) end
G.FUNCS.bmulti_toggle_trades = function() B.net.send({ type = "set_trades", trades = B.state.trades == false }) end
G.FUNCS.bmulti_trade_open_send = function() ui.open_trade_send() end
G.FUNCS.bmulti_trade_open_offer = function() ui.open_trade_offer() end
G.FUNCS.bmulti_trade_accept = function()
    local offer = B.state.offers_in[1]
    if offer then B.trade.answer(offer, true) end
    if #B.state.offers_in > 0 then ui.refresh(ui.open_trade_offer) else G.FUNCS.bmulti_close() end
end
G.FUNCS.bmulti_trade_open_pick = function() ui.open_trade_pick() end
G.FUNCS.bmulti_trade_open_counter = function() ui.open_trade_counter() end
G.FUNCS.bmulti_counter_accept = function()
    local c = B.state.counters_in[1]
    if c then B.trade.answer_counter(c, true) end
    if #B.state.counters_in > 0 then ui.refresh(ui.open_trade_counter) else G.FUNCS.bmulti_close() end
end
G.FUNCS.bmulti_counter_refuse = function()
    local c = B.state.counters_in[1]
    if c then B.trade.answer_counter(c, false) end
    if #B.state.counters_in > 0 then ui.refresh(ui.open_trade_counter) else G.FUNCS.bmulti_close() end
end
G.FUNCS.bmulti_trade_refuse = function()
    local offer = B.state.offers_in[1]
    if offer then B.trade.answer(offer, false) end
    if #B.state.offers_in > 0 then ui.refresh(ui.open_trade_offer) else G.FUNCS.bmulti_close() end
end
G.FUNCS.bmulti_forfeit = function()
    B.state.resume_pending = false
    B.net.send({ type = "game_over" })
    ui.refresh(ui.open_lobby)
end
G.FUNCS.bmulti_reconnect = function() B.reconnect() end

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
