-- The weather plugin in a stand-in app, with saved Open-Meteo answers.
-- TTYMAP=<ttymap checkout> lua test/run.lua

TTYMAP = os.getenv("TTYMAP")
local here = (debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./")
local failed = 0

local BLOCK = nil
local POINT = nil

local function fresh(opts, disk)
    for k in pairs(package.loaded) do
        if k:match("^plugin%.") or k:match("^ttymap") then package.loaded[k] = nil end
    end
    local S = dofile(here .. "stub.lua")
    BLOCK = BLOCK or S.read("test/fixtures/block-kanto.json")
    POINT = POINT or S.read("test/fixtures/point-kanto.json")
    S.answers = {
        { "precipitation_probability", POINT },
        { "api.open-meteo.com", BLOCK },
    }
    if disk then S.disk = disk end
    S.weather = require("plugin.weather")
    S.weather.setup(opts or {})
    return S
end

local function test(name, fn)
    local ok, err = pcall(fn, fresh())
    print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or "\n     " .. tostring(err)))
    if not ok then failed = failed + 1 end
end

local ARROW_TO = { ["↑"] = 0, ["↗"] = 45, ["→"] = 90, ["↘"] = 135, ["↓"] = 180, ["↙"] = 225, ["←"] = 270, ["↖"] = 315 }

-- The arrow of a label and its speed: "↙", 12 for " ↙12 ".
local function arrow_of(label)
    local a, n = (label or ""):match("^ ?([^%d ]+)(%d+) ?$")
    if a and ARROW_TO[a] then return a, tonumber(n) end
end

local function count(t, pred)
    local n = 0
    for _, v in ipairs(t) do if pred(v) then n = n + 1 end end
    return n
end

