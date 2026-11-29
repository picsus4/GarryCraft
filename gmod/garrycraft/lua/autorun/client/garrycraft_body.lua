-- GarryCraft, Garry's Mod client side.
-- Third-person view (F5 in Minecraft): your actual GMod player is drawn,
-- placed exactly on the Minecraft body (the Minecraft mod makes Steve invisible and sends the
-- body position; garrycraft_camera.lua puts the GMod player there). Its weapon is in its real
-- hands: Physgun glow and beam in the right place. Its animations (idle, walk, run,
-- crouch) follow the Minecraft player's movement, with the posture of the weapon in hand, and it
-- is lit by Minecraft's light.
-- First-person view: the GMod player is only a camera; its weapons "in hand" are
-- hidden (their glow made a blue spot on the ground). The first-person weapon is
-- drawn separately and stays visible.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local function bodyMode()
    return GC.BodyMode and GC.BodyMode(LocalPlayer())
end

-- Minecraft third-person view (outside GMod body mode, where the addon animates the player itself).
local function thirdPerson()
    local pose = GC.ClientPose and GC.ClientPose()
    return pose and GC.ClientActive and GC.ClientActive() and not pose.firstPerson and pose.bodyX ~= nil
        and not bodyMode(), pose
end

-- For garrycraft_camera.lua: draw the local player in the scene?
function GC.DrawLocalPlayer()
    local ply = LocalPlayer()
    if bodyMode() then return true end -- the addon draws its character (over-the-shoulder camera)
    local tp = thirdPerson()
    return tp and IsValid(ply) and not ply:InVehicle()
end

-- Player weapons: visible only in third-person view.
hook.Add("Think", "GarryCraft_WorldWeapons", function()
    if not GC.ClientActive or not GC.ClientActive() then return end
    local ply = LocalPlayer()
    if not IsValid(ply) then return end
    local show = GC.DrawLocalPlayer()
    for _, wep in ipairs(ply:GetWeapons()) do
        if IsValid(wep) and wep:GetNoDraw() == show then wep:SetNoDraw(not show) end
    end
end)

-- Animation: from the Minecraft player's speed and posture (the GMod player, teleported
-- onto the body at every moment, has no speed of its own). The weapon then turns the activity
-- into a posture (Physgun, pistol...), as for any GMod player.
hook.Add("CalcMainActivity", "GarryCraft_Body", function(ply, velocity)
    if ply ~= LocalPlayer() then return end
    local tp, pose = thirdPerson()
    if not tp then return end
    local speed = pose.speed or 0 -- blocks per tick
    local act
    if not pose.onGround and not pose.flying and pose.onGround ~= nil then
        act = ACT_MP_JUMP -- in the air (jump, fall)
    elseif pose.crouch then
        act = speed > 0.01 and ACT_MP_CROUCHWALK or ACT_MP_CROUCH_IDLE
    elseif speed > 0.2 then
        act = ACT_MP_RUN
    elseif speed > 0.01 then
        act = ACT_MP_WALK
    else
        act = ACT_MP_STAND_IDLE
    end
    ply.CalcIdeal = act
    ply.CalcSeqOverride = -1
    return act, -1
end)

-- Real body speed (Source units per second), measured from the drawn positions: the
-- direction picks walking forward, backward or sideways (move_x / move_y), like a GMod player.
local bodyVel = Vector(0, 0, 0)
local lastFeet, lastTime

local function legParams(ply, pose)
    local speed = (pose.speed or 0) * 20 * 40 -- blocks per tick -> units per second
    local yaw = math.rad(-(pose.bodyYaw + 90))
    local fwd, left = math.cos(yaw), math.sin(yaw)
    local vx, vy = bodyVel.x, bodyVel.y
    local len = math.sqrt(vx * vx + vy * vy)
    local mx, my = 1, 0
    if len > 10 then
        mx = (vx * fwd + vy * left) / len
        my = (vx * -left + vy * fwd) / len
    end
    if speed < 8 then mx, my = 0, 0 end
    return mx, my, speed
end

local function applyLegs(ply, pose)
    local mx, my, speed = legParams(ply, pose)
    ply:SetPoseParameter("move_x", mx)
    ply:SetPoseParameter("move_y", my)
    local look = math.Clamp(math.NormalizeAngle(-(pose.yaw - pose.bodyYaw)), -60, 60)
    ply:SetPoseParameter("aim_yaw", look)
    ply:SetPoseParameter("head_yaw", look)
    ply:SetPoseParameter("aim_pitch", math.Clamp(pose.pitch, -60, 60))
    ply:SetPoseParameter("head_pitch", math.Clamp(pose.pitch, -60, 60))
    return speed
