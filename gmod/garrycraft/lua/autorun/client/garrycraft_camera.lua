-- GarryCraft, Garry's Mod client side.
-- Step 1: the camera follows the Minecraft player (pose read from garrysmod/data/garrycraft/pose.txt).
-- Step 2: near-black key color background (made transparent by the Minecraft mod): the GMod
--         map is cleared right after it is drawn, everything else is shown.
-- Step 3: the Minecraft terrain hides objects behind a wall.
-- Steps 4 to 6: GMod weapons (Physgun, Tool Gun, HL2 weapons...) and Q menu driven from
--         Minecraft.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local STALE_AFTER = 0.5   -- seconds without a new pose before giving the camera back
local POSE_FILE = "garrycraft/pose.txt"
local SPAWN_DISTANCE = 3  -- blocks in front of the camera

local pose            -- last valid pose
local lastSeq = -1
local lastFresh = 0   -- RealTime() of the last new pose
local badLines = 0   -- unreadable lines in a row
local seenSpawn, seenClear -- last handled G and H key counters
local seenSecondary, seenWheel, seenSlot -- right click, wheel and keys 1 to 6 already handled
local physgunOn = false
local menuOpen = false

-- Log shared with the server: garrysmod/data/garrycraft/journal.txt (read by the diagnostic).
file.CreateDir("garrycraft")
local function log(msg)
    msg = "[client] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

local cvDebug = CreateClientConVar("garrycraft_debug", "0", false, false, "Shows the received pose")
local cvOverlay = CreateClientConVar("garrycraft_overlay", "1", false, false,
    "1 = only draw objects on the key color background (overlay on Minecraft)")

-- Two pose sources written by Minecraft:
--   pose.txt       : the pose of the frame Minecraft is drawing right now (the most recent);
--   pose_frame.txt : the pose of the last frame sent to the compositor (one or two frames
--                    older, because the frame copy is asynchronous).
-- When the compositor is active, we draw with pose_frame.txt and write its number to
-- render_seq.txt: the compositor then shows exactly the Minecraft frame of that pose, and the
-- GMod objects stay glued to the world even when turning fast.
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

local compositorActive = false -- the compositor (ReShade) puts the Minecraft image into GMod
function GC.CompositorActive() return compositorActive end

local function readPose()
    -- Pose of the compositor frame, if it moves forward (compositor active).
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
            -- Incomplete line (being written) or from another mod version: ignored.
            -- If it lasts, the versions do not match: we log it once.
            bad = seq
            badLines = badLines + 1
            if badLines == 200 then
                local fields = type(bad) == "table" and bad or {}
                log("Unreadable Minecraft line (" .. #fields .. " fields, " .. tostring(fields[1]) ..
                    "): the Minecraft mod and the GMod addon may not be the same version")
            end
            return
        end
    end
    badLines = 0

    if lastSeq == -1 then
        -- First read: this file may come from an old Minecraft session.
        -- We wait for it to change before treating Minecraft as active.
        lastSeq = seq
        return
    end
    if seq ~= lastSeq then
        if seq + 600 < lastSeq then
            -- The number restarts from zero: Minecraft was restarted. So are the counters.
            seenSpawn, seenClear, seenSecondary, seenWheel, seenSlot = nil, nil, nil, nil, nil
            log("Minecraft was restarted: counters reset")
        elseif seq < lastSeq then
            return -- slightly older pose (source change): we keep ours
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

-- For the other client scripts (grabbing mobs, etc.).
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

-- Minecraft gives a vertical field of view; CalcView expects the horizontal one of a 4:3 screen.
GC.CameraPos = cameraPos
GC.CameraAngles = cameraAngles

local function calcViewFov(vfov)
    return math.deg(2 * math.atan(math.tan(math.rad(vfov) / 2) * 4 / 3))
end

