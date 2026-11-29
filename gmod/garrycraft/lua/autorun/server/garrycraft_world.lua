-- GarryCraft, côté serveur de Garry's Mod.
-- Étape 10 :
--   * Mobs Minecraft -> GMod (mobs.txt) : une boîte invisible par mob (entité garrycraft_mob) ;
--     les objets lancés et les véhicules qui la percutent blessent le vrai mob, les PNJ de GMod
--     le combattent (leurs coups de griffe ou de matraque sont transmis à Minecraft).
--   * Objets GMod -> Minecraft (props.txt) : les blocs occupés par les objets au repos, que le mod
--     remplit de barrières invisibles : on marche dessus, on s'abrite derrière.
-- Les coups vont à Minecraft par events.txt (voir garrycraft_events.lua) :
--   « <numéro> H idMob dégâts parLeJoueur poussée_x poussée_y poussée_z ».

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local MOBS_FILE = "garrycraft/mobs.txt"
local PROPS_FILE = "garrycraft/props.txt"

local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

local function host()
    for _, ply in ipairs(player.GetHumans()) do
        if ply:IsListenServerHost() or game.SinglePlayer() then return ply end
    end
end

-- Envoi d'un coup à Minecraft (même fichier et même numérotation que les tirs et explosions).
local function hitMob(mob, mcDamage, byPlayer, push)
    if not GC.SendEvent or not IsValid(mob) then return end
    mcDamage = math.Clamp(mcDamage, 0.5, 40)
    push = push or vector_origin
    -- Poussée en blocs par tick, axes Minecraft : (x, -z, y) Source -> (x, y, z) Minecraft.
    GC.SendEvent(string.format("H %d %.2f %d %.3f %.3f %.3f", mob:GetMcId(), mcDamage,
        byPlayer and 1 or 0, push.x, push.z, -push.y))
end

-- Mobs ----------------------------------------------------------------------------------------

local mobs = {} -- id Minecraft -> entité garrycraft_mob
local lastMobsSeq

local NPC_FRIENDS = { npc_citizen = true, npc_alyx = true, npc_barney = true, npc_monk = true,
    npc_vortigaunt = true, npc_dog = true, npc_eli = true, npc_kleiner = true, npc_mossman = true,
    npc_breen = true, npc_gman = true, npc_magnusson = true, npc_fisherman = true }

-- Les PNJ hostiles au joueur attaquent tous les mobs ; les PNJ amis attaquent les monstres.
local function setRelation(npc, mob)
    if not IsValid(npc) or not npc:IsNPC() or not IsValid(mob) then return end
    if mob.McObject then
        npc:AddEntityRelationship(mob, D_NU, 0) -- les PNJ ne tirent pas sur les objets
        return
    end
    local ply = host()
    local hostileNpc = IsValid(ply) and npc:Disposition(ply) == D_HT
    local friendly = NPC_FRIENDS[npc:GetClass()] or (IsValid(ply) and npc:Disposition(ply) == D_LI)
    if hostileNpc then
        npc:AddEntityRelationship(mob, D_HT, 50)
    elseif friendly and mob.McHostile then
        npc:AddEntityRelationship(mob, D_HT, 60)
    else
        npc:AddEntityRelationship(mob, D_NU, 0)
    end
end

hook.Add("OnEntityCreated", "GarryCraft_MobRelations", function(ent)
    timer.Simple(0.2, function()
        if not IsValid(ent) or not ent:IsNPC() then return end
        for _, mob in pairs(mobs) do setRelation(ent, mob) end
    end)
end)

local function readMobs()
    local s = GC.ReadData(MOBS_FILE)
    if not s then return nil end
    local lines = string.Explode("\n", s)
    local h = string.Explode(" ", lines[1] or "")
    if h[1] ~= "GM1" then return nil end
    local seq = tonumber(h[2])
    if not seq or seq == lastMobsSeq then return nil end
    lastMobsSeq = seq
    local list, projectiles = {}, {}
    for i = 2, #lines do
        local f = string.Explode(" ", lines[i])
        if f[1] == "P" and #f >= 9 then
            local id, x, y, z = tonumber(f[2]), tonumber(f[4]), tonumber(f[5]), tonumber(f[6])
            if id and x and y and z then projectiles[id] = { type = f[3], x = x, y = y, z = z } end
        elseif #f >= 8 then
            local id = tonumber(f[1])
            local x, y, z, w, hgt = tonumber(f[3]), tonumber(f[4]), tonumber(f[5]), tonumber(f[6]), tonumber(f[7])
            if id and x and y and z and w and hgt then
                list[id] = { type = f[2], x = x, y = y, z = z, w = w, h = hgt, hostile = f[8] == "1",
                    object = f[9] == "o" }
            end
        end
    end
    return list, projectiles
end

-- Projectiles Minecraft (flèches, tridents, boules de feu, boules de neige...) : on regarde ce
-- qu'ils traversent dans GMod entre deux positions et on blesse ou pousse ce qu'ils touchent.
local PROJECTILE_DAMAGE = {
    Arrow = 30, SpectralArrow = 30, ThrownTrident = 45, LargeFireball = 30, SmallFireball = 15,
    DragonFireball = 40, WitherSkull = 40, ShulkerBullet = 20, LlamaSpit = 5,
    FireworkRocketEntity = 25, Snowball = 1, ThrownEgg = 1, WindCharge = 1, BreezeWindCharge = 1,
}
local FIRE_PROJECTILES = { LargeFireball = true, SmallFireball = true, DragonFireball = true }
local projLast, projDone = {}, {}

local function handleProjectiles(projectiles, base, o)
    for id, p in pairs(projectiles) do
        local pos = GC.ToSource(base, p.x, p.y, p.z, o.x, o.y, o.z)
        local last = projLast[id]
        if last and not projDone[id] and last:DistToSqr(pos) > 1 then
            local tr = GC.RawTraceLine({
                start = last, endpos = pos, mask = MASK_SHOT,
                filter = function(ent)
                    local c = ent:GetClass()
                    -- (les PNJ sont touchés par leur double dans Minecraft : pas deux fois)
                    return c ~= "garrycraft_terrain" and c ~= "garrycraft_mob" and not ent:IsPlayer()
                        and not ent:IsNPC()
                end,
            })
            if tr.Hit and IsValid(tr.Entity) then
                projDone[id] = true
                local amount = PROJECTILE_DAMAGE[p.type] or 10
                local dir = (pos - last):GetNormalized()
                local info = DamageInfo()
                info:SetDamage(amount)
                info:SetAttacker(game.GetWorld())
                info:SetInflictor(game.GetWorld())
                info:SetDamageType(FIRE_PROJECTILES[p.type] and DMG_BURN or DMG_SLASH)
                info:SetDamagePosition(tr.HitPos)
                info:SetDamageForce(dir * 300 * math.max(amount, 8))
                tr.Entity:TakeDamageInfo(info)
                local phys = tr.Entity:GetPhysicsObject()
                if IsValid(phys) and tr.Entity:GetMoveType() == MOVETYPE_VPHYSICS then
                    phys:ApplyForceOffset(dir * math.min(phys:GetMass(), 100) * 6 * math.max(amount, 8), tr.HitPos)
                end
                if FIRE_PROJECTILES[p.type] then tr.Entity:Ignite(5) end
            end
        end
        projLast[id] = pos
    end
    for id in pairs(projLast) do
        if not projectiles[id] then projLast[id], projDone[id] = nil, nil end
    end
