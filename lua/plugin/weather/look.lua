-- How the wind is shown: the colours of its speed, and the "glyph-speed"
-- marks, an arrow with the speed beside it. Pure.

local M = {}

-- The looks, the first the default: arrows with their speed, and the
-- wind as moving trails (`flow.lua`).
M.NAMES = { "glyph-speed", "flow" }

local ARROWS = { "↑", "↗", "→", "↘", "↓", "↙", "←", "↖" }

-- Points of the lattice: about this many columns apart, and no closer
-- than these on screen (3D's far ground). Both looks share it, so
-- switching asks for nothing new.
M.DENSITY = { cols = 14, min_dc = 9, min_dr = 3 }

-- Wind in m/s, calm to violent, for each style: light colours on the
-- dark map, deeper ones on the bright map's white.
M.WIND = {
    dark = {
        { 0, "#b4c2d6" },
        { 3, "#5fd6c4" },
        { 6, "#8fd05a" },
        { 10, "#e8cf4a" },
        { 15, "#f2903c" },
        { 20, "#e8473e" },
        { 28, "#d45be8" },
    },
    bright = {
        { 0, "#5c6b80" },
        { 3, "#0d8f83" },
        { 6, "#3f8a1c" },
        { 10, "#a87c00" },
        { 15, "#cc5a00" },
        { 20, "#cc1f1f" },
        { 28, "#9c1fb0" },
    },
}
-- The map's own ground, for the trails' faded tails.
M.GROUND = { dark = "#141a2a", bright = "#ffffff" }

--- The style the map is drawn in: "dark" or "bright".
function M.style()
    local s = ttymap.opt and ttymap.opt.render and ttymap.opt.render.style
    return s == "bright" and "bright" or "dark"
end

--- The colour of `speed` m/s in `style`.
function M.color(speed, style)
    local scale = M.WIND[style] or M.WIND.dark
    local c = scale[1][2]
    for _, s in ipairs(scale) do
        if speed >= s[1] then c = s[2] end
    end
    return c
end

--- The arrow for wind from `from` degrees on a map whose top faces
--- `heading`: it points where the wind goes.
function M.arrow(from, heading)
    local to = (from + 180 - (heading or 0)) % 360
    return ARROWS[math.floor(to / 45 + 0.5) % 8 + 1]
end

local DEG = 2 * math.pi * 6378137 / 360

--- One label per point: the arrow and the speed in m/s, coloured by the
--- speed. On the flat map a label clears its cells, so a space each
--- side frames it, the arrow on its point. `keep(lon, lat, first, width)`,
--- if given, says whether the `width` cells from `first` cells right of
--- the point are free of the map's names.
function M.marks(points, values, opts)
    local out = {}
    local flat = not (opts.alt and opts.alt > 0)
    for _, p in ipairs(points) do
        local v = values(p)
        if v and v.speed and v.dir then
            local text = M.arrow(v.dir, opts.heading) .. math.floor(v.speed + 0.5)
            local color = M.color(v.speed, opts.style)
            if flat then
                -- A label starts one cell right of its point: two cells
                -- back puts the arrow on it, after the space.
                local line = " " .. text .. " "
                if not opts.keep or opts.keep(p.lon, p.lat, -1, utf8.len(line)) then
                    -- Web Mercator: a cell spans the same longitude across the map.
                    local cell = opts.mpc / (DEG * math.max(math.cos(math.rad(opts.lat0 or p.lat)), 0.05))
                    out[#out + 1] = { lon = p.lon - 2 * cell, lat = p.lat, label = line, color = color }
                end
            elseif not opts.keep or opts.keep(p.lon, p.lat, 1, utf8.len(text)) then
                out[#out + 1] = { lon = p.lon, lat = p.lat, alt = opts.alt, label = text, color = color }
            end
        end
    end
    return out
end

--- The legend: { text, color } runs.
function M.legend(style)
    local runs = { { "wind m/s", "muted" } }
    for _, e in ipairs(M.WIND[style] or M.WIND.dark) do
        runs[#runs + 1] = { (" ■%d"):format(e[1]), e[2] }
    end
    return runs
end

return M
