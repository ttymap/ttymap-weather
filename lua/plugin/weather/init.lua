-- weather: the weather over the map, from Open-Meteo.
--
-- Wind, temperature and rain on a sparse lattice of points over what the
-- map shows, flat or 3D, and a window for one chosen point. Off until
-- "Toggle weather"; while off it registers no tick and asks nothing.
--
-- Requests: the lattice is fixed in degrees and asked for in blocks
-- (`lattice.lua`), only once the map has been still for `settle_secs`,
-- and kept on disk with `ttymap.http.fetch_cached` for the models' hour.

local api = require("plugin.weather.api")
local lattice = require("plugin.weather.lattice")
local look = require("plugin.weather.look")
local panel = require("plugin.weather.panel")
local flow = require("plugin.weather.flow")
local options = require("ttymap.options")
local attribution = require("ttymap.attribution")
local fmt = require("ttymap.fmt")
local window = require("ttymap.window")

local DEFAULTS = {
    look = "arrows",      -- "arrows" | "numbers" | "rain" | "glyph" | "glyph-speed"
    stride = 1,           -- ask for every n-th lattice point each way, interpolate the rest
    at = false,           -- a past time to show, "2024-08-16T09:00Z"; false = now
    endpoint = false,     -- another Open-Meteo compatible URL
    settle_secs = 0.7,    -- how long the map stays still before it asks
    legend = true,
}

local CREDIT = "Weather: Open-Meteo.com (CC BY 4.0)"
local MAX_INFLIGHT = 4
local RETRY_SECS = 60
local CHECK_SECS = 60

local settings = DEFAULTS
local at = nil        -- unix seconds of `settings.at`

local overlay = false -- the lattice is on
local tick = nil
local marks = nil
local credit = nil

local blocks = {}     -- key → { url, points, job, phase, fetched_at, stale_age, retry_at, err }
local values = {}     -- lattice key → series
local queue = {}
local inflight = 0
local layout = nil
local wanted = {}     -- block keys the layout needs
local marks_dirty = false
local lines = {}      -- { points, color } drawn each frame (the "arrows" look)
local line_opts = {}

local last_cam, moved_at, dirty = nil, 0, true
local last_check = 0
local cursor = nil    -- { lon, lat } under the mouse, last frame

local stats = { requests = 0, locations = 0, cache_hits = 0, failures = 0, started = os.time() }

local point = nil     -- { lon, lat, name, series, job, phase, status }
local w = nil

local function now_t() return at or os.time() end
local function ttl() return at and api.PAST_TTL_SECS or api.TTL_SECS end

local function parse_at(s)
    if not s then return nil end
    if type(s) == "number" then return s end
    local y, mo, d, h, mi = s:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+)Z?$")
    if not y then error("weather: at must look like 2024-08-16T09:00Z", 3) end
    -- os.time reads local time: take the zone's offset back out.
    local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = 0 })
    local utc = os.date("!*t", t)
    utc.isdst = false
    return t + (t - os.time(utc))
end

-- The weather of an asked-for lattice point at the time shown, or nil.
local function asked_value(level, i, j)
    local s = values[lattice.key(level, i, j)]
    if not s then return nil end
    local n = api.hour_index(s, now_t())
    return {
        temp = s.temp[n], precip = s.precip[n], speed = s.speed[n], dir = s.dir[n],
        code = s.code[n], snow = api.is_snow(s.code[n]),
    }
end

