local t = require "ttymap.test"
local H = dofile("test/helper.lua")

local ARROW_TO = {
    ["↑"] = 0,
    ["↗"] = 45,
    ["→"] = 90,
    ["↘"] = 135,
    ["↓"] = 180,
    ["↙"] = 225,
    ["←"] = 270,
    ["↖"] = 315,
}

-- The arrow of a label and its speed: "↙", 12 for " ↙12 ".
local function arrow_of(label)
    local a, n = (label or ""):match("^ ?([^%d ]+)(%d+) ?$")
    if a and ARROW_TO[a] then return a, tonumber(n) end
end

local function count(list, pred)
    local n = 0
    for _, v in ipairs(list) do
        if pred(v) then n = n + 1 end
    end
    return n
end

local function said(S, pattern)
    for _, x in ipairs(S.texts) do
        if x.text:find(pattern) then return x.text end
    end
end

describe("weather", function()
    it("off, it registers no tick and asks nothing", function()
        local S = H.start()
        assert(S.ticking() == 0)
        S.run(5)
        assert(#S.requests == 0)
    end)

    it("on, it asks only once the map has been still", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(0.3)
        assert(#S.requests == 0, "asked while settling")
        S.run(1)
        assert(#S.requests > 0, "nothing asked")
        local st = S.weather.stats()
        assert(st.locations == 9 * st.requests, "a block is nine locations: " .. st.locations .. "/" .. st.requests)
        assert(t.screen():find("wind m/s", 1, true), "no legend")
        assert(t.screen():find("Weather: Open-Meteo.com (CC BY 4.0)", 1, true), "no credit")
    end)

    it("a pan that keeps to the same blocks asks nothing new", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local n = #S.requests
        S.camera({ lon = 139.92 })
        S.run(2)
        assert(#S.requests == n, "pan asked " .. (#S.requests - n))
    end)

    it("panning asks nothing until the map stops", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local n = #S.requests
        for k = 1, 30 do
            S.camera({ lon = 139.9 + k * 0.2 })
            S.run(0.2)
        end
        assert(#S.requests == n, "asked mid-pan")
        S.run(1)
        assert(#S.requests > n, "nothing asked after the pan")
    end)

    it("the next start answers from disk, an hour later from the network", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        S.stop()
        local S2 = H.start({}, S.disk)
        S2.wall = S.wall + 600
        S2.call("weather", { on = true })
        S2.run(2)
        assert(#S2.requests == 0, "asked again within the hour")
        assert(S2.weather.stats().cache_hits > 0)
        S2.wall = S.wall + 3700
        S2.run(61, 1)
        assert(#S2.requests > 0, "not asked after the hour")
    end)

    it("glyph-speed shows each point's arrow and speed, coloured by the speed", function()
        local look = require "plugin.weather.look"
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local m = S.all_marks()
        assert(count(m, function(x) return arrow_of(x.label) end) > 10, "no arrows")
        for _, x in ipairs(m) do
            local speed = tonumber(x.label:match("%d+"))
            assert(
                x.color == look.color(speed, "dark")
                    or x.color == look.color(speed - 0.5, "dark")
                    or x.color == look.color(speed + 0.49, "dark"),
                x.label .. " " .. x.color
            )
        end
        assert(#S.lines == 0, "lines drawn")
        assert(not S.animating(), "asked for frames while still")
    end)

    it("the bright style colours the speeds deeper", function()
        ttymap.opt.render.style = "bright"
        local look = require "plugin.weather.look"
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local bright = {}
        for _, e in ipairs(look.WIND.bright) do
            bright[e[2]] = true
        end
        local m = S.all_marks()
        assert(#m > 0 and count(m, function(x) return bright[x.color] end) == #m, "a dark-style colour")
    end)

    it("W switches to trails that ask for every frame, and back", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local n = #S.requests
        t.keys("W")
        S.run(2)
        assert(S.animating(), "trails without frames")
        assert(#S.lines > 10, "few trails: " .. #S.lines)
        for _, l in ipairs(S.lines) do
            assert(l.opts and l.opts.halo == false, "a trail with a halo")
        end
        assert(#S.all_marks() == 0, "arrows under the trails")
        assert(#S.requests == n, "switching asked " .. (#S.requests - n))
        t.keys("W")
        S.run(2)
        assert(not S.animating() and #S.lines == 0, "trails left")
        assert(#S.all_marks() > 10, "no arrows back")
    end)

    it("W turns the weather on, and off stops the frames", function()
        local S = H.start()
        t.keys("W")
        S.run(2)
        assert(S.animating())
        S.palette("Toggle weather")
        assert(S.ticking() == 0 and not S.animating())
    end)

    it("trails move the way the arrows point", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local arrows = {}
        for _, x in ipairs(S.all_marks()) do
            local a, speed = arrow_of(x.label)
            if speed >= 3 then arrows[#arrows + 1] = { x.lon, x.lat, ARROW_TO[a] } end
        end
        t.keys("W")
        S.run(2)
        local agree, total = 0, 0
        for _, l in ipairs(S.lines) do
            local h, tl = l.pts[1], l.pts[#l.pts]
            local dx, dy = (h[1] - tl[1]) * math.cos(math.rad(h[2])), h[2] - tl[2]
            if dx * dx + dy * dy > 1e-8 then
                local best, bd = nil, math.huge
                for _, a in ipairs(arrows) do
                    local d = (a[1] - h[1]) ^ 2 + (a[2] - h[2]) ^ 2
                    if d < bd then
                        best, bd = a, d
                    end
                end
                if best then
                    total = total + 1
                    local diff = math.abs((math.deg(math.atan(dx, dy)) - best[3] + 540) % 360 - 180)
                    if diff <= 67.5 then agree = agree + 1 end
                end
            end
        end
        assert(total > 10, "trails did not move")
        assert(agree >= total * 0.8, ("%d of %d trails go the arrows' way"):format(agree, total))
    end)

    -- Frames at 60 Hz with the jitter of a real loop, a little short and long.
    local function lines_per_frame(S, seconds)
        local out = {}
        for n = 1, math.floor(seconds * 60) do
            t.step(1, n % 2 == 0 and 0.0163 or 0.0170)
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
        for k = 2, #frames do
            if not same(frames[k], frames[k - 1]) then n = n + 1 end
        end
        return n
    end

    it("trails step every frame on the flat map, the same lines between none", function()
        local S = H.start()
        t.keys("W")
        S.run(2)
        local flat = steps(lines_per_frame(S, 2))
        assert(flat >= 115, ("flat map: %d steps in 2 s"):format(flat))
    end)

    it("in 3D trails step 30 times a second, the same lines between", function()
        local flow = require "plugin.weather.flow"
        local S = H.start()
        S.in_frame(function(frame)
            local function wind() return 10, 0 end
            local state, at, frames = flow.new(), 0, {}
            for n = 1, 60 do
                at = at + (n % 2 == 0 and 0.0163 or 0.0170)
                flow.tick(state, frame, at, true, wind, "dark")
            end
            for n = 1, 120 do
                at = at + (n % 2 == 0 and 0.0163 or 0.0170)
                local lines = {}
                for k, l in ipairs(flow.tick(state, frame, at, true, wind, "dark")) do
                    lines[k] = { pts = l[1], color = l[2] }
                end
                frames[n] = lines
            end
            local d3 = steps(frames)
            assert(d3 >= 56 and d3 <= 62, ("3D: %d steps in 2 s"):format(d3))
            for k = 2, #frames do
                assert(#frames[k] > 0, "a frame without trails")
            end
        end)
    end)

    it("while the camera moves the trails ask for no frames of their own, and still again they do", function()
        local S = H.start()
        t.keys("W")
        S.run(1)
        assert(S.animating(), "still: no frames asked")
        for n = 1, 30 do
            ttymap.map.set_camera({ heading = n * 2 })
            t.step(1, 1 / 60)
            if n > 1 then assert(not S.animating(), "moving: frames asked at frame " .. n) end
            assert(#S.lines > 0, "moving: no trails")
        end
        S.run(0.2, 1 / 60)
        assert(S.animating(), "still again: no frames asked")
        assert(S.ticking() == 1, "ticks left behind")
    end)

    it("in 3D the trails move as fast over the ground as on the flat map", function()
        local flow = require "plugin.weather.flow"
        local S = H.start()
        S.in_frame(function(frame)
            flow.CELLS_PER_TRAIL = frame:area_width() * frame:area_height()
            flow.LIFE_MIN, flow.LIFE_MAX = 100, 100
            local function wind() return 10, 0 end
            local function pace(three_d)
                math.randomseed(7)
                local state, at = flow.new(), 0
                flow.tick(state, frame, at, three_d, wind, "dark")
                local tr = state.trails[1]
                local from = tr.lon
                for n = 1, 60 do
                    at = at + (n % 2 == 0 and 0.0163 or 0.0170)
                    flow.tick(state, frame, at, three_d, wind, "dark")
                end
                assert(state.trails[1] == tr, "the trail started again")
                return (tr.lon - from) / state.at
            end
            local flat, d3 = pace(false), pace(true)
            assert(flat > 0, "the trail did not move")
            assert(math.abs(flat - d3) < flat * 0.001, ("flat %.6f°/s, 3D %.6f°/s"):format(flat, d3))
        end)
    end)

    it("on a ttymap without animate or halo the trails still draw", function()
        local S = H.start()
        S.old = true
        t.keys("W")
        S.run(2)
        assert(S.ticking() == 1 and not S.animating())
        assert(#S.lines > 10, "no trails")
        for _, l in ipairs(S.lines) do
            assert(l.opts == nil, "halo sent to an old ttymap")
        end
    end)

    it("the arrows keep clear of the map's names", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local before = S.all_marks()
        local x0 = before[1]
        local col, row = S.in_frame(function(frame) return frame:project(x0.lon, x0.lat) end)
        S.labels = { { text = "Tokyo", col = col + 1, row = row } }
        S.call("weather", { on = false })
        S.call("weather", { on = true })
        S.run(2)
        local m = S.all_marks()
        assert(#m > 5 and #m < #before, ("%d arrows, %d before the name"):format(#m, #before))
        S.in_frame(function(frame)
            for _, x in ipairs(m) do
                local c, r = frame:project(x.lon, x.lat)
                local first, last = c + 1, c + utf8.len(x.label)
                assert(not (r == row and last >= col and first <= col + 6), x.label .. " over Tokyo")
            end
        end)
    end)

    it("without the network it keeps the data and says how old", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        local marks = #S.all_marks()
        S.answers = { { "open-meteo", false, "network: connection refused" } }
        S.wait(3700)
        local text = said(S, "refused")
        assert(text and text:find("old"), "no notice: " .. tostring(text))
        assert(#S.all_marks() == marks, "marks dropped")
    end)

    it("a refusal with nothing on disk is said, and tried again a minute later", function()
        local S = H.start()
        S.answers = { { "open-meteo", false, "HTTP 429" } }
        S.palette("Toggle weather")
        S.run(2)
        local n = #S.requests
        local text = said(S, "weather:")
        assert(text and text:find("no answer"), tostring(text))
        S.wait(30)
        assert(#S.requests == n, "retried too soon")
        S.wait(31)
        assert(#S.requests > n, "never retried")
    end)

    it("the chosen point's window shows now and the next hours", function()
        local S = H.start()
        S.cursor = { 140.21, 35.42 }
        S.palette("Toggle weather")
        S.run(0.1)
        S.palette("Weather at the point (mouse, else center)")
        S.run(0.2)
        local screen = t.screen()
        assert(screen:find("35.40°N 140.20°E", 1, true), screen)
        assert(screen:find("m/s", 1, true) and screen:find("%d%d:00"), screen)
        local asked = S.requests[#S.requests]
        assert(asked:find("latitude=35.4&longitude=140.2", 1, true), "point not snapped: " .. asked)
        t.keys("q")
        assert(not t.screen():find("35.40°N 140.20°E", 1, true), "the window stayed")
    end)

    it("turned off, nothing is left: no tick, no marks, no credit", function()
        local S = H.start()
        S.palette("Toggle weather")
        S.run(2)
        assert(t.screen():find("Open-Meteo", 1, true))
        S.palette("Toggle weather")
        S.run(0.1)
        assert(S.ticking() == 0 and next(S.marks) == nil, "a tick or marks left")
        assert(not t.screen():find("Open-Meteo", 1, true), "credit left")
    end)

    it("the lattice step follows the zoom and its URL stays the same", function()
        local lattice = require "plugin.weather.lattice"
        local api = require "plugin.weather.api"
        assert(lattice.step_for(0.1 * 111320 * math.cos(math.rad(36)), 36) == 2)
        assert(lattice.step_for(0.015 * 111320 * math.cos(math.rad(36)), 36) == 0.375)
        local pts = lattice.block_points(0.5, 93, 46)
        assert(#pts == 9)
        local a = api.lattice_url(pts)
        assert(a == api.lattice_url(lattice.block_points(0.5, 93, 46)))
        assert(a:find("latitude=34.5,34.5,34.5,34.75", 1, true), a)
    end)
end)
