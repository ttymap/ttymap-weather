-- A small JSON decoder for the tests, as ttymap.json.parse: null is nil.

local M = {}

function M.decode(s)
    local pos = 1
    local value

    local function ws() pos = s:find("[^ \t\r\n]", pos) or #s + 1 end

    local function str()
        local out, i = {}, pos + 1
        while true do
            local c = s:sub(i, i)
            if c == '"' then break end
            if c == "\\" then
                local e = s:sub(i + 1, i + 1)
                if e == "u" then
                    out[#out + 1] = utf8.char(tonumber(s:sub(i + 2, i + 5), 16))
                    i = i + 6
                else
                    out[#out + 1] = ({ n = "\n", t = "\t", r = "\r", b = "\b", f = "\f" })[e] or e
                    i = i + 2
                end
            else
                out[#out + 1] = c
                i = i + 1
            end
        end
        pos = i + 1
        return table.concat(out)
    end

    value = function()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            local t = {}
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
            while true do
                ws()
                local k = str()
                ws()
                pos = pos + 1 -- :
                t[k] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "}" then return t end
            end
        elseif c == "[" then
            local t, n = {}, 0
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
            while true do
                n = n + 1
                t[n] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "]" then return t end
            end
        elseif c == '"' then
            return str()
        elseif s:sub(pos, pos + 3) == "true" then
            pos = pos + 4; return true
        elseif s:sub(pos, pos + 4) == "false" then
            pos = pos + 5; return false
        elseif s:sub(pos, pos + 3) == "null" then
            pos = pos + 4; return nil
        end
        local num = s:match("^-?[%d.eE+-]+", pos)
        if not num then error("json: unexpected " .. c .. " at " .. pos) end
        pos = pos + #num
        return tonumber(num)
    end

    local ok, v = pcall(value)
    if not ok then return nil, v end
    return v
end

return M