-- Minecraft G and H keys: we compare the received counters with the ones already handled.
local function handleKeys()
    if seenSpawn == nil then
        seenSpawn, seenClear = pose.spawn, pose.clear
        seenSecondary, seenWheel, seenSlot = pose.secondary, pose.wheel, pose.slotCount
        log("Starting counters: G=" .. seenSpawn .. " H=" .. seenClear)
        return
    end
    if pose.spawn < seenSpawn or pose.clear < seenClear or pose.secondary < seenSecondary
        or pose.slotCount < seenSlot then
        seenSpawn, seenClear = pose.spawn, pose.clear
        seenSecondary, seenWheel, seenSlot = pose.secondary, pose.wheel, pose.slotCount
        log("Minecraft counters restarted from zero: G=" .. seenSpawn)
    end
    if pose.spawn > seenSpawn then
        seenSpawn = pose.spawn
        local ang = cameraAngles()
        net.Start("garrycraft_spawn")
        net.WriteVector(cameraPos() + ang:Forward() * SPAWN_DISTANCE * GC.SCALE)
        net.WriteFloat(ang.y)
        net.SendToServer()
        log("G key #" .. seenSpawn .. " received from Minecraft, request sent to the server")
    end
    -- Q menu: Minecraft hands control to GMod while Q is held; we open the real menu.
    if pose.menu ~= menuOpen then
        menuOpen = pose.menu
        if IsValid(g_SpawnMenu) then
            if menuOpen then g_SpawnMenu:Open() else g_SpawnMenu:Close() end
        end
        log(menuOpen and "Q menu opened" or "Q menu closed")
    end

    -- Weapons mode (X key in Minecraft): the server gives the GMod weapons and takes out the Physgun.
    if pose.physgun ~= physgunOn then
        physgunOn = pose.physgun
        net.Start("garrycraft_physgun")
        net.WriteBool(physgunOn)
        net.SendToServer()
        log(physgunOn and "GMod weapons mode on" or "GMod weapons mode off")
    end
    if pose.clear > seenClear then
        seenClear = pose.clear
        net.Start("garrycraft_clear")
        net.SendToServer()
        log("H key received from Minecraft, cleanup requested")
    end
end

-- Step 3: terrain mesh, to hide objects behind Minecraft blocks.
local terrainMeshes = {}
local terrainSeq
-- $nocull: both faces in a single pass (half as many draws as before).
local depthMaterial = CreateMaterial("garrycraft_depth2", "UnlitGeneric", {
    ["$basetexture"] = "color/white",
    ["$nocull"] = 1,
})

local clearFarMeshes -- further down (far terrain)
local farSeqClient
-- Detailed zone in chunks of 8 x 8 columns: only the chunks whose blocks (or those of their
-- border) change are rebuilt.
local NEAR_CHUNK = 8
local nearMeshes = {} -- key "minX minY minZ cx cz" -> { meshes, sig }

