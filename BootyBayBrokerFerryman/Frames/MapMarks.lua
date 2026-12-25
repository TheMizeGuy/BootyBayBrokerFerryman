local ADDON, ns = ...

-- Another addon's marks on the world map: treasure pins under the client's own and the trip's
-- lines, in one counter-scaled frame, so a zoom costs one call. MapTrail hands this every publish.
local M = {}
ns.MapMarks = M

M.SIZE = 13             -- UI units across a pin
M.PINS = 400            -- pins at most on one map
M.ATLAS = { mark = "VignetteLoot" }

local min, Marks = math.min, ns.Marks
M.pins = 0              -- pins shown: MapTrail sets their scale while it draws (6.4)

local frame, scaled
local holders, pins, hx, hy, made, used = {}, {}, {}, {}, 0, 0
-- wanted: sets are applied and the option is on; heard: the rev of Marks the last publish acted on.
local wanted, heard, drawnRev, dirty, curMap, cw, ch, scale = false, false, false, false, 0, 0, 0, 0
local stitched = false  -- drawn on another addon's stitched map: the marks of the host's landmass, placed by its call

local function Enter(pin)
    GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
    GameTooltip:AddLine(pin.label)
    GameTooltip:Show()
end
local function Leave() GameTooltip:Hide() end

-- A 1 x 1 holder on the canvas stands at the mark. The pin is centred on it but lives in the scaled
-- frame, so a zoom moves it without resizing it.
local function New(k)
    local h = frame:CreateTexture(nil, "BACKGROUND")
    h:SetSize(1, 1)
    local pin = CreateFrame("Frame", nil, scaled)
    pin:SetSize(M.SIZE, M.SIZE)
    pin:SetPoint("CENTER", h, "CENTER", 0, 0)
    pin:SetMouseClickEnabled(false)
    pin:SetMouseMotionEnabled(true)
    pin.owningMap, pin.label = WorldMapFrame, ""
    pin:SetScript("OnEnter", Enter)
    pin:SetScript("OnLeave", Leave)
    local tex = pin:CreateTexture(nil, "ARTWORK")
    tex:SetAllPoints(pin)
    tex:SetAtlas(M.ATLAS.mark)
    pin:Hide()
    holders[k], pins[k], hx[k], hy[k], made = h, pin, false, false, k
end

local function Lay(k)
    for i = used + 1, k do pins[i]:Show() end
    for i = k + 1, used do pins[i]:Hide() end
    used, M.pins = k, k
end

function M.Scale(s)
    if not frame or not s or s <= 0 or s == scale then return 0 end
    scale = s
    scaled:SetScale(1 / s)
    return 1
end

local function Draw()
    curMap, drawnRev, dirty, stitched = WorldMapFrame:GetMapID(), Marks.rev, false, ns.Others.Stitched()
    -- Read at each drawing: another addon may insert frame levels below the dig sites' later.
    ns.MapLoop.Level(frame)
    scaled:SetFrameLevel(frame:GetFrameLevel() - 1)
    local list = stitched and Marks.Land((ns.Env.MapRect(curMap))) or not stitched and Marks.OnMap(curMap)
    if not list then return Lay(0) end
    local canvas = WorldMapFrame:GetCanvas()
    cw, ch = canvas:GetWidth(), canvas:GetHeight()
    M.Scale(WorldMapFrame:GetCanvasScale())
    local k = 0
    for i = 1, list.n do
        local set = list[i]
        local x, y, top, left, label = set.x, set.y, set.top, set.left, set.label
        local sx, sy = cw / (left - set.right), ch / (top - set.bottom)
        for j = 1, set.n do
            local cx, cy = (left - y[j]) * sx, (x[j] - top) * sy
            if stitched then
                cx, cy = ns.Others.Canvas(set.land, x[j], y[j])
                cx, cy = cx and cx * cw, cy and -cy * ch
            end
            if k >= M.PINS then break end
            if cx then k = k + 1 end
            if cx and k > made then New(k) end
            if cx and (cx ~= hx[k] or cy ~= hy[k]) then
                holders[k]:SetPoint("CENTER", frame, "TOPLEFT", cx, cy)
                hx[k], hy[k] = cx, cy
            end
            if cx then pins[k].label = label end
        end
    end
    Lay(k)
end

local function Clear()
    Lay(0)
    drawnRev, curMap = false, 0
end

-- Whether the drawing is out of date.
local function Moved()
    local canvas = WorldMapFrame:GetCanvas()
    return dirty or curMap ~= WorldMapFrame:GetMapID() or cw ~= canvas:GetWidth() or ch ~= canvas:GetHeight()
        or stitched ~= ns.Others.Stitched()
end
local function Refresh()
    if wanted and (drawnRev ~= Marks.rev or Moved()) then Draw() end
end
local function Resized()
    if wanted and curMap == WorldMapFrame:GetMapID() then Refresh() end
end
-- While MapTrail draws, its zoom callback scales these pins, within the calls it allows a frame.
local function OnScale(self)
    if not wanted or used == 0 then return end
    local trail = ns.MapTrail
    if trail and trail.wanted then return end
    M.Scale(self:GetMap():GetCanvasScale())
end

local function Create()
    local canvas = WorldMapFrame:GetCanvas()
    frame = CreateFrame("Frame", "FerrymanMapMarks", canvas)
    frame:SetAllPoints(canvas)
    -- The dig sites' level is the lowest of the client's pins, so all of them draw over a mark. A
    -- new frame stands one level over its parent, so the pins' parent goes one under.
    local level = WorldMapFrame:GetPinFrameLevelsManager():GetValidFrameLevel("PIN_FRAME_LEVEL_DIG_SITE")
    frame:SetFrameLevel(level)
    scaled = CreateFrame("Frame", nil, frame)
    scaled:SetFrameLevel(level - 1)
    scaled:SetAllPoints(frame)
    local provider = CreateFromMixins(MapCanvasDataProviderMixin)
    provider.RefreshAllData, provider.OnMapChanged, provider.OnCanvasSizeChanged = Refresh, Refresh, Resized
    provider.RemoveAllData, provider.OnCanvasScaleChanged = Clear, OnScale
    WorldMapFrame:AddDataProvider(provider)
end

function M.Redraw()
    if not (frame and wanted) then return end
    if WorldMapFrame:IsShown() then Draw() else dirty = true end
end

function M.OnChange(snap, what)
    -- The minimap's marks first; a fault there never keeps the world map's from drawing.
    local ok, err = pcall(ns.MiniMarks.OnChange, snap, what)
    if not ok then geterrorhandler()(err) end
    local want = Marks.held > 0 and snap.options.marks and true or false
    if want == wanted and (Marks.rev == heard or not want) then return end
    heard = Marks.rev
    if want and not frame then Create() end
    if not frame then return end
    wanted = want
    if not want then
        Clear()
        return frame:Hide()
    end
    frame:Show()
    if WorldMapFrame:IsShown() then Draw() else dirty = true end
end