end

local mobsAnnounced = false
local lastMobsData = 0
timer.Create("GarryCraft_Mobs", 0, 0, function()
    if not GC.Throttle("mobs", 0.05) then return end
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local list, projectiles = readMobs()
    if not list then
        -- Minecraft ne donne plus de nouvelles : on retire les boîtes.
        if RealTime() - lastMobsData > 2 and next(mobs) then
            for id, mob in pairs(mobs) do if IsValid(mob) then mob:Remove() end end
            mobs = {}
        end
        return
    end
    lastMobsData = RealTime()
    handleProjectiles(projectiles, base, o)
    for id, m in pairs(list) do
        local mob = mobs[id]
        local pos = GC.ToSource(base, m.x, m.y, m.z, o.x, o.y, o.z)
        if not IsValid(mob) then
            mob = ents.Create("garrycraft_mob")
            if IsValid(mob) then
                mob:SetPos(pos)
                mob:Spawn()
                mob:SetMcId(id)
                mob:SetMcType(m.type)
                mob.McHostile = m.hostile
                mob.McObject = m.object -- objet (au sol, wagonnet, bateau...) : pas un être vivant
                mob:SetBox(m.w, m.h)
                mobs[id] = mob
                for _, npc in ipairs(ents.GetAll()) do
                    if npc:IsNPC() then setRelation(npc, mob) end
                end
                if not mobsAnnounced then
                    mobsAnnounced = true
                    log("Mobs Minecraft présents dans GMod (premier : " .. m.type .. ")")
                end
            end
        else
            mob:SetBox(m.w, m.h)
            if not mob.GarryCraftHeld then mob:MoveTo(pos) end
        end
    end
    for id, mob in pairs(mobs) do
        if not list[id] then
            if IsValid(mob) then mob:Remove() end
            mobs[id] = nil
        end
    end
end)

-- Coups reçus par une boîte de mob dans GMod. Les balles, explosions et coups de pied-de-biche
-- du joueur sont déjà calculés par Minecraft (étape 9) : on ne les compte pas deux fois.
function GC.MobInjured(mob, dmg)
    if mob.McObject then return end
    local attacker = dmg:GetAttacker()
    if dmg:IsBulletDamage() or dmg:IsExplosionDamage() or dmg:IsDamageType(DMG_CRUSH)
        or dmg:IsDamageType(DMG_PHYSGUN) then return end
    -- Coups de mêlée de toutes les armes (couteaux, épées, poings des addons...) : la boîte du mob
    -- a été touchée dans GMod, Minecraft applique le coup.
    local byPlayer = IsValid(attacker) and attacker:IsPlayer()
    local amount = dmg:GetDamage()
    if amount <= 0 then return end
    local push = dmg:GetDamageForce()
    push = push:LengthSqr() > 0 and push:GetNormalized() * 0.3 or vector_origin
    hitMob(mob, amount / 5, byPlayer, push)
end

-- Objets lancés et véhicules qui percutent un mob. Vérifié 20 fois par seconde : objet rapide
-- dont la boîte touche celle du mob (fiable, quel que soit le rebond calculé par la physique).
local cooldown = {} -- [objet][mob] = instant du dernier coup
timer.Create("GarryCraft_Impacts", 0.05, 0, function()
    if not next(mobs) then return end
    local now = CurTime()
    for _, ent in ipairs(ents.GetAll()) do
        local cls = ent:GetClass()
        if (cls == "prop_physics" or cls == "prop_physics_multiplayer" or string.StartsWith(cls, "prop_vehicle")
            or cls == "prop_ragdoll") and IsValid(ent:GetPhysicsObject()) then
            local phys = ent:GetPhysicsObject()
            local vel = phys:GetVelocity()
            local speed = vel:Length()
            if speed > 250 then
                local amin, amax = ent:WorldSpaceAABB()
                for _, mob in pairs(mobs) do
                    if IsValid(mob) and not mob.McObject then
                        local p = mob:GetPos()
                        local r, h = (mob.boxR or 16) + 20, (mob.boxH or 64) + 20
                        if amax.x > p.x - r and amin.x < p.x + r and amax.y > p.y - r and amin.y < p.y + r
                            and amax.z > p.z - 20 and amin.z < p.z + h then
                            cooldown[ent] = cooldown[ent] or {}
                            if now - (cooldown[ent][mob] or 0) > 0.6 then
                                cooldown[ent][mob] = now
                                local mass = math.Clamp(phys:GetMass() / 25, 0.5, 8)
                                local damage = (speed - 200) / 120 * mass
                                hitMob(mob, damage, true, vel:GetNormalized() * math.min(speed / 1000, 1.2))
                            end
                        end
                    end
                end
            end
        end
    end
    for ent in pairs(cooldown) do
        if not IsValid(ent) then cooldown[ent] = nil end
    end
end)

-- Objets solides dans Minecraft ---------------------------------------------------------------

local SOLID_SKIP = { garrycraft_terrain = true, garrycraft_mob = true, prop_ragdoll = true }
local MAX_CELLS_PER_PROP = 96

local function propCells(ent, base, o, cells)
    local s = GC.SCALE
    local mins, maxs = ent:OBBMins(), ent:OBBMaxs()
    local size = maxs - mins
    local volume = (size.x / s) * (size.y / s) * (size.z / s)
    if volume < 0.05 then return end -- canettes, bouteilles... trop petites pour un bloc
    local amin, amax = ent:WorldSpaceAABB()
    local x1, y1, z1 = GC.ToMinecraft(base, amin, o.x, o.y, o.z)
    local x2, y2, z2 = GC.ToMinecraft(base, amax, o.x, o.y, o.z)
    -- (l'axe z Minecraft est inversé par rapport à y Source : on remet dans l'ordre)
    local bx1, bx2 = math.floor(math.min(x1, x2)), math.floor(math.max(x1, x2))
    local by1, by2 = math.floor(math.min(y1, y2)), math.floor(math.max(y1, y2))
    local bz1, bz2 = math.floor(math.min(z1, z2)), math.floor(math.max(z1, z2))
    local count, found = 0, false
    for bx = bx1, bx2 do
        for by = by1, by2 do
            for bz = bz1, bz2 do
                count = count + 1
                if count > MAX_CELLS_PER_PROP then return end
                -- Le centre du bloc est-il dans l'objet ?
                local center = GC.ToSource(base, bx + 0.5, by + 0.5, bz + 0.5, o.x, o.y, o.z)
                local l = ent:WorldToLocal(center)
                if l.x >= mins.x and l.x <= maxs.x and l.y >= mins.y and l.y <= maxs.y
                    and l.z >= mins.z and l.z <= maxs.z then
                    cells[bx .. " " .. by .. " " .. bz] = true
                    found = true
                end
            end
        end
    end
    -- Objet assez gros mais qui ne couvre aucun centre de bloc : on prend le bloc de son centre.
    if not found and volume >= 0.25 then
        local x, y, z = GC.ToMinecraft(base, ent:WorldSpaceCenter(), o.x, o.y, o.z)
        cells[math.floor(x) .. " " .. math.floor(y) .. " " .. math.floor(z)] = true
    end
end

