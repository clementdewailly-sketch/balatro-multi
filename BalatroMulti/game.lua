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

local MODES = {
    ffa = { "Chacun pour soi", "Le plus petit score au Boss perd une vie" },
    teams = { "En équipe", "La moyenne la plus basse au Boss coûte une vie à l'équipe" },
    coop = { "Coop", "Les scores de l'équipe s'additionnent pour battre le Boss" },
}
function B.mode_name(m) return (MODES[m] or MODES.ffa)[1] end
function B.mode_desc(m) return (MODES[m] or MODES.ffa)[2] end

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
    if not st.target or st.target.kind ~= "salon" or ip ~= "127.0.0.1" then
        st.target = { kind = "ip", ip = ip, port = port }
    end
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
    st.connection_lost, st.resume_pending = false, false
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
    st.target = { kind = "salon", code = code }
    B.connect("127.0.0.1", B.JOIN_PORT, 15, "salon " .. code:sub(1, 4) .. "-" .. code:sub(5, 8) .. "-" .. code:sub(9, 12) .. "-" .. code:sub(13, 16))
    return true
end

-- Reconnexion en pleine partie : même cible, même pseudo, le serveur rend la place.
function B.reconnect()
    local t = st.target
    if not t then return end
    st.reconnecting = true
    if t.kind == "salon" then
        local ok, err = B.join_salon(t.code)
        if not ok then B.notify(err, "life_lost") end
    else
        B.connect(t.ip, t.port, 3)
    end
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
    B.trade.reset()
    B.team.reset()
    B.spectate.reset()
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
    st.coop_wait = nil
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
    local screens = { lobby = ui.open_lobby, scores = ui.open_scores, waiting = ui.open_waiting,
                      team_wait = ui.open_team_wait, trade_offer = ui.open_trade_offer,
                      trade_counter = ui.open_trade_counter, spectate = ui.open_spectate }
    local fn = screens[ui.current]
    if fn then ui.refresh(fn) end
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
local orig_end_round = end_round
function B.launch_boss()
    st.boss_launchable = false
    st.hud_dirty = true
    local e = st.boss_e
    if e and G.STATE == G.STATES.BLIND_SELECT then orig_select_blind(e) end
end

local function boss_go(ante)
    st.boss_go[ante] = true
    if st.waiting_boss ~= ante then return end
    st.waiting_boss = nil
    send_live(0, true)
    if st.boss_auto and ui.current == "waiting" and G.OVERLAY_MENU then
        -- Le joueur attendait devant l'écran : on lance le Boss pour lui.
        G.FUNCS.bmulti_close()
        B.notify("Tout le monde est là : place au Boss !", "info")
        G.E_MANAGER:add_event(Event({
            trigger = "after", delay = 0.3, blocking = false, blockable = false,
            func = function() B.launch_boss() return true end,
        }))
    else
        st.boss_launchable = true
        st.hud_dirty = true
        B.notify("Tout le monde est là : clique sur LANCER LE BOSS", "info")
    end
end

-- ---------- vies et mode Coop ----------

local function mr_bones_saves(chips, target)
    for _, j in ipairs(G.jokers and G.jokers.cards or {}) do
        if j.ability and j.ability.name == "Mr. Bones" and not j.debuff and chips >= target * 0.25 then return true end
    end
    return false
end

local function my_lives()
    local me = B.me()
    return me and me.lives or 1
end

-- Blind raté : on paie une vie au lieu de perdre la partie, sauf s'il ne reste que la dernière.
local function survive_or_die(ante)
    if my_lives() <= 1 then return end -- le jeu fait son game over normal
    net.send({ type = "blind_lost", ante = ante })
    G.GAME.chips = G.GAME.blind.chips -- passe le test de victoire du jeu
    if type(G.GAME.blind.dollars) == "number" then G.GAME.blind.dollars = 0 end -- pas de récompense
    B.notify("Blind raté : tu perds une vie mais tu continues", "life_lost")
end

-- Coop : le serveur envoie le total de l'équipe pour le Boss.
function B.team_verdict(ante, total)
    local w = st.coop_wait
    if not w or w.ante ~= ante then return end
    st.coop_wait = nil
    if ui.current == "team_wait" and G.OVERLAY_MENU then G.FUNCS.bmulti_close() end
    if (total or 0) >= w.target then
        G.GAME.chips = G.GAME.blind.chips
        B.notify("L'équipe a battu le Boss ensemble !", "info")
    else
        survive_or_die(ante)
    end
    orig_end_round(unpack(w.args))
end

