-- GarryCraft, Garry's Mod client side.
-- Step 8: GMod objects are lit by Minecraft's light (day, night, caves,
-- torches). Minecraft writes the light of each block around the player into
-- garrysmod/data/garrycraft/light.txt; each object takes the light of the block it is in.

if not GarryCraft then include("autorun/garrycraft_shared.lua") end
local GC = GarryCraft

local LIGHT_FILE = "garrycraft/light.txt"
local STALE_AFTER = 1.5 -- seconds without new light: GMod goes back to its own lighting
local cvLight = CreateClientConVar("garrycraft_lumiere", "1", false, false,
    "Lights GMod objects with Minecraft's light (day/night, torches)")

local grid          -- last light grid read
local lastSeq = -1
local lastFresh = 0
local nextRead = 0
local announced = false

local function log(msg)
    msg = "[client] " .. msg
    print("[GarryCraft] " .. msg)
    file.Append("garrycraft/journal.txt", os.date("%H:%M:%S ") .. msg .. "\n")
end

local function readGrid()
    local s = GC.ReadData(LIGHT_FILE)
    if not s then return end
    local nl = string.find(s, "\n", 1, true)
    if not nl then return end
    local h = string.Explode(" ", string.sub(s, 1, nl - 1))
    if h[1] ~= "GL1" or #h ~= 12 then return end
    local n = {}
    for i = 2, 12 do
        n[i] = tonumber(h[i])
        if not n[i] then return end
    end
    if n[2] == lastSeq then return end
    local g = { ox = n[3], oy = n[4], oz = n[5], minX = n[6], minY = n[7], minZ = n[8],
        sx = n[9], sy = n[10], sz = n[11], day = n[12] / 1000 }
    g.data = string.sub(s, nl + 1, nl + g.sx * g.sy * g.sz * 2)
    if #g.data ~= g.sx * g.sy * g.sz * 2 then return end
    lastSeq, lastFresh, grid = n[2], RealTime(), g
    if not announced then
        announced = true
        log(string.format("Minecraft light received (day = %d %%)", math.floor(g.day * 100 + 0.5)))
    end
end

local function enabled()
    return cvLight:GetBool() and grid ~= nil and RealTime() - lastFresh < STALE_AFTER
        and GC.Base() ~= nil
end

local HEXV = {}
for i = 0, 15 do HEXV[string.byte(string.format("%x", i))] = i end

-- Sky and block light (0 to 15) of the Minecraft block containing this Source point.
local function cellLight(base, p)
    local g, s = grid, GC.SCALE
    local x = math.floor(g.ox + (p.x - base.x) / s) - g.minX
    local y = math.floor(g.oy + (p.z - base.z) / s) - g.minY
    local z = math.floor(g.oz - (p.y - base.y) / s) - g.minZ
    if x < 0 or y < 0 or z < 0 or x >= g.sx or y >= g.sy or z >= g.sz then return nil end
    local i = ((y * g.sz + z) * g.sx + x) * 2 + 1
    return HEXV[string.byte(g.data, i)] or 0, HEXV[string.byte(g.data, i + 1)] or 0
end

-- Minecraft brightness curve, with the default brightness setting (50%):
-- value shown on screen, from 0 to 1.
local function curve(level)
    local f = math.Clamp(level, 0, 15) / 15
    local v = f / (4 - 3 * f)
    local bright = 1 - (1 - v) ^ 4
    return 0.04 + 0.96 * (v + (bright - v) * 0.5)
end

-- Source expects a linear intensity, not a screen value: we convert.
local function linear(v)
    return v ^ 2.2
end

local NIGHT, DAY, TORCH = Vector(0.75, 0.82, 1.0), Vector(1, 1, 1), Vector(1.0, 0.86, 0.68)
local SUNSET = Vector(1.0, 0.78, 0.56)

