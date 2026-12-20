local ADDON, ns = ...

-- What other addons beside Ferryman change of the maps and the gestures Ferryman shares with them (INTERFACES 5.1,
-- 11.4): another addon's stitched world map (the global OpenMapAPI, its calls feature-tested and guarded, a secret or
-- missing answer no answer), the mask another addon last gave the minimap, and Alt-click as Ferryman's own gesture.
local M = {}
ns.Others = M

M.WORLD = 947           -- the world map, Azeroth: a stitched point there names no zone

local Secret = issecretvalue or function() return false end
local function On(v) return not Secret(v) and v == true end
local function Num(v) return not Secret(v) and type(v) == "number" and v == v and v > -math.huge and v < math.huge end
local function Fraction(v) return Num(v) and v >= 0 and v <= 1 end

-- One call of the stitched map's, called with a dot; one it lacks, or that raises, answers nothing.
local function Call(name, a, b, c) return OpenMapAPI[name](a, b, c) end
local function Ask(name, a, b, c)
    if type(OpenMapAPI) ~= "table" then return end
    local ok, r1, r2 = pcall(Call, name, a, b, c)
    if ok then return r1, r2 end
end

-- The stitched map's own word that its view came or went (its registry, where it has one): the trip, the side trail,
-- the loop and the marks drawn again once; a secret or no boolean is no word. Without one, at the next map change.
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

-- Whether another addon shows its stitched world map now; the first look to find its registry asks for its word.
function M.Stitched()
    if not listening and type(OpenMapAPI) == "table" then pcall(Listen) end
    return On((Ask("IsStitched")))
end

-- Where a click under the stitched map lands: nil while it is not stitched, or the stitched map cannot say where the
-- cursor stands, or the point lies on the host map or cannot be placed there (the host's own position stands); the
-- zone and its fractions when the point lies past the host or the host is the world map; false where no zone takes it.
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

-- A point of a landmass on the stitched canvas, as fractions of the host's canvas (past 0 to 1 off the host), or nil.
function M.Canvas(landmass, x, y)
    local cx, cy = Ask("CanvasFromWorldPos", landmass, x, y)
    if Num(cx) and Num(cy) then return cx, cy end
end

-- Alt-click is Ferryman's with no other modifier: with Shift or Control it is another addon's gesture.
function M.Alt() return On(IsAltKeyDown()) and not On(IsShiftKeyDown()) and not On(IsControlKeyDown()) end

-- The minimap's mask as another addon or the client last set it after Ferryman loaded; Ferryman's folder loads
-- before the addons that reshape the minimap. The client's own round mask, which it sets by its atlas name at every
-- change of Rotate Minimap (UI/Blizzard_Minimap/Camelot/Minimap.lua:11), reads as no mask: the map is round again.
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
-- The minimap's shape: the mask seen set (drawn to its square's corners), else whether the shape convention says
-- square.
function M.Shape() return mask or ns.Env.MinimapSquare() end
-- The mask of Ferryman's minimap frames for a shape Shape gave: the minimap's own, else Ferryman's round or square art.
function M.Mask(shape, art)
    if type(shape) == "string" or type(shape) == "number" then return shape end
    return art .. (shape and "TrailMaskSquare.tga" or "TrailMask.tga")
end
-- Puts that mask on a minimap frame's mask texture, clamped to black: a name the client knows as an atlas by its atlas,
-- anything else as a file.
local CLAMP = "CLAMPTOBLACKADDITIVE"
function M.Apply(tex, shape, art)
    if type(shape) == "string" and type(C_Texture) == "table" then
        local ok, atlas = pcall(C_Texture.GetAtlasInfo, shape)
        if ok and not Secret(atlas) and type(atlas) == "table" then return tex:SetAtlas(shape, false, nil, nil, CLAMP, CLAMP) end
    end
    tex:SetTexture(M.Mask(shape, art), CLAMP, CLAMP)
end
