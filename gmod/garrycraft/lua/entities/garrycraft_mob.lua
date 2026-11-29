-- GarryCraft : un mob Minecraft dans GMod. Boîte invisible à sa place exacte (mise à jour 20 fois
-- par seconde depuis mobs.txt) : les objets rebondissent dessus, les véhicules le percutent, et
-- c'est un NextBot, donc les PNJ de GMod peuvent le viser et le combattre.

AddCSLuaFile()

ENT.Base = "base_nextbot"
ENT.Type = "nextbot"
ENT.Spawnable = false
ENT.AdminOnly = true
ENT.PrintName = "Mob Minecraft"

function ENT:SetupDataTables()
    self:NetworkVar("Int", 0, "McId")
    self:NetworkVar("String", 0, "McType")
end

function ENT:Initialize()
    if CLIENT then return end
    self:SetModel("models/hunter/blocks/cube025x025x025.mdl")
    self:SetNoDraw(true)
    self:DrawShadow(false)
    -- Les PNJ de Half-Life 2 ne « remarquent » que les joueurs, les PNJ et les entités marquées
    -- FL_OBJECT : sans ce drapeau, ils ignoreraient les mobs Minecraft.
    self:AddFlags(FL_OBJECT)
    self:SetHealth(1000000)
    self:SetMaxHealth(1000000)
    if self.loco then
        self.loco:SetGravity(0)
        self.loco:SetStepHeight(0)
    end
end

-- Taille en unités Source (largeur et hauteur du mob en blocs).
function ENT:SetBox(width, height)
    local s = GarryCraft.SCALE
    local r = math.max(width * s / 2, 4)
    local h = math.max(height * s, 8)
    -- Une seule fois : recréer l'objet physique d'un mob pendant que des objets le touchent
    -- pouvait faire planter le moteur physique (un mob qui grandit garde sa première taille).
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

-- Pas d'intelligence : c'est Minecraft qui fait bouger le mob.
function ENT:RunBehaviour()
    while true do coroutine.wait(1) end
end

function ENT:OnInjured(dmg)
    if GarryCraft.MobInjured then GarryCraft.MobInjured(self, dmg) end
    dmg:SetDamage(0) -- c'est Minecraft qui décide de sa mort
end

function ENT:OnKilled(dmg) end

function ENT:Draw() end
