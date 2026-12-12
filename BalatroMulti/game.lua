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
    difficulty = "normal",
    sync_boss = true,
    live = {},           -- id -> ce que fait le joueur en ce moment
    boss_go = {},        -- ante -> true quand le Boss est débloqué
    waiting_boss = nil,  -- ante du Boss qu'on attend
    pending_select = nil,
    hud_collapsed = false,
}
local st = B.state

-- Decks de base, dans l'ordre du jeu.
B.DECKS = {
    { key = "b_red", name = "Deck rouge", desc = "+1 défausse à chaque manche" },
    { key = "b_blue", name = "Deck bleu", desc = "+1 main à chaque manche" },
    { key = "b_yellow", name = "Deck jaune", desc = "Commence avec 10 $ de plus" },
    { key = "b_green", name = "Deck vert", desc = "Fin de manche : 2 $ par main et 1 $ par défausse restantes, pas d'intérêts" },
    { key = "b_black", name = "Deck noir", desc = "+1 emplacement de joker, -1 main à chaque manche" },
    { key = "b_magic", name = "Deck magique", desc = "Commence avec le bon Boule de cristal et 2 cartes Le Fou" },
    { key = "b_nebula", name = "Deck nébuleuse", desc = "Commence avec le bon Télescope, -1 emplacement de consommable" },
    { key = "b_ghost", name = "Deck fantôme", desc = "Cartes spectrales en boutique, commence avec une carte Hex" },
    { key = "b_abandoned", name = "Deck abandonné", desc = "Commence sans figures (ni Valets, ni Dames, ni Rois)" },
    { key = "b_checkered", name = "Deck à damier", desc = "Commence avec 26 Piques et 26 Coeurs" },
    { key = "b_zodiac", name = "Deck zodiaque", desc = "Commence avec les bons Marchand de tarots, Marchand de planètes et Surstock" },
    { key = "b_painted", name = "Deck peint", desc = "+2 cartes en main, -1 emplacement de joker" },
    { key = "b_anaglyph", name = "Deck anaglyphe", desc = "Gagne une étiquette Double après chaque Boss vaincu" },
    { key = "b_plasma", name = "Deck plasma", desc = "Équilibre jetons et multi au calcul du score, blinds x2" },
    { key = "b_erratic", name = "Deck erratique", desc = "Rangs et couleurs des cartes tirés au hasard" },
}

function B.deck_info(key)
    for _, d in ipairs(B.DECKS) do
        if d.key == key then return d end
    end
    return B.DECKS[1]
end

function B.deck_name(key)
    local ok, name = pcall(localize, { type = "name_text", set = "Back", key = key })
    if ok and type(name) == "string" and name ~= "ERROR" then return name end
    for _, d in ipairs(B.DECKS) do
        if d.key == key then return d.name end
    end
    return tostring(key)
end

local function factorial(n)
    local r = 1
    for i = 2, n do r = r * i end
    return r
end

-- Difficulté choisie par l'hôte : multiplicateur des blinds selon l'ante.
B.DIFFICULTIES = {
    { key = "facile", name = "Facile", desc = "Blinds x0,6", mult = function() return 0.6 end },
    { key = "normal", name = "Normal", desc = "Comme le jeu de base", mult = function() return 1 end },
    { key = "exponentiel", name = "Exponentiel", desc = "x1,5 de plus à chaque ante (ante 8 : x17)",
      mult = function(a) return 1.5 ^ (a - 1) end },
    { key = "factoriel", name = "Factoriel", desc = "Racine de ante! (ante 8 : x200)",
      mult = function(a) return math.sqrt(factorial(a)) end },
    { key = "cauchemar", name = "Cauchemar", desc = "x ante! (ante 8 : x40 320)",
      mult = function(a) return factorial(a) end },
}

function B.difficulty(key)
    for _, d in ipairs(B.DIFFICULTIES) do
        if d.key == key then return d end
    end
    return B.DIFFICULTIES[2]
end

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

function B.notify(text, kind)
    table.insert(st.log, text)
    while #st.log > 5 do table.remove(st.log, 1) end
    table.insert(notif_queue, { text = text, kind = kind or "info" })
end

-- Les notifications s'affichent dans le panneau des joueurs (jamais par-dessus les cartes).
local function show_next_notification(dt)
    notif_timer = notif_timer - dt
    if notif_timer > 0 then return end
    if G.STAGE ~= G.STAGES.RUN then
        notif_queue, st.flash = {}, nil -- hors d'une run, le journal du lobby suffit
        return
    end
    if #notif_queue == 0 then
        if st.flash then st.flash, st.hud_dirty = nil, true end
        return
    end
    st.flash = table.remove(notif_queue, 1)
    st.hud_dirty = true
    play_sound(st.flash.kind == "life_lost" and "cancel" or "timpani", 1, 0.6)
    notif_timer = 3.5
end

-- ---------- connexion ----------