end

hook.Add("UpdateAnimation", "GarryCraft_Body", function(ply, velocity, maxSeqGroundSpeed)
    if ply ~= LocalPlayer() then return end
    local tp, pose = thirdPerson()
    if not tp then return end
    local speed = applyLegs(ply, pose)
    -- Leg speed = real speed / speed expected by the animation (as in GMod): the
    -- feet do not slide on the ground.
    local ground = ply:GetSequenceGroundSpeed(ply:GetSequence())
    if not ground or ground < 1 then ground = maxSeqGroundSpeed end
    local rate = 1
    if speed >= 8 and ground and ground > 1 then rate = math.Clamp(speed / ground, 0.3, 2.5) end
    ply:SetPlaybackRate(rate)
    ply:SetRenderAngles(Angle(0, -(pose.bodyYaw + 90), 0)) -- the body faces like in Minecraft
    return true
end)

-- Drawn position: exactly the feet of the Minecraft body, every frame. The network position
-- of the GMod player arrives late (and interpolation made it float or
-- sink into the ground): we do not use it for drawing.
local pinned = false
local function pinBody()
    local ply = LocalPlayer()
    if not IsValid(ply) then return end
    local tp, pose = thirdPerson()
    if tp and not ply:InVehicle() then
        local feet = GC.ToSource(GC.Base(), pose.bodyX, pose.bodyY, pose.bodyZ, pose.ox, pose.oy, pose.oz)
        if not feet then return end
        local now = SysTime()
        if lastFeet and lastTime then
            local dt = now - lastTime
            if dt > 0.004 then
                local v = (feet - lastFeet) / dt
                if v:Length() > 1500 then v = Vector(0, 0, 0) end -- teleport
                bodyVel = LerpVector(math.min(1, dt * 10), bodyVel, v)
                lastFeet, lastTime = feet, now
            end
        else
            lastFeet, lastTime = feet, now
        end
        ply:SetRenderOrigin(feet)
        ply:SetRenderAngles(Angle(0, -(pose.bodyYaw + 90), 0))
        ply:InvalidateBoneCache()
        pinned = true
    elseif pinned then
        ply:SetRenderOrigin(nil)
        ply:InvalidateBoneCache()
        pinned = false
    end
end
hook.Add("Think", "GarryCraft_PinBody", pinBody)
hook.Add("PreRender", "GarryCraft_PinBody", pinBody)

-- Minecraft light on the player.
local lit = false
hook.Add("PrePlayerDraw", "GarryCraft_Body", function(ply)
    if ply ~= LocalPlayer() then return end
    pinBody()
    local tp, pose = thirdPerson()
    if not tp or not pinned then return end
    -- The engine recomputes move_x/move_y from the player's network velocity (almost zero): we
    -- put ours back right before drawing, otherwise it slides without moving its legs.
    applyLegs(ply, pose)
    ply:InvalidateBoneCache()
    if not GC.ApplyMinecraftLight then return end
    local origin = ply:GetRenderOrigin() or ply:GetPos()
    lit = GC.ApplyMinecraftLight(origin + Vector(0, 0, 36))
end)
hook.Add("PostPlayerDraw", "GarryCraft_Body", function(ply)
    if ply == LocalPlayer() and lit then
        render.SuppressEngineLighting(false)
        lit = false
    end
end)

-- Diagnostic (log): height of the drawn feet and of the ground under them, once every 2 s in
-- third-person view, to check that the character really touches the ground.
local nextDiag = 0
hook.Add("Think", "GarryCraft_BodyDiag", function()
    local tp, pose = thirdPerson()
    if not tp or not pinned or RealTime() < nextDiag then return end
    nextDiag = RealTime() + 2
    local ply = LocalPlayer()
    local feet = ply:GetRenderOrigin()
    if not feet then return end
    local tr = util.TraceLine({ start = feet + Vector(0, 0, 30), endpos = feet - Vector(0, 0, 60), filter = ply })
    local line = string.format("[body] feet z=%.1f ground=%s onGround=%s fly=%s act=%s seq=%s speed=%.0f",
        feet.z, tr.Hit and string.format("%.1f", tr.HitPos.z) or "aucun", tostring(pose.onGround),
        tostring(pose.flying), tostring(ply.CalcIdeal), ply:GetSequenceName(ply:GetSequence()) or "?",
        (pose.speed or 0) * 800)
    print("[GarryCraft] [client] " .. line)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. "[client] " .. line .. "\n")
end)
