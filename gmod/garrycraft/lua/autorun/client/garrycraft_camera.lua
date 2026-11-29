-- GarryCraft, côté client de Garry's Mod.
-- Étape 1 : la caméra suit le joueur Minecraft (pose lue dans garrysmod/data/garrycraft/pose.txt).
-- Étape 2 : fond de couleur clé presque noire (rendu transparent par le mod Minecraft) : la map
--           de GMod est effacée juste après avoir été dessinée, tout le reste s'affiche.
-- Étape 3 : le terrain Minecraft cache les objets qui sont derrière un mur.
-- Étapes 4 à 6 : armes de GMod (Physgun, Tool Gun, armes de HL2...) et menu Q pilotés depuis
--           Minecraft.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local STALE_AFTER = 0.5   -- secondes sans nouvelle pose avant de rendre la caméra normale
local POSE_FILE = "garrycraft/pose.txt"
local SPAWN_DISTANCE = 3  -- blocs devant la caméra

local pose            -- dernière pose valide
local lastSeq = -1
local lastFresh = 0   -- RealTime() de la dernière pose nouvelle
local badLines = 0   -- lignes illisibles d'affilée
local seenSpawn, seenClear -- derniers compteurs de touches G et H traités
local seenSecondary, seenWheel, seenSlot -- clic droit, molette et touches 1 à 6 déjà traités
local physgunOn = false
local menuOpen = false

-- Journal partagé avec le serveur : garrysmod/data/garrycraft/journal.txt (lu par le diagnostic).
file.CreateDir("garrycraft")
local function log(msg)
    msg = "[client] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

local cvDebug = CreateClientConVar("garrycraft_debug", "0", false, false, "Affiche la pose reçue")
local cvOverlay = CreateClientConVar("garrycraft_overlay", "1", false, false,
    "1 = n'afficher que les objets sur fond magenta (superposition sur Minecraft)")