local function nearSig(t, x0, z0, x1, z1)
    local parts = {}
    local bx0, bz0 = math.max(0, x0 - 1), math.max(0, z0 - 1)
    local bx1, bz1 = math.min(t.sx, x1 + 1), math.min(t.sz, z1 + 1)
    local shapes = t.shapes or {}
    for y = 0, t.sy - 1 do
        for z = bz0, bz1 - 1 do
            local i = 1 + z * t.sx + y * t.sx * t.sz
            parts[#parts + 1] = string.sub(t.data, i + bx0, i + bx1 - 1)
            -- Shapes of the partial blocks in the row (open / closed door...).
            for x = math.max(x0, bx0), math.min(x1, bx1) - 1 do
                local sh = shapes[i + x]
                if sh then parts[#parts + 1] = "|" .. x .. ":" .. sh.text end
            end
        end
    end
    return table.concat(parts)
end

-- The compositor writes Minecraft's real depth: the terrain depth meshes are then
-- never drawn. We do not build them (a big frame rate gain
-- in heavy maps: cities, forests...), we only keep the block data.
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
        -- The compositor no longer provides depth: we rebuild right away.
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
    GC.ClientTerrain = t -- also used for bullet impacts (garrycraft_impacts.lua)
    farSeqClient = nil -- the far terrain re-centers around the new detailed zone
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
    -- Chunks aligned on the world grid: when the zone moves by a few blocks, the
    -- inner chunks keep their mesh.
    for wz = math.floor(t.minZ / NEAR_CHUNK) * NEAR_CHUNK, t.minZ + t.sz - 1, NEAR_CHUNK do
        for wx = math.floor(t.minX / NEAR_CHUNK) * NEAR_CHUNK, t.minX + t.sx - 1, NEAR_CHUNK do
            local x0, z0 = math.max(0, wx - t.minX), math.max(0, wz - t.minZ)
            local x1, z1 = math.min(t.sx, wx + NEAR_CHUNK - t.minX), math.min(t.sz, wz + NEAR_CHUNK - t.minZ)
            local key = wx .. " " .. wz .. " " .. t.ox .. " " .. t.oy .. " " .. t.oz
            seen[key] = true
            -- Signature in absolute coordinates: an inner chunk stays identical when the
            -- zone slides horizontally.
            local sig = t.minY .. " " .. (t.minX + x0) .. " " .. (t.minZ + z0) .. " " .. (t.minX + x1) .. " "
                .. (t.minZ + z1) .. " " .. (x0 > 0 and 1 or 0) .. (z0 > 0 and 1 or 0)
                .. (x1 < t.sx and 1 or 0) .. (z1 < t.sz and 1 or 0) .. " " .. nearSig(t, x0, z0, x1, z1)
            local m = nearMeshes[key]
            if not m or m.sig ~= sig then
                if m then for _, mesh in ipairs(m.meshes) do mesh:Destroy() end end
                local tris = GC.TerrainTriangles(t, base, x0, z0, x1, z1)
                local meshes = {}
                local CHUNK = 30000 -- vertices per mesh (multiple of 3)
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

-- Far terrain (beyond the detailed zone): depth-only ground surface, so that
-- GMod objects are hidden behind distant hills. One mesh per chunk of
-- 16 x 16 columns, rebuilt only when that chunk (or its border) changes, a few per frame.
local farMeshes = {} -- key -> { mesh, sig }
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
    -- Walls: each column higher than its neighbor carries the wall between the two.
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

-- Signature of a chunk with its border (the walls depend on the neighboring columns).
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
    if f.ox ~= t.ox or f.oy ~= t.oy or f.oz ~= t.oz then return end -- old world
    farSeqClient = f.seq
    f.exclude = { t.minX, t.minZ, t.minX + t.sx, t.minZ + t.sz } -- already drawn block by block
    GC.ClientFarTerrain = f
    if meshesSkipped then return end -- depth provided by the compositor: no meshes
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

-- Reads the pose, the keys and the terrain every frame, independently of rendering.
local wasActive
local nextTerrain, nextCamPos, nextAliveWrite = 0, 0, 0
-- What the player is aiming at up close (excluding the terrain and Minecraft mob boxes).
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

-- vehicle.txt file for Minecraft: "GV3 seq driving aimUsable aimProp [x y z]".
--   driving   : the Minecraft player is placed at the driver's eyes every frame;
--   aimUsable : aiming up close at a vehicle, a button, an object or an NPC, and the E key
--               then goes to GMod ("use") instead of opening the inventory;
--   aimProp   : aiming at a GMod object that a right click (Minecraft hand) puts into the inventory.
local vehicleSeq, lastVehicleLine, wasDriving, wasBody = 0, nil, false, false

-- View computed by addons (MGSV CalcView...): captured on the way to hand it to
-- Minecraft in GMod body mode. Each addon CalcView is wrapped once.
local addonView, addonViewFrame = nil, 0
local addonFeet, addonViewTime, lastSentViewTime -- feet and time of the last captured view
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
                    -- Feet and camera taken at the same instant, with the time: Minecraft replays them
                    -- smoothly (interpolation), whatever the frame rate of each game.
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
        -- GMod object that can be picked up into the Minecraft inventory (right click, Minecraft hand).
        aimProp = valid and (ent:GetClass() == "prop_physics" or ent:GetClass() == "garrycraft_block")
    end
    local state = (driving and "1" or body and "2" or "0") .. " " .. (aim and "1" or "0") .. " "
        .. (aimProp and "1" or "0")
    if not driving and not body and state == lastVehicleLine then return end -- nothing new
    vehicleSeq = vehicleSeq + 1
    local line = "GV3 " .. vehicleSeq .. " " .. state
    if driving then
        local x, y, z = GC.ToMinecraft(GC.Base(), ply:EyePos(), pose.ox, pose.oy, pose.oz)
        line = line .. string.format(" %.4f %.4f %.4f", x, y, z)
    elseif body then
        -- GMod body mode: the GMod player's feet, the addon camera (over the shoulder...) and
        -- the time (SysTime) of that instant.
        local fresh = addonView and FrameNumber() - addonViewFrame < 30 and addonFeet
        local feet = fresh and addonFeet or ply:GetPos()
        local camPos = fresh and addonView.origin or ply:EyePos()
        local t = fresh and addonViewTime or SysTime()
        if t == lastSentViewTime then return end -- no new frame: nothing to send
        lastSentViewTime = t
        local x, y, z = GC.ToMinecraft(GC.Base(), feet, pose.ox, pose.oy, pose.oz)
        local cx, cy, cz = GC.ToMinecraft(GC.Base(), camPos, pose.ox, pose.oy, pose.oz)
        line = line .. string.format(" %.4f %.4f %.4f %.4f %.4f %.4f %.6f", x, y, z, cx, cy, cz, t)
    end
    GC.WriteData("garrycraft/vehicle.txt", line .. "\n")
    if driving ~= wasDriving then
        wasDriving = driving
        log(driving and "Driving (WASD, space = handbrake, Shift = boost, E = get out)"
            or "Got out of the vehicle")
    end
    if body ~= wasBody then
        wasBody = body
        log(body and "GMod body mode (weapon driving the body: " .. tostring(IsValid(ply:GetActiveWeapon())
            and ply:GetActiveWeapon():GetClass()) .. ")" or "GMod body mode off")
    end
    lastVehicleLine = state
end

-- Minecraft hand hits (weapons mode off, X key): pickaxe, axe, sword... hit
-- the aimed GMod objects and NPCs, 4 times per second while the click is held.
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
        log(wasActive and "Minecraft detected, the camera follows" or "No more news from Minecraft")
    end
    if not active() or not IsValid(LocalPlayer()) then return end
    -- In single player, the Escape menu pauses GMod: nothing falls anymore. We close it.
    if gui.IsGameUIVisible() then gui.HideGameUI() end
    handleKeys()

    local now = RealTime()
    -- Signal for the Minecraft mod: "GMod is in game and follows the camera". As long as it is
    -- missing (main menu, loading), Minecraft leaves the GMod window normal and clickable.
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
        nextCamPos = now + 1 / 66 -- every tick: the Physgun fires from the player's eyes
        net.Start("garrycraft_campos")
        -- The GMod player is placed at the character's eyes: the camera in first-person view,
        -- the head of the Minecraft body in third-person view (otherwise its weapon glow and
        -- the origin of its shots would float near the camera, behind the character).
        local eye = cameraPos()
        if not pose.firstPerson and pose.bodyX then
            eye = GC.ToSource(GC.Base(), pose.bodyX, pose.bodyY, pose.bodyZ, pose.ox, pose.oy, pose.oz)
                + Vector(0, 0, 64) -- feet exactly on those of the Minecraft body
        end
        net.WriteVector(eye)
        net.SendToServer()
    end
end)

-- Weapon selection: replica of the GMod / Half-Life 2 selector (slots 1 to 6 at the top of the
-- screen, yellow weapon icon). Wheel or keys 1 to 6 to choose, left click to confirm.
-- (The commands of the real selector, invnext / slot1..., are blocked for addons.)
local SELECTION_TIMEOUT = 3 -- seconds without input: the selector closes without switching weapons
local selectingUntil = 0
local selected -- weapon highlighted in the selector
local confirming = false -- left click used to confirm: do not fire while it is held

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

-- Icons: the Half-Life 2 icon font for its weapons, their own icon for the others (Tool Gun...).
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
-- Opaque colors: a semi-transparent color would blend with the background and turn dark.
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

-- The commands sent to the GMod server carry Minecraft's aim and keys:
-- the real GMod weapons are the ones that shoot, grab, weld...
local secondaryUntil = 0
local flashHeld = false
local pendingWeapon, pendingUntil = nil, 0 -- confirmed weapon, not in hand yet
-- Keys sent by Minecraft (physical positions, ZQSD on AZERTY = WASD on QWERTY).
local KEY_FORWARD, KEY_BACK, KEY_LEFT, KEY_RIGHT = 1, 2, 4, 8
local KEY_JUMP, KEY_SPEED, KEY_USE = 16, 32, 64
local function keyHeld(bit_) return bit.band(pose.keys or 0, bit_) ~= 0 end

hook.Add("CreateMove", "GarryCraft_Input", function(cmd)
    if not active() then return end
    cmd:ClearMovement()
    local buttons = 0
    -- E (when aiming at something usable) or V: GMod "use".
    if keyHeld(KEY_USE) then buttons = bit.bor(buttons, IN_USE) end

    local ply = LocalPlayer()
    if IsValid(ply) and ply:InVehicle() then
        -- Driving: WASD steer, space = handbrake, Shift = boost, click = vehicle weapon,
        -- E = get out.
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
        -- In a vehicle, the view angles are relative to the vehicle.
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
        -- GMod body mode: the Minecraft keys make the GMod player walk. Space = jump,
        -- Shift = crouch (hold: prone, depending on the addon), Ctrl = sprint, Alt = walk.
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
            secondaryUntil = RealTime() + 0.1 -- a short press, over a few ticks
        end
        if RealTime() < secondaryUntil then buttons = bit.bor(buttons, IN_ATTACK2) end
        -- Right click held (aiming with addon weapons, zoom...): bit 20 of the keys.
        if keyHeld(1048576) then buttons = bit.bor(buttons, IN_ATTACK2) end
        -- F: flashlight (Source impulse 100), once per press.
        -- Like a real key bound to "impulse 100": addons that intercept it
        -- (PlayerBindPress: MGSV switches shoulders...) receive it; otherwise, flashlight.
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
                cmd:SetMouseWheel(delta) -- move the held object closer / further
            elseif hook.Run("PlayerBindPress", ply, delta > 0 and "invprev" or "invnext", true,
                    delta > 0 and MOUSE_WHEEL_UP or MOUSE_WHEEL_DOWN) == true then
                -- An addon took the wheel (MGSV: pistol, rifle, sniper), as in GMod.
                -- Keys 1 to 6 keep the GMod selector.
            else
                moveSelection(-delta) -- wheel up = previous weapon, as in GMod
            end
        end
        if seenSlot and pose.slotCount > seenSlot then
            seenSlot = pose.slotCount
            selectSlot(math.Clamp(pose.slot, 1, 6))
        end

        -- Selector open: the left click confirms the weapon instead of firing.
        if pose.attack and not confirming and RealTime() < selectingUntil and IsValid(selected) then
            confirming = true
            pendingWeapon, pendingUntil = selected, RealTime() + 1
            selectingUntil = 0
            surface.PlaySound("common/wpn_hudoff.wav")
        end
        -- Not every command reaches the server (one per tick, not one per frame):
        -- we ask for the weapon again on every sent command until it is really in hand.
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
    if gui.IsGameUIVisible() then gui.HideGameUI() end -- in case Think is paused
    -- GMod body mode: the addon camera decides (it is sent to Minecraft, which draws
    -- from there; the GMod scene is drawn from the Minecraft pose, so from the same place).
    if GC.BodyMode(ply) then return end
    return {
        origin = cameraPos(),
        angles = cameraAngles(),
        fov = calcViewFov(pose.fov),
        drawviewer = false,
    }
end)

-- The weapon in hand follows the Minecraft camera exactly.
hook.Add("CalcViewModelView", "GarryCraft_ViewModel", function(wep, vm, oldPos, oldAng, pos, ang)
    if active() then return cameraPos(), cameraAngles() end
end)

-- The Minecraft terrain only writes depth (no color): whatever is behind a
-- block fails the depth test and is not drawn.
-- Minecraft mobs also hide what is behind them: an invisible silhouette (depth
-- only) in place of each one, read from mobs.txt (20 times per second). For standing mobs
-- (zombie, skeleton...): a narrow body and a head; for the others: their box.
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
    -- The compositor put Minecraft's real depth into GMod (pixel by pixel: fences,
    -- leaves, mobs...): the approximate block masking is no longer needed, it would get in the way.
    if GarryCraftLink and GarryCraftLink.DepthActive and GarryCraftLink.DepthActive() then
        buildFarMeshes() -- keeps being updated, in case the depth stops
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

