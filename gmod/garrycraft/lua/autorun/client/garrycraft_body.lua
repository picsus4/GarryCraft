-- GarryCraft, côté client de Garry's Mod.
-- Vue à la troisième personne (F5 dans Minecraft) : c'est ton vrai joueur GMod qui est dessiné,
-- placé exactement sur le corps Minecraft (le mod Minecraft rend Steve invisible et envoie la
-- position du corps ; garrycraft_camera.lua y place le joueur GMod). Son arme est dans ses vraies
-- mains : lueur et rayon du Physgun au bon endroit. Ses animations (immobile, marche, course,
-- accroupi) suivent les mouvements du joueur Minecraft, avec la posture de l'arme en main, et il
-- est éclairé par la lumière de Minecraft.
-- Vue à la première personne : le joueur GMod n'est qu'une caméra ; ses armes « en main » sont
-- masquées (leur lueur faisait une tache bleue au sol). L'arme vue à la première personne est
-- dessinée à part et reste visible.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local function bodyMode()
    return GC.BodyMode and GC.BodyMode(LocalPlayer())
end

-- Vue à la 3e personne de Minecraft (hors mode corps GMod, où l'addon anime lui-même le joueur).
local function thirdPerson()
    local pose = GC.ClientPose and GC.ClientPose()
    return pose and GC.ClientActive and GC.ClientActive() and not pose.firstPerson and pose.bodyX ~= nil
        and not bodyMode(), pose
end

-- Pour garrycraft_camera.lua : dessiner le joueur local dans la scène ?
function GC.DrawLocalPlayer()
    local ply = LocalPlayer()
    if bodyMode() then return true end -- l'addon dessine son personnage (caméra à l'épaule)
    local tp = thirdPerson()
    return tp and IsValid(ply) and not ply:InVehicle()
end

-- Armes du joueur : visibles seulement en vue à la troisième personne.
hook.Add("Think", "GarryCraft_WorldWeapons", function()
    if not GC.ClientActive or not GC.ClientActive() then return end
    local ply = LocalPlayer()
    if not IsValid(ply) then return end
    local show = GC.DrawLocalPlayer()
    for _, wep in ipairs(ply:GetWeapons()) do
        if IsValid(wep) and wep:GetNoDraw() == show then wep:SetNoDraw(not show) end
    end
end)

-- Animation : selon la vitesse et la posture du joueur Minecraft (le joueur GMod, téléporté
-- sur le corps à chaque instant, n'a pas de vitesse propre). L'arme traduit ensuite l'activité
-- en posture (Physgun, pistolet...), comme pour tout joueur de GMod.
hook.Add("CalcMainActivity", "GarryCraft_Body", function(ply, velocity)
    if ply ~= LocalPlayer() then return end
    local tp, pose = thirdPerson()
    if not tp then return end
    local speed = pose.speed or 0 -- blocs par tick
    local act
    if not pose.onGround and not pose.flying and pose.onGround ~= nil then
        act = ACT_MP_JUMP -- en l'air (saut, chute)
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

-- Vitesse réelle du corps (unités Source par seconde), mesurée sur les positions affichées : la
-- direction sert à choisir marche avant, arrière ou de côté (move_x / move_y), comme un joueur GMod.
local bodyVel = Vector(0, 0, 0)
local lastFeet, lastTime

local function legParams(ply, pose)
    local speed = (pose.speed or 0) * 20 * 40 -- blocs par tick -> unités par seconde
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
    -- Vitesse des jambes = vitesse réelle / vitesse prévue par l'animation (comme GMod) : les
    -- pieds ne glissent pas sur le sol.
    local ground = ply:GetSequenceGroundSpeed(ply:GetSequence())
    if not ground or ground < 1 then ground = maxSeqGroundSpeed end
    local rate = 1
    if speed >= 8 and ground and ground > 1 then rate = math.Clamp(speed / ground, 0.3, 2.5) end
    ply:SetPlaybackRate(rate)
    ply:SetRenderAngles(Angle(0, -(pose.bodyYaw + 90), 0)) -- le corps regarde comme Minecraft
    return true
end)

-- Position affichée : exactement les pieds du corps Minecraft, à chaque image. La position
-- réseau du joueur GMod arrive avec du retard (et l'interpolation le faisait flotter ou
-- s'enfoncer dans le sol) : on ne s'en sert pas pour le dessin.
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
                if v:Length() > 1500 then v = Vector(0, 0, 0) end -- téléportation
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

-- Lumière de Minecraft sur le joueur.
local lit = false
hook.Add("PrePlayerDraw", "GarryCraft_Body", function(ply)
    if ply ~= LocalPlayer() then return end
    pinBody()
    local tp, pose = thirdPerson()
    if not tp or not pinned then return end
    -- Le moteur recalcule move_x/move_y d'après la vitesse réseau du joueur (presque nulle) : on
    -- remet les nôtres juste avant le dessin, sinon il glisse sans bouger les jambes.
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

-- Diagnostic (journal) : hauteur des pieds dessinés et du sol sous eux, 1 fois toutes les 2 s en
-- vue à la 3e personne, pour vérifier que le personnage touche bien le sol.
local nextDiag = 0
hook.Add("Think", "GarryCraft_BodyDiag", function()
    local tp, pose = thirdPerson()
    if not tp or not pinned or RealTime() < nextDiag then return end
    nextDiag = RealTime() + 2
    local ply = LocalPlayer()
    local feet = ply:GetRenderOrigin()
    if not feet then return end
    local tr = util.TraceLine({ start = feet + Vector(0, 0, 30), endpos = feet - Vector(0, 0, 60), filter = ply })
    local line = string.format("[corps] pieds z=%.1f sol=%s auSol=%s vol=%s act=%s seq=%s vitesse=%.0f",
        feet.z, tr.Hit and string.format("%.1f", tr.HitPos.z) or "aucun", tostring(pose.onGround),
        tostring(pose.flying), tostring(ply.CalcIdeal), ply:GetSequenceName(ply:GetSequence()) or "?",
        (pose.speed or 0) * 800)
    print("[GarryCraft] [client] " .. line)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. "[client] " .. line .. "\n")
end)
