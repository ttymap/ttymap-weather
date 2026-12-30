-- The 3D view's sky after the weather under the eye, by
-- `ttymap.map.set_weather`. It asks for one point, by itself while the
-- camera moves, so it rounds the point and spaces its requests.

local api = require("plugin.weather.api")

local M = {}

-- Degrees the point is rounded to, about 10 km.
M.SNAP = 0.1
-- Seconds between two requests, and after one that failed.
M.GAP_SECS, M.RETRY_SECS = 30, 60
-- Metres up from which ttymap shows no weather.
M.TOP_M = 12000

local DEG = 2 * math.pi * 6378137 / 360

local function num(x) return type(x) == "number" and x or nil end

--- What `set_weather` takes for `series` at `t`, or nil where the
--- forecast does not reach.
function M.weather(series, t)
    local times = series.time
    if #times == 0 or t < times[1] or t >= times[#times] + 3600 then return nil end
    local n = api.hour_index(series, t)
    local code = num(series.code[n]) or 0
    local w = { cloud = math.max(0, math.min(1, (num(series.cloud[n]) or 0) / 100)) }
    w.visibility = num(series.visibility[n])
    if code == 45 or code == 48 then w.visibility = math.min(w.visibility or 1000, 1000) end
    if code >= 51 then
        -- The code says it falls; the amount of the hour before may be 0.
        w[api.is_snow(code) and "snow" or "rain"] = math.max(num(series.precip[n]) or 0, 0.2)
        if code >= 95 then w.thunder = true end
    end
    return w
end

--- The ground under the eye of `cam`, `width` metres across at the point
--- it circles, rounded; nil where no weather shows.
function M.under_eye(cam, width)
    if cam.mode ~= "3d" then return nil end
    local lon, lat, high = cam.lon, cam.lat, cam.alt or 0
    if not cam.eye then
        local dist = width / 2 / math.tan(math.rad(cam.fov or 45) / 2)
        local back = dist * math.sin(math.rad(cam.pitch)) / DEG
        high = high + dist * math.cos(math.rad(cam.pitch))
        lat = lat - back * math.cos(math.rad(cam.heading))
        lon = lon - back * math.sin(math.rad(cam.heading)) / math.max(math.cos(math.rad(cam.lat)), 0.05)
    end
    if high >= M.TOP_M or math.abs(lat) > 89.9 then return nil end
    local function snap(x) return math.floor(x / M.SNAP + 0.5) * M.SNAP end
    return snap((lon + 180) % 360 - 180), snap(lat)
end

--- A sky that counts its requests in `stats`. `at` is the past time to
--- show, `ttl` how long an answer is kept.
function M.new(stats, at, ttl, endpoint)
    local have -- { url, series, till }
    local job -- { url, net, handle }
    local missed -- the URL that is not on disk
    local asked_at, retry_at = -math.huge, -math.huge
    local shown, shown_key

    local self = {}

    local function show(w)
        local key = w and ("%s|%s|%s|%s|%s"):format(w.cloud, w.visibility, w.rain or 0, w.snow or 0, w.thunder or false)
        if key == shown_key then return end
        shown_key = key
        if w then
            shown = ttymap.map.set_weather(w)
        elseif shown then
            shown:remove()
            shown = nil
        end
    end

    local function drain()
        local body, err, stale = job.handle:try_take()
        if body == nil and err == nil then return end
        local done, now = job, os.time()
        job = nil
        local list = body and not stale and api.parse(body)
        if list and list[1] then
            missed = nil
            if not done.net then stats.cache_hits = stats.cache_hits + 1 end
            -- A copy from disk was asked for in the hour after its first.
            local first = list[1].time[1]
            local from = (done.net or at or not first) and now or math.min(now, first + 3600)
            have = { url = done.url, series = list[1], till = math.max(from + ttl, now + 60) }
        elseif done.net then
            stats.failures = stats.failures + 1
            stats.last_error = err or (stale and stale.err) or "no hourly data"
            retry_at = now + M.RETRY_SECS
        else
            missed = done.url
        end
    end

    local function ask(url)
        local now = os.time()
        if job or now < retry_at or (have and have.url == url and now < have.till) then return end
        if missed ~= url then
            job = { url = url, handle = ttymap.http.fetch_cached(url, ttl, { cache_only = true }) }
        elseif now - asked_at >= M.GAP_SECS then
            asked_at = now
            stats.requests, stats.locations = stats.requests + 1, stats.locations + 1
            job = { url = url, net = true, handle = ttymap.http.fetch_cached(url, ttl) }
        end
    end

    --- Follow the weather under the eye; `known(lon, lat)` gives the
    --- series of a place asked for already, if any.
    function self.tick(frame, known)
        if job then drain() end
        local lon, lat = M.under_eye(frame:camera(), (frame:meters_per_cell() or 0) * frame:area_width())
        if not lon or ttymap.map.sky() == false then return show(nil) end
        local series = known(lon, lat)
        if not series then
            ask(api.sky_url(lon, lat, at, endpoint))
            series = have and os.time() < have.till and have.series
        end
        show(series and M.weather(series, at or ttymap.clock()) or nil)
    end

    --- Whether it shows any weather.
    function self.shows() return shown ~= nil end

    return self
end

return M