local function on_message(msg)
    local t = msg.type
    if t == "!connected" then
        net.send({ type = "hello", name = B.player_name(), version = B.VERSION })
    elseif t == "!error" and st.reconnecting and st.in_game then
        st.reconnecting = false
        if G.OVERLAY_MENU then G.FUNCS.bmulti_close() end
        B.notify("Reconnexion impossible, réessaie dans un instant", "life_lost")
    elseif t == "!error" then
        ui.open_menu("Connexion impossible (" .. tostring(msg.message) .. ") : vérifie l'adresse et que l'hôte est dans son lobby.")
    elseif t == "!closed" then
        if st.in_game and G.STAGE == G.STAGES.RUN then
            -- On garde la partie : le joueur peut se reconnecter depuis le panneau.
            st.connection_lost, st.reconnecting = true, false
            st.hud_dirty = true
            B.notify("Connexion perdue : clique sur Reconnecter", "life_lost")
        else
            B.leave()
            ui.open_menu("Connexion au serveur perdue.")
        end
    elseif t == "welcome" then
        st.id = msg.id
        st.connection_lost, st.reconnecting = false, false
        if msg.resumed and st.in_game and G.STAGE == G.STAGES.RUN then
            if G.OVERLAY_MENU then G.FUNCS.bmulti_close() end
            st.hud_dirty = true
            B.notify("De retour dans la partie !", "info")
        else
            st.resume_pending = msg.resumed and true or false
            ui.open_lobby()
        end
    elseif t == "state" then
        st.phase, st.mode, st.lives, st.host = msg.phase, msg.mode, msg.lives, msg.host
        st.difficulty, st.sync_boss = msg.difficulty or "normal", msg.sync_boss ~= false
        st.trades = msg.trades ~= false
        st.team_jokers = msg.team_jokers ~= false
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
    elseif t == "team_boss" then
        B.team_verdict(msg.ante, msg.total)
    elseif t:sub(1, 6) == "trade_" then
        B.trade.on_message(msg)
    elseif t == "team_jokers" then
        B.team.on_message(msg)
    elseif t == "watchers" or t == "board" then
        B.spectate.on_message(msg)
    elseif t == "error" then
        if msg.fatal then
            B.leave()
            ui.open_menu(msg.message)
        else
            B.trade.on_error()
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
        B.spectate.stop()
        B.spectate.reset()
        st.in_game = false
        st.waiting_boss, st.coop_wait, st.boss_launchable = nil, nil, false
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
    if B.trade then B.trade.tick() end
    if B.team then B.team.tick(dt) end
    if B.spectate then B.spectate.tick(dt) end
    redraw_throttled(dt)
    ui.update_hud(dt)
end

-- ---------- hooks ----------

local orig_update = Game.update
function Game:update(dt)
    orig_update(self, dt)
    B.tick(dt)
end

-- Fin d'une manche : score du Boss envoyé au serveur, et blind raté = une vie en moins.
function end_round(...)
    if st.in_game and not st.eliminated and G.GAME and G.GAME.blind then
        local ante = G.GAME.round_resets.ante
        local chips, target = to_number(G.GAME.chips), to_number(G.GAME.blind.chips)
        local boss = G.GAME.blind.boss
        if boss and not st.reported_boss[ante] then
            st.reported_boss[ante] = true
            net.send({ type = "boss_result", ante = ante, score = chips })
        end
        if chips < target and not mr_bones_saves(chips, target) then
            if st.mode == "coop" and boss and not st.connection_lost then
                -- On attend le total de l'équipe avant de décider (B.team_verdict).
                st.coop_wait = { ante = ante, target = target, args = { ... } }
                ui.open_team_wait()
                return
            end
            survive_or_die(ante)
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
            st.boss_e, st.boss_auto = e, true
            -- Le bouton du jeu se désactive après un clic : on le réactive pour pouvoir recliquer.
            if e and e.config then
                e.config.button = "select_blind"
                e.disable_button = nil
            end
            net.send({ type = "boss_ready", ante = ante })
            send_live(0, true)
            ui.open_waiting()
            return
        end
    end
    st.boss_launchable = false
    st.hud_dirty = true
    return orig_select_blind(e, ...)
end

local orig_main_menu = Game.main_menu
function Game:main_menu(...)
    local ret = orig_main_menu(self, ...)
    if st.in_game then
        -- Le joueur a quitté sa run multijoueur : il abandonne.
        st.in_game = false
        st.connection_lost = false
        if not st.reported_over then net.send({ type = "game_over" }) end
    end
    ui.add_menu_button()
    ui.remove_hud()
    if B.team then B.team.remove_area() end
    if net.status == "online" then
        G.E_MANAGER:add_event(Event({
            trigger = "after", delay = 0.8, blocking = false, blockable = false,
            func = function() ui.open_lobby() return true end,
        }))
    end
    return ret
end

local orig_start_run = Game.start_run
function Game:start_run(args, ...)
    ui.remove_menu_button()
    -- Joueur revenu dans une partie en cours : "Continuer" reprend sa run multijoueur.
    if st.resume_pending and args and args.savetext then
        st.resume_pending = false
        st.in_game, st.eliminated, st.reported_over = true, false, false
        st.boss_go, st.reported_boss = st.boss_go or {}, st.reported_boss or {}
    end
    return orig_start_run(self, args, ...)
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