-- Smoothed light: weighted average of the 8 cells around the point (like Minecraft's smooth
-- lighting), not counting full cells (light 0 inside solid blocks). No more sudden
-- jump when an object moves from one cell to the next.
local function levelsAt(base, p)
    local g, s = grid, GC.SCALE
    local fx = g.ox + (p.x - base.x) / s - g.minX - 0.5
    local fy = g.oy + (p.z - base.z) / s - g.minY - 0.5
    local fz = g.oz - (p.y - base.y) / s - g.minZ - 0.5
    local x0, y0, z0 = math.floor(fx), math.floor(fy), math.floor(fz)
    local tx, ty, tz = fx - x0, fy - y0, fz - z0
    local sumS, sumB, wsum = 0, 0, 0
    local nearest
    for dx = 0, 1 do
        for dy = 0, 1 do
            for dz = 0, 1 do
                local x, y, z = x0 + dx, y0 + dy, z0 + dz
                if x >= 0 and y >= 0 and z >= 0 and x < g.sx and y < g.sy and z < g.sz then
                    local i = ((y * g.sz + z) * g.sx + x) * 2 + 1
                    local sky = HEXV[string.byte(g.data, i)] or 0
                    local blk = HEXV[string.byte(g.data, i + 1)] or 0
                    local w = (dx == 1 and tx or 1 - tx) * (dy == 1 and ty or 1 - ty) * (dz == 1 and tz or 1 - tz)
                    if sky > 0 or blk > 0 then
                        sumS, sumB, wsum = sumS + sky * w, sumB + blk * w, wsum + w
                    end
                    nearest = nearest or { sky, blk }
                end
            end
        end
    end
    if wsum > 0.02 then return sumS / wsum, sumB / wsum end
    if nearest then return nearest[1], nearest[2] end
    return nil
end

-- Color of a light (sky and block levels) by time of day: bluish night, white day,
-- orange sunrise and sunset; warm torches that flicker very slightly.
local function colorFrom(sky, blk, flicker)
    local day = grid.day
    local vs = curve(sky - (1 - day) * 11)
    local vb = curve(blk) * (flicker or 1)
    local tint = LerpVector(day, NIGHT, DAY)
    local warm = math.Clamp(1 - math.abs(day - 0.45) / 0.3, 0, 1)
    if warm > 0 then tint = LerpVector(warm * 0.6, tint, SUNSET) end
    return Vector(linear(math.max(vs * tint.x, vb * TORCH.x)),
        linear(math.max(vs * tint.y, vb * TORCH.y)),
        linear(math.max(vs * tint.z, vb * TORCH.z)))
end

local function lightColor(pos)
    local base = GC.Base()
    local sky, blk = levelsAt(base, pos)
    local sky2, blk2 = levelsAt(base, pos + Vector(0, 0, GC.SCALE * 0.5))
    if not sky then
        if not sky2 then return nil end
        sky, blk = sky2, blk2
    elseif sky2 then
        sky, blk = math.max(sky, sky2), math.max(blk, blk2)
    end
    return colorFrom(sky, blk)
end

-- Per-face lighting (Source ambient cube: +X, -X, +Y, -Y, +Z, -Z): each face takes the
-- light from the side it faces. An object near a torch is lit on that side and
-- dark on the other; the bottom is darker than the top.
local BOX_DIRS = { Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0), Vector(0, 0, 1), Vector(0, 0, -1) }
local FACE_GAIN = { 0.85, 0.85, 0.85, 0.85, 1.0, 0.55 }
local function lightBox(pos, radius)
    local center = lightColor(pos)
    if not center then return nil end
    local base = GC.Base()
    local reach = math.max(radius or 0, GC.SCALE * 0.6)
    local flicker = 1 + 0.04 * math.sin(RealTime() * 9 + pos.x * 0.05 + pos.y * 0.07)
    local box = {}
    for i, d in ipairs(BOX_DIRS) do
        local sky, blk = levelsAt(base, pos + d * reach)
        local c = sky and colorFrom(sky, blk, flicker) or center
        -- Half from the face, half from the center: soft contrast, never a black face in the sun.
        local g = FACE_GAIN[i]
        box[i] = Vector((c.x * 0.6 + center.x * 0.4) * g, (c.y * 0.6 + center.y * 0.4) * g,
            (c.z * 0.6 + center.z * 0.4) * g)
    end
    return box, center
