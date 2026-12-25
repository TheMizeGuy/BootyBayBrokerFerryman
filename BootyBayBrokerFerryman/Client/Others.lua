local ADDON, ns = ...

-- What other addons change about the maps and clicks that Ferryman shares with them: a stitched
-- world map (the global `OpenMapAPI`), the minimap's mask and the modifier keys. A secret or
-- missing answer counts as none.
local M = {}
ns.Others = M

M.WORLD = 947           -- the world map, Azeroth: a stitched point there names no zone

local Secret = issecretvalue
local function On(v) return not Secret(v) and v == true end
local function Num(v) return not Secret(v) and type(v) == "number" and v == v and v > -math.huge and v < math.huge end
local function Fraction(v) return Num(v) and v >= 0 and v <= 1 end

-- The functions of `OpenMapAPI` take no self. One that is missing or raises answers nothing.
local function Call(name, a, b, c) return OpenMapAPI[name](a, b, c) end
local function Ask(name, a, b, c)
    if type(OpenMapAPI) ~= "table" then return end
    local ok, r1, r2 = pcall(Call, name, a, b, c)
    if ok then return r1, r2 end
end

-- Where `OpenMapAPI` has callbacks, Ferryman's drawings on the world map are renewed when its
-- stitched view comes or goes. Without them that waits for the next map change.
local listening = false
local function Redraw(mod)      -- a fault in one drawing keeps neither the other nor the sender from going on
    local ok, err = pcall(mod.Redraw)
    if not ok then geterrorhandler()(err) end
end
local function Changed(_, stitched)
    if Secret(stitched) or type(stitched) ~= "boolean" then return end
    if ns.MapTrail then Redraw(ns.MapTrail) end
    if ns.MapMarks then Redraw(ns.MapMarks) end
end
local function Listen()
    if type(OpenMapAPI.RegisterCallback) == "function" then
        listening = true
        OpenMapAPI.RegisterCallback("Ferryman", "OpenMap_StitchedChanged", Changed)
    end
end

-- Subscribes at the first look that finds the callbacks, because that addon may load later.
function M.Stitched()
    if not listening and type(OpenMapAPI) == "table" then pcall(Listen) end
    return On((Ask("IsStitched")))
end

-- Where a click on the stitched map lands, as a zone and fractions. Past the edge of the `host` map
-- its own cursor position is no use, because it stops at the border. Nil: take that position after
-- all. False: no zone is there.
function M.Cursor(host)
    if not M.Stitched() then return nil end
    local u, v = Ask("CursorPosition")
    if not (Num(u) and Num(v)) then return nil end
    if host ~= M.WORLD then
        local hx, hy = Ask("MapFromWorld", host, u, v)
        if not (Num(hx) and Num(hy)) or Fraction(hx) and Fraction(hy) then return nil end
    end
    local zone = Ask("MapAt", u, v)
    if not Num(zone) or zone == M.WORLD then return false end
    local mx, my = Ask("MapFromWorld", zone, u, v)
    if Fraction(mx) and Fraction(my) then return zone, mx, my end
    return false
end

-- In fractions of the host map's canvas, so a point beyond its edge lies outside 0 to 1.
function M.Canvas(landmass, x, y)
    local cx, cy = Ask("CanvasFromWorldPos", landmass, x, y)
    if Num(cx) and Num(cy) then return cx, cy end
end

-- With Shift or Control held too, Alt-click is another addon's gesture.
function M.Alt() return On(IsAltKeyDown()) and not On(IsShiftKeyDown()) and not On(IsControlKeyDown()) end

-- The mask another addon gave the minimap. The hook goes in at load, before the addons that reshape
-- the minimap. The client sets its own round mask (`M.ROUND`) at every change of Rotate Minimap,
-- which means that the map is round again.
M.ROUND = "ui-hud-minimap-frame-generic-mask"
local mask = false
if type(Minimap) == "table" and type(Minimap.SetMaskTexture) == "function" then
    hooksecurefunc(Minimap, "SetMaskTexture", function(_, tex)
        if Secret(tex) then return end
        if tex == M.ROUND then
            mask = false
        elseif type(tex) == "string" and tex ~= "" or Num(tex) and tex > 0 then
            mask = tex
        end
    end)
end
-- A mask's path or ID, else whether `GetMinimapShape` says that the minimap is square.
function M.Shape() return mask or ns.Env.MinimapSquare() end
function M.Mask(shape, art)
    if type(shape) == "string" or type(shape) == "number" then return shape end
    return art .. (shape and "TrailMaskSquare.tga" or "TrailMask.tga")
end
-- The client knows some masks as atlas names, which only `SetAtlas` takes.
local CLAMP = "CLAMPTOBLACKADDITIVE"
function M.Apply(tex, shape, art)
    if type(shape) == "string" and type(C_Texture) == "table" then
        local ok, atlas = pcall(C_Texture.GetAtlasInfo, shape)
        if ok and not Secret(atlas) and type(atlas) == "table" then return tex:SetAtlas(shape, false, nil, nil, CLAMP, CLAMP) end
    end
    tex:SetTexture(M.Mask(shape, art), CLAMP, CLAMP)
end