-- Rendering: the engine draws its whole scene (objects, weapons, effects, explosions, beams...),
-- without post-processing (bloom would affect the background).
--
-- The background is cleared with a near-black key color (1, 0, 1). With the GarryCraft compositor
-- (ReShade add-on installed in GMod), each clear to this color is replaced by the image
-- of the Minecraft world: GMod smoke and glows then blend with the real Minecraft. Without
-- it, the GMod window makes this color transparent (the older method, black shadows).
local KEY = { 1, 0, 1 }
-- Same perspective as Minecraft -------------------------------------------------------------
-- The final image has the aspect of the Minecraft window (screen.txt), not necessarily GMod's
-- (which may run in 21:9). And the way GMod converts the field of view depends on
-- internal settings. Rather than guessing, we MEASURE: during rendering, two test points
-- (top and right, halfway to the edge) are projected to the screen; we correct the field of view
-- and the aspect until they land exactly where Minecraft draws them.
local mcAspect -- width / height of the Minecraft image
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
            log(string.format("Minecraft image: %dx%d (GMod: %dx%d)", w, h, ScrW(), ScrH()))
        end
    end
end

local function sceneFov()
    -- Horizontal "4:3" field of view expected by GMod, corrected by the measurement.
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
    local rY, rX = ndcY / 0.5, ndcX / 0.5 -- 1 = perfect
    fovCorr = math.Clamp(fovCorr * math.Clamp(rY, 0.9, 1.1), 0.5, 2)
    aspectCorr = math.Clamp(aspectCorr * math.Clamp(rX / rY, 0.9, 1.1), 0.5, 2)
    if fovCorr <= 0.55 or fovCorr >= 1.9 or aspectCorr <= 0.55 or aspectCorr >= 1.9 then
        -- The measurement does not converge: we go back to the direct computation and stop measuring.
        fovCorr, aspectCorr, calibrationOff = 1, 1, true
        log("Perspective measurement impossible: using the direct computation")
        return
    end
    local good = math.abs(rY - 1) < 0.002 and math.abs(rX - 1) < 0.002
    if good and not calibrated then
        calibrated = true
        log(string.format("Perspective matched to Minecraft (field of view x%.3f, aspect x%.3f)",
            fovCorr, aspectCorr))
    end
