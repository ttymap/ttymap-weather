-- The looks: what marks a lattice of values becomes. Pure.
--
-- Each look takes the points shown, `values(p)` (that point's weather
-- now, or nil), the map's heading and the height marks stand at, and
-- returns marks for `ttymap.map.add_marks`.

local M = {}

M.NAMES = { "arrows", "numbers", "rain" }

local ARROWS = { "↑", "↗", "→", "↘", "↓", "↙", "←", "↖" }
local STRONG = { "⇑", "⇗", "⇒", "⇘", "⇓", "⇙", "⇐", "⇖" }

-- Wind in m/s: calm grey-blue to violent magenta.
M.WIND = {
    { 0, "#b4c2d6" }, { 3, "#5fd6c4" }, { 6, "#8fd05a" }, { 10, "#e8cf4a" },
    { 15, "#f2903c" }, { 20, "#e8473e" }, { 28, "#d45be8" },
}
-- Air temperature in °C.
M.TEMP = {
    { -99, "#b4a7ff" }, { -10, "#8fa8ff" }, { 0, "#6fc8ef" }, { 10, "#7fdca0" },
    { 18, "#d6e070" }, { 24, "#f4b860" }, { 28, "#f2804a" }, { 33, "#ee4f5f" },
}
-- Rain in mm in the hour.
M.RAIN = {
    { 0.1, "#8fb4e0" }, { 1, "#4fb0ff" }, { 4, "#46e0f0" }, { 10, "#c08cff" }, { 20, "#ff6fd8" },
}
M.SNOW = "#e8eef8"

function M.color(scale, v)
    local c = scale[1][2]
    for _, s in ipairs(scale) do
        if v >= s[1] then c = s[2] end
    end
    return c
end

--- The arrow for wind from `from` degrees, on a map whose top faces
--- `heading`: it points where the wind goes.
function M.arrow(from, heading, strong)
    local to = (from + 180 - (heading or 0)) % 360
    local n = math.floor(to / 45 + 0.5) % 8 + 1
    return (strong and STRONG or ARROWS)[n]
end

local function temp_text(t) return ("%d°"):format(math.floor(t + 0.5)) end

local function rain_text(r)
    if r >= 10 then return ("%dmm"):format(math.floor(r + 0.5)) end
    return ("%.1fmm"):format(r)
end

-- Temperatures as coloured numbers beside a small grey arrow, and the
-- hour's rain under them where it rains.
local function numbers(points, values, heading, alt, lat_step)
    local out = {}
    for _, p in ipairs(points) do
        local v = values(p)
        if v and v.temp then
            out[#out + 1] = {
                lon = p.lon, lat = p.lat, alt = alt,
                glyph = v.dir and M.arrow(v.dir, heading, false) or "·",
                color = v.speed and M.color(M.WIND, v.speed) or "muted",
            }
            local rains = v.precip and v.precip >= 0.1
            -- In 3D a line below falls on the same row far off: one label.
            local joined = rains and alt and alt > 0
            out[#out + 1] = {
                lon = p.lon, lat = p.lat, alt = alt,
                label = temp_text(v.temp) .. (joined and (" " .. rain_text(v.precip)) or ""),
                color = M.color(M.TEMP, v.temp),
            }
            if rains and not joined then
                out[#out + 1] = {
                    lon = p.lon, lat = p.lat - lat_step * 0.18, alt = alt,
                    label = rain_text(v.precip),
                    color = v.snow and M.SNOW or M.color(M.RAIN, v.precip),
                }
            end
        end
    end
    return out
end

local DOTS = { { 0.1, "░" }, { 1, "▒" }, { 4, "▓" }, { 10, "█" } }

local function dot(r)
    local g
    for _, d in ipairs(DOTS) do
        if r >= d[1] then g = d[2] end
    end
    return g
end