local propsSeq = 0
timer.Create("GarryCraft_SolidProps", 0.1, 0, function()
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local cells = {}
    local ply = host()
    local center = IsValid(ply) and ply:GetPos() or base
    local range = (48 * GC.SCALE) ^ 2
    for _, ent in ipairs(ents.GetAll()) do
        local phys = ent:GetPhysicsObject()
        if IsValid(phys) and not SOLID_SKIP[ent:GetClass()] and not ent:IsPlayer() and not ent:IsNPC()
            and not ent:IsWeapon() and not ent:IsNextBot() and ent:GetMoveType() == MOVETYPE_VPHYSICS
            and ent:GetSolid() ~= SOLID_NONE and not ent:IsPlayerHolding()
            and phys:GetVelocity():LengthSqr() < 60 * 60 and ent:GetPos():DistToSqr(center) < range then
            -- Un véhicule occupé ne se remplit pas de barrières (le joueur est dedans).
            if not (ent:IsVehicle() and IsValid(ent:GetDriver())) then
                propCells(ent, base, o, cells)
            end
        end
    end
    propsSeq = propsSeq + 1
    local out = { "GP1 " .. propsSeq }
    for k in pairs(cells) do out[#out + 1] = k end
    GC.WriteData(PROPS_FILE, table.concat(out, "\n") .. "\n")
end)


-- Main Minecraft (pioche, hache, épée...) sur les objets et PNJ de GMod -------------------------

util.AddNetworkString("garrycraft_mine")

-- Code d'outil envoyé par Minecraft : type + 8 × matériau (voir Tools.java).
-- Types : 0 main, 1 pioche, 2 hache, 3 épée, 4 pelle, 5 houe, 6 masse/trident, 7 autre objet.
local TYPE_ON_PROPS = { [0] = 6, 16, 16, 10, 12, 8, 20, 6 }
local TYPE_ON_NPCS = { [0] = 5, 10, 18, 25, 8, 6, 30, 5 }
-- Matériaux : 0 aucun, 1 bois, 2 pierre, 3 fer, 4 or, 5 diamant, 6 netherite, 7 cuivre.
local TIER = { [0] = 1, 1, 1.3, 1.7, 1.3, 2.2, 2.6, 1.5 }

local HIT_SOUNDS = {
    wood = "physics/wood/wood_box_impact_hard%d.wav",
    metal = "physics/metal/metal_solid_impact_hard%d.wav",
    glass = "physics/glass/glass_impact_hard%d.wav",
    flesh = "physics/flesh/flesh_impact_hard%d.wav",
}
local BREAK_SOUNDS = {
    wood = "physics/wood/wood_crate_break%d.wav",
    metal = "physics/metal/metal_box_break%d.wav",
    glass = "physics/glass/glass_sheet_break%d.wav",
}

local function materialOf(ent)
    local phys = ent:GetPhysicsObject()
    local m = IsValid(phys) and string.lower(phys:GetMaterial() or "") or ""
    if m:find("wood", 1, true) then return "wood" end
    if m:find("metal", 1, true) or m:find("canister", 1, true) or m:find("computer", 1, true) then return "metal" end
    if m:find("glass", 1, true) then return "glass" end
    if m:find("flesh", 1, true) then return "flesh" end
    return "metal"
end

-- Casse « à la Minecraft » : particules et bruit de bloc cassé dans Minecraft, aux blocs
-- couverts par l'objet (au plus 6).
local function minecraftBreak(ent, mat)
    local base, o = GC.Base(), GC.Origin
    if not base or not o or not GC.SendEvent then return end
    local amin, amax = ent:WorldSpaceAABB()
    local step = GC.SCALE
    local sent, seen = 0, {}
    for x = amin.x + step / 2, math.max(amax.x, amin.x + step / 2), step do
        for y = amin.y + step / 2, math.max(amax.y, amin.y + step / 2), step do
            for z = amin.z + step / 2, math.max(amax.z, amin.z + step / 2), step do
                local mx, my, mz = GC.ToMinecraft(base, Vector(x, y, z), o.x, o.y, o.z)
                local key = math.floor(mx) .. " " .. math.floor(my) .. " " .. math.floor(mz)
                if not seen[key] and sent < 6 then
                    seen[key] = true
                    sent = sent + 1
                    GC.SendEvent(string.format("K %.2f %.2f %.2f %s", mx, my, mz, mat))
                end
            end
        end
    end
end

net.Receive("garrycraft_mine", function(_, ply)
    local ent = net.ReadEntity()
    local code = net.ReadUInt(6)
    local hit = net.ReadVector()
    if not IsValid(ply) or not IsValid(ent) or ent:IsPlayer() then return end
    local cls = ent:GetClass()
    if cls == "garrycraft_terrain" or cls == "garrycraft_mob" then return end
    if hit:DistToSqr(ply:EyePos()) > (6 * GC.SCALE) ^ 2 then return end
    if cls == "garrycraft_block" then
        -- Bloc détaché : cassé d'un coup (comme un bloc tendre), il tombe en objet à ramasser.
        local base, o = GC.Base(), GC.Origin
        if base and o and GC.SendEvent then
            local x, y, z = GC.ToMinecraft(base, ent:GetPos(), o.x, o.y, o.z)
            GC.SendEvent(string.format("K %.2f %.2f %.2f stone", x, y, z))
            GC.SendEvent(string.format("I %.2f %.2f %.2f %s", x, y, z, ent:GetBlockName()))
        end
        ent:Remove()
        return
    end
    local kind, tier = code % 8, math.floor(code / 8)
    local living = ent:IsNPC() or ent:IsNextBot()
    local amount = ((living and TYPE_ON_NPCS or TYPE_ON_PROPS)[kind] or 6) * (TIER[tier] or 1)
    local aim = ply:GetAimVector()

    local info = DamageInfo()
    info:SetDamage(amount)
    info:SetAttacker(ply)
    info:SetInflictor(ply)
    info:SetDamageType(DMG_CLUB)
    info:SetDamagePosition(hit)
    info:SetDamageForce(aim * amount * 200)

    local mat = living and "flesh" or materialOf(ent)
    ent:EmitSound(string.format(HIT_SOUNDS[mat] or HIT_SOUNDS.metal, math.random(1, 3)), 70)
    if living then
        ent:TakeDamageInfo(info) -- PNJ : dégâts normaux de GMod
        return
    end
    if ent:Health() > 0 then
        -- Caisses et objets cassables : dégâts normaux, fissures selon la vie restante.
        ent.GarryCraftMaxHealth = ent.GarryCraftMaxHealth or math.max(ent:GetMaxHealth(), ent:Health())
        if ent:Health() - amount <= 0 then minecraftBreak(ent, mat) end
        ent:TakeDamageInfo(info)
        if IsValid(ent) then
            ent:SetNW2Float("garrycraft_mined", 1 - ent:Health() / ent.GarryCraftMaxHealth)
            ent.GarryCraftMinedAt = CurTime()
        end
        return
    end

    -- Objet incassable dans GMod (canapé, frigo...) : il se « mine » comme un bloc.
    local phys = ent:GetPhysicsObject()
    local mass = IsValid(phys) and phys:GetMass() or 50
    if IsValid(phys) and ent:GetMoveType() == MOVETYPE_VPHYSICS then
        phys:ApplyForceOffset(aim * math.min(mass, 150) * 15, hit)
    end
    ent.GarryCraftMined = (ent.GarryCraftMined or 0) + amount
    ent.GarryCraftMinedAt = CurTime()
    local need = math.Clamp(mass * 1.2, 30, 400)
    if ent.GarryCraftMined >= need then
        minecraftBreak(ent, mat)
        ent:Remove()
    else
        ent:SetNW2Float("garrycraft_mined", ent.GarryCraftMined / need) -- fissures (client)
    end
end)

-- Comme un bloc qu'on arrête de miner : les fissures disparaissent au bout de quelques secondes.
timer.Create("GarryCraft_MinedDecay", 1, 0, function()
    local now = CurTime()
    for _, ent in ipairs(ents.GetAll()) do
        if ent.GarryCraftMinedAt and now - ent.GarryCraftMinedAt > 4 and ent:Health() <= 0 then
            ent.GarryCraftMined, ent.GarryCraftMinedAt = nil, nil
            ent:SetNW2Float("garrycraft_mined", 0)
        end
    end
end)

-- Eau, lave et feu de Minecraft ---------------------------------------------------------------
-- Dans l'eau, les objets flottent (le bois mieux que le métal) et s'éteignent ; dans la lave
-- ou le feu, objets et PNJ prennent feu.
timer.Create("GarryCraft_Fluids", 0.05, 0, function()
    local t, base = GC.Terrain, GC.Base()
    if not t or not base then return end
    for _, ent in ipairs(ents.GetAll()) do
        local cls = ent:GetClass()
        if cls ~= "garrycraft_terrain" and cls ~= "garrycraft_mob" and not ent:IsPlayer()
            and ent:GetSolid() ~= SOLID_NONE and not IsValid(ent:GetOwner()) then
            local code = GC.TerrainCode(t, base, ent:WorldSpaceCenter())
            if code == 50 then
                if ent:IsOnFire() then ent:Extinguish() end
                local phys = ent:GetPhysicsObject()
                if IsValid(phys) and ent:GetMoveType() == MOVETYPE_VPHYSICS and phys:IsMotionEnabled()
                    and not ent:IsPlayerHolding() then
                    local m = string.lower(phys:GetMaterial() or "")
                    local float = m:find("wood", 1, true) and 1.6 or (m:find("metal", 1, true) and 0.6 or 1.25)
                    phys:Wake()
                    phys:ApplyForceCenter(Vector(0, 0, phys:GetMass() * 600 * float * 0.05))
                    phys:SetVelocity(phys:GetVelocity() * 0.9)
                    phys:AddAngleVelocity(-phys:GetAngleVelocity() * 0.1)
                end
            elseif (code == 51 or code == 52) and not ent:IsOnFire() then
                ent:Ignite(code == 51 and 8 or 4)
            end
        end
    end
end)

-- PNJ suspendus en l'air : quand le bloc Minecraft sous leurs pieds disparaît (cassé, poussé par
-- un piston...), GMod ne s'en aperçoit pas toujours. Rien sous les pieds : on les fait tomber.
timer.Create("GarryCraft_NpcGround", 0.5, 0, function()
    if not GC.Base() then return end
    for _, npc in ipairs(ents.GetAll()) do
        if npc:IsNPC() and npc:IsOnGround() and npc:GetMoveType() == MOVETYPE_STEP then
            local pos = npc:GetPos()
            local tr = GC.RawTraceHull({
                start = pos + Vector(0, 0, 4), endpos = pos - Vector(0, 0, 8),
                mins = npc:OBBMins() * 0.9, maxs = npc:OBBMaxs() * 0.9,
                mask = MASK_NPCSOLID, filter = npc,
            })
            if not tr.Hit then
                npc:SetGroundEntity(NULL)
                npc:RemoveFlags(FL_ONGROUND)
            end
        end
    end
end)