function B.connect(ip, port, retries, label)
    B.cfg.name = B.player_name()
    B.save_config()
    st.log = {}
    st.players = {}
    st.id = nil
    ui.open_connecting(label or (tostring(ip) .. ":" .. tostring(port)))
    net.connect(ip, port, retries)
end

function B.leave()
    net.disconnect()
    st.id, st.host, st.players = nil, nil, {}
    st.in_game = false
end

-- Lance l'exécutable rangé dans le dossier bin/ du mod (serveur ou pont vers un salon).
local function launch(args, title, minimized)
    local os_name = love.system.getOS()
    local win = os_name == "Windows"
    local file = win and "bmulti-server.exe" or (os_name == "OS X" and "bmulti-server-macos" or "bmulti-server-linux")
    local exe = B.mod.path .. "bin/" .. file
    local f = io.open(exe, "rb")
    if not f then
        return false, "Programme introuvable (" .. file .. "). Réinstalle le mod avec l'installeur."
    end
    f:close()
    if win then
        exe = exe:gsub("/", "\\")
        os.execute('start "' .. title .. '" ' .. (minimized and "/MIN " or "") .. '"' .. exe .. '" ' .. args)
    else
        os.execute('"' .. exe .. '" ' .. args .. " > /dev/null 2>&1 &")
    end
    return true
end

function B.launch_server(port, solo)
    return launch("--port " .. tostring(port) .. " --exit-when-empty" .. (solo and " --allow-solo" or ""),
        "Balatro Multi - serveur", false)
end

-- Code de salon : 16 caractères, tirets, espaces et minuscules acceptés.
local CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"
function B.salon_code(text)
    local code = tostring(text or ""):upper():gsub("[^%w]", "")
    if #code ~= 16 then return nil end
    for i = 1, 16 do
        if not CODE_ALPHABET:find(code:sub(i, i), 1, true) then return nil end
    end
    return code
end

B.JOIN_PORT = 47790

-- Ami : lance un petit pont local vers le salon de l'hôte, puis le jeu s'y connecte.
function B.join_salon(code)
    local ok, err = launch("--join " .. code .. " --listen " .. B.JOIN_PORT, "Balatro Multi - connexion", true)
    if not ok then return false, err end
    B.connect("127.0.0.1", B.JOIN_PORT, 15, "salon " .. code:sub(1, 4) .. "-" .. code:sub(5, 8) .. "-" .. code:sub(9, 12) .. "-" .. code:sub(13, 16))
    return true
end

-- ---------- run multijoueur ----------

local function start_run(msg)
    st.in_game = true
    st.eliminated = false
    st.reported_over = false
    st.reported_boss = {}
    st.end_text = nil
    st.difficulty = msg.difficulty or "normal"
    st.sync_boss = msg.sync_boss ~= false
    st.live, st.boss_go = {}, {}
    st.waiting_boss, st.pending_select = nil, nil
    ui.current = nil
    if G.OVERLAY_MENU then G.FUNCS.exit_overlay_menu() end
    -- Chacun joue avec le deck choisi dans le lobby, sur la même seed.
    local me = B.me()
    local deck = me and me.deck or "b_red"
    pcall(function() G.GAME.viewed_back = Back(G.P_CENTERS[deck] or G.P_CENTERS.b_red) end)
    G.FUNCS.start_run(nil, { stake = 1, seed = msg.seed })
    B.notify("Partie lancée ! TAB : tableau complet des joueurs", "info")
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

-- ---------- ce que fait le joueur, envoyé aux autres ----------

local PACK_STATES = { "TAROT_PACK", "PLANET_PACK", "SPECTRAL_PACK", "STANDARD_PACK", "BUFFOON_PACK", "SMODS_BOOSTER_OPENED" }
local BLIND_LABELS = { Small = "Petite Blind", Big = "Grosse Blind", Boss = "Boss" }

local function blind_name()
    local b = G.GAME.blind
    if b and b.config and b.config.blind and b.config.blind.key then
        local ok, name = pcall(localize, { type = "name_text", key = b.config.blind.key, set = "Blind" })
        if ok and type(name) == "string" and name ~= "ERROR" then return name end
    end
    return b and b.name or "?"
end

local function collect_live()
    local S, s = G.STATES, G.STATE
    local live = {
        ante = G.GAME.round_resets.ante,
        hands = G.GAME.current_round.hands_left,
        discards = G.GAME.current_round.discards_left,
        dollars = to_number(G.GAME.dollars),
        waiting = st.waiting_boss or 0,
        chips = 0, target = 0, blind = "",
    }
    if s == S.SHOP then live.phase = "Boutique"
    elseif s == S.BLIND_SELECT then
        live.phase = "Choix du blind"
        live.blind = BLIND_LABELS[G.GAME.blind_on_deck] or ""
    elseif s == S.ROUND_EVAL then live.phase = "Encaisse"
    elseif s == S.GAME_OVER then live.phase = "Perdu"
    else
        live.phase = "En combat"
        for _, name in ipairs(PACK_STATES) do
            if S[name] and s == S[name] then live.phase = "Booster" end
        end
        if live.phase == "En combat" then
            live.blind = blind_name()
            live.chips = to_number(G.GAME.chips)
            live.target = to_number(G.GAME.blind and G.GAME.blind.chips)
        end
    end
    return live
