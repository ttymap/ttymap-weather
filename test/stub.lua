-- A stand-in for the ttymap app, enough to run the weather plugin in
-- plain Lua 5.4: a flat map on a plate carrée, HTTP answered from
-- `S.answers` (url pattern → body or error) and a disk cache in memory.

local root = assert(TTYMAP, "set TTYMAP to a ttymap checkout")
local here = debug.getinfo(1, "S").source:sub(2):match("(.*/)test/") or "./"
package.path = here .. "lua/?.lua;" .. here .. "lua/?/init.lua;"
    .. root .. "/runtime/lua/?.lua;" .. root .. "/runtime/lua/?/init.lua;" .. package.path

local json = dofile(here .. "test/json.lua")

local S = {
    clock = 0, wall = 1723802400, ticks = {}, marks = {}, commands = {}, keys = {}, ctl = {},
    windows = {}, notes = {}, polylines = 0, lines = {},
    animate = {},      -- tick fn → asked for every frame
    old = false,       -- a ttymap without on_tick's animate and polyline's halo
    disk = {},         -- url → { body, at }
    answers = {},      -- { { pattern, body | false, err } }
    requests = {},     -- urls asked of the network
}

S.cam = { lon = 139.9, lat = 35.55, zoom = 7.4, heading = 0, pitch = 0, mode = "2d" }
S.W, S.H = 240, 67
S.deg_per_col = 0.02

function S.read(path)
    local f = assert(io.open(here .. path, "r"))
    local s = f:read("a")
    f:close()
    return s
end

-- Plate carrée around the camera, a cell twice as tall as wide.
S.frame = {
    camera = function() return S.cam end,
    area_width = function() return S.W end,
    area_height = function() return S.H end,
    meters_per_cell = function() return S.deg_per_col * 111320 * math.cos(math.rad(S.cam.lat)) end,
    project = function(_, lon, lat)
        local col = math.floor(S.W / 2 + (lon - S.cam.lon) / S.deg_per_col + 0.5)
        local row = math.floor(S.H / 2 - (lat - S.cam.lat) / (S.deg_per_col * 2) + 0.5)
        if col < 0 or col >= S.W or row < 0 or row >= S.H then return nil, nil end
        return col, row
    end,
    unproject = function(_, col, row)
        return S.cam.lon + (col - S.W / 2) * S.deg_per_col, S.cam.lat - (row - S.H / 2) * S.deg_per_col * 2
    end,
    cursor = function() return S.cursor_lon, S.cursor_lat end,
    labels = function() return S.labels or {} end,
    place = function() return nil end,
    show_ui = function() return true end,
    text_at = function(_, col, row, text) S.texts[#S.texts + 1] = { col = col, row = row, text = text } end,
    polyline = function(_, pts, color, opts)
        if opts and opts.halo ~= nil and S.old then error('polyline: unknown field "halo" (alt)') end
        S.polylines = S.polylines + 1
        S.lines[#S.lines + 1] = { pts = pts, color = color, opts = opts }
    end,
}

local function handle(list, item)
    list[item] = true
    return { remove = function() list[item] = nil end }
end

local function job(url, opts, ttl)
    local j = { url = url }
    local cached = S.disk[url]
    if cached and S.wall - cached.at < ttl then
        j.out = { cached.body }
    elseif opts and opts.cache_only then
        j.out = { nil, "not cached" }
    else
        S.requests[#S.requests + 1] = url
        for _, a in ipairs(S.answers) do
            if url:find(a[1], 1, true) then
                if a[2] then
                    S.disk[url] = { body = a[2], at = S.wall }
                    j.out = { a[2] }
                elseif cached then
                    j.out = { cached.body, nil, { stale = true, age = S.wall - cached.at, err = a[3] } }
                else
                    j.out = { nil, a[3] }
                end
                break
            end
        end
        j.out = j.out or { nil, "HTTP 404" }
    end
    function j:try_take()
        local out = self.out
        self.out = { nil, nil }
        return table.unpack(out, 1, 3)
    end
    function j:cancel() self.cancelled = true end
    return j
end

ttymap = {
    json = { parse = json.decode },
    http = { fetch_cached = function(url, ttl, opts) return job(url, opts, ttl) end },
    now = function() return S.clock end,
    notify = function(msg) S.notes[#S.notes + 1] = msg end,
    opt = { render = { style = "dark" } },
    on_tick = function(fn, opts)
        if opts and opts.animate ~= nil and S.old then error('on_tick: unknown field "animate" (before_map)') end
        S.animate[fn] = opts and opts.animate or nil
        local h = handle(S.ticks, fn)
        local remove = h.remove
        function h.remove() S.animate[fn] = nil; remove() end
        return h
    end,
    register_palette_command = function(spec)
        S.commands[spec.label] = spec.invoke
        if spec.key then S.keys[spec.key] = spec.invoke end
        return handle({}, spec)
    end,
    ctl = { handle = function(name, _, fn) S.ctl[name] = fn end },
    map = {
        camera = function() return S.cam end,
        add_marks = function(list)
            local h = { list = list }
            function h:set(l) self.list = l end
            function h:remove() S.marks[self] = nil end
            S.marks[h] = true
            return h
        end,
    },
    window = {
        open = function(spec)
            local w = { spec = spec }
            function w:close() S.windows[self] = nil end
            function w:show() return false end
            S.windows[w] = true
            return w
        end,
        focused = function() return { name = "" } end,
    },
}

-- os.time follows the stub's wall clock.
local real_time = os.time
os.time = function(t) if t then return real_time(t) end return S.wall end

function S.tick(dt)
    dt = dt or 0.1
    S.clock = S.clock + dt
    S.texts, S.lines = {}, {}
    -- As ttymap, from a list taken first: a tick may remove itself or add one.
    local fns = {}
    for fn in pairs(S.ticks) do fns[#fns + 1] = fn end
    for _, fn in ipairs(fns) do fn(S.frame, dt) end
end

function S.ticks_for(seconds, dt)
    dt = dt or 0.1
    for _ = 1, math.floor(seconds / dt + 0.5) do S.tick(dt) end
end

function S.call(name, params)
    local out, err
    S.ctl[name](params or {}, function(r, e) out, err = r, e end)
    return out, err
end

function S.all_marks()
    local out = {}
    for h in pairs(S.marks) do
        for _, m in ipairs(h.list) do out[#out + 1] = m end
    end
    return out
end

function S.animating()
    return next(S.animate) ~= nil
end

function S.ticking()
    local n = 0
    for _ in pairs(S.ticks) do n = n + 1 end
    return n
end

return S