end

function GC.LightColorAt(pos)
    if not enabled() then return nil end
    return lightColor(pos)
end

-- "Box" lighting of a model: lighter on top, darker underneath, like blocks.
local function applyLight(c)
    render.SuppressEngineLighting(true)
    render.SetModelLighting(BOX_TOP, c.x, c.y, c.z)
    render.SetModelLighting(BOX_BOTTOM, c.x * 0.4, c.y * 0.4, c.z * 0.4)
    local side = 0.75
    for _, dir in ipairs({ BOX_FRONT, BOX_BACK, BOX_LEFT, BOX_RIGHT }) do
        render.SetModelLighting(dir, c.x * side, c.y * side, c.z * side)
    end
end

local function applyBox(box)
    render.SuppressEngineLighting(true)
    for i = 1, 6 do
        local c = box[i]
        render.SetModelLighting(i - 1, c.x, c.y, c.z)
    end
end

-- For the other scripts (third-person character): applies Minecraft's light
-- at the given point; returns true if render.SuppressEngineLighting(false) must be called afterwards.
function GC.ApplyMinecraftLight(pos)
    local box = enabled() and lightBox(pos, GC.SCALE * 0.5)
    if not box then return false end
    applyBox(box)
    return true
end

-- Smooth transition (about a quarter of a second) when the light changes.
local function smoothed(ent, target)
    local cur = ent.GarryCraftLightBox
    if not cur then
        cur = {}
        for i = 1, 6 do cur[i] = Vector(target[i]) end
        ent.GarryCraftLightBox = cur
        return cur
    end
    local k = math.min(1, FrameTime() * 8)
    for i = 1, 6 do
        local c, t = cur[i], target[i]
        c.x = c.x + (t.x - c.x) * k
        c.y = c.y + (t.y - c.y) * k
        c.z = c.z + (t.z - c.z) * k
    end
    return cur
end

-- Minecraft cracks (destroy_stage_0 to 9, copied by the mod into data/garrycraft) on the
-- objects being broken with a pickaxe, as on a block.
local crackMats = {}
local function crackMaterial(stage)
    local m = crackMats[stage]
    if m == nil then
        m = Material("../data/garrycraft/destroy_stage_" .. stage .. ".png", "alphatest mips noclamp")
        if m:IsError() then
            m = false
        else
            local mx = Matrix()
            mx:Scale(Vector(4, 4, 1)) -- finer cracks on the model texture
            m:SetMatrix("$basetexturetransform", mx)
        end
        crackMats[stage] = m
    end
    return m or nil
end

local function drawCracks(ent, mined, light, flags)
    local mat = crackMaterial(math.Clamp(math.floor(mined * 10), 0, 9))
    if not mat then return end
    local v = light and math.max(light.x, light.y, light.z) or 1
    render.MaterialOverride(mat)
    render.SetColorModulation(v, v, v)
    ent:DrawModel(flags)
    render.SetColorModulation(1, 1, 1)
    render.MaterialOverride(nil)
end

local function litDraw(self, flags)
    local box, c
    if enabled() then
        local radius = self:BoundingRadius() * 0.5
        box, c = lightBox(self:WorldSpaceCenter(), radius)
    end
    if not self.GarryCraftLogged then
        self.GarryCraftLogged = true
        log(string.format("Light of %s (%s): %s", self:GetModel() or "?", self:GetClass(),
            c and string.format("%.2f %.2f %.2f", c.x, c.y, c.z) or "none (out of range or disabled)"))
    end
    if box then applyBox(smoothed(self, box)) end
    local old = self.GarryCraftOldOverride
    if old then
        old(self, flags)
    elseif self.Draw then
        self:Draw(flags) -- scripted entity: its own drawing (lamps, thrusters...)
    else
        self:DrawModel(flags)
    end
    if c then render.SuppressEngineLighting(false) end
    local mined = self:GetNW2Float("garrycraft_mined", 0)
    if mined > 0 then drawCracks(self, mined, c, flags) end
