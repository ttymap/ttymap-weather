-- The "flow" look: short trails that drift with the wind, as lines on
-- the ground. Each lives a second or two, then starts again somewhere
-- else on screen, so the trails stay evenly spread.

local look = require("plugin.weather.look")

local M = {}

-- One trail per this many cells of the map area.
M.CELLS_PER_TRAIL = 80
-- Seconds a trail lives, between these.
M.LIFE_MIN, M.LIFE_MAX = 1.0, 2.4
-- Screen cells a second for each m/s of wind, at the camera's pivot.
M.PACE = 0.9
-- Positions a trail keeps: its length.
M.TAIL = 10
-- Seconds between the positions it keeps.
M.EVERY = 1 / 12
-- No trail is drawn below this many m/s, so a calm leaves the map be.
M.CALM = 3
-- Seconds between steps in 3D, where each step redraws the whole picture.
-- Between them the same lines are drawn, so the map is not redrawn.
M.STEP_3D = 1 / 30
-- Leeway for ticks that come a little early: two 60 Hz ticks are one step.
local EARLY = 1 / 120

local DEG = 2 * math.pi * 6378137 / 360

local function mix(hex, toward, f)
    local function ch(h, n) return tonumber(h:sub(n, n + 1), 16) end
    local out = "#"
    for _, n in ipairs({ 2, 4, 6 }) do
        out = out .. ("%02x"):format(math.floor(ch(hex, n) * (1 - f) + ch(toward, n) * f + 0.5))
    end
    return out
end

-- Wind colours per style, and the same faded toward the map's ground
-- for the tails.
local HEADS, TAILS = {}, {}
for style, scale in pairs(look.WIND) do
    HEADS[style], TAILS[style] = {}, {}
    for n, s in ipairs(scale) do
        HEADS[style][n] = s[2]
        TAILS[style][n] = mix(s[2], look.GROUND[style], 0.35)
    end
end

local function band(speed)
    local b = 1
    for n, s in ipairs(look.WIND.dark) do
        if speed >= s[1] then b = n end
    end
    return b
end

function M.new() return { trails = {}, lines = {} } end

local function spawn(frame)
    local w, h = frame:area_width(), frame:area_height()
    for _ = 1, 8 do
        local lon, lat = frame:unproject(math.random(0, w - 1), math.random(0, h - 3))
        if lon then
            return {
                pts = { { lon, lat } },
                age = 0,
                life = M.LIFE_MIN + math.random() * (M.LIFE_MAX - M.LIFE_MIN),
                since = 0,
                lon = lon,
                lat = lat,
            }
        end
    end
end

--- Move every trail by `dt` seconds of `wind(lon, lat)` (→ east, north
--- m/s toward, or nil) and return the lines to draw, in `style`'s
--- colours: { points, color }.
function M.step(state, frame, dt, wind, style)
    local heads, tails = HEADS[style] or HEADS.dark, TAILS[style] or TAILS.dark
    local w, h = frame:area_width(), frame:area_height()
    local want = math.floor(w * h / M.CELLS_PER_TRAIL)
    local mpc = frame:meters_per_cell() or 1000
    dt = math.min(dt, 0.1)
    local trails = state.trails
    while #trails < want do
        local t = spawn(frame)
        if not t then break end
        trails[#trails + 1] = t
    end
    while #trails > want do
        trails[#trails] = nil
    end
    local out = {}
    for n = 1, #trails do
        local t = trails[n]
        t.age = t.age + dt
        local e, no = wind(t.lon, t.lat)
        local col = e and frame:project(t.lon, t.lat)
        if t.age > t.life or not col then
            local fresh = spawn(frame)
            if fresh then
                trails[n] = fresh
            else
                t.age = 0
            end
        else
            local k = M.PACE * mpc * dt
            local coslat = math.max(math.cos(math.rad(t.lat)), 0.05)
            t.lon = t.lon + e * k / (DEG * coslat)
            t.lat = t.lat + no * k / DEG
            t.speed = math.sqrt(e * e + no * no)
            t.since = t.since + dt
            if t.since >= M.EVERY then
                t.since = 0
                table.insert(t.pts, 1, { t.lon, t.lat })
                if #t.pts > M.TAIL then t.pts[#t.pts] = nil end
            end
            local pts = t.pts
            if #pts >= 2 and t.speed >= M.CALM then
                local b = band(t.speed)
                local head = { { t.lon, t.lat } }
                local half = math.max(2, #pts // 2)
                for m = 1, half do
                    head[#head + 1] = pts[m]
                end
                out[#out + 1] = { head, heads[b] }
                if #pts > half then
                    local tail = {}
                    for m = half, #pts do
                        tail[#tail + 1] = pts[m]
                    end
                    out[#out + 1] = { tail, tails[b] }
                end
            end
        end
    end
    return out
end

--- The lines to draw at `t` (seconds): a step by the time since the last
--- one, at every call on the flat map, in 3D only once `STEP_3D` has
--- passed and otherwise the very same lines as before.
function M.tick(state, frame, t, three_d, wind, style)
    if state.at and three_d and t - state.at < M.STEP_3D - EARLY then return state.lines end
    local dt = state.at and t - state.at or 0
    state.at = t
    state.lines = M.step(state, frame, dt, wind, style)
    return state.lines
end

return M
