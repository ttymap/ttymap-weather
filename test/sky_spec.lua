---@diagnostic disable: duplicate-set-field
local t = require("ttymap.test")
local H = dofile("test/helper.lua")
local sky = require("plugin.weather.sky")

local HOUR = 1723802400

-- An answer for one point: four hours from the one before HOUR.
local function answer(v)
    local function four(x) return { x, x, x, x } end
    return ttymap.json.stringify({
        hourly = {
            time = { HOUR - 3600, HOUR, HOUR + 3600, HOUR + 7200 },
            weather_code = four(v.code),
            cloud_cover = four(v.cloud or 100),
            precipitation = four(v.mm or 0),
            visibility = four(v.visibility or 24000),
        },
    })
end

local RAIN = answer({ code = 63, mm = 2.5, visibility = 9000 })

local function start(opts, body)
    local S = H.start(opts or { sky = true })
    S.answers = { { "open-meteo", body or RAIN } }
    return S
end

local function fly(S, lon, lat, alt)
    S.camera({ lon = lon, lat = lat, mode = "3d", eye = true, alt = alt or 1000, sea = true, pitch = 80 })
end

describe("the sky", function()
    it("shows the weather under the camera, with the credit", function()
        local S = start()
        fly(S, 139.74, 35.68)
        S.run(1)
        assert(S.sky and S.sky.rain == 2.5 and S.sky.cloud == 1 and S.sky.visibility == 9000)
        assert(not S.sky.snow and not S.sky.thunder)
        assert(S.skies == 1, "set again without a change")
        assert(t.screen():find("Open-Meteo", 1, true), "no credit")
        S.camera({ mode = "2d" })
        S.run(3)
        assert(S.sky == nil, "left on the flat map")
        assert(not t.screen():find("Open-Meteo", 1, true), "credit left")
    end)

    it("off, it asks nothing", function()
        local S = start({ sky = false })
        fly(S, 139.7, 35.7)
        S.run(2)
        assert(#S.requests == 0 and S.ticking() == 0, "asked while off")
    end)

    it("on, it asks nothing on the flat map, from 12 km up or without ttymap's sky", function()
        local S = start()
        S.run(2)
        assert(#S.requests == 0, "asked on the flat map")
        fly(S, 139.7, 35.7, 12500)
        S.run(2)
        assert(#S.requests == 0, "asked from 12.5 km up")
        ttymap.map.set_sky(false)
        fly(S, 139.7, 35.7)
        S.run(2)
        assert(#S.requests == 0, "asked with the sky off")
    end)

    it("sends the point rounded to 0.1 degrees, and the sky's variables only", function()
        local S = start()
        fly(S, 139.7449, 35.6812)
        S.run(1)
        assert(#S.requests == 1, #S.requests .. " requests")
        local url = S.requests[1]
        assert(url:find("latitude=35.7&longitude=139.7&", 1, true), url)
        assert(url:find("hourly=weather_code,cloud_cover,precipitation,visibility&", 1, true), url)
        fly(S, 139.7312, 35.7101)
        S.wait(40)
        assert(#S.requests == 1, "asked again for the same rounded point")
    end)

    it("in flight asks at most every 30 seconds", function()
        local S = start()
        for k = 0, 119 do
            fly(S, 139 + k * 0.05, 35)
            S.wall = S.wall + 1
        end
        assert(#S.requests >= 3 and #S.requests <= 4, #S.requests .. " requests in 2 minutes")
    end)

    it("after a failed answer keeps the weather for its hour, then clears", function()
        local S = start()
        fly(S, 139.7, 35.7)
        S.run(1)
        S.answers = { { "open-meteo", false, "HTTP 429" } }
        fly(S, 140.5, 35.7)
        S.wait(40)
        assert(#S.requests == 2 and S.sky and S.sky.rain == 2.5, "weather dropped")
        S.wait(19)
        assert(#S.requests == 2, "tried again too soon")
        S.wait(3600)
        assert(S.sky == nil, "kept past its hour")
        S.answers = { { "open-meteo", RAIN } }
        S.clock = HOUR
        S.wait(61)
        assert(S.sky and S.sky.rain == 2.5, "never came back")
    end)

    it("follows ttymap's clock as far as the forecast reaches", function()
        local S = start()
        fly(S, 139.7, 35.7)
        S.run(1)
        S.clock = HOUR + 7200
        S.run(0.2)
        assert(S.sky)
        S.clock = HOUR + 4 * 3600
        S.run(0.2)
        assert(S.sky == nil, "a weather nobody forecast")
        assert(#S.requests == 1)
    end)

    it("with the wind on takes a wind point near the camera and asks no more", function()
        local S = start(nil, H.BLOCK)
        S.camera({ lon = 139.5, lat = 35.5, zoom = 12 })
        S.palette("Toggle weather")
        S.run(2)
        for _, url in ipairs(S.requests) do
            assert(url:find("wind_direction_10m,weather_code,cloud_cover", 1, true), url)
        end
        local n = #S.requests
        assert(n > 0)
        S.camera({ mode = "3d", pitch = 30 })
        S.run(0.2)
        assert(S.sky and S.sky.rain, "no weather from the wind's points")
        assert(#S.requests == n, "asked for a point it had")
    end)

    it("says so on a ttymap that cannot, and leaves the rest working", function()
        local S = H.start()
        S.stop()
        local said
        ttymap.notify = function(m) said = m end
        package.loaded["plugin.weather"] = nil
        ttymap.map.set_weather = nil
        require("plugin.weather").setup({ sky = true })
        assert(said and said:find("newer ttymap", 1, true), tostring(said))
        assert(S.ticking() == 0)
    end)

    it("reads the codes: fog, snow, storms, and rain whose hour had none", function()
        local function at(v)
            local list = assert(require("plugin.weather.api").parse(answer(v)))
            return assert(sky.weather(list[1], HOUR))
        end
        local clear = at({ code = 0, cloud = 0, mm = 0.1 })
        assert(clear.cloud == 0 and not clear.rain, "rain from a clear sky")
        assert(at({ code = 45, visibility = 5000 }).visibility == 1000)
        assert(at({ code = 48, visibility = 100 }).visibility == 100)
        local snow = at({ code = 86, mm = 1.5 })
        assert(snow.snow == 1.5 and not snow.rain)
        assert(at({ code = 61, mm = 0 }).rain == 0.2)
        local storm = at({ code = 97, mm = 8 })
        assert(storm.thunder and storm.rain == 8)
        assert(require("plugin.weather.api").describe(97) == "Heavy thunderstorm")
    end)
end)
