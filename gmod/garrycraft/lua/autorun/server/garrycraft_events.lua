-- GarryCraft, côté serveur de Garry's Mod.
-- Étape 9 : les actions de GMod agissent sur le vrai monde Minecraft, et l'inverse.
--   GMod -> Minecraft (garrysmod/data/garrycraft/events.txt) :
--     explosions (grenades, roquettes, barils, SLAM, dynamite...) -> vraie explosion Minecraft ;
--     tirs de toutes les armes (joueur et PNJ) et coups de pied-de-biche -> touchent les mobs,
--     cassent le verre, les feuilles et les plantes.
--   Minecraft -> GMod (garrysmod/data/garrycraft/mc_events.txt) :
--     TNT et creepers -> souffle qui projette et casse les objets de GMod, blesse ses PNJ.
--
-- Format des deux fichiers : une ligne d'en-tête « GE1 <session> » (ou « ME1 <session> »), puis
-- une ligne par événement : « <numéro> X x y z puissance » ou
-- « <numéro> B x y z dx dy dz dégâts distance parLeJoueur », en coordonnées Minecraft.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local OUT_FILE = "garrycraft/events.txt"
local IN_FILE = "garrycraft/mc_events.txt"
local MAX_OUT = 256 * 1024 -- au-delà, le fichier repart de zéro (nouvelle session)

file.CreateDir("garrycraft")

local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

-- Envoi vers Minecraft ------------------------------------------------------------------------

local outSeq, outSize = 0, 0
local function newSession()
    local header = "GE1 " .. os.time() .. math.random(1000, 9999) .. "\n"
    GC.WriteData(OUT_FILE, header)
    outSize = #header
end
newSession()

local function send(line)
    outSeq = outSeq + 1
    line = outSeq .. " " .. line .. "\n"
    if outSize + #line > MAX_OUT then newSession() end
    GC.AppendData(OUT_FILE, line)
    outSize = outSize + #line
end

GC.SendEvent = send -- utilisé aussi par garrycraft_world.lua (coups portés aux mobs)

local function toMinecraft(v)
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return nil end
    return GC.ToMinecraft(base, v, o.x, o.y, o.z)
end

-- Explosions ----------------------------------------------------------------------------------

