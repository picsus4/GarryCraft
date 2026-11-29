-- GarryCraft, Garry's Mod server side.
-- Step 2: spawns and cleans up the objects requested from Minecraft (G and H keys).
-- Step 3: turns the Minecraft terrain into a physical surface that objects fall onto.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

file.CreateDir("garrycraft")
file.Write("garrycraft/journal.txt", "") -- new log every time a map starts
local function log(msg)
    msg = "[serveur] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end
log("Server addon loaded")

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
    GC.Cleaning = true -- a cleaned-up grenade does not explode in Minecraft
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

-- The map sun would be drawn on top of Minecraft, with a pink glow: we turn it off.
local function sunOff()
    for _, sun in ipairs(ents.FindByClass("env_sun")) do sun:Fire("TurnOff") end
    for _, flare in ipairs(ents.FindByClass("env_lensflare")) do flare:Remove() end
end

-- Step 3: the Minecraft origin is placed 60 blocks above the map floor, in the middle.
-- The Minecraft world therefore "floats" in the air, far from the GMod floor, which no longer gets in the way.
local function chooseBase()
    local down = GC.RawTraceLine({ start = Vector(0, 0, 0), endpos = Vector(0, 0, -32000),
        mask = MASK_SOLID_BRUSHONLY })
    local groundZ = down.Hit and down.HitPos.z or -12288
    local base = Vector(0, 0, groundZ + 60 * GC.SCALE)
    if not util.IsInWorld(base) then base = Vector(0, 0, groundZ + 20 * GC.SCALE) end
    SetGlobalVector("garrycraft_base", base)
    SetGlobalBool("garrycraft_ready", true)
    log(string.format("Minecraft origin placed in GMod (%.0f, %.0f, %.0f), map floor at %.0f",
        base.x, base.y, base.z, groundZ))
end

hook.Add("InitPostEntity", "GarryCraft_Setup", function()
    sunOff()
    chooseBase()
end)
if game.GetWorld and IsValid(game.GetWorld()) then
    timer.Simple(0, function() sunOff() chooseBase() end) -- addon reloaded, map already running
end

-- Step 3: physical surface of the terrain, rebuilt when Minecraft sends a change.
local terrainEnt
local terrainSeq, terrainOrigin
local terrainBuilds = 0

-- The physical terrain is split into 8 x 8 block chunks (like Minecraft sections):
-- when a block changes, only its chunk is rebuilt (the new one is created before the old one
-- is removed), and objects resting elsewhere are never disturbed. A single huge physics
-- object recreated on every broken block crashed the GMod physics engine.
local CHUNK = 8
local chunks = {} -- key "cx cz" -> { ent = entity, sig = content }

-- Sub-grid of a chunk: same fields as t, limited to columns [x0, x0 + w) x [z0, z0 + d).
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
        -- Removed on the next tick, once the new chunk is in place.
        timer.Simple(0, function() if IsValid(old) then old:Remove() end end)
    end
end

-- A terrain chunk rebuilt under objects resting on it: the new collision is born
-- touching them and the physics engine lets them sink into it (vehicle with buried wheels,
-- stuck). So we lift them by a few units and wake them up: they fall back onto it.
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
                ent.GarryCraftLifted = true -- once per rebuild
                ent:SetPos(ent:GetPos() + Vector(0, 0, ent:IsVehicle() and 4 or 2))
                phys:Wake()
                timer.Simple(0, function() if IsValid(ent) then ent.GarryCraftLifted = nil end end)
            end
        end
    end
end

local nearPending = {} -- key -> { sub, sig, base, fresh }: near chunks to build
local NEAR_BUDGET = 0.003 -- seconds of building per tick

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
        -- New world (or Minecraft restarted): the objects of the old one are removed.
        clearProps()
        log("New Minecraft world: objects removed")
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
                -- Built later, a few milliseconds per tick (no stutter); the old
                -- chunk stays in place until then. Brand-new chunks go first.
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
    GC.TerrainPresent = next(chunks) ~= nil -- addon "world only" traces (shared)

    terrainBuilds = terrainBuilds + 1
    if terrainBuilds <= 3 or terrainBuilds % 20 == 0 then
        log(string.format("Terrain #%d: %d chunk(s) to rebuild (%.0f ms of analysis)",
            t.seq, rebuilt, (SysTime() - started) * 1000))
    end
end

local farSeq -- far terrain (further down)
timer.Create("GarryCraft_Terrain", 0.25, 0, function()
    if not GC.Base() then return end
    local t = GC.ReadTerrain()
    if t then
        GC.Origin = { x = t.ox, y = t.oy, z = t.oz } -- used by the events
        GC.Terrain = t -- water, lava, fire: used by garrycraft_world.lua
    end
    if not t or t.seq == terrainSeq then return end
    local first = terrainSeq == nil
    terrainSeq = t.seq
    farSeq = nil -- the detailed zone moved: the far terrain re-centers around it
    rebuildTerrain(t)
    if first then log("First terrain received from Minecraft") end
end)

