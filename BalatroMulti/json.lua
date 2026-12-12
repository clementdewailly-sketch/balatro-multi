-- Petit encodeur / décodeur JSON, juste ce qu'il faut pour le protocole.
local json = {}

local escapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
                  ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function encode(v)
    local t = type(v)
    if t == "nil" then return "null"
    elseif t == "boolean" then return tostring(v)
    elseif t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "0" end
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return string.format("%.17g", v)
    elseif t == "string" then
        return '"' .. v:gsub('[%c"\\]', function(c)
            return escapes[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    elseif t == "table" then
        local out = {}
        if v[1] ~= nil or next(v) == nil then
            for i = 1, #v do out[i] = encode(v[i]) end
            return "[" .. table.concat(out, ",") .. "]"
        end
        for k, val in pairs(v) do out[#out + 1] = encode(tostring(k)) .. ":" .. encode(val) end
        return "{" .. table.concat(out, ",") .. "}"
    end
    error("type non encodable : " .. t)
end
json.encode = encode

local function utf8_char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40) end
    return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

function json.decode(s)
    local i = 1
    local value

    local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end

    local function str()
        i = i + 1
        local buf = {}
        while true do
            local c = s:sub(i, i)
            if c == "" then error("chaîne non terminée") end
            if c == '"' then i = i + 1; break end
            if c == "\\" then
                local e = s:sub(i + 1, i + 1)
                local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
                if e == "u" then
                    buf[#buf + 1] = utf8_char(tonumber(s:sub(i + 2, i + 5), 16))
                    i = i + 6
                else
                    buf[#buf + 1] = map[e] or e
                    i = i + 2
                end
            else
                buf[#buf + 1] = c
                i = i + 1
            end
        end
        return table.concat(buf)
    end

    value = function()
        ws()
        local c = s:sub(i, i)
        if c == "{" then
            local obj = {}
            i = i + 1; ws()
            if s:sub(i, i) == "}" then i = i + 1; return obj end
            while true do
                ws()
                local k = str()
                ws(); i = i + 1 -- ':'
                obj[k] = value()
                ws()
                local d = s:sub(i, i); i = i + 1
                if d == "}" then return obj end
            end
        elseif c == "[" then
            local arr = {}
            i = i + 1; ws()
            if s:sub(i, i) == "]" then i = i + 1; return arr end
            while true do
                arr[#arr + 1] = value()
                ws()
                local d = s:sub(i, i); i = i + 1
                if d == "]" then return arr end
            end
        elseif c == '"' then return str()
        elseif s:sub(i, i + 3) == "true" then i = i + 4; return true
        elseif s:sub(i, i + 4) == "false" then i = i + 5; return false
        elseif s:sub(i, i + 3) == "null" then i = i + 4; return nil
        else
            local num = s:match("^-?[%d%.eE+-]+", i)
            if not num then error("JSON invalide à la position " .. i) end
            i = i + #num
            return tonumber(num)
        end
    end

    return value()
end

return json
