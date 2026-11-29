-- GarryCraft, Garry's Mod server side.
-- Step 9: GMod actions affect the real Minecraft world, and vice versa.
--   GMod -> Minecraft (garrysmod/data/garrycraft/events.txt):
--     explosions (grenades, rockets, barrels, SLAM, dynamite...) -> real Minecraft explosion;
--     shots from every weapon (player and NPC) and crowbar hits -> hit mobs,
--     break glass, leaves and plants.
--   Minecraft -> GMod (garrysmod/data/garrycraft/mc_events.txt):
--     TNT and creepers -> blast that throws and breaks GMod objects, hurts its NPCs.
--
-- Format of both files: a header line "GE1 <session>" (or "ME1 <session>"), then
-- one line per event: "<number> X x y z power" or
-- "<number> B x y z dx dy dz damage distance byPlayer", in Minecraft coordinates.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local OUT_FILE = "garrycraft/events.txt"
local IN_FILE = "garrycraft/mc_events.txt"
local MAX_OUT = 256 * 1024 -- beyond this, the file restarts from zero (new session)

file.CreateDir("garrycraft")

local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

-- Sending to Minecraft ------------------------------------------------------------------------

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

GC.SendEvent = send -- also used by garrycraft_world.lua (hits on mobs)

local function toMinecraft(v)
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return nil end
    return GC.ToMinecraft(base, v, o.x, o.y, o.z)
end

-- Explosions ----------------------------------------------------------------------------------

local recent = {} -- avoids sending the same explosion twice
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
    if GC.FlashLight then GC.FlashLight(x, y, z, 15, 0.6) end -- the flash lights up Minecraft
    log(string.format("GMod explosion (%s) sent to Minecraft: block (%d, %d, %d), power %.1f",
        what, math.floor(x), math.floor(y), math.floor(z), power))
end

-- Grenades, rockets, SLAM: engine explosions, detected when the entity disappears.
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

-- Explosive barrels, gas canisters...
hook.Add("PropBreak", "GarryCraft_Explosions", function(attacker, prop)
    if not IsValid(prop) or GC.Cleaning then return end
    local m = string.lower(prop:GetModel() or "")
    if m:find("explosive", 1, true) or m:find("gascan", 1, true) or m:find("propane", 1, true)
        or m:find("canister01", 1, true) or m:find("canister02", 1, true) then
        explosion(prop:WorldSpaceCenter(), 3, string.GetFileFromFilename(m))
    end
end)

-- Explosions made in Lua (Tool Gun dynamite, addons...): util.BlastDamage.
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

-- Shots ---------------------------------------------------------------------------------------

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
    -- 100 health points in GMod, 20 in Minecraft: damage divided by 5.
    send(string.format("B %.3f %.3f %.3f %.4f %.4f %.4f %.2f %.1f %d", x, y, z,
        dir.x, dir.z, -dir.y, gmodDamage / 5, math.min(distance / GC.SCALE, 96), byPlayer and 1 or 0))
end

-- Bullet impacts on Minecraft blocks: GMod hits the terrain (block boxes); we
-- send the point and the face that was hit to the clients, which draw a bullet hole there.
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
    return true -- bullets unchanged, with our callback added
end)

-- Melee weapons (crowbar, knives, addon swords...): their hit touches the mob box
-- in GMod, and GC.MobInjured (garrycraft_world.lua) passes it on to Minecraft.

-- Hits taken by the player in GMod (zombie claws, stunstick, fire, car crash...):
-- the Minecraft player feels them. Bullets and explosions are already computed by Minecraft.
local nextPlayerHurt = 0
hook.Add("EntityTakeDamage", "GarryCraft_PlayerHurt", function(target, dmg)
    if not target:IsPlayer() or not GC.Base() then return end
    if target.GarryCraftWeapons then return end -- weapons mode: the health is GMod's
    if dmg:IsBulletDamage() or dmg:IsExplosionDamage() or dmg:IsFallDamage()
        or dmg:IsDamageType(DMG_DROWN) then return end
    local attacker = dmg:GetAttacker()
    if attacker == target then return end
    local amount = dmg:GetDamage()
    if amount <= 0 then return end
    local now = CurTime()
    if now < nextPlayerHurt then return end -- at most 4 hits per second (fire hits in bursts)
    nextPlayerHurt = now + 0.25
    send(string.format("M %.2f", math.Clamp(amount / 5, 0.5, 20)))
end)

-- In Minecraft mode, the GMod player is only a camera: it takes no damage (the
-- Minecraft player feels it). In GMod weapons mode (X key), it lives and dies in GMod;
-- the damage Minecraft would deal to it also arrives here ("PD", GmodHealth.java).
hook.Add("PlayerShouldTakeDamage", "GarryCraft_NoDeath", function(ply)
    if GC.Base() and not ply.GarryCraftWeapons then return false end
end)

local RESPAWN_DELAY = 3
hook.Add("PlayerDeath", "GarryCraft_Death", function(ply)
    ply.GarryCraftDiedAt = CurTime()
    log("Player died in GMod: respawning in " .. RESPAWN_DELAY .. " s")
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
    return false -- no respawn on click before the delay
end)

-- Damage taken by the Minecraft player in weapons mode: removed from the GMod player's health.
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
            -- An addon (god mode, armor...) blocked the hit: the health drops anyway.
            if ply:Alive() and ply:Health() >= before then
                local left = math.floor(before - amount)
                if left <= 0 then ply:Kill() else ply:SetHealth(left) end
            end
        end
    end
end

