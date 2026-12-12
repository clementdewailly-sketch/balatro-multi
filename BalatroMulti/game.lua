-- État de la partie, messages du serveur et accroches (hooks) dans le jeu.
local B = BMULTI
local net = B.net
local ui = B.ui

B.state = {
    id = nil,          -- notre identifiant sur le serveur
    host = nil,        -- identifiant de l'hôte
    phase = "lobby",   -- lobby | in_game
    mode = "ffa",      -- ffa | teams
    lives = 4,
    players = {},
    teams = {},
    log = {},          -- derniers événements, affichés dans le lobby
    in_game = false,   -- on joue une run multijoueur en ce moment
    eliminated = false,
    reported_over = false,
    reported_boss = {},
    end_text = nil,
}
local st = B.state

local notif_queue, notif_timer = {}, 0

function B.is_host() return st.id ~= nil and st.id == st.host end

function B.me()
    for _, p in ipairs(st.players) do
        if p.id == st.id then return p end
    end
end

function B.player_name()
    local n = B.cfg.name
    if not n or n == "" then
        local prof = G.PROFILES and G.PROFILES[G.SETTINGS.profile]
        n = prof and prof.name or "Joueur"
    end
    return n
end

function B.save_config()
    pcall(SMODS.save_mod_config, B.mod)
end

local NOTIF_COLOURS = { life_lost = "RED", eliminated = "BLACK", info = "BLUE" }

function B.notify(text, kind)
    table.insert(st.log, text)
    while #st.log > 5 do table.remove(st.log, 1) end
    table.insert(notif_queue, { text = text, kind = kind or "info" })
end

local function show_next_notification(dt)
    notif_timer = notif_timer - dt
    if notif_timer > 0 or #notif_queue == 0 then return end
    if G.STAGE ~= G.STAGES.RUN or not G.play then
        notif_queue = {} -- hors d'une run, le journal du lobby suffit
        return
    end
    local n = table.remove(notif_queue, 1)
    attention_text({
        text = n.text,
        scale = 0.45,
        hold = 3,
        align = "cm",
        offset = { x = 0, y = -2.7 },
        major = G.play,
        backdrop_colour = G.C[NOTIF_COLOURS[n.kind] or "BLUE"],
    })
    play_sound(n.kind == "life_lost" and "cancel" or "timpani", 1, 0.6)
    notif_timer = 2.5
end

-- ---------- connexion ----------

function B.connect(ip, port, retries)
    B.cfg.name = B.player_name()
    B.save_config()
    st.log = {}
    st.players = {}
    st.id = nil
    ui.open_connecting(ip, port)
    net.connect(ip, port, retries)
end

function B.leave()
    net.disconnect()
    st.id, st.host, st.players = nil, nil, {}
    st.in_game = false
end

-- Lance l'exécutable du serveur rangé dans le dossier bin/ du mod.
function B.launch_server(port, solo)
    local os_name = love.system.getOS()
    local win = os_name == "Windows"
    local file = win and "bmulti-server.exe" or (os_name == "OS X" and "bmulti-server-macos" or "bmulti-server-linux")
    local exe = B.mod.path .. "bin/" .. file
    local f = io.open(exe, "rb")
    if not f then
        return false, "Serveur introuvable (" .. file .. "). Réinstalle le mod avec l'installeur."
    end
    f:close()
    local args = " --port " .. tostring(port) .. " --exit-when-empty" .. (solo and " --allow-solo" or "")
    if win then
        exe = exe:gsub("/", "\\")
        os.execute('start "Balatro Multi - serveur" "' .. exe .. '"' .. args)
    else
        os.execute('"' .. exe .. '"' .. args .. " > /dev/null 2>&1 &")
    end
    return true
end

-- ---------- run multijoueur ----------

local function start_run(seed)
    st.in_game = true
    st.eliminated = false
    st.reported_over = false
    st.reported_boss = {}
    st.end_text = nil
    ui.current = nil
    if G.OVERLAY_MENU then G.FUNCS.exit_overlay_menu() end
    -- Même deck pour tout le monde (Deck rouge) : la seed partagée donne alors les mêmes cartes.
    pcall(function() G.GAME.viewed_back = Back(G.P_CENTERS.b_red) end)
    G.FUNCS.start_run(nil, { stake = 1, seed = seed })
    B.notify("Partie lancée ! Appuie sur TAB pour voir les scores", "info")
end