-- Physgun et Gravity Gun sur les mobs Minecraft (voir client/garrycraft_grab.lua) ---------------
-- Le client envoie les clics ; ici on vise depuis les yeux du joueur (la caméra Minecraft) : le
-- viseur doit passer n'importe où sur le corps du mob (avec un peu de marge). Le mob est tenu par
-- le point attrapé, 20 fois par seconde, puis lâché ou projeté. Minecraft déplace le vrai mob
-- (événement « T id x y z vx vy vz », vitesse en blocs par tick). Le joueur porte le mob tenu
-- (garrycraft_held) : le client dessine le rayon courbe du Physgun jusqu'à lui.
util.AddNetworkString("garrycraft_grab")
local GRAB_PHYSGUN, RELEASE, GRAVGUN_TOGGLE, PUNT = 1, 2, 3, 4
local PHYSGUN_RANGE, GRAVGUN_RANGE, GRAVGUN_HOLD = 4096, 6 * 40, 2.5 * 40
local PUNT_SPEED = 1400
local MARGIN = 8 -- unités de marge autour du corps du mob
local holding = {} -- joueur -> { mob, dist, offset, gun, last, lastTime }

-- Intersection rayon / boîte alignée (méthode des « dalles ») : distance d'entrée, ou nil.
local function rayBox(origin, dir, mins, maxs)
    local tmin, tmax = 0, math.huge
    for _, axis in ipairs({ "x", "y", "z" }) do
        local o, d = origin[axis], dir[axis]
        if math.abs(d) < 1e-6 then
            if o < mins[axis] or o > maxs[axis] then return nil end
        else
            local t1, t2 = (mins[axis] - o) / d, (maxs[axis] - o) / d
            if t1 > t2 then t1, t2 = t2, t1 end
            tmin, tmax = math.max(tmin, t1), math.min(tmax, t2)
            if tmin > tmax then return nil end
        end
    end
    return tmin
end

local function blockedByTerrain(from, to)
    local tr = GC.RawTraceLine({ start = from, endpos = to, mask = MASK_SOLID, ignoreworld = true,
        filter = function(e) return e:GetClass() == "garrycraft_terrain" end })
    return tr.Hit
end

-- Mob visé : celui dont le corps croise le viseur le plus près ; à défaut (Gravity Gun), le plus
-- proche du viseur dans un cône de 10°. Renvoie le mob, la distance et le point attrapé.
local function aimedMob(ply, range, cone)
    local eye, aim = ply:EyePos(), ply:GetAimVector()
    local best, bestDist
    for _, mob in pairs(mobs) do
        if IsValid(mob) then
            local p, r, h = mob:GetPos(), (mob.boxR or 16) + MARGIN, (mob.boxH or 40) + MARGIN
            local t = rayBox(eye, aim, p + Vector(-r, -r, -MARGIN), p + Vector(r, r, h))
            if t and t <= range and (not bestDist or t < bestDist) then
                local hit = eye + aim * t
                if not blockedByTerrain(eye, hit) then best, bestDist = mob, t end
            end
        end
    end
    if best then return best, bestDist, eye + aim * bestDist end
    if not cone then return nil end
    local cosMax, bestDot = math.cos(math.rad(cone)), nil
    for _, mob in pairs(mobs) do
        if IsValid(mob) then
            local center = mob:GetPos() + Vector(0, 0, (mob.boxH or 40) / 2)
            local to = center - eye
            local dist = to:Length()
            local dot = dist > 1 and aim:Dot(to / dist) or -1
            if dist <= range and dot >= cosMax and (not bestDot or dot > bestDot)
                and not blockedByTerrain(eye, center) then
                best, bestDot, bestDist = mob, dot, dist
            end
        end
    end
    if best then return best, bestDist, best:GetPos() + Vector(0, 0, (best.boxH or 40) / 2) end
end