end

local SKIP = { garrycraft_terrain = true, viewmodel = true, gmod_hands = true,
    physgun_beam = true, worldspawn = true, garrycraft_mob = true }

-- Hooks the lighting onto an object, and hooks it again if someone replaced it in the meantime:
-- the GMod spawn effect takes over the object's drawing during the animation, then
-- resets it, erasing ours.
local baseTranslucent
local function customTranslucent(ent)
    if ent.RenderGroup == RENDERGROUP_TRANSLUCENT or ent.RenderGroup == RENDERGROUP_BOTH then return true end
    local fn = ent.DrawTranslucent
    if not fn then return false end
    if not baseTranslucent then
        baseTranslucent = {}
        for _, name in ipairs({ "base_anim", "base_gmodentity", "base_entity", "base_ai", "base_nextbot" }) do
            local b = scripted_ents.GetStored(name)
            if b and b.t and b.t.DrawTranslucent then baseTranslucent[b.t.DrawTranslucent] = true end
        end
    end
    return not baseTranslucent[fn]
end

local function adopt(ent)
    if ent.RenderOverride == litDraw or ent == LocalPlayer() then return end
    local class = ent:GetClass()
    if SKIP[class] or string.sub(class, 1, 7) == "class C" then return end -- effects, particles...
    local model = ent:GetModel()
    if not model or model == "" or string.sub(model, 1, 1) == "*" then return end
    -- Entities that draw themselves as translucent (portals, force fields, screens...):
    -- our drawing only calls Draw, their DrawTranslucent was never called anymore (invisible
    -- portals). We leave them alone.
    if customTranslucent(ent) then return end
    ent.GarryCraftOldOverride = ent.RenderOverride
    ent.RenderOverride = litDraw
    if not ent.GarryCraftAdopted then
        ent.GarryCraftAdopted = true
        log(string.format("Minecraft lighting hooked onto %s (%s)", model, class))
    end
end

local nextScan = 0
local scanLogged, scanError = false, false
hook.Add("Think", "GarryCraft_Light", function()
    local now = RealTime()
    if now > nextRead then
        nextRead = now + 0.2
        readGrid()
    end
    if now > nextScan then
        nextScan = now + 0.25
        local ok, err = pcall(function()
            local count = 0
            for _, ent in ipairs(ents.GetAll()) do
                if IsValid(ent) then
                    adopt(ent)
                    count = count + 1
                end
            end
            if not scanLogged then
                scanLogged = true
                log("Searching for objects to light: " .. count .. " entities seen")
            end
        end)
        if not ok and not scanError then
            scanError = true
            log("Error while lighting objects: " .. tostring(err))
        end
    end
end)

-- The weapon in hand and the hands: light of the block the camera is in.
local function viewLight()
    if not enabled() then return false end
    local box = lightBox(EyePos(), GC.SCALE * 0.4)
    if not box then return false end
    applyBox(box)
    return true
end

local vmLit, handsLit = false, false
hook.Add("PreDrawViewModel", "GarryCraft_Light", function() vmLit = viewLight() end)
hook.Add("PostDrawViewModel", "GarryCraft_Light", function()
    if vmLit then render.SuppressEngineLighting(false) vmLit = false end
end)
hook.Add("PreDrawPlayerHands", "GarryCraft_Light", function() handsLit = viewLight() end)
hook.Add("PostDrawPlayerHands", "GarryCraft_Light", function()
    if handsLit then render.SuppressEngineLighting(false) handsLit = false end
end)

-- Reflections of shiny objects (machines, metal, glass): they reflect the GMod map sky,
-- always in broad daylight and invisible here, and do not follow the lighting. We turn them off.
RunConsoleCommand("mat_specular", "0")
timer.Simple(5, function()
    local cv = GetConVar("mat_specular")
    if cv and cv:GetInt() ~= 0 then
        log("mat_specular could not be set to 0: shiny objects will stay bright at night")
    end
end)