end

local function sceneView()
    readScreen()
    return {
        origin = cameraPos(), angles = cameraAngles(), fov = sceneFov(),
        aspect = (mcAspect or ScrW() / ScrH()) * aspectCorr,
        -- znear / zfar: the same as in the compositor (converted Minecraft depth).
        x = 0, y = 0, w = ScrW(), h = ScrH(), znear = 2, zfar = 30000,
        -- In third-person view, no weapon "in hand": the character holds it.
        drawhud = false, drawviewmodel = pose.physgun and pose.firstPerson,
        drawviewer = GC.DrawLocalPlayer and GC.DrawLocalPlayer() or false,
        drawmonitors = true,
        -- With the compositor, the background is the real Minecraft image: addon full-screen
        -- effects (colors, blur, night vision...) apply to the whole image. Without it, they
        -- would damage the background key color: turned off.
        dopostprocess = compositorActive, bloomtone = false,
    }
end

local lastRenderSeq
local screenFxDone = false
hook.Add("RenderScreenspaceEffects", "GarryCraft_ScreenFxSeen", function() screenFxDone = true end)
hook.Add("RenderScene", "GarryCraft_Scene", function()
    if not overlay() then return end
    -- For the compositor: the pose this frame is drawn with.
    -- "F" appended: flashlight on (the compositor draws its beam, as in GMod).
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
    -- Addon full-screen effects (RenderScreenspaceEffects hook), if the view did not run them.
    if compositorActive and not screenFxDone then
        screenFxDone = true
        hook.Run("RenderScreenspaceEffects")
    end
    return true
end)