local function force_game_over()
    st.eliminated = true
    st.reported_over = true -- le serveur le sait déjà
    G.E_MANAGER:add_event(Event({
        trigger = "after",
        delay = 1.5,
        blocking = false,
        blockable = false,
        func = function()
            if G.STAGE == G.STAGES.RUN and G.STATE ~= G.STATES.GAME_OVER then
                G.STATE = G.STATES.GAME_OVER
                G.STATE_COMPLETE = false
            end
            return true
        end,
    }))
end

local function to_number(x)
    if type(x) == "table" and x.to_number then return x:to_number() end -- compatibilité Talisman
    return tonumber(x) or 0
end

-- ---------- messages du serveur ----------

local function refresh_ui()
    if not G.OVERLAY_MENU then ui.current = nil return end
    if ui.current == "lobby" then ui.open_lobby()
    elseif ui.current == "scores" then ui.open_scores()
    end
end

local function on_message(msg)
    local t = msg.type
    if t == "!connected" then
        net.send({ type = "hello", name = B.player_name(), version = B.VERSION })
    elseif t == "!error" then
        ui.open_menu("Connexion impossible (" .. tostring(msg.message) .. ")")
    elseif t == "!closed" then
        local was_in_game = st.in_game
        B.leave()
        if was_in_game and G.STAGE == G.STAGES.RUN then
            B.notify("Connexion au serveur perdue", "eliminated")
        else
            ui.open_menu("Connexion au serveur perdue.")
        end
    elseif t == "welcome" then
        st.id = msg.id
        ui.open_lobby()
    elseif t == "state" then
        st.phase, st.mode, st.lives, st.host = msg.phase, msg.mode, msg.lives, msg.host
        st.players, st.teams = msg.players or {}, msg.teams or {}
        refresh_ui()
    elseif t == "error" then
        if msg.fatal then
            B.leave()
            ui.open_menu(msg.message)
        else
            B.notify(msg.message, "life_lost")
            refresh_ui()
        end
    elseif t == "event" then
        B.notify(msg.text, msg.kind)
        refresh_ui()
    elseif t == "start" then
        start_run(msg.seed)
    elseif t == "eliminated" then
        if st.in_game then force_game_over() end
    elseif t == "game_end" then
        st.in_game = false
        st.end_text = msg.text
        st.phase = "lobby"
        ui.open_end()
    end
end

function B.tick(dt)
    net.poll(on_message)
    if st.in_game and not st.reported_over and G.STATE == G.STATES.GAME_OVER then
        st.reported_over = true
        net.send({ type = "game_over" })
    end
    show_next_notification(dt)
end

-- ---------- hooks ----------

local orig_update = Game.update
function Game:update(dt)
    orig_update(self, dt)
    B.tick(dt)
end

-- Fin d'une manche : si c'était un Boss Blind, on envoie le score au serveur.
local orig_end_round = end_round
function end_round(...)
    if st.in_game and not st.eliminated and G.GAME and G.GAME.blind and G.GAME.blind.boss then
        local ante = G.GAME.round_resets.ante
        if not st.reported_boss[ante] then
            st.reported_boss[ante] = true
            net.send({ type = "boss_result", ante = ante, score = to_number(G.GAME.chips) })
        end
    end
    return orig_end_round(...)
end

local orig_main_menu = Game.main_menu
function Game:main_menu(...)
    local ret = orig_main_menu(self, ...)
    if st.in_game then
        -- Le joueur a quitté sa run multijoueur : il abandonne.
        st.in_game = false
        if not st.reported_over then net.send({ type = "game_over" }) end
    end
    ui.add_menu_button()
    if net.status == "online" then
        G.E_MANAGER:add_event(Event({
            trigger = "after", delay = 0.8, blocking = false, blockable = false,
            func = function() ui.open_lobby() return true end,
        }))
    end
    return ret
end

local orig_start_run = Game.start_run
function Game:start_run(...)
    ui.remove_menu_button()
    return orig_start_run(self, ...)
end

-- TAB pendant une run multijoueur : tableau des scores.
local orig_key = Controller.key_press_update
function Controller:key_press_update(key, dt)
    orig_key(self, key, dt)
    if key == "tab" and net.status == "online" and G.STAGE == G.STAGES.RUN then
        if ui.current == "scores" and G.OVERLAY_MENU then
            G.FUNCS.bmulti_close()
        elseif not G.OVERLAY_MENU then
            ui.open_scores()
        end
    end
end