local function sendMob(mob, feet, velocity)
    local base, o = GC.Base(), GC.Origin
    if not base or not o or not GC.SendEvent or not IsValid(mob) then return end
    local x, y, z = GC.ToMinecraft(base, feet, o.x, o.y, o.z)
    local k = 1 / GC.SCALE / 20 -- unités Source par seconde -> blocs par tick
    local vx = math.Clamp(velocity.x * k, -4, 4)
    local vy = math.Clamp(velocity.z * k, -4, 4)
    local vz = math.Clamp(-velocity.y * k, -4, 4)
    GC.SendEvent(string.format("T %d %.3f %.3f %.3f %.4f %.4f %.4f", mob:GetMcId(), x, y, z, vx, vy, vz))
    mob:MoveTo(feet)
end

-- Contour lumineux bleu (comme celui du Physgun sur les objets GMod) sur le mob tenu : c'est
-- Minecraft qui le dessine (effet « surbrillance »), événement « G id 1/0 ».
local function glow(mob, on)
    if IsValid(mob) and GC.SendEvent then GC.SendEvent(string.format("G %d %d", mob:GetMcId(), on and 1 or 0)) end
end

local grabLogs = 0
local function grabLog(msg)
    if grabLogs < 30 then grabLogs = grabLogs + 1 log(msg) end
end

local function hold(ply, mob, dist, grabPoint, gun, kind)
    holding[ply] = { mob = mob, dist = dist, offset = grabPoint - mob:GetPos(), gun = gun,
        kind = kind or "mob" }
    mob.GarryCraftHeld = true
    ply:SetNW2Entity("garrycraft_held", mob)
    ply:SetNW2Vector("garrycraft_held_offset", grabPoint - mob:GetPos())
    if kind ~= "block" then glow(mob, true) end
end

local function release(ply, velocity)
    local h = holding[ply]
    holding[ply] = nil
    if IsValid(ply) then ply:SetNW2Entity("garrycraft_held", NULL) end
    if not h then return end
    if h.kind == "block" then
        -- Bloc détaché : un vrai objet physique, il garde son élan (ou reçoit celui du tir).
        if IsValid(h.mob) then
            h.mob.GarryCraftHeld = nil
            local phys = h.mob:GetPhysicsObject()
            if IsValid(phys) and velocity:LengthSqr() > 1 then phys:SetVelocity(velocity) end
        end
        return
    end
    if IsValid(h.mob) then
        h.mob.GarryCraftHeld = nil
        if h.last then sendMob(h.mob, h.last, velocity) end
    end
    glow(h.mob, false)
end

-- Blocs Minecraft attrapés : on demande à Minecraft de retirer le bloc visé (« D x y z demande »),
-- qui répond (« BD demande x y z nom ») ; on crée alors le cube physique et on le tient ou le lance.
local pendingDetach, detachSeq = {}, 0

local function aimedTerrain(ply, range)
    local eye, aim = ply:EyePos(), ply:GetAimVector()
    local tr = GC.RawTraceLine({ start = eye, endpos = eye + aim * range, filter = ply })
    if tr.Hit and IsValid(tr.Entity) and tr.Entity:GetClass() == "garrycraft_terrain" then return tr end
end

-- Attraper les blocs de Minecraft au Physgun / Gravity Gun : désactivé (à la demande).
GC.GrabBlocks = false
local function requestDetach(ply, tr, gun, action, dist)
    if not GC.GrabBlocks then return end
    local base, o = GC.Base(), GC.Origin
    if not base or not o or not GC.SendEvent then return end
    local x, y, z = GC.ToMinecraft(base, tr.HitPos - tr.HitNormal * 2, o.x, o.y, o.z)
    detachSeq = detachSeq + 1
    pendingDetach[detachSeq] = { ply = ply, gun = gun, action = action, dist = dist, time = CurTime() }
    GC.SendEvent(string.format("D %d %d %d %d", math.floor(x), math.floor(y), math.floor(z), detachSeq))
end

function GC.OnBlockDetached(request, x, y, z, name)
    local req = pendingDetach[tonumber(request) or -1]
    pendingDetach[tonumber(request) or -1] = nil
    if not req or not name or name == "-" then return end
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local block = ents.Create("garrycraft_block")
    if not IsValid(block) then return end
    block:SetPos(GC.ToSource(base, x + 0.5, y + 0.5, z + 0.5, o.x, o.y, o.z))
    block:SetBlockName(name)
    block:Spawn()
    block:Activate()
    block.GarryCraftRestAt = nil
    -- Le terrain GMod contient encore ce bloc pendant un instant (jusqu'à sa mise à jour) : le cube
    -- n'entre en collision avec rien pendant une demi-seconde, pour ne pas naître coincé dedans.
    block:SetCollisionGroup(COLLISION_GROUP_IN_VEHICLE)
    timer.Simple(0.5, function()
        if IsValid(block) then block:SetCollisionGroup(COLLISION_GROUP_NONE) end
    end)
    local ply = req.ply
    if not IsValid(ply) then return end
    local aim = ply:GetAimVector()
    if req.action == "punt" then
        local phys = block:GetPhysicsObject()
        if IsValid(phys) then phys:SetVelocity(aim * PUNT_SPEED) end
        ply:EmitSound("weapons/physcannon/superphys_launch" .. math.random(1, 4) .. ".wav")
    elseif req.action == "hold" and not req.released and not holding[ply] then
        hold(ply, block, req.dist, block:GetPos(), req.gun, "block")
        if req.gun == "weapon_physcannon" then ply:EmitSound("weapons/physcannon/physcannon_pickup.wav") end
    end
end

net.Receive("garrycraft_grab", function(_, ply)
    if not IsValid(ply) then return end
    local action = net.ReadUInt(3)
    local h = holding[ply]
    if action == GRAB_PHYSGUN then
        if h then return end
        local mob, dist, point = aimedMob(ply, PHYSGUN_RANGE, nil)
        if mob then
            hold(ply, mob, dist, point, "weapon_physgun")
        else
            local tr = aimedTerrain(ply, PHYSGUN_RANGE)
            if tr then requestDetach(ply, tr, "weapon_physgun", "hold", tr.Fraction * PHYSGUN_RANGE) end
        end
        grabLog("Physgun : " .. (mob and ("mob " .. mob:GetMcType() .. " attrapé") or "aucun mob visé"))
    elseif action == RELEASE then
        for _, req in pairs(pendingDetach) do
            if req.ply == ply and req.gun == "weapon_physgun" then req.released = true end
        end
        if h and h.gun == "weapon_physgun" then
            -- Lâché avec l'élan du dernier mouvement.
            local now = CurTime()
            local feet = ply:EyePos() + ply:GetAimVector() * h.dist - h.offset
            local dt = math.max(now - (h.lastTime or now), 0.02)
            release(ply, h.last and (feet - h.last) / dt or vector_origin)
        end
    elseif action == GRAVGUN_TOGGLE then
        if h then
            release(ply, vector_origin)
        else
            local mob, _, point = aimedMob(ply, GRAVGUN_RANGE, 10)
            if not mob then
                local tr = aimedTerrain(ply, GRAVGUN_RANGE)
                if tr then requestDetach(ply, tr, "weapon_physcannon", "hold", GRAVGUN_HOLD) end
            end
            if mob then
                -- Le Gravity Gun ramène le mob devant lui, tenu par son milieu.
                hold(ply, mob, GRAVGUN_HOLD, mob:GetPos() + Vector(0, 0, (mob.boxH or 40) / 2), "weapon_physcannon")
                ply:EmitSound("weapons/physcannon/physcannon_pickup.wav")
            end
            grabLog("Gravity Gun : " .. (mob and ("mob " .. mob:GetMcType() .. " attrapé") or "aucun mob à portée"))
        end
    elseif action == PUNT then
        local aim = ply:GetAimVector()
        if h and h.gun == "weapon_physcannon" then
            release(ply, aim * PUNT_SPEED)
            ply:EmitSound("weapons/physcannon/superphys_launch" .. math.random(1, 4) .. ".wav")
        elseif not h then
            local mob = aimedMob(ply, GRAVGUN_RANGE, 10)
            if not mob then
                local tr = aimedTerrain(ply, GRAVGUN_RANGE)
                if tr then requestDetach(ply, tr, "weapon_physcannon", "punt", 0) end
            end
            grabLog("Gravity Gun (tir) : " .. (mob and ("mob " .. mob:GetMcType() .. " projeté") or "aucun mob à portée"))
            if mob then
                sendMob(mob, mob:GetPos() + Vector(0, 0, 4), aim * PUNT_SPEED * 0.7)
                ply:EmitSound("weapons/physcannon/superphys_launch" .. math.random(1, 4) .. ".wav")
            end
        end
    end
end)

timer.Create("GarryCraft_HoldMobs", 0, 0, function()
    if not GC.Throttle("holdmobs", 0.05) then return end
    for ply, h in pairs(holding) do
        local wep = IsValid(ply) and ply:GetActiveWeapon()
        if not IsValid(ply) or not IsValid(h.mob) or not IsValid(wep) or wep:GetClass() ~= h.gun then
            if IsValid(ply) then
                release(ply, vector_origin)
            else
                glow(h.mob, false)
                holding[ply] = nil
            end
        elseif h.kind == "block" then
            -- Le cube suit la visée en restant un objet physique (il cogne, il pousse).
            local phys = h.mob:GetPhysicsObject()
            if IsValid(phys) then
                local target = ply:EyePos() + ply:GetAimVector() * h.dist
                local vel = (target - h.mob:GetPos()) * 12
                if vel:Length() > 2500 then vel = vel:GetNormalized() * 2500 end
                phys:Wake()
                phys:SetVelocity(vel)
                phys:AddAngleVelocity(-phys:GetAngleVelocity() * 0.3)
            end
        else
            h.last = ply:EyePos() + ply:GetAimVector() * h.dist - h.offset
            h.lastTime = CurTime()
            sendMob(h.mob, h.last, vector_origin)
        end
    end
end)

-- PNJ dans l'eau Minecraft : ils flottent à la surface, la tête et les épaules hors de l'eau, en
-- se balançant, et nagent vers leur ennemi (ou restent sur place). À chaque tick du serveur. ----
local function waterSurface(t, base, pos)
    -- Hauteur Source du haut de la colonne d'eau au-dessus de ce point (nil si pas d'eau).
    local s = GC.SCALE
    local probe = Vector(pos.x, pos.y, pos.z)
    if GC.TerrainCode(t, base, probe) ~= 50 then return nil end
    for _ = 1, 8 do
        local above = probe + Vector(0, 0, s)
        if GC.TerrainCode(t, base, above) ~= 50 then break end
        probe = above
    end
    -- Haut du bloc d'eau trouvé : on arrondit au bloc Minecraft.
    local _, y = GC.ToMinecraft(base, probe, GC.Origin.x, GC.Origin.y, GC.Origin.z)
    return base.z + (math.floor(y) + 1 - GC.Origin.y) * s - 4 -- l'eau est un peu sous le bloc