-- Far terrain (up to 160 blocks): ground columns as boxes, in chunks of 16 x 16
-- columns. Only the chunks that change are rebuilt, a few per tick (no stutter).
local farChunks = {} -- key "cx cz" -> { ent, sig }
local farPending = {} -- key -> { chunk, sig }
local FAR_PER_TICK = 12
local MAP_LIMIT = 15900 -- Source units: beyond this, outside the map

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

-- Far chunk built (its collision exists)?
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
    if f.ox ~= o.x or f.oy ~= o.y or f.oz ~= o.z then return end -- old world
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
        log(string.format("Far terrain #%d: %d chunk(s) to build", f.seq, count))
    end
end)

hook.Add("Think", "GarryCraft_FarTerrainBuild", function()
    local base, o = GC.Base(), GC.Origin
    if not base or not o or not next(farPending) then return end
    -- At most 2 ms per tick (and never while the near terrain is being built, which comes first):
    -- in a city, each far chunk has a lot of boxes.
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

-- The GMod player follows the camera (in noclip), so that sound and display stay consistent.
net.Receive("garrycraft_campos", function(_, ply)
    if not IsValid(ply) then return end
    local pos = net.ReadVector()
    if ply:InVehicle() then return end -- when driving, the vehicle leads the camera
    if not ply:Alive() then return end
    -- GMod body mode (MGSV...): the GMod player walks by itself, Minecraft follows it.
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
        log("Object request refused (player is not the host)")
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
    -- A shadow would darken the magenta background, which would no longer be transparent: no shadow.
    prop:DrawShadow(false)
    -- Raise the object by half its height so that it does not spawn half inside the ground.
    prop:SetPos(pos + Vector(0, 0, prop:OBBMaxs().z))
    local phys = prop:GetPhysicsObject()
    if IsValid(phys) then phys:Wake() end
    local inWorld = util.IsInWorld(prop:GetPos())
    log(string.format("Object created: %s at (%.0f, %.0f, %.0f)%s", prop:GetModel(), pos.x, pos.y, pos.z,
        inWorld and "" or " -- OUTSIDE THE MAP, it will disappear"))

    table.insert(spawned, prop)
    while #spawned > MAX_PROPS do
        local old = table.remove(spawned, 1)
        if IsValid(old) then old:Remove() end
    end
end)

net.Receive("garrycraft_clear", function(_, ply)
    if not IsValid(ply) then return end
    clearProps()
    log("Objects cleaned up (H key)")
end)

-- Weapons: the real GMod weapons, given to the player when weapons mode is turned on (X).
net.Receive("garrycraft_physgun", function(_, ply)
    if not IsValid(ply) then return end
    local on = net.ReadBool()
    if on and not ply.GarryCraftWeapons and ply:Alive() then
        -- GMod health capped at 100 (no free healing by toggling X again).
        ply:SetMaxHealth(100)
        if ply:Health() > 100 then ply:SetHealth(100) end
    end
    ply.GarryCraftWeapons = on -- weapons mode: the player lives and dies in GMod (garrycraft_events.lua)
    if on then
        -- The Sandbox mode weapons (Physgun, Tool Gun, Gravity Gun, HL2 weapons...) and their
        -- ammo, then the Physgun in hand.
        hook.Run("PlayerLoadout", ply)
        if not ply:HasWeapon("weapon_physgun") then ply:Give("weapon_physgun") end
        if not ply:HasWeapon("gmod_tool") then ply:Give("gmod_tool") end
        ply:SelectWeapon("weapon_physgun")
        log("GMod weapons given (" .. #ply:GetWeapons() .. "), Physgun in hand")
    end
end)

-- The Minecraft terrain cannot be grabbed.
hook.Add("PhysgunPickup", "GarryCraft_NoTerrain", function(ply, ent)
    -- (nor the Minecraft mob boxes: Minecraft is the one moving them)
    if ent:GetClass() == "garrycraft_terrain" or ent:GetClass() == "garrycraft_mob" then return false end
end)

-- The held object is shared with the client, which draws the beam to it.
hook.Add("OnPhysgunPickup", "GarryCraft_Held", function(ply, ent)
    ply:SetNW2Entity("garrycraft_held", ent)
end)
hook.Add("PhysgunDrop", "GarryCraft_Held", function(ply, ent)
    ply:SetNW2Entity("garrycraft_held", NULL)
end)

-- What is created from the Q menu (objects, ragdolls, NPCs, vehicles, entities): no shadow
-- (it would not be transparent), and cleaned up by the H key like the rest.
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

-- The terrain must never be unfrozen (Physgun reload, Gravity Gun): it would fall.
local function isTerrain(ent) return IsValid(ent) and ent:GetClass() == "garrycraft_terrain" end
hook.Add("CanPlayerUnfreeze", "GarryCraft_TerrainFrozen", function(ply, ent) if isTerrain(ent) then return false end end)
hook.Add("GravGunPickupAllowed", "GarryCraft_TerrainFrozen", function(ply, ent) if isTerrain(ent) then return false end end)
hook.Add("GravGunPunt", "GarryCraft_TerrainFrozen", function(ply, ent) if isTerrain(ent) then return false end end)
