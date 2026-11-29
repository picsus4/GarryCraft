-- GarryCraft : le terrain Minecraft, sous forme de surface physique invisible.
-- Créé et remplacé par le serveur à chaque changement de terrain.

AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Terrain Minecraft (GarryCraft)"
ENT.Spawnable = false

if SERVER then
    -- convexes : liste de boîtes, chacune donnée par ses 8 coins (positions monde).
    function ENT:BuildCollision(convexes)
        local origin = self:GetPos()
        local localConvexes = {}
        for i, corners in ipairs(convexes) do
            local c = {}
            for j, p in ipairs(corners) do c[j] = p - origin end
            localConvexes[i] = c
        end
        self:PhysicsInitMultiConvex(localConvexes)
        self:SetSolid(SOLID_VPHYSICS)
        -- Comme un objet gelé au Physgun (MOVETYPE_VPHYSICS, mouvement coupé) et non un objet
        -- « sans mouvement » : les roues des véhicules de GMod traversaient le terrain en
        -- MOVETYPE_NONE, alors qu'elles roulent sur les objets gelés.
        self:SetMoveType(MOVETYPE_VPHYSICS)
        self:EnableCustomCollisions(true)
        local phys = self:GetPhysicsObject()
        if IsValid(phys) then
            phys:EnableMotion(false)
            phys:Sleep()
            return true
        end
        return false
    end
end

function ENT:Draw()
    -- Invisible : c'est Minecraft qui dessine le terrain.
end
