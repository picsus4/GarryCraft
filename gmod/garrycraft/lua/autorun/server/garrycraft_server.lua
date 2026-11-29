-- GarryCraft, côté serveur de Garry's Mod.
-- Étape 2 : fait apparaître et nettoie les objets demandés depuis Minecraft (touches G et H).
-- Étape 3 : transforme le terrain Minecraft en surface physique sur laquelle les objets tombent.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

file.CreateDir("garrycraft")
file.Write("garrycraft/journal.txt", "") -- nouveau journal à chaque lancement de map
local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end
log("Addon serveur chargé")

util.AddNetworkString("garrycraft_spawn")
util.AddNetworkString("garrycraft_clear")
util.AddNetworkString("garrycraft_campos")
util.AddNetworkString("garrycraft_physgun")

local MODELS = {
    "models/props_c17/oildrum001.mdl",
    "models/props_borealis/bluebarrel001.mdl",
    "models/props_junk/watermelon01.mdl",
    "models/props_c17/FurnitureCouch001a.mdl",
    "models/props_junk/wood_crate001a.mdl",
    "models/props_c17/doll01.mdl",
    "models/props_wasteland/cargo_container01.mdl",
}

local spawned = {}
local MAX_PROPS = 60

local function clearProps()
    GC.Cleaning = true -- une grenade nettoyée n'explose pas dans Minecraft
    for _, prop in ipairs(spawned) do
        if IsValid(prop) then prop:Remove() end
    end
    spawned = {}
    GC.Cleaning = false
end

local function wakeProps()
    for _, prop in ipairs(spawned) do
        if IsValid(prop) then
            local phys = prop:GetPhysicsObject()
            if IsValid(phys) then phys:Wake() end
        end
    end
end

-- Le soleil de la map se dessinerait par-dessus Minecraft, avec une lueur rose : on l'éteint.
local function sunOff()
    for _, sun in ipairs(ents.FindByClass("env_sun")) do sun:Fire("TurnOff") end
    for _, flare in ipairs(ents.FindByClass("env_lensflare")) do flare:Remove() end
end

-- Étape 3 : l'origine Minecraft est placée 60 blocs au-dessus du sol de la map, au centre.
-- Le monde Minecraft « flotte » donc en l'air, loin du sol de GMod, qui ne gêne plus.
local function chooseBase()
    local down = GC.RawTraceLine({ start = Vector(0, 0, 0), endpos = Vector(0, 0, -32000),
        mask = MASK_SOLID_BRUSHONLY })
    local groundZ = down.Hit and down.HitPos.z or -12288
    local base = Vector(0, 0, groundZ + 60 * GC.SCALE)
    if not util.IsInWorld(base) then base = Vector(0, 0, groundZ + 20 * GC.SCALE) end
    SetGlobalVector("garrycraft_base", base)
    SetGlobalBool("garrycraft_ready", true)
    log(string.format("Origine Minecraft placée en GMod (%.0f, %.0f, %.0f), sol de la map à %.0f",
        base.x, base.y, base.z, groundZ))
end

hook.Add("InitPostEntity", "GarryCraft_Setup", function()
    sunOff()
    chooseBase()
end)
if game.GetWorld and IsValid(game.GetWorld()) then
    timer.Simple(0, function() sunOff() chooseBase() end) -- addon rechargé, map déjà lancée
end

-- Étape 3 : surface physique du terrain, reconstruite quand Minecraft envoie un changement.
local terrainEnt
local terrainSeq, terrainOrigin
local terrainBuilds = 0

-- Le terrain physique est découpé en morceaux de 8 x 8 blocs (comme les tronçons de Minecraft) :
-- quand un bloc change, seul son morceau est reconstruit (le nouveau est créé avant que l'ancien
-- soit retiré), et les objets posés ailleurs ne sont jamais dérangés. Un seul énorme objet
-- physique recréé à chaque bloc cassé faisait planter le moteur physique de GMod.
local CHUNK = 8
local chunks = {} -- clé "cx cz" -> { ent = entité, sig = contenu }

