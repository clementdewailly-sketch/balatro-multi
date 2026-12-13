-- Mode spectateur : regarder le plateau d'un autre joueur (jokers, consommables, main, score).
--
-- Un joueur n'envoie son plateau que si quelqu'un le regarde, au plus une fois par seconde
-- et seulement s'il a changé. Le spectateur le voit dans une fenêtre avec un bandeau SPECTATEUR.
local B = BMULTI
local net, st = B.net, B.state
local spec = {}
B.spectate = spec

local send_timer, last_board = 0, nil

function spec.reset()
    st.watching = nil  -- id du joueur qu'on regarde
    st.watchers = {}   -- pseudos de ceux qui nous regardent
    st.boards = {}     -- id -> dernier plateau reçu
    send_timer, last_board = 0, nil
end

local function pack_area(area)
    local list = {}
    for _, c in ipairs(area and area.cards or {}) do
        local ok, packed = pcall(B.trade.pack, c)
        if ok then list[#list + 1] = packed end
    end
    return list
end

local function my_board()
    return {
        jokers = pack_area(G.jokers),
        consumables = pack_area(G.consumeables),
        hand = pack_area(G.hand),
        joker_limit = G.jokers and G.jokers.config.card_limit or 5,
        consumable_limit = G.consumeables and G.consumeables.config.card_limit or 2,
        deck = G.deck and G.deck.cards and #G.deck.cards or 0,
    }
end

-- Liste des joueurs qu'on peut regarder (tous sauf soi).
local function targets()
    local list = {}
    for _, p in ipairs(st.players) do
        if p.id ~= st.id then list[#list + 1] = p.id end
    end
    table.sort(list)
    return list
end

function spec.watch(id)
    st.watching = id
    net.send({ type = "watch", target = id })
    B.ui.open_spectate()
end

function spec.stop()
    if st.watching then
        st.watching = nil
        net.send({ type = "watch" }) -- sans cible : on arrête de regarder
    end
end

-- Joueur suivant (+1) ou précédent (-1).
function spec.cycle(step)
    local list = targets()
    if #list == 0 then return end
    local idx = 1
    for i, id in ipairs(list) do
        if id == st.watching then idx = i end
    end
    local id = list[(idx - 1 + step) % #list + 1]
    st.watching = id
    net.send({ type = "watch", target = id })
    B.ui.refresh(B.ui.open_spectate)
end

function spec.on_message(msg)
    if msg.type == "watchers" then
        local before = #st.watchers
        st.watchers = msg.names or {}
        if before == 0 and #st.watchers > 0 then
            last_board, send_timer = nil, 0 -- on envoie notre plateau tout de suite
        end
        st.hud_dirty = true
    elseif msg.type == "board" then
        st.boards[msg.id] = msg.board
        if st.watching == msg.id then st.live_dirty = true end
    end
end

function spec.tick(dt)
    -- Fenêtre fermée autrement (touche Échap...) : on arrête de regarder.
    if st.watching and (not G.OVERLAY_MENU or B.ui.current ~= "spectate") then spec.stop() end
    if #st.watchers == 0 or not st.in_game or G.STAGE ~= G.STAGES.RUN or net.status ~= "online" then return end
    send_timer = send_timer - dt
    if send_timer > 0 then return end
    send_timer = 1
    local ok, board = pcall(my_board)
    if not ok then return end
    local key = B.json.encode(board)
    if key ~= last_board then
        last_board = key
        net.send({ type = "board", board = board })
    end
end

spec.reset()
return spec
