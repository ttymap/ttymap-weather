-- The window for a chosen point: the weather there now and the next
-- hours. Pure: it turns a series into window lines.

local api = require("plugin.weather.api")
local look = require("plugin.weather.look")

local M = {}

local BARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local function bar(r)
    if not r or r < 0.1 then return " " end
    local n = math.min(#BARS, 1 + math.floor(math.log(r * 10, 2)))
    return BARS[math.max(1, n)]
end

-- Window lines take style names, not colors: strong wind and rain stand
-- out, the rest is body text.
local function wind_style(s) return s and s >= 15 and "accent_alt" or "body" end
local function rain_style(r) return r and r >= 0.1 and "link" or "muted" end

local function fmt_temp(t) return t and ("%3d°"):format(math.floor(t + 0.5)) or "   ?" end

local function fmt_wind(s, d)
    if not s then return "      ?" end
    return ("%s %2d m/s"):format(d and look.arrow(d, 0, s >= 15) or " ", math.floor(s + 0.5))
end

local function fmt_rain(r)
    if not r then return "     ?" end
    if r < 0.05 then return "    - " end
    return ("%4.1fmm"):format(r)
end

--- Window lines for a point. `p` is { name, lon, lat, series, at,
--- status }; `series` may be nil while it loads.
function M.lines(p)
    local lines = {}
    local function line(...) lines[#lines + 1] = { ... } end
    local where = ("%.2f°%s %.2f°%s"):format(
        math.abs(p.lat),
        p.lat >= 0 and "N" or "S",
        math.abs(p.lon),
        p.lon >= 0 and "E" or "W"
    )
    line({ text = p.name or where, style = "accent" })
    if p.name then line({ text = where, style = "muted" }) end
    local s = p.series
    if not s then
        line({ text = p.status or "Loading…", style = "muted" })
        return lines
    end
    local t = p.at or os.time()
    local i = api.hour_index(s, t)
    local temp, rain, speed, dir, code = s.temp[i], s.precip[i], s.speed[i], s.dir[i], s.code[i]
    line({ text = "" })
    line(
        { text = os.date(p.at and "%Y-%m-%d %H:%M" or "Now %H:%M", s.time[i]) .. "  ", style = "muted" },
        { text = api.describe(code), style = "body" }
    )
    line(
        { text = fmt_temp(temp), style = "body" },
        { text = "  " .. fmt_wind(speed, dir), style = wind_style(speed) },
        { text = "  " .. fmt_rain(rain), style = rain_style(rain) }
    )
    line({ text = "" })
    line({ text = "        °C    rain  prob  wind", style = "muted" })
    for n = i + 1, #s.time do
        local r = s.precip[n]
        local prob = s.prob[n]
        line(
            { text = os.date("%H:%M", s.time[n]) .. " ", style = "muted" },
            { text = fmt_temp(s.temp[n]), style = "body" },
            { text = " " .. fmt_rain(r), style = rain_style(r) },
            { text = bar(r), style = rain_style(r) },
            { text = prob and ("%4d%%"):format(prob) or "    ?", style = "muted" },
            { text = "  " .. fmt_wind(s.speed[n], s.dir[n]), style = wind_style(s.speed[n]) }
        )
    end
    if p.status then line({ text = p.status, style = "muted" }) end
    return lines
end

return M