-- Sous-grille d'un morceau : mêmes champs que t, limitée aux colonnes [x0, x0 + w) x [z0, z0 + d).
local function subTerrain(t, x0, z0, w, d)
    local parts = {}
    for y = 0, t.sy - 1 do
        for z = z0, z0 + d - 1 do
            local i = 1 + x0 + z * t.sx + y * t.sx * t.sz
            parts[#parts + 1] = string.sub(t.data, i, i + w - 1)
        end
    end
    return { ox = t.ox, oy = t.oy, oz = t.oz, minX = t.minX + x0, minY = t.minY, minZ = t.minZ + z0,
        sx = w, sy = t.sy, sz = d, data = table.concat(parts) }
end

local function buildChunk(sub, base)
    local boxes = GC.TerrainBoxes(sub)
    if #boxes == 0 then return nil, 0 end
    local convexes = {}
    for i, b in ipairs(boxes) do
        local c = {}
        for _, xx in ipairs({ b[1], b[4] }) do
            for _, yy in ipairs({ b[2], b[5] }) do
                for _, zz in ipairs({ b[3], b[6] }) do
                    c[#c + 1] = GC.ToSource(base, xx, yy, zz, sub.ox, sub.oy, sub.oz)
                end
            end
        end
        convexes[i] = c
    end
    local ent = ents.Create("garrycraft_terrain")
    if not IsValid(ent) then return nil, 0 end
    ent:SetPos(base)
    ent:Spawn()
    if not ent:BuildCollision(convexes) then
        ent:Remove()
        return nil, #convexes
    end
    return ent, #convexes
end

local function removeChunk(key)
    local c = chunks[key]
    chunks[key] = nil
    if c and IsValid(c.ent) then
        local old = c.ent
        -- Retiré au tick suivant, une fois le nouveau morceau en place.
        timer.Simple(0, function() if IsValid(old) then old:Remove() end end)
    end
end

-- Un morceau de terrain refait sous des objets posés dessus : la nouvelle collision naît
-- collée à eux et le moteur physique les laisse s'y enfoncer (véhicule aux roues enterrées,
-- bloqué). On les soulève donc de quelques unités et on les réveille : ils retombent dessus.
local function liftObjectsOn(sub, base)
    local a = GC.ToSource(base, sub.minX, sub.minY, sub.minZ, sub.ox, sub.oy, sub.oz)
    local b = GC.ToSource(base, sub.minX + sub.sx, sub.minY + sub.sy, sub.minZ + sub.sz, sub.ox, sub.oy, sub.oz)
    local mins = Vector(math.min(a.x, b.x), math.min(a.y, b.y), math.min(a.z, b.z))
    local maxs = Vector(math.max(a.x, b.x), math.max(a.y, b.y), math.max(a.z, b.z))
    for _, ent in ipairs(ents.FindInBox(mins, maxs)) do
        local cls = ent:GetClass()
        if IsValid(ent) and ent:GetMoveType() == MOVETYPE_VPHYSICS and cls ~= "garrycraft_terrain"
            and cls ~= "garrycraft_mob" and not ent:IsPlayerHolding() and not ent.GarryCraftLifted then
            local phys = ent:GetPhysicsObject()
            if IsValid(phys) and phys:IsMotionEnabled() then
                ent.GarryCraftLifted = true -- une fois par reconstruction
                ent:SetPos(ent:GetPos() + Vector(0, 0, ent:IsVehicle() and 4 or 2))
                phys:Wake()
                timer.Simple(0, function() if IsValid(ent) then ent.GarryCraftLifted = nil end end)
            end
        end
    end
end

local nearPending = {} -- clé -> { sub, sig, base, fresh } : morceaux proches à construire
local NEAR_BUDGET = 0.003 -- secondes de construction par tick

hook.Add("Think", "GarryCraft_NearTerrainBuild", function()
    if not next(nearPending) then return end
    local started, built = SysTime(), 0
    for pass = 1, 2 do
        for key, p in pairs(nearPending) do
            if pass == 2 or p.fresh then
                nearPending[key] = nil
                local c = chunks[key]
                local ent = buildChunk(p.sub, p.base)
                if c then liftObjectsOn(p.sub, p.base) end
                removeChunk(key)
                chunks[key] = { ent = ent, sig = p.sig }
                built = built + 1
                if SysTime() - started > NEAR_BUDGET then break end
            end
        end
        if SysTime() - started > NEAR_BUDGET then break end
    end
    GC.TerrainPresent = next(chunks) ~= nil
    if built > 0 and not next(nearPending) then wakeProps() end
end)

local function rebuildTerrain(t)
    local base = GC.Base()
    if not base then return end
    local started = SysTime()

    local origin = t.ox .. " " .. t.oy .. " " .. t.oz
    if terrainOrigin and origin ~= terrainOrigin then
        -- Nouveau monde (ou Minecraft relancé) : les objets de l'ancien sont retirés.
        clearProps()
        log("Nouveau monde Minecraft : objets retirés")
        for key in pairs(chunks) do removeChunk(key) end
        nearPending = {}
        if GC.ClearFarTerrain then GC.ClearFarTerrain() end
    end
    terrainOrigin = origin

    local seen, rebuilt, total = {}, 0, 0
    local cx1, cx2 = math.floor(t.minX / CHUNK), math.floor((t.minX + t.sx - 1) / CHUNK)
    local cz1, cz2 = math.floor(t.minZ / CHUNK), math.floor((t.minZ + t.sz - 1) / CHUNK)
    for cx = cx1, cx2 do
        for cz = cz1, cz2 do
            local key = cx .. " " .. cz
            seen[key] = true
            local x0 = math.max(cx * CHUNK, t.minX) - t.minX
            local x1 = math.min(cx * CHUNK + CHUNK, t.minX + t.sx) - t.minX
            local z0 = math.max(cz * CHUNK, t.minZ) - t.minZ
            local z1 = math.min(cz * CHUNK + CHUNK, t.minZ + t.sz) - t.minZ
            local sub = subTerrain(t, x0, z0, x1 - x0, z1 - z0)
            local sig = sub.minX .. " " .. sub.minY .. " " .. sub.minZ .. " " .. sub.sx .. " " .. sub.sz .. " " .. sub.data
            local c = chunks[key]
            if not c or c.sig ~= sig or (c.ent ~= nil and not IsValid(c.ent)) then
                -- Construit plus tard, quelques millisecondes par tick (pas d'à-coup) ; l'ancien
                -- morceau reste en place jusque-là. Les morceaux tout neufs passent en premier.
                nearPending[key] = { sub = sub, sig = sig, base = base, fresh = c == nil }
                rebuilt = rebuilt + 1
            else
                nearPending[key] = nil
            end
        end
    end
    for key in pairs(chunks) do
        if not seen[key] then removeChunk(key) end
    end
    for key in pairs(nearPending) do
        if not seen[key] then nearPending[key] = nil end
    end
    GC.TerrainPresent = next(chunks) ~= nil -- traces « monde seulement » des addons (shared)

    terrainBuilds = terrainBuilds + 1
    if terrainBuilds <= 3 or terrainBuilds % 20 == 0 then
        log(string.format("Terrain n°%d : %d morceau(x) à reconstruire (%.0f ms d'analyse)",
            t.seq, rebuilt, (SysTime() - started) * 1000))
    end
end

local farSeq -- terrain lointain (plus bas)
timer.Create("GarryCraft_Terrain", 0.25, 0, function()
    if not GC.Base() then return end
    local t = GC.ReadTerrain()
    if t then
        GC.Origin = { x = t.ox, y = t.oy, z = t.oz } -- utilisé par les événements
        GC.Terrain = t -- eau, lave, feu : utilisés par garrycraft_world.lua
    end
    if not t or t.seq == terrainSeq then return end
    local first = terrainSeq == nil
    terrainSeq = t.seq
    farSeq = nil -- la zone détaillée a bougé : le terrain lointain se recale autour
    rebuildTerrain(t)
    if first then log("Premier terrain reçu de Minecraft") end
end)

-- Terrain lointain (jusqu'à 160 blocs) : des colonnes de sol en boîtes, par morceaux de 16 x 16
-- colonnes. Seuls les morceaux qui changent sont refaits, quelques-uns par tick (pas d'à-coup).
local farChunks = {} -- clé "cx cz" -> { ent, sig }
local farPending = {} -- clé -> { chunk, sig }
local FAR_PER_TICK = 12
local MAP_LIMIT = 15900 -- unités Source : au-delà, hors de la map

local function removeFar(key)
    local c = farChunks[key]
    farChunks[key] = nil
    if c and IsValid(c.ent) then
        local old = c.ent
        timer.Simple(0, function() if IsValid(old) then old:Remove() end end)
    end
end

function GC.ClearFarTerrain()
    for key in pairs(farChunks) do removeFar(key) end
    farPending = {}
    farSeq = nil
end

-- Morceau lointain construit (sa collision existe) ?
function GC.FarChunkReady(x, z)
    local C = GC.FAR_CHUNK
    local c = farChunks[math.floor(x / C) .. " " .. math.floor(z / C)]
    return c ~= nil and IsValid(c.ent)
end

local function buildFarChunk(chunk, base, o)
    local rects = GC.FarChunkRects(chunk)
    local bottom = chunk.minTop - 4
    local convexes = {}
    for _, r in ipairs(rects) do
        local c, ok = {}, true
        for _, xx in ipairs({ r[1], r[3] }) do
            for _, yy in ipairs({ bottom, r[5] }) do
                for _, zz in ipairs({ r[2], r[4] }) do
                    local p = GC.ToSource(base, xx, yy, zz, o.x, o.y, o.z)
                    if math.abs(p.x) > MAP_LIMIT or math.abs(p.y) > MAP_LIMIT or math.abs(p.z) > MAP_LIMIT then
                        ok = false
                    end
                    c[#c + 1] = p
                end
            end
        end
        if ok then convexes[#convexes + 1] = c end
    end
    if #convexes == 0 then return nil end
    local ent = ents.Create("garrycraft_terrain")
    if not IsValid(ent) then return nil end
    ent:SetPos(base)
    ent:Spawn()
    if not ent:BuildCollision(convexes) then
        ent:Remove()
        return nil
    end
    ent.GarryCraftFar = true
    return ent
end

timer.Create("GarryCraft_FarTerrain", 0.5, 0, function()
    if not GC.Base() or not GC.Origin then return end
    local f = GC.ReadFarTerrain()
    if not f or f.seq == farSeq then return end
    local o = GC.Origin
    if f.ox ~= o.x or f.oy ~= o.y or f.oz ~= o.z then return end -- ancien monde
    local first = farSeq == nil
    farSeq = f.seq
    local t = GC.Terrain
    if t then f.exclude = { t.minX, t.minZ, t.minX + t.sx, t.minZ + t.sz } end
    GC.FarTerrain = f
    local C = GC.FAR_CHUNK
    local seen, pending, count = {}, {}, 0
    for cx = math.floor(f.minX / C), math.floor((f.minX + f.size - 1) / C) do
        for cz = math.floor(f.minZ / C), math.floor((f.minZ + f.size - 1) / C) do
            local key = cx .. " " .. cz
            local chunk, sig = GC.FarChunk(f, cx, cz)
            if chunk then
                seen[key] = true
                local c = farChunks[key]
                if not c or c.sig ~= sig or (c.ent ~= nil and not IsValid(c.ent)) then
                    pending[key] = { chunk = chunk, sig = sig }
                    count = count + 1
                end
            end
        end
    end
    for key in pairs(farChunks) do
        if not seen[key] then removeFar(key) end
    end
    farPending = pending
    if count > 0 then
        log(string.format("Terrain lointain n°%d : %d morceau(x) à construire", f.seq, count))
    end
end)

hook.Add("Think", "GarryCraft_FarTerrainBuild", function()
    local base, o = GC.Base(), GC.Origin
    if not base or not o or not next(farPending) then return end
    -- Au plus 2 ms par tick (et jamais pendant la construction du terrain proche, prioritaire) :
    -- dans une ville, chaque morceau lointain a beaucoup de boîtes.
    if next(nearPending) then return end
    local started, n = SysTime(), 0
    for key, p in pairs(farPending) do
        farPending[key] = nil
        local ent = buildFarChunk(p.chunk, base, o)
        removeFar(key)
        farChunks[key] = { ent = ent, sig = p.sig }
        n = n + 1
        if n >= FAR_PER_TICK or SysTime() - started > 0.002 then break end
    end
    if not next(farPending) then wakeProps() end
end)

-- Le joueur GMod suit la caméra (en noclip), pour que le son et l'affichage restent cohérents.
net.Receive("garrycraft_campos", function(_, ply)
    if not IsValid(ply) then return end
    local pos = net.ReadVector()
    if ply:InVehicle() then return end -- au volant, c'est le véhicule qui mène la caméra
    if not ply:Alive() then return end
    -- Mode corps GMod (MGSV...) : le joueur GMod marche lui-même, Minecraft le suit.
    if GC.BodyMode(ply) then
        if ply:GetMoveType() == MOVETYPE_NOCLIP then
            ply:SetMoveType(MOVETYPE_WALK)
            ply:SetPos(pos - Vector(0, 0, 64))
            ply:SetVelocity(-ply:GetVelocity())
        end
        return
    end
    if ply:GetMoveType() ~= MOVETYPE_NOCLIP then ply:SetMoveType(MOVETYPE_NOCLIP) end
    ply:SetPos(pos - Vector(0, 0, 64))
end)

net.Receive("garrycraft_spawn", function(_, ply)
    if not IsValid(ply) or not ply:IsListenServerHost() and not game.SinglePlayer() then
        log("Demande d'objet refusée (joueur non hôte)")
        return
    end
    local pos = net.ReadVector()
    local yaw = net.ReadFloat()

    local prop = ents.Create("prop_physics")
    if not IsValid(prop) then return end
    prop:SetModel(MODELS[math.random(#MODELS)])
    prop:SetPos(pos)
    prop:SetAngles(Angle(0, yaw, 0))
    prop:Spawn()
    -- Une ombre assombrirait le fond magenta, qui ne serait plus transparent : pas d'ombre.
    prop:DrawShadow(false)
    -- Monte l'objet de sa demi-hauteur pour qu'il ne naisse pas à moitié dans le sol.
    prop:SetPos(pos + Vector(0, 0, prop:OBBMaxs().z))
    local phys = prop:GetPhysicsObject()
    if IsValid(phys) then phys:Wake() end
    local inWorld = util.IsInWorld(prop:GetPos())
    log(string.format("Objet créé : %s à (%.0f, %.0f, %.0f)%s", prop:GetModel(), pos.x, pos.y, pos.z,
        inWorld and "" or " -- HORS DE LA MAP, il va disparaître"))

    table.insert(spawned, prop)
    while #spawned > MAX_PROPS do
        local old = table.remove(spawned, 1)
        if IsValid(old) then old:Remove() end
    end
end)

net.Receive("garrycraft_clear", function(_, ply)
    if not IsValid(ply) then return end
    clearProps()
    log("Objets nettoyés (touche H)")
end)

-- Armes : les vraies armes de GMod, données au joueur quand on active le mode armes (X).
net.Receive("garrycraft_physgun", function(_, ply)
    if not IsValid(ply) then return end
    local on = net.ReadBool()
    if on and not ply.GarryCraftWeapons and ply:Alive() then
        -- Vie de GMod ramenée à 100 au plus (pas de soin gratuit en rebasculant avec X).
        ply:SetMaxHealth(100)
        if ply:Health() > 100 then ply:SetHealth(100) end
    end
    ply.GarryCraftWeapons = on -- mode armes : le joueur vit et meurt dans GMod (garrycraft_events.lua)
    if on then
        -- Les armes du mode Sandbox (Physgun, Tool Gun, Gravity Gun, armes de HL2...) et leurs
        -- munitions, puis le Physgun en main.
        hook.Run("PlayerLoadout", ply)
        if not ply:HasWeapon("weapon_physgun") then ply:Give("weapon_physgun") end
        if not ply:HasWeapon("gmod_tool") then ply:Give("gmod_tool") end
        ply:SelectWeapon("weapon_physgun")
        log("Armes GMod données (" .. #ply:GetWeapons() .. "), Physgun en main")
    end
end)

-- Le terrain Minecraft ne s'attrape pas.
hook.Add("PhysgunPickup", "GarryCraft_NoTerrain", function(ply, ent)
    -- (ni les boîtes des mobs Minecraft : c'est Minecraft qui les fait bouger)
    if ent:GetClass() == "garrycraft_terrain" or ent:GetClass() == "garrycraft_mob" then return false end
end)

-- L'objet tenu est partagé avec le client, qui dessine le rayon jusqu'à lui.
hook.Add("OnPhysgunPickup", "GarryCraft_Held", function(ply, ent)
    ply:SetNW2Entity("garrycraft_held", ent)
end)
hook.Add("PhysgunDrop", "GarryCraft_Held", function(ply, ent)
    ply:SetNW2Entity("garrycraft_held", NULL)
end)

-- Ce qui est créé depuis le menu Q (objets, ragdolls, PNJ, véhicules, entités) : sans ombre
-- (elle ne serait pas transparente), et nettoyé par la touche H comme le reste.
local function adopt(ent)
    if not IsValid(ent) then return end
    ent:DrawShadow(false)
    table.insert(spawned, ent)
    while #spawned > MAX_PROPS do
        local old = table.remove(spawned, 1)
        if IsValid(old) then old:Remove() end
    end
end
hook.Add("PlayerSpawnedProp", "GarryCraft_Menu", function(ply, model, ent) adopt(ent) end)
hook.Add("PlayerSpawnedRagdoll", "GarryCraft_Menu", function(ply, model, ent) adopt(ent) end)
hook.Add("PlayerSpawnedNPC", "GarryCraft_Menu", function(ply, ent) adopt(ent) end)
hook.Add("PlayerSpawnedSENT", "GarryCraft_Menu", function(ply, ent) adopt(ent) end)
hook.Add("PlayerSpawnedVehicle", "GarryCraft_Menu", function(ply, ent) adopt(ent) end)
hook.Add("PlayerSpawnedEffect", "GarryCraft_Menu", function(ply, model, ent) adopt(ent) end)

-- Le terrain ne doit jamais être dégelé (rechargement du Physgun, Gravity Gun) : il tomberait.
local function isTerrain(ent) return IsValid(ent) and ent:GetClass() == "garrycraft_terrain" end
hook.Add("CanPlayerUnfreeze", "GarryCraft_TerrainFrozen", function(ply, ent) if isTerrain(ent) then return false end end)
hook.Add("GravGunPickupAllowed", "GarryCraft_TerrainFrozen", function(ply, ent) if isTerrain(ent) then return false end end)
hook.Add("GravGunPunt", "GarryCraft_TerrainFrozen", function(ply, ent) if isTerrain(ent) then return false end end)
