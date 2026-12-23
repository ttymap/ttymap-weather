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

test("arrows draw lines coloured by speed, numbers temperatures, rain shades", function(S)
    S.commands["Toggle weather"]()
    S.ticks_for(2)
    assert(S.polylines > 0, "no arrows")
    S.call("weather", { look = "numbers" })
    S.ticks_for(2)
    local m = S.all_marks()
    assert(count(m, function(x) return x.label and x.label:find("°") end) > 10, "no temperatures")
    assert(count(m, function(x) return x.label and x.label:find("mm") end) > 0, "no rain")
    S.call("weather", { look = "rain" })
    S.ticks_for(2)
    m = S.all_marks()
    assert(count(m, function(x) return x.glyph and x.glyph:find("[░▒▓█]") end) > 10, "no rain field")
end)

test("the rain field leaves the map's names clear", function(S)
    S.labels = { { text = "Tokyo", col = 120, row = 33 } }
    S.call("weather", { on = true, look = "rain" })
    S.ticks_for(2)
    for _, m in ipairs(S.all_marks()) do
        if m.glyph and m.glyph:find("[░▒▓█]") then
            local col, row = S.frame:project(m.lon, m.lat)
            assert(not (row == 33 and col >= 119 and col <= 125), "shade over Tokyo")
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
