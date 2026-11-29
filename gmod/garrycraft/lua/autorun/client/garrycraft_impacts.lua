-- GarryCraft, Garry's Mod client side.
-- GMod bullet impacts on Minecraft blocks: a bullet hole (GMod decal)
-- stuck on the face that was hit. It disappears after 30 seconds, or as soon as the block is broken.
-- Block particles are made by Minecraft itself (EventLink.java).

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local MAX_HOLES, LIFETIME = 120, 30
local holes = {}
local mats = {}
for i = 1, 5 do
    local m = Material("decals/concrete/shot" .. i)
    if not m:IsError() then mats[#mats + 1] = m end
end

net.Receive("garrycraft_holes", function()
    local n = net.ReadUInt(6)
    local now = RealTime()
    for _ = 1, n do
        local pos, normal = net.ReadVector(), net.ReadNormal()
        if #holes >= MAX_HOLES then table.remove(holes, 1) end
        holes[#holes + 1] = { pos = pos + normal * 0.3, normal = normal, born = now,
            mat = mats[math.random(math.max(#mats, 1))], rot = math.random(0, 359),
            size = math.Rand(4, 6) }
    end
end)

-- Was the block under the impact broken? (checked twice per second)
local nextCheck = 0
local function prune()
    local now = RealTime()
    if now < nextCheck then return end
    nextCheck = now + 0.5
    local t, base = GC.ClientTerrain, GC.Base()
    for i = #holes, 1, -1 do
        local h = holes[i]
        local gone = now - h.born > LIFETIME
        if not gone and t and base then
            -- Right behind the face that was hit, there must always be a solid block.
            -- (Far from you, outside the known zone, the impact also disappears: no matter.)
            local c = GC.TerrainCode(t, base, h.pos - h.normal * 4)
            gone = c ~= 49 and c ~= 53
        end
        if gone then table.remove(holes, i) end
    end
end

hook.Add("PostDrawTranslucentRenderables", "GarryCraft_Holes", function(depth, skybox, skybox3d)
    if depth or skybox or skybox3d or #holes == 0 or #mats == 0 then return end
    prune()
    local now = RealTime()
    for _, h in ipairs(holes) do
        local fade = math.Clamp((LIFETIME - (now - h.born)) / 3, 0, 1) -- fades out over 3 seconds
        render.SetMaterial(h.mat)
        render.DrawQuadEasy(h.pos, h.normal, h.size, h.size, Color(255, 255, 255, 255 * fade), h.rot)
    end
end)
