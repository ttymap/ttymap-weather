-- Open-Meteo's forecast API: the URLs this plugin asks and what it reads
-- from the answers. Pure.
--
-- Open-Meteo counts each location of a request as one call
-- (`X-RateLimit-Cost` of a two-point request is 2.0), so a block of
-- lattice points costs as many calls as it has points.

local M = {}

M.FORECAST = "https://api.open-meteo.com/v1/forecast"
-- The same models' past runs, for a past `at`.
M.HISTORICAL = "https://historical-forecast-api.open-meteo.com/v1/forecast"

-- The lattice needs the wind; the point's window the rest too. Under ten
-- variables count as one call per location.
M.LATTICE_VARS = "wind_speed_10m,wind_direction_10m"
-- The sky needs these too.
M.SKY_VARS = "weather_code,cloud_cover,precipitation,visibility"
M.POINT_VARS = "temperature_2m,precipitation,wind_speed_10m,wind_direction_10m,weather_code,"
    .. "precipitation_probability"

-- The models behind the best match update every hour or more seldom.
M.TTL_SECS = 3600
-- Answers about the past do not change.
M.PAST_TTL_SECS = 30 * 24 * 3600

local function num(x)
    local s = ("%.4f"):format(x):gsub("0+$", ""):gsub("%.$", "")
    if s == "-0" then s = "0" end
    return s
end

local function iso_hour(t) return os.date("!%Y-%m-%dT%H:00", t) end

-- The hours asked for: `before` hours before `at` (or now) to `after` after.
local function span(at, before, after)
    if at then
        local h = at - at % 3600
        return ("&start_hour=%s&end_hour=%s"):format(iso_hour(h - before * 3600), iso_hour(h + after * 3600))
    end
    return ("&past_hours=%d&forecast_hours=%d"):format(math.max(before, 1), after + 1)
end

local function base(endpoint, at) return endpoint or (at and M.HISTORICAL or M.FORECAST) end

--- The URL for a list of points { lon, lat }, with the hours around `at`
--- (unix seconds, nil for now) the lattice shows. With `sky`, what the
--- sky needs too, for no more calls.
function M.lattice_url(points, at, endpoint, sky)
    local lats, lons = {}, {}
    for n, p in ipairs(points) do
        lats[n], lons[n] = num(p.lat), num(p.lon)
    end
    return ("%s?latitude=%s&longitude=%s&hourly=%s&wind_speed_unit=ms&timeformat=unixtime%s"):format(
        base(endpoint, at),
        table.concat(lats, ","),
        table.concat(lons, ","),
        sky and (M.LATTICE_VARS .. "," .. M.SKY_VARS) or M.LATTICE_VARS,
        span(at, 1, 2)
    )
end

--- A point snapped to 0.05° (about 5 km), so a chosen place is not sent
--- more exactly than the models resolve it.
function M.snap(lon, lat)
    local function s(x) return math.floor(x / 0.05 + 0.5) * 0.05 end
    return s(lon), s(lat)
end

--- The URL for one point's next `hours` hours.
function M.point_url(lon, lat, hours, at, endpoint)
    return ("%s?latitude=%s&longitude=%s&hourly=%s&wind_speed_unit=ms&timeformat=unixtime%s"):format(
        base(endpoint, at),
        num(lat),
        num(lon),
        M.POINT_VARS,
        span(at, 0, hours - 1)
    )
end

--- The URL for the weather the sky shows at one point.
function M.sky_url(lon, lat, at, endpoint)
    return ("%s?latitude=%s&longitude=%s&hourly=%s&timeformat=unixtime%s"):format(
        base(endpoint, at),
        num(lat),
        num(lon),
        M.SKY_VARS,
        span(at, 1, 2)
    )
end

--- The answers of a request, one per point in the order asked:
--- { time = {...}, temp = {...}, precip = {...}, prob = {...},
---   speed = {...}, dir = {...}, code = {...}, cloud = {...},
---   visibility = {...} }, or nil and an error.
function M.parse(body)
    local data, err = ttymap.json.parse(body)
    if not data then return nil, err end
    if data.error then return nil, tostring(data.reason or "error") end
    if data.hourly then data = { data } end
    local out = {}
    for n = 1, #data do
        local h = data[n] and data[n].hourly
        if not h or not h.time then return nil, "no hourly data" end
        out[n] = {
            time = h.time,
            temp = h.temperature_2m or {},
            precip = h.precipitation or {},
            prob = h.precipitation_probability or {},
            speed = h.wind_speed_10m or {},
            dir = h.wind_direction_10m or {},
            code = h.weather_code or {},
            cloud = h.cloud_cover or {},
            visibility = h.visibility or {},
        }
    end
    return out
end

--- The index of the hour whose values stand for `t`: the hour that
--- has begun, whose precipitation is that of the hour before it.
function M.hour_index(series, t)
    local best
    for n = 1, #series.time do
        local ht = series.time[n]
        if ht and ht <= t then best = n end
    end
    return best or 1
end

-- WMO weather codes, as Open-Meteo gives them.
local CODES = {
    [0] = "Clear",
    [1] = "Mainly clear",
    [2] = "Partly cloudy",
    [3] = "Overcast",
    [45] = "Fog",
    [48] = "Rime fog",
    [51] = "Light drizzle",
    [53] = "Drizzle",
    [55] = "Dense drizzle",
    [56] = "Freezing drizzle",
    [57] = "Freezing drizzle",
    [61] = "Light rain",
    [63] = "Rain",
    [65] = "Heavy rain",
    [66] = "Freezing rain",
    [67] = "Freezing rain",
    [71] = "Light snow",
    [73] = "Snow",
    [75] = "Heavy snow",
    [77] = "Snow grains",
    [80] = "Light showers",
    [81] = "Showers",
    [82] = "Violent showers",
    [85] = "Snow showers",
    [86] = "Heavy snow showers",
    [95] = "Thunderstorm",
    [96] = "Thunderstorm, hail",
    [97] = "Heavy thunderstorm",
    [99] = "Thunderstorm, hail",
}

function M.describe(code) return CODES[code] or (code and ("code " .. code) or "?") end

--- Whether a weather code falls as snow.
function M.is_snow(code) return code ~= nil and ((code >= 71 and code <= 77) or code == 85 or code == 86) end

return M