-- Deux sources de pose écrites par Minecraft :
--   pose.txt       : la pose de l'image que Minecraft est en train de dessiner (la plus récente) ;
--   pose_frame.txt : la pose de la dernière image envoyée au compositeur (une ou deux images plus
--                    ancienne, car la copie de l'image est asynchrone).
-- Quand le compositeur est actif, on dessine avec pose_frame.txt et on écrit son numéro dans
-- render_seq.txt : le compositeur affiche alors exactement l'image Minecraft de cette pose, et les
-- objets de GMod restent collés au monde même en tournant vite.
local FRAME_FILE = "garrycraft/pose_frame.txt"
local frameSeq, frameFreshAt = -1, 0

local function parsePose(s)
    if not s then return nil end
    local p = string.Explode(" ", string.Trim(s))
    if #p ~= 30 or p[1] ~= "GC9" or p[30] ~= "E" then return nil, p end
    local seq = tonumber(p[2])
    if not seq then return nil, p end
    return p, seq
end

local compositorActive = false -- le compositeur (ReShade) met l'image de Minecraft dans GMod
function GC.CompositorActive() return compositorActive end

local function readPose()
    -- Pose de l'image du compositeur, si elle avance (compositeur actif).
    local fp, fseq = parsePose(GC.ReadData(FRAME_FILE))
    if fp and fseq ~= frameSeq then
        if frameSeq ~= -1 then frameFreshAt = RealTime() end
        frameSeq = fseq
    end
    local useFrame = fp and RealTime() - frameFreshAt < 0.3
    compositorActive = useFrame and true or false

    local p, seq
    if useFrame then
        p, seq = fp, fseq
    else
        local bad
        p, seq = parsePose(GC.ReadData(POSE_FILE))
        if not p then
            -- Ligne incomplète (en cours d'écriture) ou d'une autre version du mod : ignorée.
            -- Si ça dure, c'est que les versions ne correspondent pas : on le note une fois.
            bad = seq
            badLines = badLines + 1
            if badLines == 200 then
                local fields = type(bad) == "table" and bad or {}
                log("Ligne de Minecraft illisible (" .. #fields .. " champs, " .. tostring(fields[1]) ..
                    ") : le mod Minecraft et l'addon GMod ne sont peut-être pas de la même version")
            end
            return
        end
    end
    badLines = 0

    if lastSeq == -1 then
        -- Première lecture : ce fichier peut dater d'une ancienne session de Minecraft.
        -- On attend qu'il change pour considérer Minecraft comme actif.
        lastSeq = seq
        return
    end
    if seq ~= lastSeq then
        if seq + 600 < lastSeq then
            -- Le numéro repart de zéro : Minecraft a été relancé. Les compteurs aussi.
            seenSpawn, seenClear, seenSecondary, seenWheel, seenSlot = nil, nil, nil, nil, nil
            log("Minecraft a été relancé : compteurs remis à zéro")
        elseif seq < lastSeq then
            return -- pose un peu plus ancienne (changement de source) : on garde la nôtre
        end
        lastSeq = seq
        lastFresh = RealTime()
    end

    local v = {}
    for i = 3, 29 do
        v[i] = tonumber(p[i])
        if not v[i] then return end
    end
    pose = { seq = seq, x = v[3], y = v[4], z = v[5], yaw = v[6], pitch = v[7], fov = v[8],
        firstPerson = v[9] == 1, spawn = v[10], clear = v[11],
        physgun = v[12] == 1, attack = v[13] == 1, secondary = v[14], reload = v[15] == 1,
        wheel = v[16], menu = v[17] == 1, slotCount = v[18], slot = v[19],
        ox = v[20], oy = v[21], oz = v[22], keys = v[23],
        bodyX = v[24], bodyY = v[25], bodyZ = v[26], bodyYaw = v[27], speed = v[28],
        crouch = bit.band(v[29], 1) ~= 0, onGround = bit.band(v[29], 2) ~= 0, flying = bit.band(v[29], 4) ~= 0 }
end

-- Pour les autres scripts du client (attraper les mobs, etc.).
function GC.ClientPose() return pose end
function GC.ClientActive()
    return pose ~= nil and RealTime() - lastFresh < STALE_AFTER and GC.Base() ~= nil
end

local function active()
    return pose ~= nil and RealTime() - lastFresh < STALE_AFTER and GC.Base() ~= nil
end

local function overlay()
    return active() and cvOverlay:GetBool()
end

local function cameraPos()
    return GC.ToSource(GC.Base(), pose.x, pose.y, pose.z, pose.ox, pose.oy, pose.oz)
end

local function cameraAngles()
    return Angle(pose.pitch, -(pose.yaw + 90), 0)
end

-- Minecraft donne un champ de vision vertical ; CalcView attend l'horizontal d'un écran 4:3.
GC.CameraPos = cameraPos
GC.CameraAngles = cameraAngles

local function calcViewFov(vfov)
    return math.deg(2 * math.atan(math.tan(math.rad(vfov) / 2) * 4 / 3))
end

-- Touches G et H de Minecraft : on compare les compteurs reçus à ceux déjà traités.
local function handleKeys()
    if seenSpawn == nil then
        seenSpawn, seenClear = pose.spawn, pose.clear
        seenSecondary, seenWheel, seenSlot = pose.secondary, pose.wheel, pose.slotCount
        log("Compteurs de départ : G=" .. seenSpawn .. " H=" .. seenClear)
        return
    end
    if pose.spawn < seenSpawn or pose.clear < seenClear or pose.secondary < seenSecondary
        or pose.slotCount < seenSlot then
        seenSpawn, seenClear = pose.spawn, pose.clear
        seenSecondary, seenWheel, seenSlot = pose.secondary, pose.wheel, pose.slotCount
        log("Compteurs de Minecraft repartis de zéro : G=" .. seenSpawn)
    end
    if pose.spawn > seenSpawn then
        seenSpawn = pose.spawn
        local ang = cameraAngles()
        net.Start("garrycraft_spawn")
        net.WriteVector(cameraPos() + ang:Forward() * SPAWN_DISTANCE * GC.SCALE)
        net.WriteFloat(ang.y)
        net.SendToServer()
        log("Touche G n°" .. seenSpawn .. " reçue de Minecraft, demande envoyée au serveur")
    end
    -- Menu Q : Minecraft donne la main à GMod pendant que Q est maintenu ; on ouvre le vrai menu.
    if pose.menu ~= menuOpen then
        menuOpen = pose.menu
        if IsValid(g_SpawnMenu) then
            if menuOpen then g_SpawnMenu:Open() else g_SpawnMenu:Close() end
        end
        log(menuOpen and "Menu Q ouvert" or "Menu Q fermé")
    end

    -- Mode armes (touche X dans Minecraft) : le serveur donne les armes de GMod et sort le Physgun.
    if pose.physgun ~= physgunOn then
        physgunOn = pose.physgun
        net.Start("garrycraft_physgun")
        net.WriteBool(physgunOn)
        net.SendToServer()
        log(physgunOn and "Mode armes GMod activé" or "Mode armes GMod désactivé")
    end
    if pose.clear > seenClear then
        seenClear = pose.clear
        net.Start("garrycraft_clear")
        net.SendToServer()
        log("Touche H reçue de Minecraft, nettoyage demandé")
    end
end

-- Étape 3 : maillage du terrain, pour cacher les objets derrière les blocs Minecraft.
local terrainMeshes = {}
local terrainSeq
-- $nocull : les deux faces en un seul passage (deux fois moins de dessins qu'avant).
local depthMaterial = CreateMaterial("garrycraft_depth2", "UnlitGeneric", {
    ["$basetexture"] = "color/white",
    ["$nocull"] = 1,
})

local clearFarMeshes -- plus bas (terrain lointain)
local farSeqClient
-- Zone détaillée en morceaux de 8 x 8 colonnes : seuls les morceaux dont les blocs (ou ceux de leur
-- bordure) changent sont refaits.
local NEAR_CHUNK = 8
local nearMeshes = {} -- clé "minX minY minZ cx cz" -> { meshes, sig }

local function nearSig(t, x0, z0, x1, z1)
    local parts = {}
    local bx0, bz0 = math.max(0, x0 - 1), math.max(0, z0 - 1)
    local bx1, bz1 = math.min(t.sx, x1 + 1), math.min(t.sz, z1 + 1)
    local shapes = t.shapes or {}
    for y = 0, t.sy - 1 do
        for z = bz0, bz1 - 1 do
            local i = 1 + z * t.sx + y * t.sx * t.sz
            parts[#parts + 1] = string.sub(t.data, i + bx0, i + bx1 - 1)
            -- Formes des blocs partiels de la rangée (porte ouverte / fermée...).
            for x = math.max(x0, bx0), math.min(x1, bx1) - 1 do
                local sh = shapes[i + x]
                if sh then parts[#parts + 1] = "|" .. x .. ":" .. sh.text end
            end
        end
    end
    return table.concat(parts)
end

-- Le compositeur écrit la vraie profondeur de Minecraft : les maillages de profondeur du
-- terrain ne sont alors jamais dessinés. On ne les construit pas (gros gain d'images par seconde
-- dans les maps chargées : villes, forêts...), on garde seulement les données des blocs.
local function depthFromCompositor()
    return GarryCraftLink and GarryCraftLink.DepthActive and GarryCraftLink.DepthActive() or false
end
local meshesSkipped = false

local function rebuildTerrainMesh()
    local base = GC.Base()
    if not base then return end
    local t = GC.ReadTerrain()
    local skip = depthFromCompositor()
    if not skip and meshesSkipped then
        -- Le compositeur ne donne plus la profondeur : on reconstruit tout de suite.
        meshesSkipped = false
        t = t or GC.ClientTerrain
        farSeqClient = nil
    elseif not t or t.seq == terrainSeq then
        return
    end
    if not t then return end
    terrainSeq = t.seq
    local old = GC.ClientTerrain
    if old and old ~= t and (old.ox ~= t.ox or old.oy ~= t.oy or old.oz ~= t.oz) then clearFarMeshes() end
    GC.ClientTerrain = t -- utilisé aussi pour les impacts de balles (garrycraft_impacts.lua)
    farSeqClient = nil -- le terrain lointain se recale autour de la nouvelle zone détaillée
    if skip then
        if not meshesSkipped then
            meshesSkipped = true
            for _, m in pairs(nearMeshes) do for _, mesh in ipairs(m.meshes) do mesh:Destroy() end end
            nearMeshes, terrainMeshes = {}, {}
            clearFarMeshes()
        end
        return
    end

    local seen = {}
    -- Morceaux alignés sur la grille du monde : quand la zone se déplace de quelques blocs, les
    -- morceaux intérieurs gardent leur maillage.
    for wz = math.floor(t.minZ / NEAR_CHUNK) * NEAR_CHUNK, t.minZ + t.sz - 1, NEAR_CHUNK do
        for wx = math.floor(t.minX / NEAR_CHUNK) * NEAR_CHUNK, t.minX + t.sx - 1, NEAR_CHUNK do
            local x0, z0 = math.max(0, wx - t.minX), math.max(0, wz - t.minZ)
            local x1, z1 = math.min(t.sx, wx + NEAR_CHUNK - t.minX), math.min(t.sz, wz + NEAR_CHUNK - t.minZ)
            local key = wx .. " " .. wz .. " " .. t.ox .. " " .. t.oy .. " " .. t.oz
            seen[key] = true
            -- Signature en coordonnées absolues : un morceau intérieur reste identique quand la
            -- zone glisse à l'horizontale.
            local sig = t.minY .. " " .. (t.minX + x0) .. " " .. (t.minZ + z0) .. " " .. (t.minX + x1) .. " "
                .. (t.minZ + z1) .. " " .. (x0 > 0 and 1 or 0) .. (z0 > 0 and 1 or 0)
                .. (x1 < t.sx and 1 or 0) .. (z1 < t.sz and 1 or 0) .. " " .. nearSig(t, x0, z0, x1, z1)
            local m = nearMeshes[key]
            if not m or m.sig ~= sig then
                if m then for _, mesh in ipairs(m.meshes) do mesh:Destroy() end end
                local tris = GC.TerrainTriangles(t, base, x0, z0, x1, z1)
                local meshes = {}
                local CHUNK = 30000 -- sommets par maillage (multiple de 3)
                for first = 1, #tris, CHUNK do
                    local verts = {}
                    for i = first, math.min(first + CHUNK - 1, #tris) do
                        verts[#verts + 1] = { pos = tris[i] }
                    end
                    local mesh = Mesh(depthMaterial)
                    mesh:BuildFromTriangles(verts)
                    meshes[#meshes + 1] = mesh
                end
                nearMeshes[key] = { meshes = meshes, sig = sig }
            end
        end
    end
    for key, m in pairs(nearMeshes) do
        if not seen[key] then
            for _, mesh in ipairs(m.meshes) do mesh:Destroy() end
            nearMeshes[key] = nil
        end
    end
    terrainMeshes = {}
    for _, m in pairs(nearMeshes) do
        for _, mesh in ipairs(m.meshes) do terrainMeshes[#terrainMeshes + 1] = mesh end
    end
end

-- Terrain lointain (au-delà de la zone détaillée) : surface du sol en profondeur seule, pour que
-- les objets GMod soient cachés derrière les collines lointaines. Un maillage par morceau de
-- 16 x 16 colonnes, refait seulement quand ce morceau (ou sa bordure) change, quelques-uns par image.
local farMeshes = {} -- clé -> { mesh, sig }
local farPending = {}
local FAR_MESHES_PER_FRAME = 16

local function farChunkTris(f, chunk, base)
    local C = GC.FAR_CHUNK
    local ox, oy, oz = f.ox, f.oy, f.oz
    local verts = {}
    local function v(x, y, z) verts[#verts + 1] = { pos = GC.ToSource(base, x, y, z, ox, oy, oz) } end
    local function quad(a, b, c, d)
        v(a[1], a[2], a[3]) v(b[1], b[2], b[3]) v(c[1], c[2], c[3])
        v(a[1], a[2], a[3]) v(c[1], c[2], c[3]) v(d[1], d[2], d[3])
    end
    for _, r in ipairs(GC.FarChunkRects(chunk)) do
        local x1, z1, x2, z2, y = r[1], r[2], r[3], r[4], r[5]
        quad({ x1, y, z1 }, { x2, y, z1 }, { x2, y, z2 }, { x1, y, z2 })
    end
    -- Parois : chaque colonne plus haute que sa voisine porte la paroi entre les deux.
    for lz = 0, C - 1 do
        for lx = 0, C - 1 do
            local top = chunk.grid[lx + lz * C]
            if top then
                local x, z = chunk.x0 + lx, chunk.z0 + lz
                local n = GC.FarColumn(f, x + 1, z)
                if n and n < top then quad({ x + 1, n, z }, { x + 1, top, z }, { x + 1, top, z + 1 }, { x + 1, n, z + 1 }) end
                n = GC.FarColumn(f, x - 1, z)
                if n and n < top then quad({ x, n, z }, { x, n, z + 1 }, { x, top, z + 1 }, { x, top, z }) end
                n = GC.FarColumn(f, x, z + 1)
                if n and n < top then quad({ x, n, z + 1 }, { x, top, z + 1 }, { x + 1, top, z + 1 }, { x + 1, n, z + 1 }) end
                n = GC.FarColumn(f, x, z - 1)
                if n and n < top then quad({ x, n, z }, { x + 1, n, z }, { x + 1, top, z }, { x, top, z }) end
            end
        end
    end
    return verts
end

-- Signature d'un morceau avec sa bordure (les parois dépendent des colonnes voisines).
local function farBorderSig(f, chunk)
    local C = GC.FAR_CHUNK
    local parts = {}
    for i = -1, C do
        parts[#parts + 1] = GC.FarColumn(f, chunk.x0 - 1, chunk.z0 + i) or "-"
        parts[#parts + 1] = GC.FarColumn(f, chunk.x0 + C, chunk.z0 + i) or "-"
        parts[#parts + 1] = GC.FarColumn(f, chunk.x0 + i, chunk.z0 - 1) or "-"
        parts[#parts + 1] = GC.FarColumn(f, chunk.x0 + i, chunk.z0 + C) or "-"
    end
    return table.concat(parts, ",")
end

function clearFarMeshes()
    for _, m in pairs(farMeshes) do if m.mesh then m.mesh:Destroy() end end
    farMeshes, farPending, farSeqClient = {}, {}, nil
end

local function readFarTerrain()
    local f = GC.ReadFarTerrain()
    local t = GC.ClientTerrain
    if not f or f.seq == farSeqClient or not t then return end
    if f.ox ~= t.ox or f.oy ~= t.oy or f.oz ~= t.oz then return end -- ancien monde
    farSeqClient = f.seq
    f.exclude = { t.minX, t.minZ, t.minX + t.sx, t.minZ + t.sz } -- déjà dessiné bloc par bloc
    GC.ClientFarTerrain = f
    if meshesSkipped then return end -- profondeur donnée par le compositeur : pas de maillages
    local C = GC.FAR_CHUNK
    local seen, pending = {}, {}
    for cx = math.floor(f.minX / C), math.floor((f.minX + f.size - 1) / C) do
        for cz = math.floor(f.minZ / C), math.floor((f.minZ + f.size - 1) / C) do
            local chunk, sig = GC.FarChunk(f, cx, cz)
            if chunk then
                local key = cx .. " " .. cz
                seen[key] = true
                sig = sig .. "|" .. farBorderSig(f, chunk)
                local m = farMeshes[key]
                if not m or m.sig ~= sig then pending[key] = { chunk = chunk, sig = sig, f = f } end
            end
        end
    end
    for key, m in pairs(farMeshes) do
        if not seen[key] then
            if m.mesh then m.mesh:Destroy() end
            farMeshes[key] = nil
        end
    end
    farPending = pending
end

local function buildFarMeshes()
    local base = GC.Base()
    if not base or not next(farPending) then return end
    local n = 0
    for key, p in pairs(farPending) do
        farPending[key] = nil
        local old = farMeshes[key]
        if old and old.mesh then old.mesh:Destroy() end
        local verts = farChunkTris(p.f, p.chunk, base)
        local mesh
        if #verts > 0 then
            mesh = Mesh(depthMaterial)
            mesh:BuildFromTriangles(verts)
        end
        farMeshes[key] = { mesh = mesh, sig = p.sig }
        n = n + 1
        if n >= FAR_MESHES_PER_FRAME then break end
    end
end

-- Lecture de la pose, des touches et du terrain à chaque image, indépendamment du rendu.
local wasActive
local nextTerrain, nextCamPos, nextAliveWrite = 0, 0, 0
-- Ce que vise le joueur de près (hors terrain et boîtes de mobs Minecraft).
local function aimTrace(reach)
    local start = cameraPos()
    return GC.RawTraceLine({
        start = start,
        endpos = start + cameraAngles():Forward() * reach,
        filter = function(ent)
            if ent == LocalPlayer() then return false end
            local c = ent:GetClass()
            return c ~= "garrycraft_mob"
        end,
    })
end

-- Fichier vehicle.txt pour Minecraft : « GV3 seq auVolant viseUtilisable viseObjet [x y z] ».
--   auVolant : le joueur Minecraft est placé aux yeux du conducteur à chaque image ;
--   viseUtilisable : on vise de près un véhicule, un bouton, un objet ou un PNJ, et la touche E
--   sert alors à GMod (« utiliser ») au lieu d'ouvrir l'inventaire ;
--   viseObjet : on vise un objet GMod qu'un clic droit (main Minecraft) met dans l'inventaire.
local vehicleSeq, lastVehicleLine, wasDriving, wasBody = 0, nil, false, false

-- Vue calculée par les addons (CalcView de MGSV...) : capturée au passage pour la donner à
-- Minecraft en mode corps GMod. Chaque CalcView d'addon est enveloppé une fois.
local addonView, addonViewFrame = nil, 0
local addonFeet, addonViewTime, lastSentViewTime -- pieds et heure de la dernière vue capturée
local wrappedViews = setmetatable({}, { __mode = "k" })
local function wrapAddonViews()
    local t = hook.GetTable().CalcView
    if not t then return end
    local todo = {}
    for id, fn in pairs(t) do
        if isstring(id) and id ~= "GarryCraft_Camera" and isfunction(fn) and not wrappedViews[fn] then
            todo[id] = fn
        end
    end
    for id, fn in pairs(todo) do
        do
            local orig = fn
            local w = function(...)
                local r = orig(...)
                if istable(r) and isvector(r.origin) then
                    -- Pieds et caméra pris au même instant, avec l'heure : Minecraft les rejoue
                    -- en douceur (interpolation), quelle que soit la cadence de chaque jeu.
                    addonView, addonViewFrame = r, FrameNumber()
                    local me = LocalPlayer()
                    addonFeet = IsValid(me) and me:GetPos() or nil
                    addonViewTime = SysTime()
                end
                return r
            end
            wrappedViews[w] = true
            hook.Add("CalcView", id, w)
        end
    end
end
timer.Create("GarryCraft_WrapViews", 1, 0, wrapAddonViews)
local function writeVehicle()
    local ply = LocalPlayer()
    if not IsValid(ply) or not GC.Base() then return end
    local driving = ply:InVehicle()
    local body = not driving and GC.BodyMode(ply)
    local aim, aimProp = false, false
    if not driving then
        local tr = aimTrace(4.5 * GC.SCALE)
        local ent = tr.Entity
        local valid = IsValid(ent) and ent:GetClass() ~= "garrycraft_terrain"
        aim = valid and tr.Fraction * 4.5 * GC.SCALE <= 90
        -- Objet GMod qu'on peut ramasser dans l'inventaire Minecraft (clic droit, main Minecraft).
        aimProp = valid and (ent:GetClass() == "prop_physics" or ent:GetClass() == "garrycraft_block")
    end
    local state = (driving and "1" or body and "2" or "0") .. " " .. (aim and "1" or "0") .. " "
        .. (aimProp and "1" or "0")
    if not driving and not body and state == lastVehicleLine then return end -- rien de nouveau
    vehicleSeq = vehicleSeq + 1
    local line = "GV3 " .. vehicleSeq .. " " .. state
    if driving then
        local x, y, z = GC.ToMinecraft(GC.Base(), ply:EyePos(), pose.ox, pose.oy, pose.oz)
        line = line .. string.format(" %.4f %.4f %.4f", x, y, z)
    elseif body then
        -- Mode corps GMod : les pieds du joueur GMod, la caméra de l'addon (à l'épaule...) et
        -- l'heure (SysTime) de cet instant.
        local fresh = addonView and FrameNumber() - addonViewFrame < 30 and addonFeet
        local feet = fresh and addonFeet or ply:GetPos()
        local camPos = fresh and addonView.origin or ply:EyePos()
        local t = fresh and addonViewTime or SysTime()
        if t == lastSentViewTime then return end -- pas de nouvelle image : rien à envoyer
        lastSentViewTime = t
        local x, y, z = GC.ToMinecraft(GC.Base(), feet, pose.ox, pose.oy, pose.oz)
        local cx, cy, cz = GC.ToMinecraft(GC.Base(), camPos, pose.ox, pose.oy, pose.oz)
        line = line .. string.format(" %.4f %.4f %.4f %.4f %.4f %.4f %.6f", x, y, z, cx, cy, cz, t)
    end
    GC.WriteData("garrycraft/vehicle.txt", line .. "\n")
    if driving ~= wasDriving then
        wasDriving = driving
        log(driving and "Au volant (ZQSD, espace = frein, Maj = turbo, E = descendre)"
            or "Descendu du véhicule")
    end
    if body ~= wasBody then
        wasBody = body
        log(body and "Mode corps GMod (arme qui pilote le corps : " .. tostring(IsValid(ply:GetActiveWeapon())
            and ply:GetActiveWeapon():GetClass()) .. ")" or "Fin du mode corps GMod")
    end
    lastVehicleLine = state
end

-- Coups de la main Minecraft (mode armes coupé, touche X) : pioche, hache, épée... frappent
-- les objets et PNJ de GMod visés, 4 fois par seconde tant que le clic est maintenu.
local nextMine = 0
local function mineWithMinecraftHand()
    if pose.physgun or bit.band(pose.keys or 0, 128) == 0 then
        nextMine = 0
        return
    end
    local now = RealTime()
    if now < nextMine then return end
    nextMine = now + 0.25
    local tr = aimTrace(4.5 * GC.SCALE)
    local ent = tr.Entity
    if not IsValid(ent) or ent:GetClass() == "garrycraft_terrain" then return end
    net.Start("garrycraft_mine")
    net.WriteEntity(ent)
    net.WriteUInt(bit.band(bit.rshift(pose.keys or 0, 8), 63), 6)
    net.WriteVector(tr.HitPos)
    net.SendToServer()
end

hook.Add("Think", "GarryCraft_ReadPose", function()
    readPose()
    if active() ~= wasActive then
        wasActive = active()
        log(wasActive and "Minecraft détecté, la caméra suit" or "Plus de nouvelles de Minecraft")
    end
    if not active() or not IsValid(LocalPlayer()) then return end
    -- En solo, le menu Échap met GMod en pause : plus rien ne tombe. On le referme.
    if gui.IsGameUIVisible() then gui.HideGameUI() end
    handleKeys()

    local now = RealTime()
    -- Signal pour le mod Minecraft : « GMod est en jeu et suit la caméra ». Tant qu'il n'est
    -- pas là (menu principal, chargement), Minecraft laisse la fenêtre de GMod normale et cliquable.
    writeVehicle()
    mineWithMinecraftHand()
    if now > nextAliveWrite then
        nextAliveWrite = now + 0.25
        GC.WriteData("garrycraft/gmod_en_jeu.txt", tostring(lastSeq))
    end
    if now > nextTerrain then
        nextTerrain = now + 0.25
        rebuildTerrainMesh()
        readFarTerrain()
    end
    if now > nextCamPos then
        nextCamPos = now + 1 / 66 -- à chaque tick : le Physgun tire depuis les yeux du joueur
        net.Start("garrycraft_campos")
        -- Le joueur GMod est placé aux yeux du personnage : la caméra en vue à la première personne,
        -- la tête du corps Minecraft en vue à la troisième personne (sinon la lueur de son arme et
        -- le départ de ses tirs flotteraient près de la caméra, derrière le personnage).
        local eye = cameraPos()
        if not pose.firstPerson and pose.bodyX then
            eye = GC.ToSource(GC.Base(), pose.bodyX, pose.bodyY, pose.bodyZ, pose.ox, pose.oy, pose.oz)
                + Vector(0, 0, 64) -- pieds exactement sur ceux du corps Minecraft
        end
        net.WriteVector(eye)
        net.SendToServer()
    end
end)

-- Choix d'arme : réplique du sélecteur de GMod / Half-Life 2 (cases 1 à 6 en haut de l'écran,
-- icône jaune de l'arme). Molette ou touches 1 à 6 pour choisir, clic gauche pour confirmer.
-- (Les commandes du vrai sélecteur, invnext / slot1..., sont bloquées pour les addons.)
local SELECTION_TIMEOUT = 3 -- secondes sans action : le sélecteur se referme sans changer d'arme
local selectingUntil = 0
local selected -- arme en surbrillance dans le sélecteur
local confirming = false -- clic gauche utilisé pour confirmer : ne pas tirer tant qu'il est tenu

local function sortedWeapons(ply)
    local list = ply:GetWeapons()
    table.sort(list, function(a, b)
        if a:GetSlot() ~= b:GetSlot() then return a:GetSlot() < b:GetSlot() end
        return a:GetSlotPos() < b:GetSlotPos()
    end)
    return list
end

local function weaponName(wep)
    local name = wep:GetPrintName() or wep:GetClass()
    if name:sub(1, 1) == "#" then name = language.GetPhrase(name:sub(2)) end
    return name
end

local function startOrCurrent(ply)
    if RealTime() < selectingUntil and IsValid(selected) then return selected end
    return ply:GetActiveWeapon()
end

local function moveSelection(step)
    local ply = LocalPlayer()
    local list = sortedWeapons(ply)
    if #list == 0 then return end
    local from, index = startOrCurrent(ply), 1
    for i, w in ipairs(list) do
        if w == from then index = i end
    end
    selected = list[(index - 1 + step) % #list + 1]
    selectingUntil = RealTime() + SELECTION_TIMEOUT
    surface.PlaySound("common/wpn_moveselect.wav")
end

local function selectSlot(slot)
    local ply = LocalPlayer()
    local inSlot = {}
    for _, w in ipairs(sortedWeapons(ply)) do
        if w:GetSlot() == slot - 1 then inSlot[#inSlot + 1] = w end
    end
    if #inSlot == 0 then return end
    local from, nextIndex = startOrCurrent(ply), 1
    for i, w in ipairs(inSlot) do
        if w == from then nextIndex = i % #inSlot + 1 end
    end
    selected = inSlot[nextIndex]
    selectingUntil = RealTime() + SELECTION_TIMEOUT
    surface.PlaySound("common/wpn_moveselect.wav")
end

-- Icônes : la police d'icônes de Half-Life 2 pour ses armes, l'icône propre aux autres (Tool Gun...).
surface.CreateFont("GarryCraft_WeaponIcons", { font = "HalfLife2", size = 96, weight = 0,
    antialias = true, additive = true })
surface.CreateFont("GarryCraft_WeaponName", { font = "Verdana", size = 14, weight = 700 })
surface.CreateFont("GarryCraft_SlotNumber", { font = "Verdana", size = 18, weight = 700 })
local HL2_ICONS = {
    weapon_crowbar = "c", weapon_pistol = "d", weapon_357 = "e", weapon_smg1 = "a",
    weapon_ar2 = "l", weapon_shotgun = "b", weapon_crossbow = "g", weapon_frag = "k",
    weapon_rpg = "i", weapon_physcannon = "m", weapon_bugbait = "j", weapon_stunstick = "n",
    weapon_slam = "o", weapon_physgun = "h",
}
local YELLOW = Color(255, 220, 0)
-- Couleurs opaques : une couleur semi-transparente se mélangerait au fond et deviendrait sombre.
local BOX, BOX_SELECTED = Color(48, 58, 70), Color(62, 78, 96)

local function drawIcon(wep, x, y, w, h)
    local char = HL2_ICONS[wep:GetClass()]
    if char then
        draw.SimpleText(char, "GarryCraft_WeaponIcons", x + w / 2, y + h / 2 - 8, YELLOW,
            TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    elseif wep.DrawWeaponSelection then
        wep:DrawWeaponSelection(x, y, w, h - 16, 255)
    end
end

local function drawWeaponSelection()
    local ply = LocalPlayer()
    local list = sortedWeapons(ply)
    local bySlot = {}
    for _, w in ipairs(list) do
        local s = w:GetSlot() + 1
        bySlot[s] = bySlot[s] or {}
        table.insert(bySlot[s], w)
    end
    local small, wide, tall, gap = 48, 170, 120, 8
    local selectedSlot = IsValid(selected) and selected:GetSlot() + 1 or 0
    local total = 5 * (small + gap) + wide
    local x, y = ScrW() / 2 - total / 2, 24
    for s = 1, 6 do
        if s == selectedSlot then
            local wy = y
            for _, w in ipairs(bySlot[s] or {}) do
                if w == selected then
                    draw.RoundedBox(8, x, wy, wide, tall, BOX_SELECTED)
                    drawIcon(w, x, wy, wide, tall)
                    draw.SimpleText(weaponName(w), "GarryCraft_WeaponName", x + wide / 2, wy + tall - 14,
                        YELLOW, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
                    wy = wy + tall + gap
                else
                    draw.RoundedBox(8, x, wy, wide, 32, BOX)
                    draw.SimpleText(weaponName(w), "GarryCraft_WeaponName", x + wide / 2, wy + 16,
                        YELLOW, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
                    wy = wy + 32 + gap
                end
            end
            draw.SimpleText(tostring(s), "GarryCraft_SlotNumber", x + 8, y + 6, YELLOW)
            x = x + wide + gap
        else
            draw.RoundedBox(8, x, y, small, small, BOX)
            draw.SimpleText(tostring(s), "GarryCraft_SlotNumber", x + 8, y + 6, YELLOW)
            x = x + small + gap
        end
    end
end

-- Les commandes envoyées au serveur GMod reprennent la visée et les touches de Minecraft :
-- ce sont les vraies armes de GMod qui tirent, attrapent, soudent...
local secondaryUntil = 0
local flashHeld = false
local pendingWeapon, pendingUntil = nil, 0 -- arme confirmée, pas encore en main
-- Touches envoyées par Minecraft (positions physiques, ZQSD en AZERTY).
local KEY_FORWARD, KEY_BACK, KEY_LEFT, KEY_RIGHT = 1, 2, 4, 8
local KEY_JUMP, KEY_SPEED, KEY_USE = 16, 32, 64
local function keyHeld(bit_) return bit.band(pose.keys or 0, bit_) ~= 0 end

hook.Add("CreateMove", "GarryCraft_Input", function(cmd)
    if not active() then return end
    cmd:ClearMovement()
    local buttons = 0
    -- E (quand on vise quelque chose d'utilisable) ou V : « utiliser » de GMod.
    if keyHeld(KEY_USE) then buttons = bit.bor(buttons, IN_USE) end

    local ply = LocalPlayer()
    if IsValid(ply) and ply:InVehicle() then
        -- Au volant : ZQSD conduisent, espace = frein à main, Maj = turbo, clic = arme du véhicule,
        -- E = descendre.
        local fwd, side = 0, 0
        if keyHeld(KEY_FORWARD) then buttons = bit.bor(buttons, IN_FORWARD) fwd = fwd + 10000 end
        if keyHeld(KEY_BACK) then buttons = bit.bor(buttons, IN_BACK) fwd = fwd - 10000 end
        if keyHeld(KEY_LEFT) then buttons = bit.bor(buttons, IN_MOVELEFT) side = side - 10000 end
        if keyHeld(KEY_RIGHT) then buttons = bit.bor(buttons, IN_MOVERIGHT) side = side + 10000 end
        if keyHeld(KEY_JUMP) then buttons = bit.bor(buttons, IN_JUMP) end
        if keyHeld(KEY_SPEED) then buttons = bit.bor(buttons, IN_SPEED) end
        if pose.attack then buttons = bit.bor(buttons, IN_ATTACK) end
        cmd:SetForwardMove(fwd)
        cmd:SetSideMove(side)
        -- Dans un véhicule, les angles de vue sont relatifs au véhicule.
        local veh = ply:GetVehicle()
        local ang = cameraAngles()
        if IsValid(veh) then
            local _, rel = WorldToLocal(vector_origin, ang, vector_origin, veh:GetAngles())
            ang = rel
        end
        cmd:SetViewAngles(ang)
        cmd:SetButtons(buttons)
        return
    end
    cmd:SetViewAngles(cameraAngles())
    if GC.BodyMode(ply) then
        -- Mode corps GMod : les touches de Minecraft font marcher le joueur GMod. Espace = saut,
        -- Maj = s'accroupir (maintenir : à plat ventre selon l'addon), Ctrl = sprint, Alt = marcher.
        local fwd, side = 0, 0
        if keyHeld(KEY_FORWARD) then buttons = bit.bor(buttons, IN_FORWARD) fwd = fwd + 10000 end
        if keyHeld(KEY_BACK) then buttons = bit.bor(buttons, IN_BACK) fwd = fwd - 10000 end
        if keyHeld(KEY_LEFT) then buttons = bit.bor(buttons, IN_MOVELEFT) side = side - 10000 end
        if keyHeld(KEY_RIGHT) then buttons = bit.bor(buttons, IN_MOVERIGHT) side = side + 10000 end
        if keyHeld(KEY_JUMP) then buttons = bit.bor(buttons, IN_JUMP) end
        if keyHeld(KEY_SPEED) then buttons = bit.bor(buttons, IN_DUCK) end
        if keyHeld(4194304) then buttons = bit.bor(buttons, IN_SPEED) end
        if keyHeld(8388608) then buttons = bit.bor(buttons, IN_WALK) end
        cmd:SetForwardMove(fwd)
        cmd:SetSideMove(side)
    end
    if pose.physgun then
        if pose.attack then buttons = bit.bor(buttons, IN_ATTACK) end
        if pose.reload then buttons = bit.bor(buttons, IN_RELOAD) end
        if seenSecondary and pose.secondary > seenSecondary then
            seenSecondary = pose.secondary
            secondaryUntil = RealTime() + 0.1 -- un appui bref, sur quelques ticks
        end
        if RealTime() < secondaryUntil then buttons = bit.bor(buttons, IN_ATTACK2) end
        -- Clic droit maintenu (viser avec les armes des addons, zoom...) : bit 20 des touches.
        if keyHeld(1048576) then buttons = bit.bor(buttons, IN_ATTACK2) end
        -- F : lampe torche (impulsion 100 de Source), une fois par appui.
        -- Comme une vraie touche liée à « impulse 100 » : les addons qui l'interceptent
        -- (PlayerBindPress : MGSV change d'épaule...) la reçoivent ; sinon, lampe torche.
        local fDown = keyHeld(2097152)
        if fDown and not flashHeld and hook.Run("PlayerBindPress", ply, "impulse 100", true, KEY_F) ~= true then
            cmd:SetImpulse(100)
        end
        flashHeld = fDown

        local wep = LocalPlayer():GetActiveWeapon()
        local holdingWithPhysgun = pose.attack and not confirming and IsValid(wep)
            and wep:GetClass() == "weapon_physgun"
        if seenWheel and pose.wheel ~= seenWheel then
            local delta = pose.wheel - seenWheel
            seenWheel = pose.wheel
            if holdingWithPhysgun then
                cmd:SetMouseWheel(delta) -- rapprocher / éloigner l'objet tenu
            elseif hook.Run("PlayerBindPress", ply, delta > 0 and "invprev" or "invnext", true,
                    delta > 0 and MOUSE_WHEEL_UP or MOUSE_WHEEL_DOWN) == true then
                -- Un addon a pris la molette (MGSV : pistolet, fusil, sniper), comme dans GMod.
                -- Les touches 1 à 6 gardent le sélecteur de GMod.
            else
                moveSelection(-delta) -- molette vers le haut = arme précédente, comme dans GMod
            end
        end
        if seenSlot and pose.slotCount > seenSlot then
            seenSlot = pose.slotCount
            selectSlot(math.Clamp(pose.slot, 1, 6))
        end

        -- Sélecteur ouvert : le clic gauche confirme l'arme au lieu de tirer.
        if pose.attack and not confirming and RealTime() < selectingUntil and IsValid(selected) then
            confirming = true
            pendingWeapon, pendingUntil = selected, RealTime() + 1
            selectingUntil = 0
            surface.PlaySound("common/wpn_hudoff.wav")
        end
        -- Toutes les commandes ne partent pas au serveur (une par tick, pas une par image) :
        -- on redemande l'arme sur chaque commande envoyée jusqu'à l'avoir vraiment en main.
        if IsValid(pendingWeapon) and RealTime() < pendingUntil then
            if wep == pendingWeapon then
                pendingWeapon = nil
            elseif cmd:CommandNumber() ~= 0 then
                cmd:SelectWeapon(pendingWeapon)
            end
        else
            pendingWeapon = nil
        end
        if not pose.attack then confirming = false end
        if confirming then buttons = bit.band(buttons, bit.bnot(IN_ATTACK)) end
    end
    cmd:SetButtons(buttons)
end)

hook.Add("CalcView", "GarryCraft_Camera", function(ply, origin, angles, fov)
    if not active() then return end
    if gui.IsGameUIVisible() then gui.HideGameUI() end -- au cas où Think est en pause
    -- Mode corps GMod : la caméra de l'addon décide (elle est envoyée à Minecraft, qui dessine
    -- depuis là ; la scène GMod est dessinée depuis la pose de Minecraft, donc au même endroit).
    if GC.BodyMode(ply) then return end
    return {
        origin = cameraPos(),
        angles = cameraAngles(),
        fov = calcViewFov(pose.fov),
        drawviewer = false,
    }
end)

-- L'arme en main suit exactement la caméra Minecraft.
hook.Add("CalcViewModelView", "GarryCraft_ViewModel", function(wep, vm, oldPos, oldAng, pos, ang)
    if active() then return cameraPos(), cameraAngles() end
end)

-- Le terrain Minecraft n'écrit que la profondeur (aucune couleur) : ce qui est derrière un
-- bloc échoue au test de profondeur et n'est pas dessiné.
-- Les mobs Minecraft cachent aussi ce qui est derrière eux : une silhouette invisible (profondeur
-- seule) à la place de chacun, lue dans mobs.txt (20 fois par seconde). Pour les mobs debout
-- (zombie, squelette...) : un corps étroit et une tête ; pour les autres : leur boîte.
local mcMobs, nextMobsRead, lastMobsText = {}, 0, nil

local function readMobsForDepth()
    local now = RealTime()
    if now < nextMobsRead then return end
    nextMobsRead = now + (GC.LinkActive() and 0 or 0.02)
    local s = GC.ReadData("garrycraft/mobs.txt")
    if not s or s == lastMobsText then return end
    lastMobsText = s
    local list = {}
    for line in string.gmatch(s, "[^\n]+") do
        local f = string.Explode(" ", line)
        if f[1] ~= "GM1" and f[1] ~= "P" and #f >= 8 then
            local x, y, z, w, h = tonumber(f[3]), tonumber(f[4]), tonumber(f[5]), tonumber(f[6]), tonumber(f[7])
            if x and y and z and w and h then list[#list + 1] = { x = x, y = y, z = z, w = w, h = h } end
        end
    end
    mcMobs = list
end

local function drawMobsDepth()
    if not pose or #mcMobs == 0 then return end
    local base, s = GC.Base(), GC.SCALE
    for _, m in ipairs(mcMobs) do
        local feet = GC.ToSource(base, m.x, m.y, m.z, pose.ox, pose.oy, pose.oz)
        local hw = m.w * s / 2
        local h = m.h * s
        if m.h > 1.4 and m.w < 0.9 then
            local body = math.min(hw, 0.25 * s)
            local head = math.min(hw, 0.25 * s)
            render.DrawBox(feet, angle_zero, Vector(-body, -body, 0), Vector(body, body, h - 0.5 * s))
            render.DrawBox(feet, angle_zero, Vector(-head, -head, h - 0.5 * s), Vector(head, head, h))
        else
            hw = hw * 0.9
            render.DrawBox(feet, angle_zero, Vector(-hw, -hw, 0), Vector(hw, hw, h * 0.95))
        end
    end
end

local function drawTerrainDepth()
    -- Le compositeur a mis la vraie profondeur de Minecraft dans GMod (pixel par pixel : barrières,
    -- feuilles, mobs...) : le masquage approximatif par blocs ne sert plus, il gênerait.
    if GarryCraftLink and GarryCraftLink.DepthActive and GarryCraftLink.DepthActive() then
        buildFarMeshes() -- continue d'être tenu à jour, au cas où la profondeur s'arrêterait
        return
    end
    readMobsForDepth()
    if #mcMobs > 0 then
        render.SetMaterial(depthMaterial)
        render.OverrideColorWriteEnable(true, false)
        drawMobsDepth()
        render.OverrideColorWriteEnable(false, true)
    end
    buildFarMeshes()
    if #terrainMeshes == 0 and not next(farMeshes) then return end
    render.SetMaterial(depthMaterial)
    render.OverrideColorWriteEnable(true, false)
    for _, m in ipairs(terrainMeshes) do m:Draw() end
    for _, m in pairs(farMeshes) do
        if m.mesh then m.mesh:Draw() end
    end
    render.CullMode(MATERIAL_CULLMODE_CCW)
    render.OverrideColorWriteEnable(false, true)
end

-- Rendu : le moteur dessine toute sa scène (objets, armes, effets, explosions, rayons...),
-- sans post-traitement (le flou lumineux toucherait le fond).
--
-- Le fond est effacé avec une couleur clé presque noire (1, 0, 1). Avec le compositeur GarryCraft
-- (add-on ReShade installé dans GMod), chaque effacement à cette couleur est remplacé par l'image
-- du monde Minecraft : la fumée et les lueurs de GMod se mélangent alors au vrai Minecraft. Sans
-- lui, la fenêtre de GMod rend cette couleur transparente (méthode d'avant, ombres noires).
local KEY = { 1, 0, 1 }
-- Perspective identique à celle de Minecraft ---------------------------------------------------
-- L'image finale a le format de la fenêtre Minecraft (screen.txt), pas forcément celui de GMod
-- (qui peut tourner en 21:9). Et la façon dont GMod convertit le champ de vision dépend de
-- réglages internes. Plutôt que de deviner, on MESURE : pendant le rendu, deux points de test
-- (en haut et à droite, à mi-chemin du bord) sont projetés à l'écran ; on corrige le champ de vision
-- et le format jusqu'à ce qu'ils tombent exactement là où Minecraft les dessine.
local mcAspect -- largeur / hauteur de l'image de Minecraft
local nextScreenRead = 0
local fovCorr, aspectCorr = 1, 1
local calibrated, nextCalib = false, 0
local renderingScene = false
local calibrationOff = false

local function readScreen()
    local now = RealTime()
    if now < nextScreenRead then return end
    nextScreenRead = now + 1
    local s = GC.ReadData("garrycraft/screen.txt")
    local w, h = string.match(s or "", "(%d+)%s+(%d+)")
    w, h = tonumber(w), tonumber(h)
    if w and h and w > 0 and h > 0 then
        local a = w / h
        if not mcAspect or math.abs(a - mcAspect) > 0.001 then
            mcAspect = a
            calibrated = false
            log(string.format("Image Minecraft : %dx%d (GMod : %dx%d)", w, h, ScrW(), ScrH()))
        end
    end
end

local function sceneFov()
    -- Champ de vision horizontal « 4:3 » attendu par GMod, corrigé par la mesure.
    local t = math.tan(math.rad(pose.fov) / 2) * 4 / 3 * fovCorr
    return math.deg(2 * math.atan(t))
end

local function calibrate()
    local now = RealTime()
    if now < nextCalib then return end
    nextCalib = now + 0.2
    local cam, ang = cameraPos(), cameraAngles()
    local t = math.tan(math.rad(pose.fov) / 2)
    local a = mcAspect or ScrW() / ScrH()
    local f, r, u = ang:Forward(), ang:Right(), ang:Up()
    local up = (cam + f * 100 + u * (100 * t * 0.5)):ToScreen()
    local right = (cam + f * 100 + r * (100 * t * a * 0.5)):ToScreen()
    local w, h = ScrW(), ScrH()
    local ndcY = (h / 2 - up.y) / (h / 2)
    local ndcX = (right.x - w / 2) / (w / 2)
    if not (ndcY > 0.05 and ndcY < 2 and ndcX > 0.05 and ndcX < 2) then return end
    local rY, rX = ndcY / 0.5, ndcX / 0.5 -- 1 = parfait
    fovCorr = math.Clamp(fovCorr * math.Clamp(rY, 0.9, 1.1), 0.5, 2)
    aspectCorr = math.Clamp(aspectCorr * math.Clamp(rX / rY, 0.9, 1.1), 0.5, 2)
    if fovCorr <= 0.55 or fovCorr >= 1.9 or aspectCorr <= 0.55 or aspectCorr >= 1.9 then
        -- La mesure ne converge pas : on revient au calcul direct et on arrête de mesurer.
        fovCorr, aspectCorr, calibrationOff = 1, 1, true
        log("Mesure de la perspective impossible : calcul direct utilisé")
        return
    end
    local good = math.abs(rY - 1) < 0.002 and math.abs(rX - 1) < 0.002
    if good and not calibrated then
        calibrated = true
        log(string.format("Perspective calée sur Minecraft (champ de vision x%.3f, format x%.3f)",
            fovCorr, aspectCorr))
    end
end

local function sceneView()
    readScreen()
    return {
        origin = cameraPos(), angles = cameraAngles(), fov = sceneFov(),
        aspect = (mcAspect or ScrW() / ScrH()) * aspectCorr,
        -- znear / zfar : les mêmes que dans le compositeur (profondeur de Minecraft convertie).
        x = 0, y = 0, w = ScrW(), h = ScrH(), znear = 2, zfar = 30000,
        -- En vue à la troisième personne, pas d'arme « en main » : c'est le personnage qui la tient.
        drawhud = false, drawviewmodel = pose.physgun and pose.firstPerson,
        drawviewer = GC.DrawLocalPlayer and GC.DrawLocalPlayer() or false,
        drawmonitors = true,
        -- Avec le compositeur, le fond est la vraie image de Minecraft : les effets plein écran des
        -- addons (couleurs, flou, vision nocturne...) s'appliquent à toute l'image. Sans lui, ils
        -- abîmeraient la couleur clé du fond : coupés.
        dopostprocess = compositorActive, bloomtone = false,
    }
end

local lastRenderSeq
local screenFxDone = false
hook.Add("RenderScreenspaceEffects", "GarryCraft_ScreenFxSeen", function() screenFxDone = true end)
hook.Add("RenderScene", "GarryCraft_Scene", function()
    if not overlay() then return end
    -- Pour le compositeur : la pose avec laquelle cette image est dessinée.
    -- « F » à la suite : lampe torche allumée (le compositeur dessine son faisceau, comme dans GMod).
    local me = LocalPlayer()
    local flash = IsValid(me) and me:Alive() and me:FlashlightIsOn()
    local tag = tostring(pose.seq) .. (flash and " F" or "")
    if tag ~= lastRenderSeq then
        lastRenderSeq = tag
        GC.WriteData("garrycraft/render_seq.txt", tag)
    end
    render.Clear(KEY[1], KEY[2], KEY[3], 255, true, true)
    renderingScene = true
    screenFxDone = false
    render.RenderView(sceneView())
    renderingScene = false
    -- Effets plein écran des addons (hook RenderScreenspaceEffects), si la vue ne les a pas lancés.
    if compositorActive and not screenFxDone then
        screenFxDone = true
        hook.Run("RenderScreenspaceEffects")
    end
    return true
end)

-- La map vient d'être dessinée : on l'efface (couleur et profondeur) avant les objets, puis on
-- écrit la profondeur du terrain Minecraft. Ciel et map disparaissent, tout le reste s'affiche.
hook.Add("PreDrawOpaqueRenderables", "GarryCraft_ClearWorld", function(depth, skybox, skybox3d)
    if depth or skybox or skybox3d or not overlay() then return end
    render.Clear(KEY[1], KEY[2], KEY[3], 255, true, true)
    drawTerrainDepth()
end)

-- Le brouillard teinterait le fond : on le coupe.
hook.Add("SetupWorldFog", "GarryCraft_NoFog", function()
    if not overlay() then return end
    render.FogMode(MATERIAL_FOG_NONE)
    return true
end)

-- Les ombres assombriraient le fond, qui ne serait plus transparent : on les coupe.
RunConsoleCommand("r_shadows", "0")
-- GMod coupe le son quand sa fenêtre n'est pas active, or c'est toujours Minecraft qui l'est :
-- réglé par snd_mute_losefocus 0 dans autoexec.cfg (la commande est bloquée pour les addons).
-- Pas de bulles d'aide de GMod par-dessus Minecraft.
RunConsoleCommand("cl_showhints", "0")

-- HUD : en mode Minecraft, rien de GMod (Minecraft a le sien). En mode armes, seuls la vie et les
-- munitions de Half-Life 2 sont cachés (GarryCraft dessine les siens) : les HUD des armes et des
-- addons (lunettes de visée, viseurs, boussoles...) restent affichés.
local HL2_HUD = { CHudHealth = true, CHudBattery = true, CHudAmmo = true, CHudSecondaryAmmo = true,
    CHudCrosshair = true, CHudWeaponSelection = true }
hook.Add("HUDShouldDraw", "GarryCraft_HideHud", function(name)
    if not active() then return end
    if not pose.physgun or pose.menu or HL2_HUD[name] then return false end
end)

-- Dessiné après tout le reste de l'écran (DrawOverlay) : le HUD de GMod est caché, et avec lui
-- HUDPaint, qui ne serait donc jamais appelé.
-- HUD façon GMod en mode armes (celui de Minecraft est masqué) : viseur, vie, munitions.
local HUD_YELLOW = Color(255, 220, 0, 230)
local HUD_BOX = Color(0, 0, 0, 90)

local function drawGmodHud()
    local w, h = ScrW(), ScrH()
    -- Viseur
    local cx, cy = math.floor(w / 2), math.floor(h / 2)
    surface.SetDrawColor(HUD_YELLOW)
    surface.DrawRect(cx - 9, cy, 6, 1)
    surface.DrawRect(cx + 4, cy, 6, 1)
    surface.DrawRect(cx, cy - 9, 1, 6)
    surface.DrawRect(cx, cy + 4, 1, 6)
    -- Vie : en mode armes, c'est celle du joueur GMod (il vit et meurt dans GMod)
    local me = LocalPlayer()
    local hp = IsValid(me) and math.max(0, me:Health()) or 0
    draw.RoundedBox(10, 32, h - 100, 210, 70, HUD_BOX)
    draw.SimpleText("VIE", "HudSelectionText", 48, h - 58, HUD_YELLOW, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    draw.SimpleText(tostring(hp), "HudNumbers", 110, h - 65, HUD_YELLOW, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    -- Munitions de l'arme en main
    local ply = LocalPlayer()
    local wep = IsValid(ply) and ply:GetActiveWeapon()
    if IsValid(wep) then
        local clip = wep:Clip1()
        local reserve = ply:GetAmmoCount(wep:GetPrimaryAmmoType())
        if clip >= 0 or reserve > 0 then
            draw.RoundedBox(10, w - 262, h - 100, 230, 70, HUD_BOX)
            draw.SimpleText("MUN.", "HudSelectionText", w - 246, h - 58, HUD_YELLOW, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
            draw.SimpleText(tostring(clip >= 0 and clip or reserve), "HudNumbers", w - 180, h - 65,
                HUD_YELLOW, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
            if clip >= 0 then
                draw.SimpleText(tostring(reserve), "HudNumbersSmall", w - 90, h - 58, HUD_YELLOW,
                    TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
            end
        end
    end
end

hook.Add("DrawOverlay", "GarryCraft_Hud", function()
    if active() and pose.physgun and not pose.menu and not (IsValid(LocalPlayer()) and LocalPlayer():InVehicle()) then drawGmodHud() end
    if active() and pose.physgun and RealTime() < selectingUntil then drawWeaponSelection() end
    if not cvDebug:GetBool() then return end
    local text
    if active() then
        text = string.format("GarryCraft : MC (%.2f, %.2f, %.2f) yaw %.1f pitch %.1f fov %.1f  #%d",
            pose.x, pose.y, pose.z, pose.yaw, pose.pitch, pose.fov, lastSeq)
    else
        text = "GarryCraft : en attente de Minecraft..."
    end
    draw.SimpleTextOutlined(text, "DermaDefaultBold", 16, 16, color_white,
        TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP, 1, color_black)
end)

log("Addon chargé (map " .. game.GetMap() .. ")")
timer.Simple(3, function()
    local a, b = GetConVar("fps_max"), GetConVar("fps_max_nofocus")
    log("fps_max=" .. (a and a:GetString() or "?") .. " fps_max_nofocus=" .. (b and b:GetString() or "inconnu"))
end)

-- Mesure de la perspective, pendant notre propre rendu de la scène (voir calibrate).
hook.Add("PostDrawOpaqueRenderables", "GarryCraft_Calibrate", function(depth, skybox, skybox3d)
    if depth or skybox or skybox3d or not renderingScene or calibrationOff or not overlay() then return end
    calibrate()
end)

-- Mort en mode armes : écran rouge et compte à rebours jusqu'à la réapparition (3 s, serveur).
local diedAt
hook.Add("DrawOverlay", "GarryCraft_Death", function()
    local ply = LocalPlayer()
    if not IsValid(ply) or not active() then return end
    if ply:Alive() then diedAt = nil return end
    diedAt = diedAt or RealTime()
    local w, h = ScrW(), ScrH()
    surface.SetDrawColor(120, 0, 0, 140)
    surface.DrawRect(0, 0, w, h)
    local left = math.max(0, math.ceil(3 - (RealTime() - diedAt)))
    draw.SimpleText("Tu es mort", "DermaLarge", w / 2, h / 2 - 20, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    draw.SimpleText(left > 0 and ("Réapparition dans " .. left .. " s") or "Réapparition...", "DermaDefaultBold",
        w / 2, h / 2 + 20, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end)

-- Diagnostic : la profondeur de Minecraft (compositeur) est-elle utilisée ? Noté au journal.
local depthState
timer.Create("GarryCraft_DepthState", 1, 0, function()
    local state
    if not GarryCraftLink then
        state = "module mémoire absent : masquage par blocs"
    elseif not GarryCraftLink.DepthActive then
        state = "module mémoire ancien (sans DepthActive) : masquage par blocs"
    elseif GarryCraftLink.DepthActive() then
        state = "profondeur de Minecraft active (masquage pixel par pixel)"
    else
        state = "profondeur de Minecraft inactive : masquage par blocs (compositeur " ..
            (compositorActive and "actif" or "inactif") .. ")"
    end
    if state ~= depthState then
        depthState = state
        log("Masquage : " .. state)
    end
end)

-- L'arme en main et les mains (vue à la première personne) ne doivent jamais être cachées par
-- le décor Minecraft (feuilles ou mur tout près) : avec la profondeur de Minecraft, on l'efface
-- juste avant de les dessiner (une fois par image), comme le fait GMod pour sa propre map.
local vmClearedFrame
local function clearForViewModel()
    if not (GarryCraftLink and GarryCraftLink.DepthActive and GarryCraftLink.DepthActive()) then return end
    local frame = FrameNumber()
    if vmClearedFrame == frame then return end
    vmClearedFrame = frame
    render.ClearDepth()
end
hook.Add("PreDrawViewModel", "GarryCraft_ViewModelDepth", clearForViewModel)
hook.Add("PreDrawPlayerHands", "GarryCraft_HandsDepth", clearForViewModel)
