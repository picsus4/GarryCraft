-- GarryCraft, server side: navigation mesh (navmesh) on the Minecraft terrain.
-- "Nextbot" NPCs from Workshop addons (and GMod's own) find their way using the map
-- navmesh. The Minecraft terrain had none: they stood still or walked
-- into the void. Here, every walkable surface (solid block, two free blocks
-- above) becomes a navigation area, linked to its neighbors (one-block step: jump;
-- drop of up to 3 blocks: one way).
--
-- Areas grouped into rectangles in 8 x 8 column chunks aligned on the world:
-- only the chunks that change are rebuilt, little by little (a few milliseconds per tick).

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

if not navmesh or not navmesh.CreateNavArea then
    log("Navmesh: API missing, addon NPCs have no paths on the Minecraft terrain")
    return
end

local CHUNK = 8
local BUDGET = 0.002 -- seconds of work per tick
local navChunks = {} -- key -> { sig, areas = { {area, x1, z1, x2, z2, y} } }
local cellArea = {} -- "x z y" -> area
local lastSeq, lastBuild, job = nil, 0, nil
local failed = false

local function walkable(t, x, y, z)
    local sx, sz, data = t.sx, t.sz, t.data
    local function code(yy)
        if yy >= t.sy then return 48 end
        return string.byte(data, 1 + x + z * sx + yy * sx * sz)
    end
    local c = code(y)
    if c ~= 49 and c ~= 53 then return false end
    local a, b = code(y + 1), code(y + 2)
    return a ~= 49 and b ~= 49 and a ~= 53 and b ~= 53 and a ~= 51 and a ~= 52 -- neither lava nor fire
end

local function chunkSig(t, x0, z0, x1, z1)
    local parts = {}
    for y = 0, t.sy - 1 do
        for z = z0, z1 - 1 do
            local i = 1 + z * t.sx + y * t.sx * t.sz
            parts[#parts + 1] = string.sub(t.data, i + x0, i + x1 - 1)
        end
    end
    return table.concat(parts)
end

local function removeAreas(c)
    for _, a in ipairs(c.areas) do
        for x = a.x1, a.x2 - 1 do
            for z = a.z1, a.z2 - 1 do cellArea[x .. " " .. z .. " " .. a.y] = nil end
        end
        if IsValid(a.area) then a.area:Remove() end
    end
    c.areas = {}
end

-- Rectangles of walkable surfaces in the chunk (cells of t), at each height.
local function buildChunk(t, base, x0, z0, x1, z1)
    local areas = {}
    for y = 0, t.sy - 1 do
        local used = {}
        for z = z0, z1 - 1 do
            for x = x0, x1 - 1 do
                local k = x + z * t.sx
                if not used[k] and walkable(t, x, y, z) then
                    local x2 = x
                    while x2 + 1 < x1 and not used[x2 + 1 + z * t.sx] and walkable(t, x2 + 1, y, z) do x2 = x2 + 1 end
                    local z2 = z
                    while z2 + 1 < z1 do
                        local ok = true
                        for xx = x, x2 do
                            if used[xx + (z2 + 1) * t.sx] or not walkable(t, xx, y, z2 + 1) then ok = false break end
                        end
                        if not ok then break end
                        z2 = z2 + 1
                    end
                    for zz = z, z2 do
                        for xx = x, x2 do used[xx + zz * t.sx] = true end
                    end
                    local bx1, bz1 = t.minX + x, t.minZ + z
                    local bx2, bz2 = t.minX + x2 + 1, t.minZ + z2 + 1
                    local by = t.minY + y + 1 -- top of the block
                    local p1 = GC.ToSource(base, bx1, by, bz1, t.ox, t.oy, t.oz)
                    local p2 = GC.ToSource(base, bx2, by, bz2, t.ox, t.oy, t.oz)
                    local lo = Vector(math.min(p1.x, p2.x), math.min(p1.y, p2.y), p1.z)
                    local hi = Vector(math.max(p1.x, p2.x), math.max(p1.y, p2.y), p1.z)
                    local ok, area = pcall(navmesh.CreateNavArea, lo, hi)
                    if ok and area and IsValid(area) then
                        local a = { area = area, x1 = bx1, z1 = bz1, x2 = bx2, z2 = bz2, y = by }
                        areas[#areas + 1] = a
                        for xx = bx1, bx2 - 1 do
                            for zz = bz1, bz2 - 1 do cellArea[xx .. " " .. zz .. " " .. by] = area end
                        end
                    elseif not ok and not failed then
                        failed = true
                        log("Navmesh: could not create area (" .. tostring(area) .. ")")
                    end
                end
            end
            coroutine.yield()
        end
    end
    return areas
end

-- Links: each edge cell looks at its 4 neighbors, from 1 block higher to 3 lower.
local function connectAll()
    local n = 0
    for _, c in pairs(navChunks) do
        for _, a in ipairs(c.areas) do
            if IsValid(a.area) then
                local seen = {}
                local function try(x, z)
                    for dy = 1, -3, -1 do
                        local other = cellArea[x .. " " .. z .. " " .. (a.y + dy)]
                        if other and other ~= a.area and not seen[other] then
                            seen[other] = true
                            if IsValid(other) and not a.area:IsConnected(other) then
                                a.area:ConnectTo(other)
                                n = n + 1
                            end
                            return
                        end
                    end
                end
                for x = a.x1, a.x2 - 1 do
                    try(x, a.z1 - 1)
                    try(x, a.z2)
                end
                for z = a.z1, a.z2 - 1 do
                    try(a.x1 - 1, z)
                    try(a.x2, z)
                end
            end
            coroutine.yield()
        end
    end
    return n
end

local function rebuild(t, base)
    local seen, changed = {}, 0
    for z0 = math.floor(t.minZ / CHUNK) * CHUNK, t.minZ + t.sz - 1, CHUNK do
        for x0 = math.floor(t.minX / CHUNK) * CHUNK, t.minX + t.sx - 1, CHUNK do
            local cx0, cz0 = math.max(0, x0 - t.minX), math.max(0, z0 - t.minZ)
            local cx1, cz1 = math.min(t.sx, x0 + CHUNK - t.minX), math.min(t.sz, z0 + CHUNK - t.minZ)
            local key = x0 .. " " .. z0
            seen[key] = true
            local sig = (t.minY .. " " .. cx0 + t.minX .. " " .. cz0 + t.minZ .. " " .. cx1 - cx0 .. " " .. cz1 - cz0 .. " ")
                .. chunkSig(t, cx0, cz0, cx1, cz1)
            local c = navChunks[key]
            if not c or c.sig ~= sig then
                if c then removeAreas(c) end
                navChunks[key] = { sig = sig, areas = buildChunk(t, base, cx0, cz0, cx1, cz1) }
                changed = changed + 1
            end
        end
    end
    for key, c in pairs(navChunks) do
        if not seen[key] then
            removeAreas(c)
            navChunks[key] = nil
        end
    end
    local links = changed > 0 and connectAll() or 0
    return changed, links
end

local function clearAll()
    for _, c in pairs(navChunks) do removeAreas(c) end
    navChunks, cellArea, job = {}, {}, nil
end

local lastOrigin
hook.Add("Think", "GarryCraft_Navmesh", function()
    if job then
        local started = SysTime()
        while job and SysTime() - started < BUDGET do
            local ok, a, b = coroutine.resume(job.co)
            if not ok then
                log("Navmesh: error " .. tostring(a))
                job = nil
            elseif coroutine.status(job.co) == "dead" then
                if a and a > 0 then
                    log(string.format("Navmesh: %d chunk(s) rebuilt, %d link(s), in %.1f s",
                        a, b or 0, SysTime() - job.started))
                end
                job = nil
            end
        end
        return
    end
    local t, base = GC.Terrain, GC.Base()
    -- At most every 10 s: less work, and fewer areas removed from under the NPCs' feet.
    if not t or not base or t.seq == lastSeq or CurTime() - lastBuild < 15 then return end
    -- Without NPCs or nextbots, no paths are needed: nothing is computed (a big gain in cities).
    lastBuild = CurTime()
    local anyNpc = false
    for _, e in ipairs(ents.GetAll()) do
        if (e:IsNPC() or (e.IsNextBot and e:IsNextBot())) and e:GetClass() ~= "garrycraft_mob" then
            anyNpc = true
            break
        end
    end
    if not anyNpc then return end
    local origin = t.ox .. " " .. t.oy .. " " .. t.oz
    if lastOrigin and origin ~= lastOrigin then clearAll() end
    lastOrigin = origin
    lastSeq, lastBuild = t.seq, CurTime()
    job = { co = coroutine.create(function() return rebuild(t, base) end), started = SysTime() }
end)

hook.Add("ShutDown", "GarryCraft_Navmesh", clearAll)
log("GarryCraft navmesh ready (addon NPCs on the Minecraft terrain)")