-- The weather of any lattice point: asked for, or with a stride found
-- bilinearly from the four asked-for points round it, the wind as a
-- vector so opposite winds cancel instead of averaging their angles.
local function value_at(level, i, j)
    local k = settings.stride
    if k <= 1 or (i % k == 0 and j % k == 0) then return asked_value(level, i, j) end
    local i0, j0 = i // k * k, j // k * k
    local fx, fy = (i - i0) / k, (j - j0) / k
    local wsum, temp, precip, u, v, wt = 0, 0, 0, 0, 0, 0
    local best, bw
    for _, c in ipairs({ { i0, j0, (1 - fx) * (1 - fy) }, { i0 + k, j0, fx * (1 - fy) },
                         { i0, j0 + k, (1 - fx) * fy }, { i0 + k, j0 + k, fx * fy } }) do
        local q, wgt = asked_value(level, c[1], c[2]), c[3]
        if q and wgt > 0 then
            wsum = wsum + wgt
            if q.temp then temp = temp + q.temp * wgt end
            if q.precip then precip = precip + q.precip * wgt end
            if q.speed and q.dir then
                local r = math.rad(q.dir)
                u, v, wt = u - q.speed * math.sin(r) * wgt, v - q.speed * math.cos(r) * wgt, wt + wgt
            end
            if not bw or wgt > bw then best, bw = q, wgt end
        end
    end
    if wsum < 0.5 then return nil end
    local out = { temp = temp / wsum, precip = precip / wsum, code = best.code, snow = best.snow }
    if wt > 0 then
        u, v = u / wt, v / wt
        out.speed = math.sqrt(u * u + v * v)
        out.dir = math.deg(math.atan(-u, -v)) % 360
    end
    return out
end

-- The wind anywhere, from the four asked-for points round it, as m/s
-- toward east and north; nil without data.
local function wind_at(lon, lat)
    if not layout then return nil end
    local k = settings.stride
    local fi, fj = lon / layout.step / k, lat / (layout.step / 2) / k
    local si, sj = math.floor(fi), math.floor(fj)
    local fx, fy = fi - si, fj - sj
    local e, n, wsum = 0, 0, 0
    for _, c in ipairs({ { 0, 0, (1 - fx) * (1 - fy) }, { 1, 0, fx * (1 - fy) },
                         { 0, 1, (1 - fx) * fy }, { 1, 1, fx * fy } }) do
        local q = asked_value(layout.level, (si + c[1]) * k, (sj + c[2]) * k)
        if q and q.speed and q.dir then
            local r = math.rad(q.dir)
            e, n, wsum = e - q.speed * math.sin(r) * c[3], n - q.speed * math.cos(r) * c[3], wsum + c[3]
        end
    end
    if wsum < 0.5 then return nil end
    return e / wsum, n / wsum
end

local flow_state = flow.new()
local flow_at = nil

------------------------------------------------------------
-- Requests
------------------------------------------------------------

local function start(b)
    inflight = inflight + 1
    if b.phase == "net" then
        stats.requests = stats.requests + 1
        stats.locations = stats.locations + #b.points
        b.job = ttymap.http.fetch_cached(b.url, ttl())
    else
        b.job = ttymap.http.fetch_cached(b.url, ttl(), { cache_only = true })
    end
end

