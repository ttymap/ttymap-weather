# ttymap-weather

The wind on the map for [ttymap](https://github.com/Kohei-Wada/ttymap), flat
or in 3D: as arrows with the speed in m/s, or as trails that drift with it.
The rest of the weather is in a window for one point: the sky, temperature,
wind and rain there now, and the temperature, rain, its chance and wind for
each of the next twelve hours. The data comes from
[Open-Meteo](https://open-meteo.com/).

Open the palette with `:` and run **Toggle weather**, or press `W`. It is off
until you do, and while off it asks nothing and costs nothing per frame. With
the `sky` option the 3D view also [shows the weather](#the-sky) you fly through.

![The wind around Tokyo Bay, and the weather in Tokyo](assets/weather.png)

## Install

ttymap does not fetch this plugin by default. Declare it in your `init.lua`
(`~/.config/ttymap/init.lua`); if it already calls
`require("ttymap.pack").setup`, add the line to that list:

```lua
require("ttymap.pack").setup({
    "ttymap/ttymap-weather",
})
```

ttymap fetches it with `git` when it next starts, and it works as soon as it
arrives. It needs ttymap 0.16.0 or later (`ttymap-version`).

## Commands

| Command | Key | What it does |
| --- | --- | --- |
| **Toggle weather** | | the wind on or off |
| **Weather: wind animation** | `W` | trails ↔ arrows; turns the wind on if it is off |
| **Weather at the point (mouse, else center)** | | a window with the weather at one point and the next twelve hours; `q` or `Esc` closes it |

The commands have ids (`weather`, `weather_flow`, `weather_point`); bind
another key with `ttymap.keymap.set("weather", "<key>")`.

## Looks

- `glyph-speed`: an arrow and the speed at each point, coloured by the speed.
  The arrows keep clear of the map's names.
- `flow`: short trails that move the way the wind blows, redder where it is
  stronger. Air under 3 m/s draws nothing, so the map stays readable.

The trails step 60 times a second on the flat map and 30 in 3D, where each
step redraws the whole picture; they cover the same ground a second either
way. Moving, turning or zooming the map keeps its frame rate, and
the trails stay on the ground while it moves.

Both follow `ttymap.opt.render.style`, with deeper colours for `"bright"`.

## The sky

With `sky = true` the 3D view shows the weather on the ground under the camera:
clouds, fog, rain, snow and thunderstorms, whether the wind is shown or not. It
changes as you fly, and with the hour of ttymap's clock, as far as the forecast
reaches: from an hour ago to about two ahead. From 12 km up, with ttymap's own
sky off and on the flat map there is none, and nothing is asked for it.

It needs a ttymap with `ttymap.map.set_weather`. An older one says so and shows
the rest as before.

## Options

```lua
require("ttymap.pack").setup({
    { "ttymap/ttymap-weather", opts = { look = "flow" } },
})
```

| Option | Default | Meaning |
| --- | --- | --- |
| `look` | `"glyph-speed"` | the look it starts in: `"glyph-speed"` or `"flow"` |
| `stride` | `4` | ask for every n-th point of the lattice each way and interpolate the rest |
| `at` | `false` | a past time to show, such as `"2024-08-16T09:00Z"`, from Open-Meteo's historical forecasts |
| `endpoint` | `false` | another Open-Meteo compatible URL |
| `settle_secs` | `0.7` | how long the map stays still before it asks |
| `legend` | `true` | the scale above the attribution line |
| `sky` | `false` | the 3D view shows the [weather under the camera](#the-sky) |

## What is sent

Each request goes to `api.open-meteo.com` (with `at`,
`historical-forecast-api.open-meteo.com`) with ttymap's User-Agent and:

- the latitudes and longitudes of lattice points, a fixed grid in degrees
  over what the map shows;
- for **Weather at the point**, that one point rounded to 0.05° (about 5 km);
- with `sky = true`, the ground under the camera, rounded to 0.1° (about
  10 km);
- the variables and the hours asked for.

The wind and the window ask after you press a key and the map is still.
**The sky asks by itself**: in 3D under 12 km, when the camera comes to
another rounded point, so a flight sends its way in steps of about 10 km. It
asks at most every 30 seconds. With the wind on, it takes a wind point near the
camera instead of asking, where there is one.

Nothing else: no key, no account, no name, no location of yours.

## Limits

Open-Meteo counts each location of a request as one call. The plugin asks only
once the map has been still, in blocks of points, and keeps each answer on
disk for an hour, the models' update interval (answers about the past for 30
days), so a small pan or the next start asks nothing new. The sky's requests
are one call each, 120 an hour at most. When one fails, the last weather stays
for its hour and the sky is clear after that.

Open-Meteo's free API is for non-commercial use, with fewer than 10,000 calls a
day, 5,000 an hour and 600 a minute; its rate limits are applied by IP
addresses and application ([terms](https://open-meteo.com/en/terms)). If it
refuses, the plugin says so and tries again a minute later.

## Attribution

Weather data by [Open-Meteo.com](https://open-meteo.com/), under
[CC BY 4.0](https://open-meteo.com/en/licence). While it shows any, the plugin
puts "Weather: Open-Meteo.com (CC BY 4.0)" on ttymap's attribution line.

## Tests

```sh
ttymap test
```

## License

Dual-licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or <http://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or <https://opensource.org/licenses/MIT>)

at your option.
