-- GarryCraft, côté client de Garry's Mod.
-- Physgun et Gravity Gun sur les mobs Minecraft : on envoie seulement les clics au serveur, qui
-- vise lui-même (les boîtes des mobs n'existent vraiment que côté serveur) et tient le mob
-- (voir garrycraft_world.lua).
--   Physgun : clic gauche maintenu sur un mob = le tenir ; relâcher = le lâcher avec l'élan.
--   Gravity Gun : clic droit = attraper / lâcher (portée 6 blocs) ; clic gauche = projeter.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

-- Actions envoyées au serveur
local GRAB_PHYSGUN, RELEASE, GRAVGUN_TOGGLE, PUNT = 1, 2, 3, 4

local lastAttack, lastSecondary = false, nil

local function send(action)
    net.Start("garrycraft_grab")
    net.WriteUInt(action, 3)
    net.SendToServer()
end

hook.Add("Think", "GarryCraft_Grab", function()
    local pose = GC.ClientPose and GC.ClientPose()
    if not pose or not GC.ClientActive or not GC.ClientActive() then return end
    local ply = LocalPlayer()
    local wep = IsValid(ply) and ply:GetActiveWeapon()
    local class = IsValid(wep) and pose.physgun and wep:GetClass() or ""
    local attack = pose.attack
    local pressed, released = attack and not lastAttack, lastAttack and not attack
    local secondaryPressed = lastSecondary ~= nil and pose.secondary > lastSecondary
    lastAttack, lastSecondary = attack, pose.secondary

    if class == "weapon_physgun" then
        if pressed then send(GRAB_PHYSGUN) elseif released then send(RELEASE) end
    elseif class == "weapon_physcannon" then
        if secondaryPressed then send(GRAVGUN_TOGGLE) end
        if pressed then send(PUNT) end
    end
end)

-- Rayon du Physgun jusqu'au mob tenu : courbe comme sur un objet GMod (il part dans la direction
-- visée puis se plie vers le point attrapé), avec la lueur au bout, à la couleur du Physgun.
local beamMat = Material("sprites/physbeama")
local glowMat = Material("sprites/physg_glow1")
if glowMat:IsError() then glowMat = Material("sprites/glow04_noz") end
local SEGMENTS = 24

local function bezier(p0, p1, p2, t)
    local u = 1 - t
    return p0 * (u * u) + p1 * (2 * u * t) + p2 * (t * t)
end

local function muzzle(ply)
    local vm = ply:GetViewModel()
    if IsValid(vm) then
        local id = vm:LookupAttachment("muzzle")
        local att = id and id > 0 and vm:GetAttachment(id)
        if att then return att.Pos end
    end
    -- À défaut : un peu sous et à droite de la caméra, là où est le canon.
    local ang = GC.CameraAngles()
    return GC.CameraPos() + ang:Forward() * 30 + ang:Right() * 8 - ang:Up() * 8
end

hook.Add("DrawPhysgunBeam", "GarryCraft_MobBeam", function(ply, wep, on, target, bone, hitPos)
    -- Seulement pour un mob ou un bloc Minecraft tenu par nous ; sinon, le vrai rayon de GMod.
    -- (Une entité « vide » transmise par le réseau peut valoir le monde : on vérifie la classe.)
    local mob = ply:GetNW2Entity("garrycraft_held")
    if not IsValid(mob) or not GC.CameraPos then return end
    local class = mob:GetClass()
    if class ~= "garrycraft_mob" and class ~= "garrycraft_block" then return end
    local pose = GC.ClientPose and GC.ClientPose()
    local start
    if ply == LocalPlayer() and pose and not pose.firstPerson then
        -- Vue à la troisième personne : l'arme dans les mains du joueur GMod dessiné.
        local att = wep:GetAttachment(1)
        start = att and att.Pos or wep:GetPos()
    else
        start = ply == LocalPlayer() and muzzle(ply) or wep:GetPos()
    end
    local finish = mob:GetPos() + ply:GetNW2Vector("garrycraft_held_offset")
    local dist = start:Distance(finish)
    local aim = ply == LocalPlayer() and GC.CameraAngles():Forward() or ply:GetAimVector()
    local control = start + aim * dist * 0.5

    local c = ply:GetWeaponColor() or Vector(0.3, 0.9, 1)
    local color = Color(c.x * 255, c.y * 255, c.z * 255, 255)
    local scroll = CurTime() * -2

    render.SetMaterial(beamMat)
    render.StartBeam(SEGMENTS + 1)
    for i = 0, SEGMENTS do
        local t = i / SEGMENTS
        render.AddBeam(bezier(start, control, finish, t), 4 + 2 * math.sin(t * math.pi), scroll + t * 3, color)
    end
    render.EndBeam()

    render.SetMaterial(glowMat)
    local pulse = 18 + math.sin(CurTime() * 12) * 3
    render.DrawSprite(finish, pulse, pulse, color)
    render.DrawSprite(start, 10, 10, color)
    return false -- notre rayon remplace celui de GMod (qui irait tout droit)
end)
