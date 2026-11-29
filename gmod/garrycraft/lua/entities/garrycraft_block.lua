-- GarryCraft: a Minecraft block detached from the world (with the Physgun or the Gravity Gun). It is a real
-- GMod physics cube, the size of a block, drawn with the texture of the original block (copied
-- by the Minecraft mod into data/garrycraft/blocks/). At rest, it becomes a Minecraft block again
-- (garrycraft_world.lua).

AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Minecraft block"
ENT.Spawnable = false

local HALF = 20 -- half a block: 40 Source units per block
local MINS, MAXS = Vector(-HALF, -HALF, -HALF), Vector(HALF, HALF, HALF)

function ENT:SetupDataTables()
    self:NetworkVar("String", 0, "BlockName")
end

function ENT:Initialize()
    self:SetModel("models/hunter/blocks/cube075x075x075.mdl")
    if SERVER then
        self:PhysicsInitBox(MINS, MAXS)
        self:SetMoveType(MOVETYPE_VPHYSICS)
        self:SetSolid(SOLID_VPHYSICS)
        local phys = self:GetPhysicsObject()
        if IsValid(phys) then
            phys:SetMass(40)
            phys:Wake()
        end
        self:DrawShadow(false)
    end
    self:SetCollisionBounds(MINS, MAXS)
    if CLIENT then self:SetRenderBounds(MINS, MAXS) end
end

-- The block name follows the entity in the duplicator (saved builds).
function ENT:OnEntityCopyTableFinish(data)
    data.BlockName = self:GetBlockName()
end

if CLIENT then
    -- Textures copied by the mod: name_side, name_top, name_bottom (without "smooth": sharp pixels,
    -- "nocull": faces are visible whatever the winding of their corners).
    local materials = {}
    local function texture(file)
        local m = materials[file]
        if m == nil then
            m = Material("../data/garrycraft/blocks/" .. file .. ".png", "alphatest nocull")
            if m:IsError() then m = false end
            materials[file] = m
        end
        return m or nil
    end

    local function faceMaterial(name, part)
        return texture(name .. "_" .. part) or texture(name .. "_side") or texture(name)
            or texture("stone_side") or texture("stone")
    end

    -- Grass and leaf color (Minecraft tints these gray textures depending on the biome;
    -- here, the plains tint).
    local GRASS = Vector(0.57, 0.74, 0.35)
    local function tint(name, part)
        if name:find("leaves", 1, true) then return GRASS end
        if part == "top" and (name == "grass_block" or name == "fern" or name == "short_grass") then return GRASS end
        return nil
    end

    -- Cube faces in local coordinates: 4 corners (top-left, top-right, bottom-right,
    -- bottom-left), so that the side image is upright (top of the texture at the top).
    local H = HALF
    local FACES = {
        { "side", { Vector(H, -H, H), Vector(H, H, H), Vector(H, H, -H), Vector(H, -H, -H) } },
        { "side", { Vector(-H, H, H), Vector(-H, -H, H), Vector(-H, -H, -H), Vector(-H, H, -H) } },
        { "side", { Vector(H, H, H), Vector(-H, H, H), Vector(-H, H, -H), Vector(H, H, -H) } },
        { "side", { Vector(-H, -H, H), Vector(H, -H, H), Vector(H, -H, -H), Vector(-H, -H, -H) } },
        { "top", { Vector(-H, H, H), Vector(H, H, H), Vector(H, -H, H), Vector(-H, -H, H) } },
        { "bottom", { Vector(-H, -H, -H), Vector(H, -H, -H), Vector(H, H, -H), Vector(-H, H, -H) } },
    }
    local UV = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }

    function ENT:Draw()
        local name = self:GetBlockName() ~= "" and self:GetBlockName() or "stone"
        -- Same light as the blocks around (day, night, torches).
        local light = 1
        if GarryCraft and GarryCraft.LightColorAt then
            local c = GarryCraft.LightColorAt(self:GetPos())
            if c then light = math.max(c.x, c.y, c.z) ^ (1 / 2.2) end
        end
        local m = self:GetWorldTransformMatrix()
        for _, face in ipairs(FACES) do
            local part, corners = face[1], face[2]
            local mat = faceMaterial(name, part)
            if mat then
                local t = tint(name, part)
                if t then
                    render.SetColorModulation(t.x * light, t.y * light, t.z * light)
                else
                    render.SetColorModulation(light, light, light)
                end
                render.SetMaterial(mat)
                mesh.Begin(MATERIAL_QUADS, 1)
                for i = 1, 4 do
                    mesh.Position(m * corners[i])
                    mesh.TexCoord(0, UV[i][1], UV[i][2])
                    mesh.Color(255, 255, 255, 255)
                    mesh.AdvanceVertex()
                end
                mesh.End()
            end
        end
        render.SetColorModulation(1, 1, 1)
    end
end