-- The map was just drawn: we clear it (color and depth) before the objects, then we
-- write the Minecraft terrain depth. Sky and map disappear, everything else is shown.
hook.Add("PreDrawOpaqueRenderables", "GarryCraft_ClearWorld", function(depth, skybox, skybox3d)
    if depth or skybox or skybox3d or not overlay() then return end
    render.Clear(KEY[1], KEY[2], KEY[3], 255, true, true)
    drawTerrainDepth()
end)

-- Fog would tint the background: we turn it off.
hook.Add("SetupWorldFog", "GarryCraft_NoFog", function()
    if not overlay() then return end
    render.FogMode(MATERIAL_FOG_NONE)
    return true
end)

-- Shadows would darken the background, which would no longer be transparent: we turn them off.
RunConsoleCommand("r_shadows", "0")
-- GMod mutes the sound when its window is not active, and Minecraft is always the active one:
-- set by snd_mute_losefocus 0 in autoexec.cfg (the command is blocked for addons).
-- No GMod tooltips on top of Minecraft.
RunConsoleCommand("cl_showhints", "0")

-- HUD: in Minecraft mode, nothing from GMod (Minecraft has its own). In weapons mode, only the
-- Half-Life 2 health and ammo are hidden (GarryCraft draws its own): weapon and addon HUDs
-- (scopes, crosshairs, compasses...) stay visible.
local HL2_HUD = { CHudHealth = true, CHudBattery = true, CHudAmmo = true, CHudSecondaryAmmo = true,
    CHudCrosshair = true, CHudWeaponSelection = true }
