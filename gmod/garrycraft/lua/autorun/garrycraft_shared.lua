-- GarryCraft, code commun au client et au serveur de Garry's Mod.
-- Conversion des coordonnées Minecraft -> Source et lecture du terrain envoyé par Minecraft.

AddCSLuaFile()

GarryCraft = GarryCraft or {}
local GC = GarryCraft

GC.SCALE = 40 -- unités Source par bloc (un joueur fait 72 unités et 1,8 bloc)

-- Canal direct en mémoire partagée avec Minecraft (module binaire gmcl/gmsv_garrycraft_win64.dll,
-- dans garrysmod/lua/bin). Chaque ancien fichier de garrysmod/data/garrycraft a son emplacement ;
-- sans le module, ou si Minecraft ne bat plus, on lit et écrit les fichiers comme avant.
GC.LINK_SLOTS = {
    ["pose.txt"] = 0, ["pose_frame.txt"] = 1, ["render_seq.txt"] = 2, ["screen.txt"] = 3,
    ["terrain.txt"] = 4, ["light.txt"] = 5, ["events.txt"] = 6, ["mc_events.txt"] = 7,
    ["mobs.txt"] = 8, ["props.txt"] = 9, ["vehicle.txt"] = 10, ["npcs.txt"] = 11,
    ["redstone.txt"] = 12, ["world.txt"] = 13, ["gmod_en_jeu.txt"] = 14, ["terrain_far.txt"] = 15,
}
if not GarryCraftLink and util.IsBinaryModuleInstalled and util.IsBinaryModuleInstalled("garrycraft") then
    local ok, err = pcall(require, "garrycraft")
    if not ok then print("[GarryCraft] Module mémoire non chargé : " .. tostring(err)) end
end
local Link = GarryCraftLink
print("[GarryCraft] Canal mémoire avec Minecraft : " .. (Link and "module chargé" or "absent, fichiers texte"))

local function linkSlot(path)
    if not Link then return nil end
    local name = string.match(path, "([^/]+)$")
    return name and GC.LINK_SLOTS[name]
end

-- Minecraft est-il branché sur la mémoire (battement de moins de 1,5 s) ?
function GC.LinkActive()
    return Link ~= nil and Link.PeerAlive()
end

-- Contenu écrit par Minecraft : la mémoire si possible, sinon le fichier.
function GC.ReadData(path)
    local i = linkSlot(path)
    if i and Link.PeerAlive() then
        local s = Link.Read(i)
        if s and s ~= "" then return s end
    end
    return file.Read(path, "DATA")
end

local linkWritten = {}
-- Écrit pour Minecraft : la mémoire et le fichier (secours). render_seq.txt n'est lu que par le
-- compositeur, dans ce même processus : la mémoire suffit quand le module est là.
function GC.WriteData(path, s)
    local i = linkSlot(path)
    if i then
        linkWritten[i] = Link.Write(i, s) or nil
        if i == GC.LINK_SLOTS["render_seq.txt"] and linkWritten[i] then return end
    end
    file.Write(path, s)
end

