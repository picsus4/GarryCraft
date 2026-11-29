-- GarryCraft: the Minecraft terrain, as an invisible physical surface.
-- Created and replaced by the server on every terrain change.

AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Minecraft terrain (GarryCraft)"
ENT.Spawnable = false

if SERVER then
    -- convexes: list of boxes, each given by its 8 corners (world positions).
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
        -- Like an object frozen with the Physgun (MOVETYPE_VPHYSICS, motion disabled) and not a
        -- "motionless" object: GMod vehicle wheels went through the terrain with
        -- MOVETYPE_NONE, while they roll on frozen objects.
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
    -- Invisible: Minecraft is the one drawing the terrain.
end
