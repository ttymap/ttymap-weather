# ttymap-weather

The weather over the map for [ttymap](https://github.com/Kohei-Wada/ttymap):
wind, temperature and rain on a sparse lattice of points over what the map
shows, flat or in 3D, and a window with the weather at one point and the
next twelve hours. The data comes from [Open-Meteo](https://open-meteo.com/).

Open the palette with `:` and run **Toggle weather**. It is off until you
do, and while off it asks nothing and costs nothing per frame.

| Command | What it does |
| --- | --- |
| **Toggle weather** | the lattice on or off |
| **Weather: next look** | arrows → numbers → rain |
| **Weather at the point (mouse, else center)** | a window for the point under the mouse |

The commands have ids (`weather`, `weather_look`, `weather_point`) and no
keys: bind them with `ttymap.keymap.set("weather", "W")`.

## Options

```lua
require("ttymap.pack").setup({
    { "ttymap/ttymap-weather", opts = { look = "numbers" } },
})
```

| Option | Default | Meaning |
| --- | --- | --- |
| `look` | `"arrows"` | `"arrows"` (wind as arrows coloured by speed), `"numbers"` (temperatures and the hour's rain), `"rain"` (rain as shaded areas) |
| `at` | `false` | a past time to show, such as `"2024-08-16T09:00Z"`, from Open-Meteo's historical forecasts |
| `endpoint` | `false` | another Open-Meteo compatible URL |
| `settle_secs` | `0.7` | how long the map stays still before it asks |
| `legend` | `true` | the scale above the attribution line |

## Requests

Open-Meteo counts each location of a request as one call. The lattice is
fixed in degrees and asked for in blocks of 3 x 3 points, only once the map
has been still, and each answer is kept on disk for an hour, the models'
update interval, so a small pan or the next start asks nothing new. A point
is sent rounded to 0.05° (about 5 km).

Open-Meteo's free API is for non-commercial use, at most 600 calls a minute,
5,000 an hour and 10,000 a day from one address
([terms](https://open-meteo.com/en/terms)). Its data is
[CC BY 4.0](https://open-meteo.com/en/licence); the plugin credits it on the
attribution line while it shows any.

## Tests

```sh
TTYMAP=/path/to/ttymap lua5.4 test/run.lua
```

## License

Dual-licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or <http://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or <https://opensource.org/licenses/MIT>)

at your option.
