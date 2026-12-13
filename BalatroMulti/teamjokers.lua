-- Jokers d'équipe (modes En équipe et Coop) : les jokers de tes coéquipiers comptent dans ton score.
--
-- Chacun envoie ses jokers à l'équipe quand il est hors combat. On les recrée en petit dans une
-- zone à part, que Steamodded parcourt avec nos propres jokers pour calculer le score
-- (SMODS.get_card_areas). Chacun n'achète, ne vend et ne range que ses propres jokers.
local B = BMULTI
local net, st = B.net, B.state
local team = {}
B.team = team

local SCALE = 0.55

local last_sent, send_timer = nil, 0

function team.reset()
    st.mates_jokers = {} -- id du coéquipier -> { name, cards = { sauvegardes } }
    st.team_dirty = false
    last_sent, send_timer = nil, 0
    team.remove_area()
end

function team.active()
    return st.in_game and st.mode ~= "ffa" and st.team_jokers ~= false
end

function team.remove_area()
    if G.bmulti_team then
        G.bmulti_team:remove()
        G.bmulti_team = nil
    end
end

-- Hauteur prise par la zone, pour que le panneau des joueurs reste au-dessus.
function team.height()
    return G.bmulti_team and (G.CARD_H * SCALE + 0.5) or 0
end

function team.count()
    return G.bmulti_team and #G.bmulti_team.cards or 0
end

-- La zone se place sous les consommables, juste au-dessus du deck.
local function ensure_area()
    if G.bmulti_team then return G.bmulti_team end
    local c, d = G.consumeables, G.deck
    if not (c and c.T and d and d.T) then return end
    local h = G.CARD_H * SCALE
    G.bmulti_team = CardArea(c.T.x, d.T.y - h - 0.35, c.T.w, h, {
        card_limit = 60, type = "title", highlight_limit = 0, card_w = G.CARD_W * SCALE,
    })
    return G.bmulti_team
end

local function rebuild()
    local area = ensure_area()
    if not area then return end
    for i = #area.cards, 1, -1 do
        local c = area.cards[i]
        area:remove_card(c)
        c:remove()
    end
    for _, mate in pairs(st.mates_jokers) do
        for _, packed in ipairs(mate.cards) do
            local data = B.trade.unpack(packed)
            local center = data and data.save_fields and G.P_CENTERS[data.save_fields.center]
            if center then
                -- Ni location ni péremption chez nous : le joker appartient à son propriétaire.
                if data.ability then
                    data.ability.rental, data.ability.perishable, data.ability.perish_tally = nil, nil, nil
                end
                local card = Card(area.T.x, area.T.y, G.CARD_W * SCALE, G.CARD_H * SCALE, G.P_CARDS.empty, G.P_CENTERS.c_base)
                card:load(data)
                card.T.w, card.T.h = G.CARD_W * SCALE, G.CARD_H * SCALE
                -- Ses effets passifs (taille de main, emplacements...) restent chez son propriétaire.
                card.added_to_deck = false
                card.bmulti_owner = mate.name
                if card.states and card.states.drag then card.states.drag.can = false end
                area:emplace(card)
            end
        end
    end
end

local function my_jokers()
    local list = {}
    for _, c in ipairs(G.jokers and G.jokers.cards or {}) do
        local ok, packed = pcall(B.trade.pack, c)
        if ok then list[#list + 1] = packed end
    end
    return list
end

function team.on_message(msg)
    if #(msg.cards or {}) == 0 then
        st.mates_jokers[msg.id] = nil
    else
        st.mates_jokers[msg.id] = { name = msg.name, cards = msg.cards }
    end
    st.team_dirty = true
end

function team.tick(dt)
    if not (team.active() and G.STAGE == G.STAGES.RUN) then
        if G.bmulti_team then team.remove_area() end
        return
    end
    -- Rien ne bouge en plein calcul de score : seulement en boutique ou au choix du blind.
    if not B.trade.safe() then return end
    send_timer = send_timer - dt
    if send_timer <= 0 and net.status == "online" then
        send_timer = 1
        local list = my_jokers()
        local key = table.concat(list, "\0")
        if key ~= last_sent then
            last_sent = key
            net.send({ type = "jokers", cards = list })
        end
    end
    if st.team_dirty then
        st.team_dirty = false
        local ok, err = pcall(rebuild)
        if not ok then B.notify("Jokers d'équipe : " .. tostring(err), "life_lost") end
        st.hud_dirty = true
    end
end

-- Steamodded calcule le score sur ces zones : on y ajoute celle des jokers d'équipe.
if SMODS and SMODS.get_card_areas then
    local orig_get_card_areas = SMODS.get_card_areas
    function SMODS.get_card_areas(_type, _context)
        local areas = orig_get_card_areas(_type, _context)
        if _type == "jokers" and G.bmulti_team and team.active() then
            areas[#areas + 1] = G.bmulti_team
        end
        return areas
    end
end

team.reset()
return team