end

hook.Add("Think", "GarryCraft_NpcSwim", function()
    local t, base = GC.Terrain, GC.Base()
    if not t or not base or not GC.Origin then return end
    local now = CurTime()
    for _, npc in ipairs(ents.FindByClass("npc_*")) do
        if npc:IsNPC() and npc:GetMoveType() == MOVETYPE_STEP and npc:Health() > 0 then
            local pos = npc:GetPos()
            local height = npc:OBBMaxs().z
            local surface = waterSurface(t, base, pos + Vector(0, 0, height * 0.5))
                or (npc.GarryCraftSwimming and waterSurface(t, base, pos + Vector(0, 0, 8)))
            if surface and surface - pos.z > height * 0.45 then
                if not npc.GarryCraftSwimming then
                    npc.GarryCraftSwimming = true
                    npc:EmitSound("player/footsteps/wade" .. math.random(1, 8) .. ".wav", 70)
                end
                -- Hauteur visée : 65 % du corps sous l'eau, avec un léger balancement.
                local targetZ = surface - height * 0.65 + math.sin(now * 2 + npc:EntIndex()) * 2
                local newPos = Vector(pos.x, pos.y, Lerp(0.15, pos.z, targetZ))
                -- Nage vers l'ennemi, à vitesse de brasse.
                local enemy = npc:GetEnemy()
                if IsValid(enemy) then
                    local dir = enemy:GetPos() - pos
                    dir.z = 0
                    if dir:LengthSqr() > 60 * 60 then
                        dir:Normalize()
                        newPos = newPos + dir * 60 * FrameTime()
                        npc:SetAngles(Angle(0, dir:Angle().y, 0))
                    end
                end
                npc:SetGroundEntity(NULL)
                npc:RemoveFlags(FL_ONGROUND)
                npc:SetPos(newPos)
                npc:SetVelocity(-npc:GetVelocity())
                if now > (npc.GarryCraftSplash or 0) then
                    npc.GarryCraftSplash = now + 1.2 + math.random()
                    npc:EmitSound("player/footsteps/wade" .. math.random(1, 8) .. ".wav", 60, 90)
                end
            elseif npc.GarryCraftSwimming then
                npc.GarryCraftSwimming = nil
            end
        end
    end
end)

-- Relations PNJ / mobs remises à jour régulièrement (un PNJ qui change d'humeur, un mob qui
-- arrive pendant un combat...).
timer.Create("GarryCraft_MobRelations", 2, 0, function()
    if not next(mobs) then return end
    for _, npc in ipairs(ents.FindByClass("npc_*")) do
        if npc:IsNPC() then
            for _, mob in pairs(mobs) do setRelation(npc, mob) end
        end
    end
end)

-- Objets et PNJ en feu : le feu passe aux blocs Minecraft autour (une fois par seconde chacun).
-- Minecraft choisit une case d'air posée sur un bloc solide (événement « F x y z rayon »), et le
-- feu se propage ensuite tout seul au bois, aux feuilles, à la laine...
timer.Create("GarryCraft_FireSpread", 1, 0, function()
    local base, o = GC.Base(), GC.Origin
    if not base or not o or not GC.SendEvent then return end
    for _, ent in ipairs(ents.GetAll()) do
        if ent:IsOnFire() and not ent:IsPlayer() and ent:GetClass() ~= "garrycraft_mob"
            and not IsValid(ent:GetOwner()) then
            local amin, amax = ent:WorldSpaceAABB()
            local bottom = Vector((amin.x + amax.x) / 2, (amin.y + amax.y) / 2, amin.z + 2)
            local x, y, z = GC.ToMinecraft(base, bottom, o.x, o.y, o.z)
            local radius = math.max(amax.x - amin.x, amax.y - amin.y) / GC.SCALE / 2 + 1
            GC.SendEvent(string.format("F %.2f %.2f %.2f %.1f", x, y, z, math.min(radius, 4)))
        end
    end
end)

