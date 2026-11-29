-- GarryCraft: a Minecraft mob in GMod. Invisible box at its exact position (updated 20 times
-- per second from mobs.txt): objects bounce off it, vehicles hit it, and
-- it is a NextBot, so GMod NPCs can target it and fight it.

AddCSLuaFile()

ENT.Base = "base_nextbot"
ENT.Type = "nextbot"
ENT.Spawnable = false
ENT.AdminOnly = true
ENT.PrintName = "Minecraft Mob"

function ENT:SetupDataTables()
    self:NetworkVar("Int", 0, "McId")
    self:NetworkVar("String", 0, "McType")
end

function ENT:Initialize()
    if CLIENT then return end
    self:SetModel("models/hunter/blocks/cube025x025x025.mdl")
    self:SetNoDraw(true)
    self:DrawShadow(false)
    -- Half-Life 2 NPCs only "notice" players, NPCs and entities flagged
    -- FL_OBJECT: without this flag, they would ignore Minecraft mobs.
    self:AddFlags(FL_OBJECT)
    self:SetHealth(1000000)
    self:SetMaxHealth(1000000)
    if self.loco then
        self.loco:SetGravity(0)
        self.loco:SetStepHeight(0)
    end
end

-- Size in Source units (mob width and height in blocks).
function ENT:SetBox(width, height)
    local s = GarryCraft.SCALE
    local r = math.max(width * s / 2, 4)
    local h = math.max(height * s, 8)
    -- Only once: recreating a mob's physics object while objects are touching it
    -- could crash the physics engine (a growing mob keeps its first size).
    if self.boxR then return end
    self.boxR, self.boxH = r, h
    self:SetCollisionBounds(Vector(-r, -r, 0), Vector(r, r, h))
    self:SetSolid(SOLID_BBOX)
    self:PhysicsInitShadow(false, false)
    local phys = self:GetPhysicsObject()
    if IsValid(phys) then phys:EnableGravity(false) end
end

function ENT:MoveTo(pos)
    self:SetPos(pos)
    local phys = self:GetPhysicsObject()
    if IsValid(phys) then phys:UpdateShadow(pos, angle_zero, FrameTime()) end
end

-- No AI: Minecraft is the one moving the mob.
function ENT:RunBehaviour()
    while true do coroutine.wait(1) end
end

function ENT:OnInjured(dmg)
    if GarryCraft.MobInjured then GarryCraft.MobInjured(self, dmg) end
    dmg:SetDamage(0) -- Minecraft decides when it dies
end

function ENT:OnKilled(dmg) end

function ENT:Draw() end