test("off, it registers no tick and asks nothing", function(S)
    assert(S.ticking() == 0)
    S.ticks_for(5)
    assert(#S.requests == 0)
end)

test("on, it asks only once the map has been still", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(0.3)
    assert(#S.requests == 0, "asked while settling")
    S.ticks_for(1)
    assert(#S.requests > 0, "nothing asked")
    local st = S.weather.stats()
    assert(st.locations == 9 * st.requests, "a block is nine locations: " .. st.locations .. "/" .. st.requests)
end)

test("a pan that keeps to the same blocks asks nothing new", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local n = #S.requests
    S.cam.lon = S.cam.lon + 0.02
    S.ticks_for(2)
    assert(#S.requests == n, "pan asked " .. (#S.requests - n))
end)

test("panning asks nothing until the map stops", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local n = #S.requests
    for _ = 1, 30 do
        S.cam.lon = S.cam.lon + 0.2
        S.ticks_for(0.2)
    end
    assert(#S.requests == n, "asked mid-pan")
    S.ticks_for(1)
    assert(#S.requests > n, "nothing asked after the pan")
end)

test("the next start answers from disk, an hour later from the network", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local disk, wall = S.disk, S.wall
    local S2 = fresh({}, disk)
    S2.wall = wall + 600
    S2.commands["Toggle weather"]()
    S2.ticks_for(2)
    assert(#S2.requests == 0, "asked again within the hour")
    assert(S2.weather.stats().cache_hits > 0)
    S2.wall = wall + 3700
    S2.ticks_for(61)
    assert(#S2.requests > 0, "not asked after the hour")
end)

test("glyph-speed shows each point's arrow and speed, coloured by the speed", function(S)
    local look = require("plugin.weather.look")
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local m = S.all_marks()
    assert(count(m, function(x) return arrow_of(x.label) end) > 10, "no arrows")
    for _, x in ipairs(m) do
        local speed = tonumber(x.label:match("%d+"))
        assert(x.color == look.color(speed, "dark") or x.color == look.color(speed - 0.5, "dark")
            or x.color == look.color(speed + 0.49, "dark"), x.label .. " " .. x.color)
    end
    assert(S.polylines == 0, "lines drawn")
    assert(not S.animating(), "asked for frames while still")
end)

test("the bright style colours the speeds deeper", function(S)
    ttymap.opt.render.style = "bright"
    local look = require("plugin.weather.look")
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local bright = {}
    for _, e in ipairs(look.WIND.bright) do bright[e[2]] = true end
    local m = S.all_marks()
    assert(#m > 0 and count(m, function(x) return bright[x.color] end) == #m, "a dark-style colour")
end)

test("W switches to trails that ask for every frame, and back", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local n = #S.requests
    S.keys.W()
    S.ticks_for(2)
    assert(S.animating(), "trails without frames")
    assert(#S.lines > 50, "few trails: " .. #S.lines)
    for _, l in ipairs(S.lines) do assert(l.opts and l.opts.halo == false, "a trail with a halo") end
    assert(#S.all_marks() == 0, "arrows under the trails")
    assert(#S.requests == n, "switching asked " .. (#S.requests - n))
    S.keys.W()
    S.ticks_for(2)
    assert(not S.animating() and #S.lines == 0, "trails left")
    assert(#S.all_marks() > 10, "no arrows back")
end)

test("W turns the weather on, and off stops the frames", function(S)
    S.keys.W()
    S.ticks_for(2)
    assert(S.animating())
    S.commands["Toggle weather"]()
    assert(S.ticking() == 0 and not S.animating())
end)

test("trails move the way the arrows point", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local arrows = {}
    for _, x in ipairs(S.all_marks()) do
        local a, speed = arrow_of(x.label)
        if speed >= 3 then arrows[#arrows + 1] = { x.lon, x.lat, ARROW_TO[a] } end
    end
    S.keys.W()
    S.ticks_for(2)
    local agree, total = 0, 0
    for _, l in ipairs(S.lines) do
        local h, t = l.pts[1], l.pts[#l.pts]
        local dx, dy = (h[1] - t[1]) * math.cos(math.rad(h[2])), h[2] - t[2]
        if dx * dx + dy * dy > 1e-8 then
            local best, bd = nil, math.huge
            for _, a in ipairs(arrows) do
                local d = (a[1] - h[1]) ^ 2 + (a[2] - h[2]) ^ 2
                if d < bd then best, bd = a, d end
            end
            if best then
                total = total + 1
                local diff = math.abs((math.deg(math.atan(dx, dy)) - best[3] + 540) % 360 - 180)
                if diff <= 67.5 then agree = agree + 1 end
            end
        end
    end
    assert(total > 20, "trails did not move")
    assert(agree >= total * 0.8, ("%d of %d trails go the arrows' way"):format(agree, total))
end)

-- Ticks at 60 Hz with the jitter of a real loop, a little short and long.
local function lines_per_tick(S, seconds)
    local out = {}
    for n = 1, math.floor(seconds * 60) do
        S.tick(n % 2 == 0 and 0.0163 or 0.0170)
        out[n] = S.lines
    end
    return out
end

local function same(a, b)
    if #a ~= #b then return false end
    for n = 1, #a do
        if a[n].color ~= b[n].color or #a[n].pts ~= #b[n].pts then return false end
        for m = 1, #a[n].pts do
            if a[n].pts[m][1] ~= b[n].pts[m][1] or a[n].pts[m][2] ~= b[n].pts[m][2] then return false end
        end
    end
    return true
end

local function steps(frames)
    local n = 0
    for k = 2, #frames do if not same(frames[k], frames[k - 1]) then n = n + 1 end end
    return n
end

test("trails step every frame on the flat map and 30 a second in 3D, the same lines between", function(S)
    S.keys.W()
    S.ticks_for(2)
    local flat = steps(lines_per_tick(S, 2))
    assert(flat >= 115, ("flat map: %d steps in 2 s"):format(flat))
    S.cam.mode = "3d"
    S.ticks_for(2)
    local frames = lines_per_tick(S, 2)
    local d3 = steps(frames)
    assert(d3 >= 56 and d3 <= 62, ("3D: %d steps in 2 s"):format(d3))
    for k = 2, #frames do assert(#frames[k] > 0, "a frame without trails") end
end)

test("while the camera moves the trails ask for no frames of their own, and still again they do", function(S)
    S.cam.mode = "3d"
    S.keys.W()
    S.ticks_for(1)
    assert(S.animating(), "still: no frames asked")
    for n = 1, 30 do
        S.cam.heading = n * 2
        S.tick(1 / 60)
        assert(not S.animating(), "moving: frames asked at tick " .. n)
        assert(#S.lines > 0, "moving: no trails")
    end
    S.ticks_for(0.2, 1 / 60)
    assert(S.animating(), "still again: no frames asked")
    assert(S.ticking() == 1, "ticks left behind")
end)

test("in 3D the trails move as fast over the ground as on the flat map", function(S)
    local flow = require("plugin.weather.flow")
    flow.CELLS_PER_TRAIL = S.frame:area_width() * S.frame:area_height()
    flow.LIFE_MIN, flow.LIFE_MAX = 100, 100
    local function wind() return 10, 0 end
    local function pace(three_d)
        math.randomseed(7)
        local state, t = flow.new(), 0
        flow.tick(state, S.frame, t, three_d, wind, "dark")
        local tr = state.trails[1]
        local from = tr.lon
        for n = 1, 60 do
            t = t + (n % 2 == 0 and 0.0163 or 0.0170)
            flow.tick(state, S.frame, t, three_d, wind, "dark")
        end
        assert(state.trails[1] == tr, "the trail started again")
        return (tr.lon - from) / state.at
    end
    local flat, d3 = pace(false), pace(true)
    assert(flat > 0, "the trail did not move")
    assert(math.abs(flat - d3) < flat * 0.001, ("flat %.6f°/s, 3D %.6f°/s"):format(flat, d3))
end)

test("on a ttymap without animate or halo the trails still draw", function(S)
    S.old = true
    S.keys.W()
    S.ticks_for(2)
    assert(S.ticking() == 1 and not S.animating())
    assert(#S.lines > 50, "no trails")
    for _, l in ipairs(S.lines) do assert(l.opts == nil, "halo sent to an old ttymap") end
end)

test("the arrows keep clear of the map's names, flat and 3D", function(S)
    S.labels = { { text = "Tokyo", col = 120, row = 33 } }
    for _, mode in ipairs({ "2d", "3d" }) do
        S.cam.mode = mode
        S.call("weather", { on = false })
        S.call("weather", { on = true })
        S.ticks_for(2)
        local m = S.all_marks()
        assert(#m > 10, mode .. ": no arrows")
        for _, x in ipairs(m) do
            local col, row = S.frame:project(x.lon, x.lat)
            local first = col + 1
            local last = first + utf8.len(x.label) - 1
            assert(not (row == 33 and last >= 119 and first <= 125), mode .. ": " .. x.label .. " over Tokyo")
        end
    end
end)

test("without the network it keeps the data and says how old", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local marks = #S.all_marks()
    S.answers = { { "open-meteo", false, "network: connection refused" } }
    S.wall = S.wall + 3700
    S.ticks_for(61)
    local said
    for _, t in ipairs(S.texts) do if t.text:find("refused") then said = t.text end end
    assert(said and said:find("old"), "no notice: " .. tostring(said))
    assert(#S.all_marks() == marks, "marks dropped")
end)

test("a refusal with nothing on disk is said, and tried again a minute later", function(S)
    S.answers = { { "open-meteo", false, "HTTP 429" } }
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    local n = #S.requests
    local said
    for _, t in ipairs(S.texts) do if t.text:find("weather:") then said = t.text end end
    assert(said and said:find("no answer"), tostring(said))
    S.wall = S.wall + 30
    S.ticks_for(30)
    assert(#S.requests == n, "retried too soon")
    S.wall = S.wall + 31
    S.ticks_for(31)
    assert(#S.requests > n, "never retried")
end)

test("the chosen point's window shows now and the next hours", function(S)
    S.cursor_lon, S.cursor_lat = 140.21, 35.42
    S.commands["Toggle weather"]()
    S.tick()
    S.commands["Weather at the point (mouse, else center)"]()
    S.tick()
    S.tick()
    local w = next(S.windows)
    assert(w, "no window")
    local text = {}
    for _, line in ipairs(w.spec.render(40)) do
        local parts = {}
        for _, run in ipairs(line) do parts[#parts + 1] = run.text end
        text[#text + 1] = table.concat(parts)
    end
    text = table.concat(text, "\n")
    assert(text:find("35.40°N 140.20°E", 1, true), text)
    assert(text:find("m/s") and text:find("%d%d:00"), text)
    local asked = S.requests[#S.requests]
    assert(asked:find("latitude=35.4&longitude=140.2", 1, true), "point not snapped: " .. asked)
end)

test("turned off, nothing is left: no tick, no marks, no credit", function(S)
    local attribution = require("ttymap.attribution")
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    assert(#attribution.list() == 1)
    S.commands["Toggle weather"]()
    assert(S.ticking() == 0 and next(S.marks) == nil and #attribution.list() == 0)
end)

test("the lattice step follows the zoom and its URL stays the same", function(S)
    local lattice = require("plugin.weather.lattice")
    local api = require("plugin.weather.api")
    assert(lattice.step_for(0.1 * 111320 * math.cos(math.rad(36)), 36) == 2)
    assert(lattice.step_for(0.015 * 111320 * math.cos(math.rad(36)), 36) == 0.375)
    local pts = lattice.block_points(0.5, 93, 46)
    assert(#pts == 9)
    local a = api.lattice_url(pts)
    assert(a == api.lattice_url(lattice.block_points(0.5, 93, 46)))
    assert(a:find("latitude=34.5,34.5,34.5,34.75", 1, true), a)
end)

os.exit(failed == 0 and 0 or 1)