-- Rain as a field of shades between the lattice points, the hour's rain
-- found by bilinear interpolation, under small grey wind arrows.
local function rain(points, values, heading, alt, lat_step, step, lookup, keep)
    local out = {}
    local SX, SY = 6, 3
    for _, p in ipairs(points) do
        -- The square from this point to its east and north neighbours.
        local a = lookup(p.i, p.j)
        local b = lookup(p.i + 1, p.j)
        local c = lookup(p.i, p.j + 1)
        local d = lookup(p.i + 1, p.j + 1)
        for y = 0, SY - 1 do
            for x = 0, SX - 1 do
                local fx, fy = (x + 0.5) / SX, (y + 0.5) / SY
                local r, wsum, snow = 0, 0, 0
                for _, q in ipairs({ { a, (1 - fx) * (1 - fy) }, { b, fx * (1 - fy) },
                                     { c, (1 - fx) * fy }, { d, fx * fy } }) do
                    local v = q[1]
                    if v and v.precip then
                        r = r + v.precip * q[2]
                        wsum = wsum + q[2]
                        if v.snow then snow = snow + q[2] end
                    end
                end
                if wsum > 0.5 then
                    r = r / wsum
                    local g = dot(r)
                    local lon, lat = p.lon + fx * step, p.lat + fy * lat_step
                    if g and (not keep or keep(lon, lat)) then
                        local is_snow = snow / wsum > 0.5
                        out[#out + 1] = {
                            lon = lon, lat = lat, alt = alt,
                            glyph = is_snow and "*" or g,
                            color = is_snow and M.SNOW or M.color(M.RAIN, r),
                        }
                    end
                end
            end
        end
        local v = values(p)
        if v and v.dir then
            out[#out + 1] = {
                lon = p.lon, lat = p.lat, alt = alt,
                glyph = M.arrow(v.dir, heading, v.speed and v.speed >= 15), color = "muted",
            }
        end
    end
    return out
end

-- Ground metres per degree of latitude.
local DEG_M = 2 * math.pi * 6378137 / 360

--- Wind arrows as lines on the ground, for the "arrows" look: each
--- { points, color }, its length growing with the speed up to `step`
--- degrees, its head two barbs, each line doubled `opts.width` metres
--- aside. Lines turn and tilt with the map.
function M.arrow_lines(points, values, opts)
    local out = {}
    local step, alt = opts.step, opts.alt
    local full = step * DEG_M * 0.6
    for _, p in ipairs(points) do
        local v = values(p)
        if v and v.speed and v.dir then
            local len = full * math.min(1, 0.35 + v.speed / 30)
            local to = math.rad((v.dir + 180) % 360)
            local kx = 1 / (DEG_M * math.max(math.cos(math.rad(p.lat)), 0.05))
            local ky = 1 / DEG_M
            local function at(along, side)
                local e = math.sin(to) * along + math.cos(to) * side
                local n = math.cos(to) * along - math.sin(to) * side
                return { p.lon + e * kx, p.lat + n * ky, alt }
            end
            local color = M.color(M.WIND, v.speed)
            local barb = math.min(len * 0.3, full * 0.18)
            -- Drawn twice, a dot apart, so it holds its own over a busy map.
            for _, off in ipairs(opts.width and { 0, opts.width } or { 0 }) do
                local head = at(len / 2, off)
                out[#out + 1] = { { at(-len / 2, off), head }, color }
                out[#out + 1] = { { at(len / 2 - barb, barb * 0.6 + off), head,
                                    at(len / 2 - barb, -barb * 0.6 + off) }, color }
            end
            if alt and alt > 0 then
                -- A stem from the ground, so the arrow stands over its place.
                out[#out + 1] = { { { p.lon, p.lat, 0 }, { p.lon, p.lat, alt } }, "muted" }
            end
            if v.speed >= 15 then
                out[#out + 1] = { { at(len / 2 - barb * 1.8, barb * 0.6), at(len / 2 - barb, 0),
                                    at(len / 2 - barb * 1.8, -barb * 0.6) }, color }
            end
        end
    end
    return out
end

--- Marks for `look`. `lookup(i, j)` is any lattice point's values, shown
--- or not, for the rain field between points; `keep(lon, lat)`, if
--- given, says whether a cell of the field may be drawn.
function M.marks(look, points, values, opts)
    if look == "numbers" then
        return numbers(points, values, opts.heading, opts.alt, opts.lat_step)
    elseif look == "rain" then
        return rain(points, values, opts.heading, opts.alt, opts.lat_step, opts.step, opts.lookup, opts.keep)
    end
    return {}
end

--- The legend of a look: a list of { text, color } runs.
function M.legend(look)
    local runs = {}
    local function scale(title, s, fmt)
        runs[#runs + 1] = { title, "muted" }
        for _, e in ipairs(s) do
            if e[1] > -99 then runs[#runs + 1] = { (" ■%s"):format(fmt(e[1])), e[2] } end
        end
    end
    if look == "numbers" then
        scale("°C", M.TEMP, function(v) return tostring(v) end)
        runs[#runs + 1] = { "  ", "muted" }
        scale("mm/h", M.RAIN, function(v) return tostring(v) end)
    elseif look == "rain" then
        runs[#runs + 1] = { "mm/h", "muted" }
        for _, d in ipairs(DOTS) do
            runs[#runs + 1] = { (" %s%s"):format(d[2], tostring(d[1])), M.color(M.RAIN, d[1]) }
        end
        runs[#runs + 1] = { "  * snow", M.SNOW }
    else
        scale("wind m/s", M.WIND, function(v) return tostring(v) end)
    end
    return runs
end

return M