end

local live_timer, last_live = 0, nil

local function send_live(dt, force)
    live_timer = live_timer - dt
    if not force and live_timer > 0 then return end
    if not (st.in_game and not st.eliminated and G.STAGE == G.STAGES.RUN and G.GAME and G.GAME.current_round) then return end
    live_timer = 0.5
    local ok, live = pcall(collect_live)
    if not ok then return end
    local key = B.json.encode(live)
    if key ~= last_live then
        last_live = key
        net.send({ type = "live", live = live })
    end
end

-- ---------- messages du serveur ----------

local function refresh_ui()
    st.hud_dirty = true
    if not G.OVERLAY_MENU then ui.current = nil return end
    if ui.current == "lobby" then ui.open_lobby()
    elseif ui.current == "scores" then ui.open_scores()
    elseif ui.current == "waiting" then ui.open_waiting()
    end
end

-- Les infos en direct arrivent souvent : on redessine au plus 2 fois par seconde.
local redraw_timer = 0
local function redraw_throttled(dt)
    redraw_timer = redraw_timer - dt
    if redraw_timer > 0 or not st.live_dirty then return end
    redraw_timer = 0.5
    st.live_dirty = false
    refresh_ui()
end

-- Le Boss est débloqué : on le lance si le joueur attendait devant.
local orig_select_blind
local function boss_go(ante)
    st.boss_go[ante] = true
    if st.waiting_boss ~= ante then return end
    st.waiting_boss = nil
    local e = st.pending_select
    st.pending_select = nil
    if ui.current == "waiting" and G.OVERLAY_MENU then G.FUNCS.bmulti_close() end
    B.notify("Tout le monde est là : place au Boss !", "info")
    send_live(0, true)
    if e then
        G.E_MANAGER:add_event(Event({
            trigger = "after", delay = 0.3, blocking = false, blockable = false,
            func = function()
                if G.STATE == G.STATES.BLIND_SELECT then orig_select_blind(e) end
                return true
            end,
        }))
    end
end

local function on_message(msg)
    local t = msg.type
    if t == "!connected" then
        net.send({ type = "hello", name = B.player_name(), version = B.VERSION })
    elseif t == "!error" then
        ui.open_menu("Connexion impossible (" .. tostring(msg.message) .. ") : vérifie l'adresse et que l'hôte est dans son lobby.")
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
        st.difficulty, st.sync_boss = msg.difficulty or "normal", msg.sync_boss ~= false
        st.salon = msg.salon
        st.net_state, st.net_detail = msg.net_state, msg.net_detail or ""
        st.players, st.teams = msg.players or {}, msg.teams or {}
        for _, p in ipairs(st.players) do
            if p.live and p.live.phase and p.live.phase ~= "" then st.live[p.id] = p.live end
        end
        refresh_ui()
    elseif t == "live" then
        st.live[msg.id] = msg.live
        st.live_dirty = true
        st.hud_dirty = true
    elseif t == "boss_go" then
        boss_go(msg.ante)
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
        start_run(msg)
    elseif t == "eliminated" then
        if st.in_game then force_game_over() end
    elseif t == "game_end" then
        st.in_game = false
        st.waiting_boss, st.pending_select = nil, nil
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
    send_live(dt)
    redraw_throttled(dt)
    ui.update_hud(dt)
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

-- Difficulté : on multiplie la mise de chaque blind selon l'ante.
local orig_blind_amount = get_blind_amount
function get_blind_amount(ante, ...)
    local amount = orig_blind_amount(ante, ...)
    if st.in_game and st.difficulty ~= "normal" and type(amount) == "number" then
        amount = amount * B.difficulty(st.difficulty).mult(math.max(ante or 1, 1))
        -- On arrondit à 2 chiffres significatifs, comme les mises du jeu.
        local step = 10 ^ math.max(math.floor(math.log10(amount)) - 1, 0)
        amount = math.floor(amount / step) * step
    end
    return amount
end

-- Synchro : avant chaque Boss, on attend que tout le monde soit arrivé.
orig_select_blind = G.FUNCS.select_blind
G.FUNCS.select_blind = function(e, ...)
    if st.in_game and st.sync_boss and not st.eliminated and G.GAME and G.GAME.blind_on_deck == "Boss" then
        local ante = G.GAME.round_resets.ante
        if not st.boss_go[ante] then
            st.waiting_boss = ante
            st.pending_select = e
            net.send({ type = "boss_ready", ante = ante })
            send_live(0, true)
            ui.open_waiting()
            return
        end
    end
    return orig_select_blind(e, ...)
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
    ui.remove_hud()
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
