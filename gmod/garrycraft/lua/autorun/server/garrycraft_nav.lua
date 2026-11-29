-- GarryCraft, côté serveur : carte de navigation (navmesh) sur le terrain Minecraft.
-- Les PNJ « nextbot » des addons du Workshop (et ceux de GMod) trouvent leur chemin grâce au
-- navmesh de la map. Le terrain Minecraft n'en avait pas : ils restaient plantés ou marchaient
-- dans le vide. Ici, chaque surface où l'on peut marcher (bloc solide, deux blocs libres
-- au-dessus) devient une zone de navigation, reliée à ses voisines (marche d'un bloc : on saute ;
-- descente jusqu'à 3 blocs : sens unique).
--
-- Zones regroupées en rectangles dans des morceaux de 8 x 8 colonnes alignés sur le monde :
-- seuls les morceaux qui changent sont refaits, petit à petit (quelques millisecondes par tick).

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

if not navmesh or not navmesh.CreateNavArea then
    log("Navmesh : API absente, PNJ des addons sans chemins sur le terrain Minecraft")
    return
end

local CHUNK = 8
local BUDGET = 0.002 -- secondes de travail par tick
local navChunks = {} -- clé -> { sig, areas = { {area, x1, z1, x2, z2, y} } }
local cellArea = {} -- "x z y" -> zone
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
    return a ~= 49 and b ~= 49 and a ~= 53 and b ~= 53 and a ~= 51 and a ~= 52 -- ni lave ni feu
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

-- Rectangles de surfaces praticables du morceau (cases de t), à chaque hauteur.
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
                    local by = t.minY + y + 1 -- dessus du bloc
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
                        log("Navmesh : création de zone impossible (" .. tostring(area) .. ")")
                    end
                end
            end
            coroutine.yield()
        end
    end
    return areas
end

-- Liaisons : chaque case de bord regarde ses 4 voisines, de 1 bloc plus haut à 3 plus bas.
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
                log("Navmesh : erreur " .. tostring(a))
                job = nil
            elseif coroutine.status(job.co) == "dead" then
                if a and a > 0 then
                    log(string.format("Navmesh : %d morceau(x) refait(s), %d liaison(s), en %.1f s",
                        a, b or 0, SysTime() - job.started))
                end
                job = nil
            end
        end
        return
    end
    local t, base = GC.Terrain, GC.Base()
    -- Au plus toutes les 10 s : moins de travail, et moins de zones retirées sous les pieds des PNJ.
    if not t or not base or t.seq == lastSeq or CurTime() - lastBuild < 15 then return end
    -- Sans PNJ ni nextbot, pas besoin de chemins : on ne calcule rien (gros gain dans les villes).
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
log("Navmesh GarryCraft prêt (PNJ des addons sur le terrain Minecraft)")