-- Ajoute à la fin (files d'événements). Si la mémoire n'a pas pu suivre, elle est vidée et
-- Minecraft relit le fichier.
function GC.AppendData(path, s)
    local i = linkSlot(path)
    if i and linkWritten[i] then
        if not Link.Append(i, s) then
            Link.Write(i, "")
            linkWritten[i] = nil
        end
    end
    file.Append(path, s)
end

if Link then
    hook.Add("Think", "GarryCraft_LinkBeat", function() Link.Beat() end)
end

-- Numéro de séquence d'un emplacement (change à chaque écriture) ; nil sans canal mémoire.
function GC.LinkSeq(path)
    local i = linkSlot(path)
    if i and Link.PeerAlive() then return Link.Seq(i) end
    return nil
end

-- Rythme des échanges : à chaque tick avec le canal mémoire (lire ne coûte presque rien),
-- sinon toutes les « interval » secondes comme avec les fichiers.
local throttleNext = {}
function GC.Throttle(key, interval)
    if GC.LinkActive() then return true end
    local now = RealTime()
    if now < (throttleNext[key] or 0) then return false end
    throttleNext[key] = now + interval
    return true
end

-- Point de la map GMod où se trouve l'origine Minecraft (bloc de départ de la session).
-- Choisi par le serveur, en l'air au-dessus du sol de la map, puis partagé avec le client.
function GC.Base()
    if not GetGlobalBool("garrycraft_ready", false) then return nil end
    return GetGlobalVector("garrycraft_base")
end

-- Minecraft : X est, Y haut, Z sud. Source : X avant, Y gauche, Z haut.
-- (x, y, z) Minecraft -> (x, -z, y) Source, à l'échelle, par rapport à l'origine.
function GC.ToSource(base, x, y, z, ox, oy, oz)
    local s = GC.SCALE
    return Vector(base.x + (x - ox) * s, base.y - (z - oz) * s, base.z + (y - oy) * s)
end

-- Lit garrysmod/data/garrycraft/terrain.txt (écrit par le mod Minecraft).
-- Renvoie nil si le fichier est absent ou incomplet.
function GC.ReadTerrain()
    local s = GC.ReadData("garrycraft/terrain.txt")
    if not s then return nil end
    local nl = string.find(s, "\n", 1, true)
    if not nl then return nil end
    local h = string.Explode(" ", string.sub(s, 1, nl - 1))
    if h[1] ~= "GT1" or #h ~= 11 then return nil end
    local n = {}
    for i = 2, 11 do
        n[i] = tonumber(h[i])
        if not n[i] then return nil end
    end
    local t = { seq = n[2], ox = n[3], oy = n[4], oz = n[5],
        minX = n[6], minY = n[7], minZ = n[8], sx = n[9], sy = n[10], sz = n[11] }
    t.data = string.sub(s, nl + 1, nl + t.sx * t.sy * t.sz)
    if #t.data ~= t.sx * t.sy * t.sz then return nil end
    -- Formes des blocs partiels (barrières, dalles, escaliers, portes...) : « index x0 y0 z0 x1 y1 z1 »
    -- en seizièmes de bloc, boîtes séparées par « ; ». Index Minecraft : 0 = première case.
    t.shapes = {}
    local rest = string.sub(s, nl + t.sx * t.sy * t.sz + 2)
    for line in string.gmatch(rest, "[^\n]+") do
        local idx, boxes = string.match(line, "^(%d+) (.+)$")
        if idx then
            local list = {}
            for b in string.gmatch(boxes, "[^;]+") do
                local v = {}
                for n in string.gmatch(b, "%-?%d+") do v[#v + 1] = tonumber(n) / 16 end
                if #v == 6 then list[#list + 1] = v end
            end
            t.shapes[tonumber(idx) + 1] = { boxes = list, text = boxes }
        end
    end
    return t
end

-- Terrain lointain (FarTerrainLink de Minecraft) : une hauteur de sol par colonne, jusqu'à 160
-- blocs autour du joueur, hors de la zone détaillée. Renvoie nil si absent ou incomplet.
function GC.ReadFarTerrain()
    local s = GC.ReadData("garrycraft/terrain_far.txt")
    if not s then return nil end
    local nl = string.find(s, "\n", 1, true)
    if not nl then return nil end
    local h = string.Explode(" ", string.sub(s, 1, nl - 1))
    if h[1] ~= "GH1" or #h ~= 9 then return nil end
    local n = {}
    for i = 2, 9 do
        n[i] = tonumber(h[i])
        if not n[i] then return nil end
    end
    local f = { seq = n[2], ox = n[3], oy = n[4], oz = n[5], minX = n[6], minZ = n[7], size = n[8], baseY = n[9] }
    f.data = string.sub(s, nl + 1, nl + f.size * f.size * 3)
    if #f.data ~= f.size * f.size * 3 then return nil end
    return f
end

-- Colonne (x, z) Minecraft du terrain lointain : hauteur du dessus du sol (bloc où l'on se pose)
-- et nature (49 sol, 50 eau, 51 lave), ou nil si inconnue. L'eau et la lave n'arrêtent pas les
-- objets à leur surface : ils s'enfoncent un peu (on ne connaît pas le fond).
function GC.FarColumn(f, x, z)
    if not f then return nil end
    -- Colonnes déjà couvertes par la zone détaillée (bloc par bloc, avec la vraie forme des
    -- barrières...) : le terrain lointain s'efface, sinon il y mettait un mur plein.
    local ex = f.exclude
    if ex and x >= ex[1] and x < ex[3] and z >= ex[2] and z < ex[4] then return nil end
    local ix, iz = x - f.minX, z - f.minZ
    if ix < 0 or iz < 0 or ix >= f.size or iz >= f.size then return nil end
    local i = (ix + iz * f.size) * 3 + 1
    local kind = string.byte(f.data, i + 2)
    if kind == 48 then return nil end
    local rel = tonumber(string.sub(f.data, i, i + 1), 16)
    if not rel then return nil end
    local top = f.baseY + rel
    if kind ~= 49 then top = top - 3 end
    return top, kind
end

-- Morceau de 16 x 16 colonnes du terrain lointain (aligné sur les chunks Minecraft) :
-- { x0, z0, grid[lx + lz * 16] = hauteur ou nil, minTop }, et sa signature (nil si vide).
GC.FAR_CHUNK = 16
function GC.FarChunk(f, cx, cz)
    local C = GC.FAR_CHUNK
    local x0, z0 = cx * C, cz * C
    local grid, parts, minTop = {}, {}, nil
    for lz = 0, C - 1 do
        for lx = 0, C - 1 do
            local top = GC.FarColumn(f, x0 + lx, z0 + lz)
            grid[lx + lz * C] = top
            parts[#parts + 1] = top or "-"
            if top and (not minTop or top < minTop) then minTop = top end
        end
    end
    if not minTop then return nil, nil end
    return { x0 = x0, z0 = z0, grid = grid, minTop = minTop }, table.concat(parts, ",")
end

-- Colonnes de même hauteur regroupées en rectangles {x1, z1, x2, z2, top} (blocs, max exclu).
function GC.FarChunkRects(chunk)
    local C, grid, used, rects = GC.FAR_CHUNK, chunk.grid, {}, {}
    for lz = 0, C - 1 do
        for lx = 0, C - 1 do
            local k = lx + lz * C
            local top = grid[k]
            if top and not used[k] then
                local lx2 = lx
                while lx2 + 1 < C and not used[lx2 + 1 + lz * C] and grid[lx2 + 1 + lz * C] == top do
                    lx2 = lx2 + 1
                end
                local lz2 = lz
                while lz2 + 1 < C do
                    local ok = true
                    for xx = lx, lx2 do
                        local kk = xx + (lz2 + 1) * C
                        if used[kk] or grid[kk] ~= top then ok = false break end
                    end
                    if not ok then break end
                    lz2 = lz2 + 1
                end
                for zz = lz, lz2 do
                    for xx = lx, lx2 do used[xx + zz * C] = true end
                end
                rects[#rects + 1] = { chunk.x0 + lx, chunk.z0 + lz, chunk.x0 + lx2 + 1, chunk.z0 + lz2 + 1, top }
            end
        end
    end
    return rects
end

-- Triangles (positions monde Source, 3 par triangle) de toutes les faces de blocs solides
-- qui touchent de l'air. Les faces au bord de la zone envoyée sont omises.
-- (x0, z0, x1, z1) : facultatif, seulement les colonnes de cette plage (cases, max exclu) ; les
-- voisines hors plage comptent quand même pour savoir si une face touche l'air.
function GC.TerrainTriangles(t, base, x0, z0, x1, z1)
    local sx, sy, sz, data = t.sx, t.sy, t.sz, t.data
    local byte = string.byte
    local function solid(x, y, z)
        return byte(data, 1 + x + z * sx + y * sx * sz) == 49 -- '1'
    end
    local function exposed(x, y, z)
        if x < 0 or y < 0 or z < 0 or x >= sx or y >= sy or z >= sz then return false end
        return not solid(x, y, z)
    end

    local tris = {}
    local n = 0
    local ox, oy, oz = t.ox, t.oy, t.oz
    local function corner(x, y, z)
        return GC.ToSource(base, x, y, z, ox, oy, oz)
    end
    local function quad(a, b, c, d)
        tris[n + 1], tris[n + 2], tris[n + 3] = a, b, c
        tris[n + 4], tris[n + 5], tris[n + 6] = a, c, d
        n = n + 6
    end

    x0, z0, x1, z1 = x0 or 0, z0 or 0, x1 or sx, z1 or sz
    local shapes = t.shapes or {}
    local function box(bx, by, bz, b)
        local ax, ay, az, cx, cy, cz = bx + b[1], by + b[2], bz + b[3], bx + b[4], by + b[5], bz + b[6]
        quad(corner(ax, cy, az), corner(cx, cy, az), corner(cx, cy, cz), corner(ax, cy, cz))
        quad(corner(ax, ay, az), corner(ax, ay, cz), corner(cx, ay, cz), corner(cx, ay, az))
        quad(corner(cx, ay, az), corner(cx, ay, cz), corner(cx, cy, cz), corner(cx, cy, az))
        quad(corner(ax, ay, az), corner(ax, cy, az), corner(ax, cy, cz), corner(ax, ay, cz))
        quad(corner(ax, ay, cz), corner(ax, cy, cz), corner(cx, cy, cz), corner(cx, ay, cz))
        quad(corner(ax, ay, az), corner(cx, ay, az), corner(cx, cy, az), corner(ax, cy, az))
    end
    for y = 0, sy - 1 do
        for z = z0, z1 - 1 do
            for x = x0, x1 - 1 do
                local sh = shapes[1 + x + z * sx + y * sx * sz]
                if sh then
                    -- Bloc partiel : sa vraie forme (poteaux et traverses d'une barrière...).
                    for _, b in ipairs(sh.boxes) do box(t.minX + x, t.minY + y, t.minZ + z, b) end
                end
                if solid(x, y, z) then
                    local bx, by, bz = t.minX + x, t.minY + y, t.minZ + z
                    if exposed(x, y + 1, z) then
                        quad(corner(bx, by + 1, bz), corner(bx + 1, by + 1, bz),
                            corner(bx + 1, by + 1, bz + 1), corner(bx, by + 1, bz + 1))
                    end
                    if exposed(x, y - 1, z) then
                        quad(corner(bx, by, bz), corner(bx, by, bz + 1),
                            corner(bx + 1, by, bz + 1), corner(bx + 1, by, bz))
                    end
                    if exposed(x + 1, y, z) then
                        quad(corner(bx + 1, by, bz), corner(bx + 1, by, bz + 1),
                            corner(bx + 1, by + 1, bz + 1), corner(bx + 1, by + 1, bz))
                    end
                    if exposed(x - 1, y, z) then
                        quad(corner(bx, by, bz), corner(bx, by + 1, bz),
                            corner(bx, by + 1, bz + 1), corner(bx, by, bz + 1))
                    end
                    if exposed(x, y, z + 1) then
                        quad(corner(bx, by, bz + 1), corner(bx, by + 1, bz + 1),
                            corner(bx + 1, by + 1, bz + 1), corner(bx + 1, by, bz + 1))
                    end
                    if exposed(x, y, z - 1) then
                        quad(corner(bx, by, bz), corner(bx + 1, by, bz),
                            corner(bx + 1, by + 1, bz), corner(bx, by + 1, bz))
                    end
                end
            end
        end
    end
    return tris
end

-- Blocs solides regroupés en grandes boîtes (fusion gloutonne) : un sol plat de 33 x 33 blocs
-- devient une seule boîte. Chaque boîte = {minX, minY, minZ, maxX, maxY, maxZ} en blocs
-- Minecraft (max exclu). Le moteur physique de GMod gère bien mieux des boîtes que des triangles.
function GC.TerrainBoxes(t)
    local sx, sy, sz, data = t.sx, t.sy, t.sz, t.data
    local byte = string.byte
    local used = {}
    local function index(x, y, z) return 1 + x + z * sx + y * sx * sz end
    local function free(x, y, z)
        local i = index(x, y, z)
        local c = byte(data, i)
        return (c == 49 or c == 53) and not used[i] -- '1' plein, '5' partiel : collision pour les deux
    end

    local boxes = {}
    for y = 0, sy - 1 do
        for z = 0, sz - 1 do
            for x = 0, sx - 1 do
                if free(x, y, z) then
                    -- 1) étendre en X
                    local x2 = x
                    while x2 + 1 < sx and free(x2 + 1, y, z) do x2 = x2 + 1 end
                    -- 2) étendre en Z tant que toute la rangée est libre
                    local z2 = z
                    while z2 + 1 < sz do
                        local ok = true
                        for xx = x, x2 do
                            if not free(xx, y, z2 + 1) then ok = false break end
                        end
                        if not ok then break end
                        z2 = z2 + 1
                    end
                    -- 3) étendre en Y tant que toute la couche est libre
                    local y2 = y
                    while y2 + 1 < sy do
                        local ok = true
                        for zz = z, z2 do
                            for xx = x, x2 do
                                if not free(xx, y2 + 1, zz) then ok = false break end
                            end
                            if not ok then break end
                        end
                        if not ok then break end
                        y2 = y2 + 1
                    end
                    for yy = y, y2 do
                        for zz = z, z2 do
                            for xx = x, x2 do used[index(xx, yy, zz)] = true end
                        end
                    end
                    boxes[#boxes + 1] = { t.minX + x, t.minY + y, t.minZ + z,
                        t.minX + x2 + 1, t.minY + y2 + 1, t.minZ + z2 + 1 }
                end
            end
        end
    end
    return boxes
end

-- Inverse de ToSource : point Source -> coordonnées Minecraft (nombres à virgule).
function GC.ToMinecraft(base, v, ox, oy, oz)
    local s = GC.SCALE
    return ox + (v.x - base.x) / s, oy + (v.z - base.z) / s, oz - (v.y - base.y) / s
end

-- Contenu du bloc Minecraft où se trouve un point Source, d'après le terrain reçu :
-- 49 '1' solide, 50 '2' eau, 51 '3' lave, 52 '4' feu, 48 '0' air (ou hors de la zone connue).
function GC.TerrainCode(t, base, pos)
    if not t or not base then return 48 end
    local x, y, z = GC.ToMinecraft(base, pos, t.ox, t.oy, t.oz)
    local ix, iy, iz = math.floor(x) - t.minX, math.floor(y) - t.minY, math.floor(z) - t.minZ
    if ix < 0 or iy < 0 or iz < 0 or ix >= t.sx or iy >= t.sy or iz >= t.sz then return 48 end
    return string.byte(t.data, 1 + ix + iz * t.sx + iy * t.sx * t.sz) or 48
end

-- Compatibilité avec les addons du Workshop : pour eux, le terrain Minecraft EST le monde.
-- Les addons testent souvent « tr.HitWorld » (outils, grappins, pas, impacts, placement...) ou
-- tracent en « brush only » (le sol de la map seulement) : le terrain, une entité invisible,
-- passait alors inaperçu. Toutes les traces Lua (dont ply:GetEyeTrace) le rapportent désormais
-- comme le monde. GarryCraft lui-même utilise les traces brutes (GC.RawTraceLine/Hull).
GC.RawTraceLine = GC.RawTraceLine or util.TraceLine
GC.RawTraceHull = GC.RawTraceHull or util.TraceHull
local BRUSH_ONLY = {
    [MASK_SOLID_BRUSHONLY] = true, [MASK_PLAYERSOLID_BRUSHONLY] = true,
    [MASK_NPCSOLID_BRUSHONLY] = true, [MASK_NPCWORLDSTATIC] = true,
}
local function isTerrain(e)
    return IsValid(e) and e:GetClass() == "garrycraft_terrain"
end
-- Texture de « monde » pour les blocs : beaucoup d'addons (pistolet à portails, décalques,
-- grappins...) refusent une surface « **studio** » (celle d'un objet).
local BLOCK_TEXTURE = "MINECRAFT/BLOCK"
local function asWorld(tr)
    tr.Entity = game.GetWorld()
    tr.HitWorld = true
    tr.HitNonWorld = false
    tr.HitSky = false
    tr.HitNoDraw = false
    if tr.HitTexture == nil or tr.HitTexture == "**studio**" then tr.HitTexture = BLOCK_TEXTURE end
    if tr.MatType == nil or tr.MatType == 0 then tr.MatType = MAT_CONCRETE end
end

-- Pour les addons, l'entité du terrain EST le monde (projectiles qui touchent un bloc, tests
-- « ent:IsWorld() » dans PhysicsCollide / Touch...).
do
    local meta = FindMetaTable("Entity")
    if meta and not GC.RawIsWorld then
        GC.RawIsWorld = meta.IsWorld
        meta.IsWorld = function(self)
            if GC.RawIsWorld(self) then return true end
            return IsValid(self) and self:GetClass() == "garrycraft_terrain"
        end
    end
end
-- Côté client, le terrain n'a pas de collision (elle n'existe que sur le serveur) : les effets des
-- addons (étincelles, douilles, traces au sol, impacts...) traversaient les blocs. On lance donc
-- le rayon dans la grille de blocs reçue de Minecraft (pas à pas, case par case) et on garde le
-- point le plus proche entre ce rayon et la trace du moteur.
local function voxelHit(startPos, endPos)
    local t, base = GC.ClientTerrain, GC.Base and GC.Base()
    if not t or not base then return nil end
    local sx, sy, sz, data, byte = t.sx, t.sy, t.sz, t.data, string.byte
    local x0, y0, z0 = GC.ToMinecraft(base, startPos, t.ox, t.oy, t.oz)
    local x1, y1, z1 = GC.ToMinecraft(base, endPos, t.ox, t.oy, t.oz)
    local dx, dy, dz = x1 - x0, y1 - y0, z1 - z0
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1e-6 then return nil end
    -- Entrée dans la zone (si le départ est dehors) : on coupe le rayon sur la boîte de la zone.
    local tmin, tmax = 0, 1
    local function clip(p, d, lo, hi)
        if math.abs(d) < 1e-9 then return p >= lo and p <= hi end
        local a, b = (lo - p) / d, (hi - p) / d
        if a > b then a, b = b, a end
        if a > tmin then tmin = a end
        if b < tmax then tmax = b end
        return tmin <= tmax
    end
    if not clip(x0, dx, t.minX, t.minX + sx) or not clip(y0, dy, t.minY, t.minY + sy)
        or not clip(z0, dz, t.minZ, t.minZ + sz) then return nil end
    local f = tmin + 1e-5
    local px, py, pz = x0 + dx * f, y0 + dy * f, z0 + dz * f
    local ix, iy, iz = math.floor(px), math.floor(py), math.floor(pz)
    local stepX, stepY, stepZ = dx > 0 and 1 or -1, dy > 0 and 1 or -1, dz > 0 and 1 or -1
    local function first(p, i, d, step)
        if math.abs(d) < 1e-9 then return math.huge, math.huge end
        local nextB = step > 0 and (i + 1) or i
        return (nextB - p) / d + f, math.abs(1 / d)
    end
    local tX, dX = first(px, ix, dx, stepX)
    local tY, dY = first(py, iy, dy, stepY)
    local tZ, dZ = first(pz, iz, dz, stepZ)
    local nx, ny, nz = 0, 0, 0
    local cur = f
    local startInside = tmin <= 0 -- un rayon qui part de l'intérieur d'un bloc ne s'y arrête pas
    for step = 1, 256 do
        local cx, cy, cz = ix - t.minX, iy - t.minY, iz - t.minZ
        if cx < 0 or cy < 0 or cz < 0 or cx >= sx or cy >= sy or cz >= sz then return nil end
        if byte(data, 1 + cx + cz * sx + cy * sx * sz) == 49 and not (startInside and step == 1) then
            if cur > tmax then return nil end
            return cur, Vector(nx, -nz, ny) -- normale Minecraft (x, y, z) -> Source (x, -z, y)
        end
        if tX < tY and tX < tZ then
            cur, ix, tX, nx, ny, nz = tX, ix + stepX, tX + dX, -stepX, 0, 0
        elseif tY < tZ then
            cur, iy, tY, nx, ny, nz = tY, iy + stepY, tY + dY, 0, -stepY, 0
        else
            cur, iz, tZ, nx, ny, nz = tZ, iz + stepZ, tZ + dZ, 0, 0, -stepZ
        end
        if cur > tmax then return nil end
    end
    return nil
end

local function compatTrace(raw, hull)
    return function(t)
        local tr = raw(t)
        if tr == nil and type(t) == "table" then tr = t.output end
        if type(tr) ~= "table" or type(t) ~= "table" then return tr end
        if CLIENT and GC.ClientTerrain and t.start and t.endpos then
            local frac, normal = voxelHit(t.start, t.endpos)
            if frac and (not tr.Hit or frac < tr.Fraction) then
                tr.Hit, tr.Fraction, tr.HitNormal = true, frac, normal
                tr.HitPos = t.start + (t.endpos - t.start) * frac
                tr.HitTexture, tr.MatType = BLOCK_TEXTURE, MAT_DIRT
                asWorld(tr)
                return tr
            end
        end
        if isTerrain(tr.Entity) then
            asWorld(tr)
        elseif SERVER and GC.TerrainPresent and t.mask and BRUSH_ONLY[t.mask] and not t.ignoreworld then
            -- Trace « monde seulement » : on cherche aussi le terrain Minecraft, et le plus proche gagne.
            local t2 = { start = t.start, endpos = t.endpos, mask = MASK_SOLID, ignoreworld = true,
                filter = isTerrain }
            if hull then t2.mins, t2.maxs = t.mins, t.maxs end
            local tr2 = raw(t2)
            if tr2 and tr2.Hit and (not tr.Hit or tr2.Fraction < tr.Fraction) then
                for k, v in pairs(tr2) do tr[k] = v end
                asWorld(tr)
            end
        end
        return tr
    end
end
util.TraceLine = compatTrace(GC.RawTraceLine, false)
util.TraceHull = compatTrace(GC.RawTraceHull, true)

-- Tool Gun sur un bloc Minecraft : le terrain est remplacé par le « monde » de GMod, un point
-- d'ancrage fixe (le terrain est reconstruit 4 fois par seconde : une liaison avec lui serait
-- coupée aussitôt). Cordes, soudures, propulseurs, roues... s'accrochent ainsi aux blocs.
-- (Côté serveur, une liaison dont le bloc d'ancrage est cassé est retirée : garrycraft_world.lua.)
hook.Add("CanTool", "GarryCraft_ToolOnBlocks", function(ply, tr, toolname)
    if tr and IsValid(tr.Entity) and tr.Entity:GetClass() == "garrycraft_terrain" then
        tr.Entity = game.GetWorld()
        tr.HitWorld = true
        tr.HitNonWorld = false
        tr.PhysicsBone = 0
    end
end)


-- « Mode corps GMod » : certaines armes d'addons pilotent tout le corps du joueur (déplacements,
-- animations, caméra à l'épaule : Metal Gear Solid V...). Avec elles en main, c'est le joueur GMod
-- qui marche (vraie physique de GMod sur le terrain Minecraft) et le joueur Minecraft le suit,
-- comme au volant d'un véhicule ; la caméra de Minecraft prend celle de l'addon.
GC.BODY_WEAPONS = GC.BODY_WEAPONS or {}
function GC.BodyMode(ply)
    if not IsValid(ply) or not ply:IsPlayer() or not ply:Alive() or ply:InVehicle() then return false end
    if MGSVSnake and MGSVSnake.Active then
        local ok, on = pcall(MGSVSnake.Active, ply)
        if ok and on then return true end
    end
    local w = ply:GetActiveWeapon()
    return IsValid(w) and GC.BODY_WEAPONS[w:GetClass()] == true
end
