-- Échanges de jokers et de consommables entre joueurs.
--
-- 1. L'expéditeur sélectionne une carte et la propose à un joueur (avec un aperçu).
-- 2. Le destinataire peut l'accepter en cadeau, la refuser, ou proposer une de ses cartes en retour.
-- 3. Une contre-offre doit à son tour être acceptée par l'expéditeur : c'est un échange 1 contre 1.
-- 4. Chacun retire sa carte ; le serveur la garde en dépôt jusqu'à ce que les deux aient donné.
-- Les cartes ne bougent qu'en boutique ou au choix du blind, jamais en plein calcul de score.
local B = BMULTI
local net, st = B.net, B.state
local trade = {}
B.trade = trade

local function reset()
    st.offers_in = {}       -- offres reçues : { id, from_name, kind, name, card }
    st.offer_out = nil      -- notre offre : { id, sort_id, kind, name, to_name, confirmed }
    st.counters_in = {}     -- contre-offres reçues pour notre offre : { id, from_name, kind, name, card }
    st.counter_out = nil    -- notre carte proposée en retour : { id, sort_id, kind, name, to_name, confirmed }
    st.incoming_cards = {}  -- cartes reçues, posées dès qu'on est hors combat
    st.trade_selected = nil
end
reset()
trade.reset = reset

function trade.safe()
    return G.STAGE == G.STAGES.RUN and (G.STATE == G.STATES.SHOP or G.STATE == G.STATES.BLIND_SELECT)
end

local function areas() return { G.jokers, G.consumeables } end

-- ---------- cartes ----------

function trade.card_name(card)
    local c = card and card.config and card.config.center
    if c then
        local ok, name = pcall(localize, { type = "name_text", set = c.set, key = c.key })
        if ok and type(name) == "string" and name ~= "ERROR" then return name end
    end
    return card and card.ability and card.ability.name or "?"
end

function trade.kind_of(card)
    local set = card and card.ability and card.ability.set
    if set == "Joker" then return "joker" end
    if set == "Tarot" or set == "Planet" or set == "Spectral" then return "consumable" end
end

-- La seule carte sélectionnée parmi les jokers et consommables (sinon nil).
function trade.selected()
    local found
    for _, area in ipairs(areas()) do
        for _, c in ipairs(area and area.highlighted or {}) do
            if found then return nil end
            found = c
        end
    end
    return found
end

local function find_card(sort_id)
    for _, area in ipairs(areas()) do
        for _, c in ipairs(area and area.cards or {}) do
            if c.sort_id == sort_id then return c end
        end
    end
end

function trade.can_send(card)
    if not (st.in_game and st.trades ~= false and net.status == "online") then return false end
    if not trade.kind_of(card) then return false end
    if not trade.safe() then return false, "Échanges en boutique ou au choix du blind" end
    if card.ability and card.ability.eternal then return false, "Carte éternelle : impossible à donner" end
    if st.offer_out or st.counter_out then return false, "Un échange est déjà en cours" end
    return true
end