local recent = {} -- évite d'envoyer deux fois la même explosion
local function explosion(pos, power, what)
    local x, y, z = toMinecraft(pos)
    if not x then return end
    local now = CurTime()
    for i = #recent, 1, -1 do
        local r = recent[i]
        if now - r.time > 0.25 then
            table.remove(recent, i)
        elseif r.pos:DistToSqr(pos) < (GC.SCALE * 1.5) ^ 2 then
            return
        end
    end
    recent[#recent + 1] = { time = now, pos = pos }
    power = math.Clamp(power, 0.5, 8)
    send(string.format("X %.2f %.2f %.2f %.2f", x, y, z, power))
    if GC.FlashLight then GC.FlashLight(x, y, z, 15, 0.6) end -- l'éclair éclaire Minecraft
    log(string.format("Explosion GMod (%s) envoyée à Minecraft : bloc (%d, %d, %d), puissance %.1f",
        what, math.floor(x), math.floor(y), math.floor(z), power))
end

-- Grenades, roquettes, SLAM : explosions du moteur, repérées quand l'entité disparaît.
local EXPLOSIVES = {
    npc_grenade_frag = 3, rpg_missile = 3.5, grenade_ar2 = 2.5, npc_satchel = 3,
    npc_tripmine = 3, grenade_helicopter = 4, apc_missile = 3.5, grenade_spit = 0,
}
hook.Add("EntityRemoved", "GarryCraft_Explosions", function(ent)
    local power = EXPLOSIVES[ent:GetClass()]
    if not power or power <= 0 or GC.Cleaning then return end
    explosion(ent:GetPos(), power, ent:GetClass())
end)
hook.Add("PreCleanupMap", "GarryCraft_Explosions", function() GC.Cleaning = true end)
hook.Add("PostCleanupMap", "GarryCraft_Explosions", function() GC.Cleaning = false end)

-- Barils explosifs, bonbonnes de gaz...
hook.Add("PropBreak", "GarryCraft_Explosions", function(attacker, prop)
    if not IsValid(prop) or GC.Cleaning then return end
    local m = string.lower(prop:GetModel() or "")
    if m:find("explosive", 1, true) or m:find("gascan", 1, true) or m:find("propane", 1, true)
        or m:find("canister01", 1, true) or m:find("canister02", 1, true) then
        explosion(prop:WorldSpaceCenter(), 3, string.GetFileFromFilename(m))
    end
end)

-- Explosions faites en Lua (dynamite du Tool Gun, addons...) : util.BlastDamage.
GC.OriginalBlastDamage = GC.OriginalBlastDamage or util.BlastDamage
GC.OriginalBlastDamageInfo = GC.OriginalBlastDamageInfo or util.BlastDamageInfo
util.BlastDamage = function(inflictor, attacker, pos, radius, damage, ...)
    if not GC.FromMinecraft then explosion(pos, radius / GC.SCALE / 1.6, "souffle") end
    return GC.OriginalBlastDamage(inflictor, attacker, pos, radius, damage, ...)
end
util.BlastDamageInfo = function(info, pos, radius, ...)
    if not GC.FromMinecraft then explosion(pos, radius / GC.SCALE / 1.6, "souffle") end
    return GC.OriginalBlastDamageInfo(info, pos, radius, ...)
end

-- Tirs ----------------------------------------------------------------------------------------

local function bulletDamage(data)
    local dmg = data.Damage or 0
    if dmg <= 0 and data.AmmoType then
        local id = game.GetAmmoID(data.AmmoType)
        if id and id >= 0 then dmg = game.GetAmmoPlayerDamage(id) end
    end
    if dmg <= 0 then dmg = 10 end
    return dmg
end

local function sendRay(src, dir, gmodDamage, distance, byPlayer)
    local x, y, z = toMinecraft(src)
    if not x then return end
    -- 100 points de vie dans GMod, 20 dans Minecraft : dégâts divisés par 5.
    send(string.format("B %.3f %.3f %.3f %.4f %.4f %.4f %.2f %.1f %d", x, y, z,
        dir.x, dir.z, -dir.y, gmodDamage / 5, math.min(distance / GC.SCALE, 96), byPlayer and 1 or 0))
end

-- Impacts de balles sur les blocs Minecraft : GMod touche le terrain (boîtes des blocs) ; on
-- envoie le point et la face touchée aux clients, qui y dessinent un trou de balle.
util.AddNetworkString("garrycraft_holes")
local pendingHoles = {}
timer.Create("GarryCraft_Holes", 0.05, 0, function()
    if #pendingHoles == 0 then return end
    net.Start("garrycraft_holes", true)
    net.WriteUInt(math.min(#pendingHoles, 32), 6)
    for i = 1, math.min(#pendingHoles, 32) do
        net.WriteVector(pendingHoles[i][1])
        net.WriteNormal(pendingHoles[i][2])
    end
    net.Broadcast()
    pendingHoles = {}
end)

hook.Add("EntityFireBullets", "GarryCraft_Bullets", function(ent, data)
    if not IsValid(ent) or not data.Src or not data.Dir then return end
    local previous = data.Callback
    data.Callback = function(attacker, tr, dmginfo)
        if tr.Hit and IsValid(tr.Entity) and tr.Entity:GetClass() == "garrycraft_terrain"
            and #pendingHoles < 64 then
            pendingHoles[#pendingHoles + 1] = { tr.HitPos, tr.HitNormal }
        end
        if previous then return previous(attacker, tr, dmginfo) end
    end
    local dmg = bulletDamage(data)
    local dir = data.Dir:GetNormalized()
    local ang = dir:Angle()
    local right, up = ang:Right(), ang:Up()
    local spread = data.Spread or vector_origin
    local count = math.Clamp(data.Num or 1, 1, 12)
    for _ = 1, count do
        local d = dir + right * math.Rand(-spread.x, spread.x) + up * math.Rand(-spread.y, spread.y)
        sendRay(data.Src, d:GetNormalized(), dmg, data.Distance or 56756, ent:IsPlayer())
    end
    return true -- balles inchangées, avec notre fonction de rappel en plus
end)

-- Armes de mêlée (pied-de-biche, couteaux, épées des addons...) : leur coup touche la boîte du mob
-- dans GMod, et GC.MobInjured (garrycraft_world.lua) le transmet à Minecraft.

-- Coups reçus par le joueur dans GMod (griffes de zombie, matraque, feu, accident de voiture...) :
-- le joueur Minecraft les ressent. Les balles et explosions sont déjà calculées par Minecraft.
local nextPlayerHurt = 0
hook.Add("EntityTakeDamage", "GarryCraft_PlayerHurt", function(target, dmg)
    if not target:IsPlayer() or not GC.Base() then return end
    if target.GarryCraftWeapons then return end -- mode armes : la vie est celle de GMod
    if dmg:IsBulletDamage() or dmg:IsExplosionDamage() or dmg:IsFallDamage()
        or dmg:IsDamageType(DMG_DROWN) then return end
    local attacker = dmg:GetAttacker()
    if attacker == target then return end
    local amount = dmg:GetDamage()
    if amount <= 0 then return end
    local now = CurTime()
    if now < nextPlayerHurt then return end -- au plus 4 coups par seconde (le feu tape en rafale)
    nextPlayerHurt = now + 0.25
    send(string.format("M %.2f", math.Clamp(amount / 5, 0.5, 20)))
end)

-- En mode Minecraft, le joueur GMod n'est qu'une caméra : il ne prend pas de dégâts (c'est le
-- joueur Minecraft qui les ressent). En mode armes GMod (touche X), il vit et meurt dans GMod ;
-- les dégâts que Minecraft lui ferait arrivent aussi ici (« PD », GmodHealth.java).
hook.Add("PlayerShouldTakeDamage", "GarryCraft_NoDeath", function(ply)
    if GC.Base() and not ply.GarryCraftWeapons then return false end
end)

local RESPAWN_DELAY = 3
hook.Add("PlayerDeath", "GarryCraft_Death", function(ply)
    ply.GarryCraftDiedAt = CurTime()
    log("Joueur mort dans GMod : réapparition dans " .. RESPAWN_DELAY .. " s")
end)
hook.Add("PlayerDeathThink", "GarryCraft_Respawn", function(ply)
    if not GC.Base() then return end
    if CurTime() >= (ply.GarryCraftDiedAt or 0) + RESPAWN_DELAY then
        ply:Spawn()
        if ply.GarryCraftWeapons then
            hook.Run("PlayerLoadout", ply)
            if ply:HasWeapon("weapon_physgun") then ply:SelectWeapon("weapon_physgun") end
        end
    end
    return false -- pas de réapparition au clic avant le délai
end)

-- Dégât subi par le joueur Minecraft en mode armes : retiré de la vie du joueur GMod.
function GC.OnMinecraftPlayerDamage(amount)
    for _, ply in ipairs(player.GetAll()) do
        if ply.GarryCraftWeapons and ply:Alive() then
            local info = DamageInfo()
            info:SetDamage(amount)
            info:SetDamageType(DMG_GENERIC)
            info:SetAttacker(game.GetWorld())
            info:SetInflictor(game.GetWorld())
            local before = ply:Health()
            ply:TakeDamageInfo(info)
            -- Un addon (mode dieu, armure...) a bloqué le coup : la vie baisse quand même.
            if ply:Alive() and ply:Health() >= before then
                local left = math.floor(before - amount)
                if left <= 0 then ply:Kill() else ply:SetHealth(left) end
            end
        end
    end
end

-- Mode créatif de Minecraft --------------------------------------------------------------------
GC.Creative = false
function GC.SetCreative(on)
    GC.Creative = on
    for _, ply in ipairs(player.GetAll()) do
        ply:SetNoTarget(on) -- les PNJ ne le voient plus
        if on then ply:GodEnable() else ply:GodDisable() end
    end
    log(on and "Minecraft en créatif : joueur GMod invisible pour les PNJ et invulnérable"
        or "Minecraft en survie : joueur GMod de nouveau visible et vulnérable")
end
hook.Add("PlayerSpawn", "GarryCraft_Creative", function(ply)
    timer.Simple(0, function()
        if IsValid(ply) and GC.Creative then
            ply:SetNoTarget(true)
            ply:GodEnable()
        end
    end)
end)

-- Vie synchronisée entre les deux jeux (HealthSync.java côté Minecraft) ----------------------
function GC.OnMinecraftHealth(mcHealth)
    for _, ply in ipairs(player.GetAll()) do
        if ply:Alive() then
            local h = math.Clamp(math.Round(mcHealth * 5), 1, math.max(ply:GetMaxHealth(), 100))
            ply.GarryCraftLastHealth = h -- reçue de Minecraft : pas renvoyée
            ply:SetHealth(h)
        end
    end
end

timer.Create("GarryCraft_HealthSync", 0.1, 0, function()
    if not GC.Base() then return end
    for _, ply in ipairs(player.GetAll()) do
        local h = ply:Alive() and math.max(0, ply:Health()) or 0
        if ply.GarryCraftLastHealth == nil then
            ply.GarryCraftLastHealth = h -- au départ, c'est Minecraft qui donne la vie (« HP »)
        elseif h ~= ply.GarryCraftLastHealth then
            ply.GarryCraftLastHealth = h
            send("HS " .. h)
        end
    end
end)

-- Vie normale de GMod en mode armes : 100. Remise à 100 à l'entrée dans le mode et à chaque
-- réapparition, et jamais au-dessus du maximum (certains addons la faisaient grimper).
function GC.ResetGmodHealth(ply)
    if not IsValid(ply) or not ply:Alive() then return end
    ply:SetMaxHealth(100)
    ply:SetHealth(100)
end
hook.Add("PlayerSpawn", "GarryCraft_Health", function(ply)
    timer.Simple(0, function()
        if IsValid(ply) and ply.GarryCraftWeapons then GC.ResetGmodHealth(ply) end
    end)
end)
timer.Create("GarryCraft_HealthClamp", 0.5, 0, function()
    for _, ply in ipairs(player.GetAll()) do
        if ply.GarryCraftWeapons and ply:Alive() and ply:Health() > math.max(ply:GetMaxHealth(), 100) then
            ply:SetHealth(math.max(ply:GetMaxHealth(), 100))
        end
    end
end)

-- Réception depuis Minecraft ------------------------------------------------------------------

local inSession, inSeq
local lastLinkSeq
timer.Create("GarryCraft_McEvents", 0, 0, function()
    if not GC.Throttle("mcevents", 0.1) then return end
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local linkSeq = GC.LinkSeq(IN_FILE)
    if linkSeq and linkSeq == lastLinkSeq then return end -- rien de nouveau dans la mémoire
    lastLinkSeq = linkSeq
    local s = GC.ReadData(IN_FILE)
    if not s or s == "" then return end
    local nl = string.find(s, "\n", 1, true)
    if not nl then return end
    local header = string.Explode(" ", string.sub(s, 1, nl - 1))
    if header[1] ~= "ME1" then return end
    local first = inSession == nil
    if header[2] ~= inSession then
        inSession, inSeq = header[2], 0
    end
    for line in string.gmatch(string.sub(s, nl + 1), "([^\n]*)\n") do
        local f = string.Explode(" ", line)
        local seq = tonumber(f[1])
        if seq and seq > inSeq then
            inSeq = seq
            -- Au premier passage, les anciens événements sont ignorés.
            if not first and f[2] == "PU" then
                -- Clic droit sur un objet GMod (main Minecraft) : dans l'inventaire.
                if GC.OnPickupRequest then GC.OnPickupRequest() end
            elseif not first and f[2] == "PL" then
                -- Clic droit avec un objet GMod en main : reposé là où on vise.
                if GC.OnPlaceRequest then GC.OnPlaceRequest(f[3]) end
            elseif not first and f[2] == "R" then
                -- Courant de redstone sur un récepteur GMod (garrycraft_world.lua).
                if GC.OnRedstone then GC.OnRedstone(tonumber(f[3]) or -1, f[4] == "1") end
            elseif not first and f[2] == "BD" then
                -- Minecraft a retiré le bloc demandé au Physgun / Gravity Gun (garrycraft_world.lua).
                if GC.OnBlockDetached then
                    GC.OnBlockDetached(f[3], tonumber(f[4]), tonumber(f[5]), tonumber(f[6]), f[7])
                end
            elseif not first and f[2] == "HP" then
                -- Vie du joueur Minecraft changée (dégât en mode Minecraft, soin, réapparition) :
                -- même vie pour le joueur GMod (20 points = 100).
                GC.OnMinecraftHealth(tonumber(f[3]) or 20)
            elseif not first and f[2] == "KD" then
                -- Mode armes : un coup mortel dans Minecraft (le joueur Minecraft a été sauvé,
                -- comme par un totem) : c'est le joueur GMod qui meurt.
                for _, ply in ipairs(player.GetAll()) do
                    if ply.GarryCraftWeapons and ply:Alive() then ply:Kill() end
                end
            elseif not first and f[2] == "GM" then
                -- Mode créatif (ou spectateur) dans Minecraft : en mode armes, le joueur GMod est
                -- invulnérable et invisible pour les PNJ.
                GC.SetCreative(f[3] == "1")
            elseif not first and f[2] == "PD" then
                -- Mode armes : Minecraft a blessé le joueur (mob, chute, feu...), c'est pour GMod.
                GC.OnMinecraftPlayerDamage(tonumber(f[3]) or 0)
            elseif not first and f[2] == "N" then
                -- Un monstre de Minecraft a frappé le double d'un PNJ de GMod.
                local npc = Entity(tonumber(f[3]) or -1)
                local amount = tonumber(f[4])
                if IsValid(npc) and npc:IsNPC() and amount then
                    local info = DamageInfo()
                    info:SetDamage(amount * 5) -- 20 points de vie dans Minecraft, 100 dans GMod
                    info:SetAttacker(game.GetWorld())
                    info:SetInflictor(game.GetWorld())
                    info:SetDamageType(f[5] == "arrow" and DMG_BULLET or DMG_SLASH)
                    info:SetDamagePosition(npc:WorldSpaceCenter())
                    npc:TakeDamageInfo(info)
                end
            elseif not first and f[2] == "X" then
                local x, y, z, power = tonumber(f[3]), tonumber(f[4]), tonumber(f[5]), tonumber(f[6])
                if x and y and z and power then
                    local pos = GC.ToSource(base, x, y, z, o.x, o.y, o.z)
                    local radius = power * 1.6 * GC.SCALE
                    GC.FromMinecraft = true
                    local world = game.GetWorld()
                    GC.OriginalBlastDamage(world, world, pos, radius, power * 45)
                    GC.FromMinecraft = false
                    log(string.format("Explosion Minecraft reçue : puissance %.1f, objets GMod projetés", power))
                end
            end
        end
    end
end)


-- Lumières de GMod -> Minecraft (GlowLink.java) -----------------------------------------------
-- Lampes et lumières du Tool Gun, lampe torche du joueur, objets et PNJ en feu, feux, lumières
-- dynamiques des addons, éclairs d'explosion : Minecraft pose des blocs de lumière invisibles
-- à ces endroits et éclaire lui-même son terrain (et, en retour, les objets GMod autour).
local flashes = {} -- { x, y, z, niveau, fin }
function GC.FlashLight(x, y, z, level, duration)
    flashes[#flashes + 1] = { x, y, z, level, CurTime() + duration }
end

local MAX_LIGHTS = 32
local lastLights, lastLightsSent = nil, 0

local function addLight(list, pos, level)
    if #list >= MAX_LIGHTS * 4 then return end
    local x, y, z = toMinecraft(pos)
    if not x then return end
    list[#list + 1] = math.floor(x)
    list[#list + 1] = math.floor(y)
    list[#list + 1] = math.floor(z)
    list[#list + 1] = level
end

timer.Create("GarryCraft_Lights", 0.25, 0, function()
    if not GC.Base() or not GC.Origin then return end
    local list = {}
    for _, ent in ipairs(ents.GetAll()) do
        if IsValid(ent) then
            local cls = ent:GetClass()
            if cls == "gmod_lamp" then
                if not ent.GetOn or ent:GetOn() then
                    -- La lampe et la tache de lumière là où elle éclaire.
                    addLight(list, ent:GetPos() + ent:GetForward() * 24, 13)
                    local tr = GC.RawTraceLine({ start = ent:GetPos(), endpos = ent:GetPos() + ent:GetForward() * 800,
                        filter = ent, mask = MASK_SOLID })
                    if tr.Hit then addLight(list, tr.HitPos - ent:GetForward() * 30, 12) end
                end
            elseif cls == "gmod_light" or cls == "light_dynamic" then
                if not ent.GetOn or ent:GetOn() then addLight(list, ent:GetPos(), 15) end
            elseif cls == "env_fire" or cls == "entityflame" then
                addLight(list, ent:GetPos() + Vector(0, 0, 20), 14)
            elseif ent:IsOnFire() and cls ~= "garrycraft_mob" then
                addLight(list, ent:WorldSpaceCenter(), 14)
            end
        end
    end
    -- Lampe torche : plus de blocs de lumière (aspect « Minecraft ») ; le compositeur dessine
    -- son faisceau sur l'image, comme la vraie lampe de GMod.
    local now = CurTime()
    for i = #flashes, 1, -1 do
        local f = flashes[i]
        if now > f[5] then
            table.remove(flashes, i)
        elseif #list < MAX_LIGHTS * 4 then
            list[#list + 1], list[#list + 2], list[#list + 3], list[#list + 4] =
                math.floor(f[1]), math.floor(f[2]), math.floor(f[3]), f[4]
        end
    end
    local text = table.concat(list, " ")
    -- Envoyé quand ça change, et toutes les 2 s pour rester allumé (Minecraft éteint après 3 s).
    if text ~= lastLights or now - lastLightsSent > 2 then
        if text ~= "" or (lastLights ~= nil and lastLights ~= "") or now - lastLightsSent > 2 then
            send("LS " .. text)
        end
        lastLights, lastLightsSent = text, now
    end
end)
