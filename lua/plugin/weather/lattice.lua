-- Which points of a fixed lattice to show, and which blocks of it to ask
-- for. Pure: it reads the frame it is given and keeps no state.
--
-- The lattice is fixed in degrees, so a small pan asks for nothing new:
-- a step in longitude from STEPS, half of it in latitude (a cell is about
-- twice as tall as it is wide). Points are asked for in square blocks of
-- BLOCK x BLOCK, each block one request, so its URL, and its copy on
-- disk, stays the same whatever the view.

local M = {}

M.STEPS = { 0.125, 0.1875, 0.25, 0.375, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8 }
M.BLOCK = 3

local R = 6378137
local DEG = 2 * math.pi * R / 360

-- Columns between points along a parallel, about.
M.COLS = 22
-- Points closer than this on screen are left out (3D's far ground).
M.MIN_DC, M.MIN_DR = 14, 5
-- At most this many lattice points are looked at, however far 3D sees.
M.MAX_CANDIDATES = 6000
-- How far 3D shows points, in screen widths of ground at the pivot.
M.REACH = 0.9

--- The lattice step for a frame: longitude degrees, from STEPS, nearest
--- `cols` (default COLS) columns apart.
function M.step_for(meters_per_cell, lat, cols)
    local deg_per_col = meters_per_cell / (DEG * math.max(math.cos(math.rad(lat)), 0.05))
    -- The step nearest `cols` columns, on a log scale.
    local best, bd = M.STEPS[#M.STEPS], math.huge
    for _, s in ipairs(M.STEPS) do
        local d = math.abs(math.log(s / deg_per_col / (cols or M.COLS)))
        if d < bd then best, bd = s, d end
    end
    return best
end

local function key(level, i, j) return level .. ":" .. i .. ":" .. j end
M.key = key

--- The lattice point i, j of `step`: lon, lat.
function M.point(step, i, j)
    local lon = i * step
    lon = (lon + 180) % 360 - 180
    return lon, j * step / 2
end

--- The block a lattice point is in, and its key. With `stride` k only
--- every k-th point each way is asked for, and a block holds BLOCK x
--- BLOCK of those; i and j must then be multiples of k.
function M.block_of(level, i, j, stride)
    local k = stride or 1
    local bi, bj = (i // k) // M.BLOCK, (j // k) // M.BLOCK
    return bi, bj, "b" .. key(level, bi, bj) .. (k > 1 and (":" .. k) or "")
end

--- Every lattice point of a block: { i, j, lon, lat }, latitudes kept
--- inside -89.9..89.9.
function M.block_points(step, bi, bj, stride)
    local k = stride or 1
    local out = {}
    for dj = 0, M.BLOCK - 1 do
        for di = 0, M.BLOCK - 1 do
            local i, j = (bi * M.BLOCK + di) * k, (bj * M.BLOCK + dj) * k
            local lon, lat = M.point(step, i, j)
            if lat > -89.9 and lat < 89.9 then
                out[#out + 1] = { i = i, j = j, lon = lon, lat = lat }
            end
        end
    end
    return out
end

-- The ground the frame shows, as a box of degrees, from cells across it.
local function ground_box(frame)
    local w, h = frame:area_width(), frame:area_height()
    local lo_lon, hi_lon, lo_lat, hi_lat
    local cam = frame:camera()
    local ref = cam.lon
    for row = 0, h - 1, 3 do
        for col = 0, w - 1, 8 do
            local lon, lat = frame:unproject(col, row)
            if lon then
                -- Unwrapped around the center, for a view across 180°.
                lon = ref + ((lon - ref + 180) % 360 - 180)
                lo_lon = lo_lon and math.min(lo_lon, lon) or lon
                hi_lon = hi_lon and math.max(hi_lon, lon) or lon
                lo_lat = lo_lat and math.min(lo_lat, lat) or lat
                hi_lat = hi_lat and math.max(hi_lat, lat) or lat
            end
        end
    end
    if not lo_lon then return nil end
    return lo_lon, hi_lon, lo_lat, hi_lat
end

--- The points to show in `frame`: a list of { i, j, lon, lat, col, row },
--- plus the step and its level (the step's index in STEPS). `alt` is
--- the height the marks stand at in 3D. `density`, if given, is
--- { cols, min_dc, min_dr } in place of COLS, MIN_DC and MIN_DR.
function M.layout(frame, alt, density)
    local cam = frame:camera()
    local mpc = frame:meters_per_cell()
    if not mpc then return nil end
    density = density or {}
    local step = M.step_for(mpc, cam.lat, density.cols)
    local level
    for n, s in ipairs(M.STEPS) do if s == step then level = n end end
    local lo_lon, hi_lon, lo_lat, hi_lat = ground_box(frame)
    if not lo_lon then return nil end
    local lat_step = step / 2
    local i0, i1 = math.floor(lo_lon / step) - 1, math.ceil(hi_lon / step) + 1
    local j0, j1 = math.floor(lo_lat / lat_step) - 1, math.ceil(hi_lat / lat_step) + 1
    j0 = math.max(j0, math.ceil(-85 / lat_step))
    j1 = math.min(j1, math.floor(85 / lat_step))
    -- Far 3D ground can span a continent: keep the lattice around the
    -- center when it would be too many points.
    while (i1 - i0 + 1) * (j1 - j0 + 1) > M.MAX_CANDIDATES do
        local ci, cj = math.floor(cam.lon / step), math.floor(cam.lat / lat_step)
        i0, i1 = math.max(i0, ci - (ci - i0) * 3 // 4), math.min(i1, ci + (i1 - ci) * 3 // 4)
        j0, j1 = math.max(j0, cj - (cj - j0) * 3 // 4), math.min(j1, cj + (j1 - cj) * 3 // 4)
    end
    local w, h = frame:area_width(), frame:area_height()
    local opts = { alt = alt or 0 }
    -- In 3D, only the ground within about a screen's width of the point
    -- the camera circles: past it the points crowd into the horizon and
    -- each would cost a request for a smudge.
    local reach = cam.mode == "3d" and mpc * w * M.REACH or nil
    local coslat = math.cos(math.rad(cam.lat))
    local cands = {}
    for j = j0, j1 do
        for i = i0, i1 do
            local lon, lat = M.point(step, i, j)
            local near = true
            if reach then
                local dx = ((lon - cam.lon + 180) % 360 - 180) * DEG * coslat
                local dy = (lat - cam.lat) * DEG
                near = dx * dx + dy * dy <= reach * reach
            end
            local col, row
            if near then col, row = frame:project(lon, lat, opts) end
            if col and col >= 1 and col < w - 4 and row >= 1 and row < h - 2 then
                cands[#cands + 1] = { i = i, j = j, lon = lon, lat = lat, col = col, row = row }
            end
        end
    end
    -- Nearest ground first (the bottom of a 3D view), so the far points
    -- that crowd together are the ones left out.
    table.sort(cands, function(a, b)
        if a.row ~= b.row then return a.row > b.row end
        return a.col < b.col
    end)
    local kept, grid = {}, {}
    local gw, gh = density.min_dc or M.MIN_DC, density.min_dr or M.MIN_DR
    for _, c in ipairs(cands) do
        local gx, gy = c.col // gw, c.row // gh
        local clear = true
        for y = gy - 1, gy + 1 do
            for x = gx - 1, gx + 1 do
                for _, o in ipairs(grid[y * 100000 + x] or {}) do
                    if math.abs(o.col - c.col) < gw and math.abs(o.row - c.row) < gh then
                        clear = false
                    end
                end
            end
        end
        if clear then
            kept[#kept + 1] = c
            local slot = gy * 100000 + gx
            grid[slot] = grid[slot] or {}
            table.insert(grid[slot], c)
        end
    end
    return { points = kept, step = step, level = level }
end

return M