-- PNJ de GMod -> Minecraft (npcs.txt) : Minecraft place à leur place un double invisible que ses
-- monstres attaquent (zombies, squelettes, araignées...). Les coups reçus par ce double reviennent
-- au PNJ (mc_events.txt : « N idPNJ dégâts »). ------------------------------------------------
local npcSeq = 0
timer.Create("GarryCraft_Npcs", 0.1, 0, function()
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local ply = host()
    local center = IsValid(ply) and ply:GetPos() or base
    local out = {}
    for _, npc in ipairs(ents.GetAll()) do
        if npc:IsNPC() and npc:Health() > 0 and npc:GetPos():DistToSqr(center) < (48 * GC.SCALE) ^ 2 then
            local x, y, z = GC.ToMinecraft(base, npc:GetPos(), o.x, o.y, o.z)
            out[#out + 1] = string.format("%d %.3f %.3f %.3f %.2f", npc:EntIndex(), x, y, z,
                npc:OBBMaxs().z / GC.SCALE)
            if #out >= 32 then break end
        end
    end
    npcSeq = npcSeq + 1
    GC.WriteData("garrycraft/npcs.txt", "GN1 " .. npcSeq .. "\n" .. table.concat(out, "\n") .. "\n")
end)

-- Hors de la zone de terrain connue (24 blocs autour du joueur), il n'y a pas de sol dans GMod :
-- objets, corps et PNJ y sont figés sur place au lieu de tomber, et repartent dès que leur sol est
-- de nouveau connu. (On ne touche pas aux objets gelés par le joueur au Physgun.) ---------------
local function insideTerrain(t, base, pos)
    local x, y, z = GC.ToMinecraft(base, pos, t.ox, t.oy, t.oz)
    -- Une marge d'un bloc : la case du bord n'a pas forcément ses voisines.
    if x >= t.minX + 1 and x < t.minX + t.sx - 1 and z >= t.minZ + 1 and z < t.minZ + t.sz - 1
        and y >= t.minY + 1 and y < t.minY + t.sy - 1 then
        return true
    end
    -- Terrain lointain : au-dessus d'un sol connu dont la collision est construite.
    local f = GC.FarTerrain
    if f and f.ox == t.ox and f.oy == t.oy and f.oz == t.oz and GC.FarChunkReady then
        local fx, fz = math.floor(x), math.floor(z)
        local top = GC.FarColumn(f, fx, fz)
        if top and y >= top - 1 and GC.FarChunkReady(fx, fz) then return true end
    end
    return false
end

local function setFrozen(ent, frozen)
    if ent:IsNPC() then
        if frozen then
            ent.GarryCraftMoveType = ent:GetMoveType()
            ent:SetMoveType(MOVETYPE_NONE)
        else
            ent:SetMoveType(ent.GarryCraftMoveType or MOVETYPE_STEP)
        end
    else
        for i = 0, ent:GetPhysicsObjectCount() - 1 do
            local phys = ent:GetPhysicsObjectNum(i)
            if IsValid(phys) then
                phys:EnableMotion(not frozen)
                if not frozen then phys:Wake() end
            end
        end
    end
    ent.GarryCraftOutside = frozen or nil
end

timer.Create("GarryCraft_OutsideTerrain", 0.1, 0, function()
    local t, base = GC.Terrain, GC.Base()
    if not t or not base then return end
    for _, ent in ipairs(ents.GetAll()) do
        local cls = ent:GetClass()
        local physical = ent:GetMoveType() == MOVETYPE_VPHYSICS or ent:IsNPC()
            or (ent.GarryCraftOutside and ent:GetMoveType() == MOVETYPE_NONE)
        if physical and cls ~= "garrycraft_terrain" and cls ~= "garrycraft_mob" and not ent:IsPlayer()
            and not IsValid(ent:GetOwner()) and not ent:IsPlayerHolding()
            and not (ent:IsVehicle() and IsValid(ent:GetDriver())) then
            local inside = insideTerrain(t, base, ent:WorldSpaceCenter())
            if not inside and not ent.GarryCraftOutside then
                -- Un objet déjà gelé par le joueur reste à lui : on ne le note pas.
                local phys = ent:GetPhysicsObject()
                if ent:IsNPC() or not IsValid(phys) or phys:IsMotionEnabled() then
                    setFrozen(ent, true)
                end
            elseif inside and ent.GarryCraftOutside then
                setFrozen(ent, false)
            end
        end
    end
end)

