-- Réseau : un thread LÖVE s'occupe du socket pour ne jamais bloquer le jeu.
local json = BMULTI.json
local net = {}

local THREAD_CODE = [[
require("love.thread")
local socket = require("socket")
local host, port, retries, gen = ...
local inbox = love.thread.getChannel("bmulti_in_" .. gen)
local outbox = love.thread.getChannel("bmulti_out_" .. gen)

local tcp, ok, err
for _ = 1, retries do
    tcp = socket.tcp()
    tcp:settimeout(3)
    ok, err = tcp:connect(host, port)
    if ok then break end
    tcp:close()
    socket.sleep(0.4)
end
if not ok then
    outbox:push("!ERR " .. tostring(err))
    return
end
tcp:setoption("tcp-nodelay", true)
outbox:push("!CONNECTED")
tcp:settimeout(0.03)

local buf = ""
while true do
    local msg = inbox:pop()
    while msg do
        if msg == "!CLOSE" then
            tcp:close()
            outbox:push("!CLOSED")
            return
        end
        local _, serr = tcp:send(msg .. "\n")
        if serr == "closed" then
            outbox:push("!CLOSED")
            return
        end
        msg = inbox:pop()
    end
    local line, rerr, partial = tcp:receive("*l", buf)
    if line then
        buf = ""
        outbox:push(line)
    elseif rerr == "timeout" then
        buf = partial or ""
    else
        outbox:push("!CLOSED")
        return
    end
end
]]

net.status = "offline" -- offline | connecting | online

-- Chaque connexion a ses propres canaux, pour qu'un ancien thread
-- en train de se fermer ne vole jamais les messages du nouveau.
local thread, inbox, outbox
local gen = 0

function net.connect(host, port, retries)
    net.disconnect()
    gen = gen + 1
    inbox = love.thread.getChannel("bmulti_in_" .. gen)
    outbox = love.thread.getChannel("bmulti_out_" .. gen)
    net.status = "connecting"
    thread = love.thread.newThread(THREAD_CODE)
    thread:start(host, tonumber(port) or 7777, retries or 1, gen)
end

function net.disconnect()
    if thread then
        inbox:push("!CLOSE")
        thread = nil
    end
    outbox = nil -- on ignore ce que l'ancien thread pourrait encore envoyer
    net.status = "offline"
end

function net.send(msg)
    if net.status == "online" then
        inbox:push(json.encode(msg))
    end
end

-- Appelé à chaque frame : renvoie les événements reçus depuis la dernière fois.
function net.poll(handler)
    if not outbox then return end
    if thread then
        local terr = thread:getError()
        if terr then
            thread = nil
            net.status = "offline"
            handler({ type = "!error", message = terr })
            return
        end
    end
    -- On garde le canal en main : le handler peut couper la connexion (outbox = nil) en cours de route.
    local box = outbox
    local line = box:pop()
    while line do
        if line == "!CONNECTED" then
            net.status = "online"
            handler({ type = "!connected" })
        elseif line == "!CLOSED" then
            thread = nil
            net.status = "offline"
            handler({ type = "!closed" })
        elseif line:sub(1, 5) == "!ERR " then
            thread = nil
            net.status = "offline"
            handler({ type = "!error", message = line:sub(6) })
        else
            local ok, msg = pcall(json.decode, line)
            if ok and type(msg) == "table" then handler(msg) end
        end
        if outbox ~= box then return end -- connexion coupée ou remplacée pendant le traitement
        line = box:pop()
    end
end

-- Adresse IP locale (aucun paquet n'est réellement envoyé).
function net.local_ip()
    local ok, socket = pcall(require, "socket")
    if not ok then return "?" end
    local udp = socket.udp()
    udp:setpeername("8.8.8.8", 80)
    local ip = udp:getsockname()
    udp:close()
    return ip or "?"
end

return net
