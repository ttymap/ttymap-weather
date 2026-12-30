---@diagnostic disable: duplicate-set-field
-- The weather plugin in `ttymap test`, with saved Open-Meteo answers, a disk
-- cache and a wall clock of its own, and a record of what it draws.

local t = require "ttymap.test"

local H = { stopped = {} }

local function read(path)
    local f = assert(io.open(path, "r"))
    local s = f:read("a")
    f:close()
    return s
end

H.BLOCK = read("test/fixtures/block-kanto.json")
H.POINT = read("test/fixtures/point-kanto.json")

local function handle_list(S)
    local out = {}
    for h in pairs(S.marks) do
        for _, m in ipairs(h.list) do
            out[#out + 1] = m
        end
    end
    return out
end

--- Start the plugin with `opts`. `disk`, if given, is the cache a run
--- before left. Returns the state the tests read and drive:
--- `requests` (URLs asked of the network), `lines` and `texts` (of the
--- last frame), `answers` ({ url part, body or false, error }), `wall`
--- (what `os.time()` says), `clock` (the world's, if not the wall's),
--- `sky` (the weather set now) and `skies` (how often one was), `labels`
--- (the map's names), `cursor`, and `old` (play a ttymap without
--- `on_tick`'s `animate` and `polyline`'s `halo`).
function H.start(opts, disk)
    local S = {
        wall = 1723802400,
        disk = disk or {},
        answers = {
            { "precipitation_probability", H.POINT },
            { "api.open-meteo.com", H.BLOCK },
        },
        requests = {},
        marks = {},
        lines = {},
        texts = {},
        ticks = {},
        animate = {},
        ctl = {},
        old = false,
        skies = 0,
    }

    local real_time = os.time
    os.time = function(d) -- luacheck: ignore 122
        if d then return real_time(d) end
        return S.wall
    end

    ttymap.http.fetch_cached = function(url, ttl, o)
        local out
        local cached = S.disk[url]
        if cached and S.wall - cached.at < ttl then
            out = { cached.body }
        elseif o and o.cache_only then
            out = { nil, "not cached" }
        else
            S.requests[#S.requests + 1] = url
            for _, a in ipairs(S.answers) do
                if url:find(a[1], 1, true) then
                    if a[2] then
                        S.disk[url] = { body = a[2], at = S.wall }
                        out = { a[2] }
                    elseif cached then
                        out = { cached.body, nil, { age = S.wall - cached.at, err = a[3] } }
                    else
                        out = { nil, a[3] }
                    end
                    break
                end
            end
            out = out or { nil, "HTTP 404" }
        end
        return {
            try_take = function()
                local o2 = out
                out = { nil, nil }
                return o2[1], o2[2], o2[3]
            end,
            cancel = function() end,
        }
    end

    ttymap.clock = function() return S.clock or S.wall end
    -- Passed on to the ttymap that runs the tests, if it has one.
    local set_weather = ttymap.map.set_weather
    ttymap.map.set_weather = function(w)
        local real = set_weather and set_weather(w)
        S.sky, S.skies = w, S.skies + 1
        return {
            remove = function()
                if S.sky == w then S.sky = nil end
                if real then real:remove() end
            end,
        }
    end

    local add_marks = ttymap.map.add_marks
    ttymap.map.add_marks = function(list)
        local real = add_marks(list)
        local h = { list = list }
        function h.set(_, l)
            h.list = l
            real:set(l)
        end
        function h.remove()
            S.marks[h] = nil
            real:remove()
        end
        S.marks[h] = true
        return h
    end

    local handle = ttymap.ctl.handle
    ttymap.ctl.handle = function(name, spec, fn)
        S.ctl[name] = fn
        if H.stopped[name] then return end
        return handle(name, spec, fn)
    end

    local register = ttymap.register_palette_command
    local commands = {}
    ttymap.register_palette_command = function(spec)
        local h = register(spec)
        commands[#commands + 1] = h
        return h
    end

    local last_frame_at
    local function proxy(frame)
        local now = ttymap.now()
        if now ~= last_frame_at then
            last_frame_at = now
            S.lines, S.texts = {}, {}
        end
        return setmetatable({
            polyline = function(_, pts, color, o)
                if o and o.halo ~= nil and S.old then error('polyline: unknown field "halo"') end
                S.lines[#S.lines + 1] = { pts = pts, color = color, opts = o }
                return frame:polyline(pts, color, o)
            end,
            text_at = function(_, col, row, text, style)
                S.texts[#S.texts + 1] = { col = col, row = row, text = text }
                return frame:text_at(col, row, text, style)
            end,
            labels = function() return S.labels or frame:labels() end,
            cursor = function()
                if S.cursor then return S.cursor[1], S.cursor[2] end
                return frame:cursor()
            end,
        }, {
            __index = function(_, k)
                local v = frame[k]
                if type(v) ~= "function" then return v end
                return function(_, ...) return v(frame, ...) end
            end,
        })
    end

    local on_tick = ttymap.on_tick
    ttymap.on_tick = function(fn, o)
        if o and o.animate ~= nil and S.old then error('on_tick: unknown field "animate"') end
        local real = on_tick(function(frame, ...) return fn(proxy(frame), ...) end, o)
        local h = {}
        function h.remove()
            S.ticks[h], S.animate[h] = nil, nil
            real:remove()
        end
        S.ticks[h] = true
        S.animate[h] = o and o.animate or nil
        return h
    end

    ttymap.map.set_camera({ lon = 139.9, lat = 35.55, zoom = 7.4, heading = 0, pitch = 0, mode = "2d" })
    t.step()
    S.weather = require "plugin.weather"
    S.weather.setup(opts or {})

    --- Frames for `seconds`, each `dt` (0.1) long.
    function S.run(seconds, dt)
        dt = dt or 0.1
        t.step(math.floor(seconds / dt + 0.5), dt)
    end

    --- Frames for `seconds`, and the wall clock moved by as much.
    function S.wait(seconds)
        S.wall = S.wall + seconds
        S.run(seconds, 1)
    end

    function S.call(name, params)
        local out, err
        S.ctl[name](params or {}, function(r, e)
            out, err = r, e
        end)
        return out, err
    end

    function S.camera(c)
        ttymap.map.set_camera(c)
        t.step()
    end

    --- Turn it off and take its commands away, for a next start in the same test.
    function S.stop()
        S.call("weather", { on = false })
        for _, h in ipairs(commands) do
            h:remove()
        end
        H.stopped.weather = true
        for k in pairs(package.loaded) do
            if k:match("^plugin%.weather") then package.loaded[k] = nil end
        end
    end

    --- Call `fn(frame)` within a frame, where the frame is good.
    function S.in_frame(fn)
        local out
        local h = on_tick(function(frame) out = table.pack(fn(frame)) end)
        t.step()
        h:remove()
        return table.unpack(out, 1, out.n)
    end

    function S.palette(label) t.keys(":", label, "Enter") end

    function S.all_marks() return handle_list(S) end

    function S.animating() return next(S.animate) ~= nil end

    function S.ticking()
        local n = 0
        for _ in pairs(S.ticks) do
            n = n + 1
        end
        return n
    end

    return S
end

return H