-- Un bloc détaché qui reste au repos 2 secondes redevient un bloc Minecraft, à la case où il est
-- (sauf s'il est gelé au Physgun : il reste alors suspendu, comme un objet GMod). ---------------
timer.Create("GarryCraft_BlocksBack", 0.5, 0, function()
    local base, o, t = GC.Base(), GC.Origin, GC.Terrain
    if not base or not o or not t or not GC.SendEvent then return end
    local now = CurTime()
    for _, block in ipairs(ents.FindByClass("garrycraft_block")) do
        local phys = block:GetPhysicsObject()
        local resting = IsValid(phys) and phys:IsMotionEnabled() and not block.GarryCraftHeld
            and not block:IsPlayerHolding() and phys:GetVelocity():LengthSqr() < 9
            and phys:GetAngleVelocity():LengthSqr() < 25
        if not resting then
            block.GarryCraftRestAt = nil
        elseif not block.GarryCraftRestAt then
            block.GarryCraftRestAt = now
        elseif now - block.GarryCraftRestAt > 2 then
            local x, y, z = GC.ToMinecraft(base, block:GetPos(), o.x, o.y, o.z)
            GC.SendEvent(string.format("P %d %d %d %s", math.floor(x), math.floor(y), math.floor(z),
                block:GetBlockName()))
            block:Remove()
        end
    end
end)

-- Liaisons du Tool Gun accrochées à un bloc Minecraft (ancrées au « monde ») : si le bloc est
-- cassé, la liaison lâche et ce qui y pendait tombe. -------------------------------------------
local function anchorStillThere(t, base, pos)
    local c = GC.TerrainCode(t, base, pos)
    if c == 49 or c == 53 then return true end
    for _, d in ipairs({ Vector(3, 0, 0), Vector(-3, 0, 0), Vector(0, 3, 0), Vector(0, -3, 0),
        Vector(0, 0, 3), Vector(0, 0, -3) }) do
        local cd = GC.TerrainCode(t, base, pos + d)
        if cd == 49 or cd == 53 then return true end
    end
    return false
end

timer.Create("GarryCraft_ToolAnchors", 1, 0, function()
    local t, base = GC.Terrain, GC.Base()
    if not t or not base then return end
    local world = game.GetWorld()
    for _, c in ipairs(ents.GetAll()) do
        local tab = IsValid(c) and c:GetTable()
        if tab and tab.Type and (tab.Ent1 == world or tab.Ent2 == world) then
            local anchor = tab.Ent1 == world and tab.LPos1 or tab.LPos2
            if isvector(anchor) and insideTerrain(t, base, anchor) and not anchorStillThere(t, base, anchor) then
                local other = tab.Ent1 == world and tab.Ent2 or tab.Ent1
                c:Remove()
                if IsValid(other) then
                    local phys = other:GetPhysicsObject()
                    if IsValid(phys) then phys:EnableMotion(true) phys:Wake() end
                end
            end
        end
    end
end)

-- Redstone <-> GMod (voir RedstoneLink.java) ----------------------------------------------------
-- Récepteurs : lampes, lumières, propulseurs, émetteurs (allumés / éteints) et dynamite (qui
-- explose). Boutons GMod : sources d'énergie dans Minecraft quand ils sont enfoncés.
local function isReceiver(ent)
    local c = ent:GetClass()
    if c == "gmod_button" then return false end
    return c == "gmod_dynamite" or (string.StartsWith(c, "gmod_") and (ent.Switch ~= nil or ent.SetOn ~= nil))
end

local redstoneSeq = 0
timer.Create("GarryCraft_Redstone", 0.2, 0, function()
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local out = {}
    for _, ent in ipairs(ents.GetAll()) do
        if IsValid(ent) and not ent:CreatedByMap() then
            local x, y, z
            if isReceiver(ent) or ent:GetClass() == "gmod_button" then
                x, y, z = GC.ToMinecraft(base, ent:WorldSpaceCenter(), o.x, o.y, o.z)
                x, y, z = math.floor(x), math.floor(y), math.floor(z)
            end
            if x and ent:GetClass() == "gmod_button" then
                local on = ent.GetOn and ent:GetOn()
                out[#out + 1] = string.format("S %d %d %d %d", x, y, z, on and 1 or 0)
            elseif x then
                out[#out + 1] = string.format("R %d %d %d %d", ent:EntIndex(), x, y, z)
            end
            if #out >= 200 then break end
        end
    end
    redstoneSeq = redstoneSeq + 1
    GC.WriteData("garrycraft/redstone.txt", "GR1 " .. redstoneSeq .. "\n" .. table.concat(out, "\n") .. "\n")
end)

function GC.OnRedstone(id, on)
    local ent = Entity(id)
    if not IsValid(ent) or not isReceiver(ent) then return end
    if ent:GetClass() == "gmod_dynamite" then
        if on and ent.Explode then
            local owner = ent.GetPlayer and ent:GetPlayer() or nil
            ent:Explode(0, owner)
        end
    elseif ent.Switch then
        ent:Switch(on)
    elseif ent.SetOn then
        ent:SetOn(on)
    end
end

-- Objets GMod dans l'inventaire Minecraft ------------------------------------------------------
-- Clic droit (main Minecraft) sur un objet GMod : il disparaît dans l'inventaire (« GI modèle »,
-- un papier « GMod : nom ») ; un bloc détaché redevient l'objet du bloc (« GB nom »). Clic droit
-- avec ce papier en main : l'objet est reposé là où on vise, et un papier est retiré (« GT »).
local REACH = 4.5 * 40

local function aimFromHost()
    local ply = host()
    if not IsValid(ply) then return nil end
    local eye = ply:EyePos()
    local tr = GC.RawTraceLine({ start = eye, endpos = eye + ply:GetAimVector() * REACH,
        filter = function(e) return e ~= ply and e:GetClass() ~= "garrycraft_mob" end })
    return tr, ply
end

function GC.OnPickupRequest()
    local tr = aimFromHost()
    local ent = tr and tr.Entity
    if not IsValid(ent) or not GC.SendEvent then return end
    local cls = ent:GetClass()
    if cls == "garrycraft_block" then
        GC.SendEvent("GB " .. ent:GetBlockName())
    elseif cls == "prop_physics" then
        GC.SendEvent("GI " .. ent:GetModel())
    else
        return
    end
    sound.Play("items/ammo_pickup.wav", ent:WorldSpaceCenter(), 70)
    ent:Remove()
end

function GC.OnPlaceRequest(model)
    if not model or not string.EndsWith(model, ".mdl") or not util.IsValidModel(model) then return end
    local tr, ply = aimFromHost()
    if not tr or not tr.Hit or not GC.SendEvent then return end
    local prop = ents.Create("prop_physics")
    if not IsValid(prop) then return end
    prop:SetModel(model)
    prop:SetAngles(Angle(0, ply:EyeAngles().y + 180, 0)) -- tourné vers le joueur
    prop:SetPos(tr.HitPos)
    prop:Spawn()
    prop:DrawShadow(false)
    -- Posé contre la surface visée, sans s'y enfoncer.
    local mins = prop:OBBMins()
    local push = tr.HitNormal.z > 0.7 and -mins.z or prop:BoundingRadius() * 0.6
    prop:SetPos(tr.HitPos + tr.HitNormal * (push + 1))
    local phys = prop:GetPhysicsObject()
    if IsValid(phys) then phys:Wake() end
    sound.Play("physics/wood/wood_box_impact_soft" .. math.random(1, 3) .. ".wav", tr.HitPos, 70)
    GC.SendEvent("GT " .. model)
end

-- Véhicule conduit : jamais gelé (un véhicule gelé hors zone puis pris en main restait bloqué).
-- Et un diagnostic au journal pendant la conduite : gel, vitesse, roues au sol ou non.
hook.Add("PlayerEnteredVehicle", "GarryCraft_VehicleUnfreeze", function(ply, veh)
    if not IsValid(veh) then return end
    if veh.GarryCraftOutside then setFrozen(veh, false) end
    -- Véhicule enfoncé dans le terrain (roues enterrées) : remis sur le sol.
    local tr = GC.RawTraceLine({ start = veh:GetPos() + Vector(0, 0, 300), endpos = veh:GetPos() - Vector(0, 0, 100),
        filter = function(e) return IsValid(e) and e:GetClass() == "garrycraft_terrain" end, ignoreworld = true })
    if tr.Hit and tr.HitPos.z > veh:GetPos().z + 2 then
        veh:SetPos(Vector(veh:GetPos().x, veh:GetPos().y, tr.HitPos.z + 8))
        log(string.format("Véhicule enfoncé de %.0f unités : remis sur le sol", tr.HitPos.z - veh:GetPos().z + 8))
    end
    local phys = veh:GetPhysicsObject()
    if IsValid(phys) then
        phys:EnableMotion(true)
        phys:Wake()
    end
    log(string.format("Véhicule %s pris : gelé avant=%s, objets physiques=%d", veh:GetClass(),
        tostring(veh.GarryCraftOutside or false), veh:GetPhysicsObjectCount()))
end)

local nextVehicleLog = 0
timer.Create("GarryCraft_VehicleDiag", 1, 0, function()
    local t, base = GC.Terrain, GC.Base()
    if not t or not base then return end
    for _, ply in ipairs(player.GetAll()) do
        local veh = ply:GetVehicle()
        if IsValid(veh) and CurTime() > nextVehicleLog then
            nextVehicleLog = CurTime() + 3
            local phys = veh:GetPhysicsObject()
            local parts = {}
            for i = 0, veh:GetPhysicsObjectCount() - 1 do
                local p = veh:GetPhysicsObjectNum(i)
                if IsValid(p) then
                    local pos = p:GetPos()
                    local tr = GC.RawTraceLine({ start = pos + Vector(0, 0, 40), endpos = pos - Vector(0, 0, 200),
                        filter = veh, mask = MASK_SOLID })
                    parts[#parts + 1] = string.format("%d:%s sol=%s %.0f", i, p:IsMotionEnabled() and "libre" or "GELE",
                        tr.Hit and (IsValid(tr.Entity) and tr.Entity:GetClass() or "monde") or "rien",
                        tr.Hit and (pos.z - tr.HitPos.z) or -1)
                end
            end
            log(string.format("Diag véhicule %s : vitesse %.0f, %s", veh:GetClass(),
                IsValid(phys) and phys:GetVelocity():Length() or -1, table.concat(parts, " | ")))
        end
    end
end)