hook.Add("HUDShouldDraw", "GarryCraft_HideHud", function(name)
    if not active() then return end
    if not pose.physgun or pose.menu or HL2_HUD[name] then return false end
end)

-- Drawn after the rest of the screen (DrawOverlay): the GMod HUD is hidden, and with it
-- HUDPaint, which would therefore never be called.
-- GMod-style HUD in weapons mode (Minecraft's is hidden): crosshair, health, ammo.
local HUD_YELLOW = Color(255, 220, 0, 230)
local HUD_BOX = Color(0, 0, 0, 90)

local function drawGmodHud()
    local w, h = ScrW(), ScrH()
    -- Crosshair
    local cx, cy = math.floor(w / 2), math.floor(h / 2)
    surface.SetDrawColor(HUD_YELLOW)
    surface.DrawRect(cx - 9, cy, 6, 1)
    surface.DrawRect(cx + 4, cy, 6, 1)
    surface.DrawRect(cx, cy - 9, 1, 6)
    surface.DrawRect(cx, cy + 4, 1, 6)
    -- Health: in weapons mode, the GMod player's (it lives and dies in GMod)
    local me = LocalPlayer()
    local hp = IsValid(me) and math.max(0, me:Health()) or 0
    draw.RoundedBox(10, 32, h - 100, 210, 70, HUD_BOX)
    draw.SimpleText("HEALTH", "HudSelectionText", 48, h - 58, HUD_YELLOW, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    draw.SimpleText(tostring(hp), "HudNumbers", 110, h - 65, HUD_YELLOW, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    -- Ammo of the weapon in hand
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
        text = string.format("GarryCraft: MC (%.2f, %.2f, %.2f) yaw %.1f pitch %.1f fov %.1f  #%d",
            pose.x, pose.y, pose.z, pose.yaw, pose.pitch, pose.fov, lastSeq)
    else
        text = "GarryCraft: waiting for Minecraft..."
    end
    draw.SimpleTextOutlined(text, "DermaDefaultBold", 16, 16, color_white,
        TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP, 1, color_black)
end)

log("Addon loaded (map " .. game.GetMap() .. ")")
timer.Simple(3, function()
    local a, b = GetConVar("fps_max"), GetConVar("fps_max_nofocus")
    log("fps_max=" .. (a and a:GetString() or "?") .. " fps_max_nofocus=" .. (b and b:GetString() or "inconnu"))
end)

-- Perspective measurement, during our own rendering of the scene (see calibrate).
hook.Add("PostDrawOpaqueRenderables", "GarryCraft_Calibrate", function(depth, skybox, skybox3d)
    if depth or skybox or skybox3d or not renderingScene or calibrationOff or not overlay() then return end
    calibrate()
end)

-- Death in weapons mode: red screen and countdown to respawn (3 s, server).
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
    draw.SimpleText("You died", "DermaLarge", w / 2, h / 2 - 20, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    draw.SimpleText(left > 0 and ("Respawning in " .. left .. " s") or "Respawning...", "DermaDefaultBold",
        w / 2, h / 2 + 20, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end)

-- Diagnostic: is the Minecraft depth (compositor) being used? Written to the log.
local depthState
timer.Create("GarryCraft_DepthState", 1, 0, function()
    local state
    if not GarryCraftLink then
        state = "memory module missing: block masking"
    elseif not GarryCraftLink.DepthActive then
        state = "old memory module (no DepthActive): block masking"
    elseif GarryCraftLink.DepthActive() then
        state = "Minecraft depth active (per-pixel masking)"
    else
        state = "Minecraft depth inactive: block masking (compositor " ..
            (compositorActive and "active" or "inactive") .. ")"
    end
    if state ~= depthState then
        depthState = state
        log("Masking: " .. state)
    end
end)

-- The weapon in hand and the hands (first-person view) must never be hidden by
-- Minecraft scenery (leaves or a wall right up close): with the Minecraft depth, we clear it
-- right before drawing them (once per frame), as GMod does for its own map.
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