-- Minecraft creative mode --------------------------------------------------------------------
GC.Creative = false
function GC.SetCreative(on)
    GC.Creative = on
    for _, ply in ipairs(player.GetAll()) do
        ply:SetNoTarget(on) -- NPCs no longer see it
        if on then ply:GodEnable() else ply:GodDisable() end
    end
    log(on and "Minecraft in creative: GMod player invisible to NPCs and invulnerable"
        or "Minecraft in survival: GMod player visible and vulnerable again")
end
hook.Add("PlayerSpawn", "GarryCraft_Creative", function(ply)
    timer.Simple(0, function()
        if IsValid(ply) and GC.Creative then
            ply:SetNoTarget(true)
            ply:GodEnable()
        end
    end)
end)

-- Health synced between the two games (HealthSync.java on the Minecraft side) ----------------
function GC.OnMinecraftHealth(mcHealth)
    for _, ply in ipairs(player.GetAll()) do
        if ply:Alive() then
            local h = math.Clamp(math.Round(mcHealth * 5), 1, math.max(ply:GetMaxHealth(), 100))
            ply.GarryCraftLastHealth = h -- received from Minecraft: not sent back
            ply:SetHealth(h)
        end
    end
end

timer.Create("GarryCraft_HealthSync", 0.1, 0, function()
    if not GC.Base() then return end
    for _, ply in ipairs(player.GetAll()) do
        local h = ply:Alive() and math.max(0, ply:Health()) or 0
        if ply.GarryCraftLastHealth == nil then
            ply.GarryCraftLastHealth = h -- at first, Minecraft provides the health ("HP")
        elseif h ~= ply.GarryCraftLastHealth then
            ply.GarryCraftLastHealth = h
            send("HS " .. h)
        end
    end
end)

-- Normal GMod health in weapons mode: 100. Reset to 100 when entering the mode and on every
-- respawn, and never above the maximum (some addons made it climb).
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

-- Receiving from Minecraft ----------------------------------------------------------------------

local inSession, inSeq
local lastLinkSeq
timer.Create("GarryCraft_McEvents", 0, 0, function()
    if not GC.Throttle("mcevents", 0.1) then return end
    local base, o = GC.Base(), GC.Origin
    if not base or not o then return end
    local linkSeq = GC.LinkSeq(IN_FILE)
    if linkSeq and linkSeq == lastLinkSeq then return end -- nothing new in memory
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
            -- On the first pass, old events are ignored.
            if not first and f[2] == "PU" then
                -- Right click on a GMod object (Minecraft hand): into the inventory.
                if GC.OnPickupRequest then GC.OnPickupRequest() end
            elseif not first and f[2] == "PL" then
                -- Right click with a GMod object in hand: put back down where you aim.
                if GC.OnPlaceRequest then GC.OnPlaceRequest(f[3]) end
            elseif not first and f[2] == "R" then
                -- Redstone power on a GMod receiver (garrycraft_world.lua).
                if GC.OnRedstone then GC.OnRedstone(tonumber(f[3]) or -1, f[4] == "1") end
            elseif not first and f[2] == "BD" then
                -- Minecraft removed the block requested by the Physgun / Gravity Gun (garrycraft_world.lua).
                if GC.OnBlockDetached then
                    GC.OnBlockDetached(f[3], tonumber(f[4]), tonumber(f[5]), tonumber(f[6]), f[7])
                end
            elseif not first and f[2] == "HP" then
                -- Minecraft player health changed (damage in Minecraft mode, healing, respawn):
                -- same health for the GMod player (20 points = 100).
                GC.OnMinecraftHealth(tonumber(f[3]) or 20)
            elseif not first and f[2] == "KD" then
                -- Weapons mode: a lethal hit in Minecraft (the Minecraft player was saved,
                -- as if by a totem): the GMod player is the one who dies.
                for _, ply in ipairs(player.GetAll()) do
                    if ply.GarryCraftWeapons and ply:Alive() then ply:Kill() end
                end
            elseif not first and f[2] == "GM" then
                -- Creative (or spectator) mode in Minecraft: in weapons mode, the GMod player is
                -- invulnerable and invisible to NPCs.
                GC.SetCreative(f[3] == "1")
            elseif not first and f[2] == "PD" then
                -- Weapons mode: Minecraft hurt the player (mob, fall, fire...), it is for GMod.
                GC.OnMinecraftPlayerDamage(tonumber(f[3]) or 0)
            elseif not first and f[2] == "N" then
                -- A Minecraft monster hit the double of a GMod NPC.
                local npc = Entity(tonumber(f[3]) or -1)
                local amount = tonumber(f[4])
                if IsValid(npc) and npc:IsNPC() and amount then
                    local info = DamageInfo()
                    info:SetDamage(amount * 5) -- 20 health points in Minecraft, 100 in GMod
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
                    log(string.format("Minecraft explosion received: power %.1f, GMod objects thrown", power))
                end
            end
        end
    end
end)


-- GMod lights -> Minecraft (GlowLink.java) ------------------------------------------------------
-- Tool Gun lamps and lights, player flashlight, burning objects and NPCs, fires, addon
-- dynamic lights, explosion flashes: Minecraft places invisible light blocks
-- at those spots and lights its own terrain (and, in return, the GMod objects around).
local flashes = {} -- { x, y, z, level, end }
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
                    -- The lamp and the spot of light where it shines.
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
    -- Flashlight: no more light blocks ("Minecraft" look); the compositor draws
    -- its beam on the image, like the real GMod flashlight.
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
    -- Sent when it changes, and every 2 s to stay lit (Minecraft turns it off after 3 s).
    if text ~= lastLights or now - lastLightsSent > 2 then
        if text ~= "" or (lastLights ~= nil and lastLights ~= "") or now - lastLightsSent > 2 then
            send("LS " .. text)
        end
        lastLights, lastLightsSent = text, now
    end
end)