-- Nos cartes qu'on peut proposer en retour.
function trade.my_cards()
    local list = {}
    for _, area in ipairs(areas()) do
        for _, c in ipairs(area and area.cards or {}) do
            if trade.kind_of(c) and not (c.ability and c.ability.eternal) then list[#list + 1] = c end
        end
    end
    return list
end

-- Place pour recevoir une carte de type `kind` en donnant une carte de type `giving` (ou rien).
function trade.room_for_swap(kind, data, giving)
    return giving == kind or trade.has_room(kind, data)
end

-- ---------- transport ----------

-- La sauvegarde de Balatro (STR_PACK) garde tout l'état de la carte : édition, compteurs, valeurs.
function trade.pack(card)
    return STR_PACK(card:save())
end

-- Lecture sûre : on vérifie que le texte reçu n'est qu'un tableau de données (aucun code),
-- puis on l'exécute sans accès à quoi que ce soit.
local ALLOWED_WORDS = { ["return"] = true, ["true"] = true, ["false"] = true, ["nil"] = true, inf = true, nan = true }

function trade.unpack(str)
    if type(str) ~= "string" or #str > 32768 or not str:match("^%s*return%s*{") then return nil end
    -- Retire les chaînes entre guillemets (avec leurs échappements).
    local out, i, n = {}, 1, #str
    while i <= n do
        local ch = str:sub(i, i)
        if ch == '"' or ch == "'" then
            local j = i + 1
            while j <= n and str:sub(j, j) ~= ch do
                if str:sub(j, j) == "\\" then j = j + 1 end
                j = j + 1
            end
            if j > n then return nil end
            out[#out + 1] = '""'
            i = j + 1
        else
            out[#out + 1] = ch
            i = i + 1
        end
    end
    local bare = table.concat(out)
    if bare:find("[^%w%s%[%]{}=,%.%-%+\"_]") or bare:find("%.%.") or bare:find("%[%[") then return nil end
    bare = bare:gsub("%d+%.?%d*[eE][%+%-]?%d+", "0"):gsub("%d+%.?%d*", "0")
    for word in bare:gmatch("[%a_][%w_]*") do
        if not ALLOWED_WORDS[word] then return nil end
    end
    local f = loadstring(str)
    if not f then return nil end
    setfenv(f, {})
    local ok, data = pcall(f)
    if ok and type(data) == "table" then return data end
end

local function center_of(data)
    local key = data and data.save_fields and data.save_fields.center
    return key and G.P_CENTERS[key]
end

function trade.has_room(kind, data)
    local area = kind == "joker" and G.jokers or G.consumeables
    if not area then return false end
    if data and data.edition and data.edition.negative then return true end
    return #area.cards < area.config.card_limit
end

-- Pose une carte reçue dans le jeu du joueur.
local function place(item)
    local data = trade.unpack(item.card)
    if not data or not center_of(data) then
        B.notify("Carte reçue illisible (mods différents ?)", "life_lost")
        return
    end
    local area = item.kind == "joker" and G.jokers or G.consumeables
    local card = Card(area.T.x + area.T.w / 2, area.T.y, G.CARD_W, G.CARD_H, G.P_CARDS.empty, G.P_CENTERS.c_base)
    card:load(data)
    card.added_to_deck = nil -- pour que ses effets passifs s'appliquent chez nous
    card:add_to_deck()
    area:emplace(card)
    card:juice_up(0.3, 0.5)
    play_sound("card1")
    B.notify("Tu as reçu " .. item.name .. " de " .. item.from_name .. " !", "info")
end

-- ---------- actions du joueur ----------

function trade.offer(card, to_id)
    local ok, reason = trade.can_send(card)
    if not ok then return B.notify(reason or "Échange impossible", "life_lost") end
    local packed_ok, packed = pcall(trade.pack, card)
    if not packed_ok then return B.notify("Impossible de préparer cette carte", "life_lost") end
    local name = trade.card_name(card)
    st.offer_out = { sort_id = card.sort_id, kind = trade.kind_of(card), name = name }
    net.send({ type = "trade_offer", to = to_id, kind = st.offer_out.kind, name = name, card = packed })
    st.hud_dirty = true
end

local function remove_from(list, id)
    for i, o in ipairs(list) do
        if o.id == id then return table.remove(list, i) end
    end
end

-- Réponse à une offre : accepter en cadeau ou refuser.
function trade.answer(offer, accept)
    if accept then
        local data = trade.unpack(offer.card)
        if not trade.has_room(offer.kind, data) then
            return B.notify(offer.kind == "joker" and "Pas de place : vends un joker d'abord"
                or "Pas de place : utilise ou vends un consommable d'abord", "life_lost")
        end
    end
    for i, o in ipairs(st.offers_in) do
        if o.id == offer.id then table.remove(st.offers_in, i) break end
    end
    net.send({ type = "trade_answer", id = offer.id, accept = accept })
    st.hud_dirty = true
end

-- Proposer une de nos cartes en retour : l'expéditeur devra accepter l'échange.
function trade.counter(offer, card)
    if not trade.safe() then return B.notify("Échanges en boutique ou au choix du blind", "life_lost") end
    if card.ability and card.ability.eternal then return B.notify("Carte éternelle : impossible à donner", "life_lost") end
    local kind = trade.kind_of(card)
    if not trade.room_for_swap(offer.kind, trade.unpack(offer.card), kind) then
        return B.notify("Pas de place pour recevoir cette carte", "life_lost")
    end
    local ok, packed = pcall(trade.pack, card)
    if not ok then return B.notify("Impossible de préparer cette carte", "life_lost") end
    local name = trade.card_name(card)
    remove_from(st.offers_in, offer.id)
    st.counter_out = { id = offer.id, sort_id = card.sort_id, kind = kind, name = name, to_name = offer.from_name, wanted = offer.name }
    net.send({ type = "trade_counter", id = offer.id, kind = kind, name = name, card = packed })
    st.hud_dirty = true
end

-- L'expéditeur répond à la contre-offre.
function trade.answer_counter(counter, accept)
    local mine = st.offer_out
    if accept and mine and not trade.room_for_swap(counter.kind, trade.unpack(counter.card), mine.kind) then
        return B.notify("Pas de place pour recevoir cette carte", "life_lost")
    end
    remove_from(st.counters_in, counter.id)
    if not accept and mine and mine.id == counter.id then st.offer_out = nil end
    net.send({ type = "trade_counter_answer", id = counter.id, accept = accept })
    st.hud_dirty = true
end

-- Échange accepté : on retire notre carte et on l'envoie (le serveur la garde en dépôt).
local function give_now(o)
    st.hud_dirty = true
    local card = find_card(o.sort_id)
    local ok, packed = false, nil
    if card and not (card.ability and card.ability.eternal) then ok, packed = pcall(trade.pack, card) end
    if not ok then
        net.send({ type = "trade_cancel", id = o.id })
        return B.notify("Tu n'as plus cette carte : échange annulé", "life_lost")
    end
    net.send({ type = "trade_give", id = o.id, card = packed })
    card:start_dissolve()
    B.notify(o.name .. " envoyé à " .. (o.to_name or "?"), "info")
end

local function clear_pending(id)
    if st.offer_out and st.offer_out.id == id then st.offer_out = nil end
    if st.counter_out and st.counter_out.id == id then st.counter_out = nil end
    remove_from(st.offers_in, id)
    remove_from(st.counters_in, id)
end

-- ---------- messages du serveur ----------

function trade.on_message(msg)
    local t = msg.type
    if t == "trade_offer" then
        table.insert(st.offers_in, msg)
        B.notify(msg.from_name .. " te propose " .. msg.name .. " (panneau des joueurs)", "info")
    elseif t == "trade_sent" and st.offer_out then
        st.offer_out.id, st.offer_out.to_name = msg.id, msg.to_name
    elseif t == "trade_counter" then
        table.insert(st.counters_in, msg)
        B.notify(msg.from_name .. " propose " .. msg.name .. " en échange", "info")
    elseif t == "trade_confirm" then
        local mine = (msg.role == "to") and st.counter_out or st.offer_out
        if mine and mine.id == msg.id then
            mine.confirmed = true
            mine.to_name = msg.to_name
        end
    elseif t == "trade_refused" then
        clear_pending(msg.id)
        B.notify(msg.by .. " a refusé l'échange (" .. msg.name .. ")", "life_lost")
    elseif t == "trade_cancelled" then
        clear_pending(msg.id)
        B.notify("Échange annulé : " .. msg.name, "life_lost")
    elseif t == "trade_receive" then
        if msg.returned then msg.from_name = "l'échange annulé (carte rendue)" end
        table.insert(st.incoming_cards, msg)
    end
    st.hud_dirty = true
    local screen = B.ui.current
    if G.OVERLAY_MENU and ((screen == "trade_offer" and #st.offers_in == 0) or (screen == "trade_counter" and #st.counters_in == 0)) then
        G.FUNCS.bmulti_close()
    end
end

-- Une erreur du serveur juste après une offre : l'offre n'est pas partie.
function trade.on_error()
    if st.offer_out and not st.offer_out.id then
        st.offer_out = nil
        st.hud_dirty = true
    end
end

function trade.tick()
    if not st.in_game then return end
    -- Le panneau se met à jour quand la sélection change.
    local sel = trade.selected()
    local id = sel and sel.sort_id or false
    if id ~= st.trade_selected then
        st.trade_selected = id
        st.hud_dirty = true
    end
    if not trade.safe() then return end
    for _, key in ipairs({ "offer_out", "counter_out" }) do
        local o = st[key]
        if o and o.confirmed then
            st[key] = nil
            give_now(o)
        end
    end
    while #st.incoming_cards > 0 do
        local ok, err = pcall(place, table.remove(st.incoming_cards, 1))
        if not ok then B.notify("Erreur en posant la carte reçue : " .. tostring(err), "life_lost") end
        st.hud_dirty = true
    end
end

return trade