local function want(key, b)
    if b.job or b.queued then return end
    b.phase, b.queued = "cache", true
    queue[#queue + 1] = key
end

local function pump()
    while inflight < MAX_INFLIGHT and #queue > 0 do
        local key = table.remove(queue, 1)
        local b = blocks[key]
        b.queued = false
        if wanted[key] then start(b) end
    end
end

local function store(b, body)
    local list, err = api.parse(body)
    if not list then return nil, err end
    for n, p in ipairs(b.points) do
        if list[n] then values[lattice.key(b.level, p.i, p.j)] = list[n] end
    end
    marks_dirty = true
    return list
end

-- A copy from disk does not say how old it is; its first hour, asked
-- for as the hour before the one then current, does.
local function asked_at(list)
    local first = list and list[1] and list[1].time[1]
    if at or not first then return os.time() end
    return math.min(os.time(), first + 3600)
end

local function drain_block(key, b)
    local body, err, stale = b.job:try_take()
    if body == nil and err == nil then return end
    b.job = nil
    inflight = inflight - 1
    if b.phase == "cache" then
        if body then
            stats.cache_hits = stats.cache_hits + 1
            b.err, b.stale_age = nil, nil
            b.fetched_at = asked_at((store(b, body)))
        else
            -- Not on disk, or older than the data's hour: ask the network.
            b.phase = "net"
            if wanted[key] then
                b.queued = true
                table.insert(queue, 1, key)
            end
        end
        return
    end
    if body then
        local _, perr = store(b, body)
        b.err = perr
        if stale then
            stats.failures = stats.failures + 1
            b.err, b.stale_age, b.retry_at = stale.err, stale.age, os.time() + RETRY_SECS
            b.fetched_at = os.time() - stale.age
        else
            b.fetched_at, b.stale_age = os.time(), nil
        end
    else
        stats.failures = stats.failures + 1
        stats.last_error = err
        b.err, b.retry_at = err, os.time() + RETRY_SECS
    end
end

-- Ask for whatever the layout needs that is missing or past its hour.
local function refresh_wanted()
    local t = os.time()
    for key in pairs(wanted) do
        local b = blocks[key]
        local expired = b.fetched_at and t - b.fetched_at >= ttl()
        local missing = not b.fetched_at
        if (expired or missing) and (not b.retry_at or t >= b.retry_at) then
            want(key, b)
        end
    end
    pump()
end

------------------------------------------------------------
-- Layout and marks
------------------------------------------------------------

local function mark_alt(frame)
    if frame:camera().mode ~= "3d" then return 0 end
    local mpc = frame:meters_per_cell() or 1000
    return math.max(300, math.min(mpc * 6, 30000))
end

local function relayout(frame)
    layout = lattice.layout(frame, mark_alt(frame), look.DENSITY[settings.look])
    wanted = {}
    if not layout then return end
    layout.alt = mark_alt(frame)
    layout.heading = frame:camera().heading
    layout.mpc = frame:meters_per_cell()
    layout.lat0 = frame:camera().lat
    local step, k = layout.step, settings.stride
    -- The blocks holding a point, or with a stride the four asked-for
    -- points round it.
    local function need(i, j)
        local i0, j0 = i // k * k, j // k * k
        local corners = k > 1 and { { i0, j0 }, { i0 + k, j0 }, { i0, j0 + k }, { i0 + k, j0 + k } }
            or { { i, j } }
        for _, c in ipairs(corners) do
            local bi, bj, key = lattice.block_of(layout.level, c[1], c[2], k)
            if not blocks[key] then
                local pts = lattice.block_points(step, bi, bj, k)
                blocks[key] = { url = api.lattice_url(pts, at, settings.endpoint or nil),
                                points = pts, level = layout.level }
            end
            wanted[key] = true
        end
    end
    for _, p in ipairs(layout.points) do
        need(p.i, p.j)
        -- The rain field and the trails reach each point's east and
        -- north neighbours.
        if settings.look == "rain" or settings.look == "flow" then
            need(p.i + 1, p.j); need(p.i, p.j + 1); need(p.i + 1, p.j + 1)
        end
    end
    refresh_wanted()
    marks_dirty = true
end

-- The cells the map's names are written in, so the rain field leaves
-- them clear.
local function label_cells(frame)
    local cells = {}
    for _, l in ipairs(frame:labels()) do
        for c = l.col - 1, l.col + fmt.width(l.text) do
            cells[l.row * 4096 + c] = true
        end
    end
    return function(lon, lat)
        local col, row = frame:project(lon, lat, { alt = layout.alt })
        return not col or not cells[row * 4096 + col]
    end
end

local function build_marks(frame)
    marks_dirty = false
    if not layout or not overlay then return end
    local level = layout.level
    local list = look.marks(settings.look, layout.points, function(p) return value_at(level, p.i, p.j) end, {
        heading = layout.heading, alt = layout.alt, step = layout.step, lat_step = layout.step / 2,
        mpc = layout.mpc, lat0 = layout.lat0,
        lookup = function(i, j) return value_at(level, i, j) end,
        keep = (settings.look == "rain" or settings.look:match("^glyph")) and label_cells(frame) or nil,
    })
    if point and w then
        list[#list + 1] = { lon = point.lon, lat = point.lat, alt = layout.alt, glyph = "◎", color = "accent_alt" }
    end
    if marks then marks:set(list) else marks = ttymap.map.add_marks(list) end
    lines = settings.look == "arrows" and look.arrow_lines(layout.points,
        function(p) return value_at(level, p.i, p.j) end,
        { step = layout.step, alt = layout.alt, width = layout.mpc and layout.mpc * 0.5 }) or {}
    line_opts.alt = layout.alt
end

------------------------------------------------------------
-- Status and legend
------------------------------------------------------------

local function ago(secs)
    if secs < 90 then return secs .. " s" end
    if secs < 5400 then return math.floor(secs / 60 + 0.5) .. " min" end
    return math.floor(secs / 3600 + 0.5) .. " h"
end

local function status()
    local loading, failing, oldest, err = 0, false, nil, nil
    for key in pairs(wanted) do
        local b = blocks[key]
        if not b.fetched_at then
            if b.err then failing, err = true, err or b.err else loading = loading + 1 end
        end
        if b.stale_age or (b.err and b.fetched_at) then
            failing, err = true, err or b.err
            local age = os.time() - b.fetched_at
            oldest = math.max(oldest or 0, age)
        end
    end
    if failing then
        local why = (err and err:match("refused")) and "refused" or "no answer"
        return oldest and ("weather: %s, data %s old"):format(why, ago(oldest))
            or ("weather: %s"):format(why)
    end
    if loading > 0 then return "weather: loading" end
    return nil
end

local function draw_legend(frame)
    local h = frame:area_height()
    local row = h - 2
    local col = 0
    local when = at and os.date("%Y-%m-%d %H:%M ", now_t()) or ""
    if when ~= "" then
        frame:text_at(col, row, when, "muted")
        col = col + fmt.width(when)
    end
    if settings.legend then
        for _, r in ipairs(look.legend(settings.look)) do
            frame:text_at(col, row, r[1], r[2])
            col = col + fmt.width(r[1])
        end
    end
    local s = status()
    if s then frame:text_at(col, row, "  " .. s, "muted") end
end

------------------------------------------------------------
-- The chosen point
------------------------------------------------------------

local function point_lines()
    return panel.lines(point)
end

local function point_fetch(phase)
    local url = api.point_url(point.lon, point.lat, 13, at, settings.endpoint or nil)
    point.phase = phase
    if phase == "net" then
        stats.requests = stats.requests + 1
        stats.locations = stats.locations + 1
        point.job = ttymap.http.fetch_cached(url, ttl())
    else
        point.job = ttymap.http.fetch_cached(url, ttl(), { cache_only = true })
    end
end

local function drain_point()
    if not point or not point.job then return end
    local body, err, stale = point.job:try_take()
    if body == nil and err == nil then return end
    point.job = nil
    if point.phase == "cache" and not body then return point_fetch("net") end
    if body then
        local list, perr = api.parse(body)
        point.series = list and list[1]
        point.status = perr and ("weather: " .. perr)
            or stale and ("no answer, data %s old"):format(ago(stale.age)) or nil
        if stale then stats.failures = stats.failures + 1 end
        if point.phase == "cache" then stats.cache_hits = stats.cache_hits + 1 end
    else
        stats.failures = stats.failures + 1
        point.status = "No answer from Open-Meteo (" .. tostring(err) .. ")"
    end
end

local ensure_tick

local function close_point()
    if w then w:close(); w = nil end
    if point and point.job then point.job:cancel() end
    point = nil
    if credit and not overlay then credit:remove(); credit = nil end
    marks_dirty = true
    ensure_tick()
end

local function open_point(lon, lat)
    lon, lat = api.snap(lon, lat)
    if point and point.job then point.job:cancel() end
    point = { lon = lon, lat = lat, at = at, want_name = true }
    point_fetch("cache")
    if not w then
        w = ttymap.window.open({
            name = "weather",
            place = "right",
            keys = { { key = "q / Esc", label = "close" } },
            render = point_lines,
            handle_key = function(key)
                if window.is_close_key(key) then close_point(); return nil end
                return { ignore = true }
            end,
        })
    end
    marks_dirty = true
    ensure_tick()
end

------------------------------------------------------------
-- The tick
------------------------------------------------------------

local function cam_key(frame)
    local c = frame:camera()
    return ("%.5f|%.5f|%.3f|%.1f|%.1f|%s|%d|%d"):format(c.lon, c.lat, c.zoom, c.heading, c.pitch, c.mode,
        frame:area_width(), frame:area_height())
end

local function on_tick(frame)
    for key, b in pairs(blocks) do
        if b.job then drain_block(key, b) end
    end
    pump()
    drain_point()
    if point and point.want_name then
        point.name = frame:place(point.lon, point.lat)
        point.want_name = false
    end
    local lon, lat = frame:cursor()
    cursor = lon and { lon = lon, lat = lat } or nil
    if not overlay then return end

    local k = cam_key(frame)
    local t = ttymap.now()
    if k ~= last_cam then
        last_cam, moved_at, dirty = k, t, true
    end
    if dirty and t - moved_at >= settings.settle_secs then
        dirty = false
        relayout(frame)
    end
    if os.time() - last_check >= CHECK_SECS then
        last_check = os.time()
        refresh_wanted()
        marks_dirty = true
    end
    if marks_dirty then build_marks(frame) end
    for n = 1, #lines do
        local l = lines[n]
        frame:polyline(l[1], l[2], line_opts)
    end
    if settings.look == "flow" and layout then
        local dt = flow_at and t - flow_at or 0
        flow_at = t
        local trails = flow.step(flow_state, frame, dt, wind_at)
        for n = 1, #trails do
            frame:polyline(trails[n][1], trails[n][2])
        end
    end
    if frame:show_ui() then draw_legend(frame) end
end

ensure_tick = function()
    local need = overlay or point ~= nil
    if need and not tick then
        tick = ttymap.on_tick(on_tick)
    elseif not need and tick then
        tick:remove()
        tick = nil
    end
end

local function set_overlay(on)
    if on == overlay then return end
    overlay = on
    if on then
        credit = credit or attribution.add(CREDIT)
        last_cam, dirty = nil, true
    else
        if marks then marks:remove(); marks = nil end
        lines = {}
        if credit and not point then credit:remove(); credit = nil end
        wanted, queue, layout = {}, {}, nil
        for _, b in pairs(blocks) do
            if b.job then b.job:cancel(); b.job = nil end
            b.queued = false
        end
        inflight = 0
    end
    ensure_tick()
end

local function choose_point()
    local c = cursor
    if not c then
        local cam = ttymap.map.camera()
        c = { lon = cam.lon, lat = cam.lat }
    end
    credit = credit or attribution.add(CREDIT)
    open_point(c.lon, c.lat)
end

local function next_look()
    local n = 1
    for i, name in ipairs(look.NAMES) do if name == settings.look then n = i end end
    settings.look = look.NAMES[n % #look.NAMES + 1]
    dirty, last_cam = true, nil
    ttymap.notify("weather: " .. settings.look)
end

local M = {}

-- What the plugin counted, for `ttymap ctl call weather_stats`.
function M.stats()
    local out = {}
    for k, v in pairs(stats) do out[k] = v end
    out.uptime = os.time() - stats.started
    local n = 0
    for _ in pairs(wanted) do n = n + 1 end
    out.blocks_wanted = n
    out.points_shown = layout and #layout.points or 0
    out.step = layout and layout.step or nil
    out.on = overlay
    return out
end

function M.setup(opts)
    settings = options.merge(DEFAULTS, opts)
    at = parse_at(settings.at or nil)
    local known = false
    for _, name in ipairs(look.NAMES) do if name == settings.look then known = true end end
    if not known then error("weather: look must be one of " .. table.concat(look.NAMES, ", "), 2) end

    ttymap.register_palette_command({
        id = "weather", label = "Toggle weather",
        invoke = function() set_overlay(not overlay) end,
    })
    ttymap.register_palette_command({
        id = "weather_point", label = "Weather at the point (mouse, else center)",
        invoke = choose_point,
    })
    ttymap.register_palette_command({
        id = "weather_look", label = "Weather: next look",
        invoke = next_look,
    })
    ttymap.ctl.handle("weather", {
        doc = "The weather overlay: turn it on or off, pick a look or a point, and read what it asked",
        params = { on = "boolean?", look = '"arrows"|"numbers"|"rain"|"glyph"|"glyph-speed"|"glyph-fade"|"flow"?',
                   stride = "number?", lon = "number?", lat = "number?", close = "boolean?" },
    }, function(p, reply)
        if p.look then settings.look = p.look; dirty, last_cam = true, nil end
        if p.stride then settings.stride = math.max(1, math.floor(p.stride)); dirty, last_cam = true, nil end
        if p.on ~= nil then set_overlay(p.on) end
        if p.lon and p.lat then
            credit = credit or attribution.add(CREDIT)
            open_point(p.lon, p.lat)
        end
        if p.close then close_point() end
        reply(M.stats())
    end)
end

return M
