local ADDON, ns = ...

-- The minimap button: LibDBIcon's, through another addon's copies of LibDataBroker and LibDBIcon when both are loaded
-- by the login (Ferryman ships neither), else Ferryman's own on the minimap's ring, made as the family's are. Nothing
-- of it runs at rest: a drag arms its one per-frame script, and a publish moves it only once, after the world's entry.
local M = {}
ns.MinimapButton = M

M.NAME = "FerrymanMinimapButton"
M.ICON = "Interface\\AddOns\\" .. ADDON .. "\\Art\\MinimapIcon.tga"
M.SIZE, M.LEVEL = 31, 8          -- LibDBIcon's button, and its absolute frame level
M.MARGIN, M.RADIUS = 5, 80       -- the centre this far off the map's edge; the ring of a map that gives no width
-- The family's ground under the icon: the client's disc darkened to the window's colour.
M.DISC = { 0x1C / 255, 0x1D / 255, 0x20 / 255, 0.85 }
-- The hover opens away from the near edges: in the top half downward, in a side third away from that side.
M.TIP = { { "ANCHOR_BOTTOMRIGHT", "ANCHOR_BOTTOM", "ANCHOR_BOTTOMLEFT" }, { "ANCHOR_RIGHT", "ANCHOR_TOP", "ANCHOR_LEFT" } }
-- The quarters each name GetMinimapShape answers keeps round (bottom-right, bottom-left, top-right, top-left); any other
-- answer is round.
M.SHAPES = { SQUARE = "0000", ["CORNER-TOPLEFT"] = "0001", ["CORNER-TOPRIGHT"] = "0010",
    ["CORNER-BOTTOMLEFT"] = "0100", ["CORNER-BOTTOMRIGHT"] = "1000", ["SIDE-LEFT"] = "0101", ["SIDE-RIGHT"] = "1010",
    ["SIDE-TOP"] = "0011", ["SIDE-BOTTOM"] = "1100", ["TRICORNER-TOPLEFT"] = "0111", ["TRICORNER-TOPRIGHT"] = "1011",
    ["TRICORNER-BOTTOMLEFT"] = "1101", ["TRICORNER-BOTTOMRIGHT"] = "1110" }

local cos, sin, rad, deg, atan2, abs, max, huge = math.cos, math.sin, math.rad, math.deg, math.atan2, math.abs, math.max,
    math.huge
local T, Driver, FindBox = ns.T, ns.Driver, ns.FindBox
local Secret = issecretvalue or function() return false end

local db                         -- FerrymanDB.minimap: LibDBIcon's db while it holds the button
local lib, ring = false, false   -- LibDBIcon and its button, when the button is borrowed
local button, icon               -- Ferryman's own button and its icon, when it is not
local angle, px, py, laid = 0, false, false, false          -- degrees from east, counter-clockwise; the offsets and the
                                                             -- shape of the last placement
local cx, cy, dragging = 0, 0, false                        -- the ring's centre in cursor units, taken at the grab
local held, r, g, b, a = false, 1, 1, 1, 1                  -- held down, and the icon's tint before it
local shown, locked                                          -- the two options as last applied
local entered = false                                        -- the shape looked at once the world was entered

local function Finite(v) return not Secret(v) and type(v) == "number" and v == v and v > -huge and v < huge end
local function Size(v) return Finite(v) and v > 0 end

-- Another addon's library through its LibStub; a raise or anything but a table is none.
local function Library(name)
    if type(LibStub) ~= "table" then return nil end
    local ok, found = pcall(LibStub, name, true)
    return ok and type(found) == "table" and found or nil
end

-- The shape a minimap addon publishes, read at every placement; none, a raise or a secret reads round.
local function Shape()
    if type(GetMinimapShape) ~= "function" then return "ROUND" end
    local ok, s = pcall(GetMinimapShape)
    return ok and not Secret(s) and type(s) == "string" and s or "ROUND"
end

-- The centre's offset from the map's centre at an angle for half-sizes rx, ry: on a round quarter on the ellipse, on a
-- square one where the angle's ray leaves the rectangle.
function M.Offset(deg0, rx, ry, shape)
    local x, y = cos(rad(deg0)), sin(rad(deg0))
    local q, s = 1 + (x < 0 and 1 or 0) + (y > 0 and 2 or 0), M.SHAPES[shape]
    if s and s:sub(q, q) == "0" then
        local m = max(abs(x), abs(y))
        x, y = x / m, y / m
    end
    return x * rx, y * ry
end

local function Place()
    local w, h = Minimap:GetWidth(), Minimap:GetHeight()
    local rx = Size(w) and w / 2 + M.MARGIN or M.RADIUS
    laid = Shape()
    px, py = M.Offset(angle, rx, Size(h) and h / 2 + M.MARGIN or rx, laid)
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", px, py)
end

-- Where Ferryman put it: the map's child, its one point the map's centre at the offsets it set last. A collector or a
-- manager that took it keeps it.
local function Standing()
    if button:GetParent() ~= Minimap or button:GetNumPoints() ~= 1 then return false end
    local p, rel, rp, x, y = button:GetPoint(1)
    return p == "CENTER" and rel == Minimap and rp == "CENTER" and Finite(x) and Finite(y) and abs(x - px) < 0.01
        and abs(y - py) < 0.01
end

-- The cursor in the map's units; nil where the client does not say.
local function Cursor()
    local x, y = GetCursorPosition()
    local s = Minimap:GetEffectiveScale()
    if Finite(x) and Finite(y) and Size(s) then return x / s, y / s end
end

local function Press(_, mouse)
    if held or mouse ~= "LeftButton" and mouse ~= "RightButton" then return end
    held, r, g, b, a = true, icon:GetVertexColor()
    icon:SetVertexColor(r * FindBox.PRESS, g * FindBox.PRESS, b * FindBox.PRESS, a)
end

local function Release()
    if not held then return end
    held = false
    icon:SetVertexColor(r, g, b, a)
end

-- The angle is saved once, at the drag's end. Also the button's OnHide: a frame hidden mid-drag may never hear it end.
local function DragStop()
    Release()
    if not dragging then return end
    dragging = false
    button:SetScript("OnUpdate", nil)
    button:UnlockHighlight()
    db.minimapPos = angle
end

local function Follow()
    if Driver.Snapshot().options.minimapLock or not Standing() then return DragStop() end
    local x, y = Cursor()
    if not x or x == cx and y == cy then return end
    angle = deg(atan2(y - cy, x - cx)) % 360
    Place()
end

-- The ring's centre is taken from the grab, never asked of the map. Locked, or taken by another addon, it stays.
local function DragStart()
    local x, y = Cursor()
    if not x or Driver.Snapshot().options.minimapLock or not Standing() then return end
    cx, cy, dragging = x - px, y - py, true
    GameTooltip:Hide()
    button:LockHighlight()
    button:SetScript("OnUpdate", Follow)
end

-- The map's size changed, or its mask: placed again while it stands, on a mask only for another shape. The world's
-- entry asks as a mask does: a minimap addon may publish its shape after its mask or in a later login handler.
local function Resized() if not dragging and Standing() then Place() end end
local function Masked() if not dragging and Shape() ~= laid and Standing() then Place() end end

-- LibDBIcon's button, asked for until it answers one.
local function Ring()
    if lib and not ring then
        local found, b0 = pcall(lib.GetMinimapButton, lib, ADDON)
        ring = found and type(b0) == "table" and b0 or false
    end
    return ring
end

-- A drag would move it now: its drag script still there (a collector clears it), on the ring and unlocked.
local function CanDrag()
    if lib then
        local o = Ring()
        return o and o:GetScript("OnDragStart") ~= nil and o:GetParent() == Minimap and not db.lock or false
    end
    return button:GetScript("OnDragStart") ~= nil and Standing() and not Driver.Snapshot().options.minimapLock
end

-- The title, then what each click does; with the travel planner off both clicks open the options.
local function Lines(tip, drag)
    tip:AddLine(T.TIP_TITLE)
    if Driver.Snapshot().options.planner then tip:AddLine(T.TIP_LEFT, 1, 1, 1) end
    tip:AddLine(T.TIP_RIGHT, 1, 1, 1)
    if drag then tip:AddLine(T.TIP_DRAG, 1, 1, 1) end
end

-- By where the owner stands on the screen, in the screen's units.
local function Anchor(owner)
    local x, y = owner:GetCenter()
    local k, w, h = owner:GetEffectiveScale() / UIParent:GetEffectiveScale(), UIParent:GetWidth(), UIParent:GetHeight()
    if not (Finite(x) and Finite(y) and Size(k) and Size(w) and Size(h)) then return "ANCHOR_LEFT" end
    x, y = x * k, y * k
    return M.TIP[y > h / 2 and 1 or 2][x > w * 2 / 3 and 3 or x < w / 3 and 1 or 2]
end

local function Hover(owner, drag)
    GameTooltip:SetOwner(owner, Anchor(owner))
    Lines(GameTooltip, drag)
    GameTooltip:Show()
end

local function Enter(self) if not dragging then Hover(self, CanDrag()) end end
-- A press that moved on a button whose drag scripts a collector cleared gets no OnMouseUp: let go here.
local function Leave()
    if not dragging then Release() end
    GameTooltip:Hide()
end

-- The left button "Where to?", the right the options, as the compartment's entry; other buttons nothing.
local function Click(_, mouse)
    if mouse == "LeftButton" or mouse == "RightButton" then Ferryman_Key(ADDON, mouse) end
end

-- Under LibDBIcon and a broker bar alike the display anchors and shows; the drag's line only on LibDBIcon's button.
local function Broker(tip)
    local ok, owner = pcall(tip.GetOwner, tip)
    local o = Ring()
    Lines(tip, ok and o and owner == o and CanDrag())
end

-- The data object when another addon loaded LibDataBroker, and LibDBIcon's button for it when LibDBIcon too; true
-- when LibDBIcon holds the button. A name taken or a raise leaves Ferryman's own.
local function Borrow()
    local ldb = Library("LibDataBroker-1.1")
    if not ldb then return false end
    local ok, object = pcall(ldb.NewDataObject, ldb, ADDON, { type = "launcher", icon = M.ICON, label = T.TIP_TITLE,
        OnClick = Click, OnTooltipShow = Broker })
    local icons = ok and type(object) == "table" and Library("LibDBIcon-1.0")
    if not (icons and pcall(icons.Register, icons, ADDON, object, db)) then return false end
    lib = icons
    return true
end

local function Texture(layer, size, file, x, y)
    local tex = button:CreateTexture(nil, layer)
    tex:SetSize(size, size)
    tex:SetPoint("CENTER", button, "CENTER", x or 0, y or 0)
    tex:SetTexture(file)
    return tex
end

-- 31 units on the ring, MEDIUM at level 8 whatever the map does: the client's disc, the icon and the tracking ring
-- where its circle lands, by the keys and files collectors and skins look for.
local function Native()
    local FILE = ns.Entry.FILE
    button = CreateFrame("Button", M.NAME, Minimap)
    button:SetSize(M.SIZE, M.SIZE)
    button:SetFrameStrata("MEDIUM")
    button:SetFixedFrameStrata(true)
    button:SetFrameLevel(M.LEVEL)
    button:SetFixedFrameLevel(true)
    button.disc = Texture("BACKGROUND", 20, FILE.back)
    button.disc:SetVertexColor(M.DISC[1], M.DISC[2], M.DISC[3], M.DISC[4])
    button.icon = Texture("ARTWORK", 17, M.ICON)
    button.ring = Texture("OVERLAY", 53, FILE.ring, 11, -12)
    icon = button.icon
    button:SetHighlightTexture(FILE.glow, "ADD")
    button:EnableMouse(true)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnClick", Click)
    button:SetScript("OnEnter", Enter)
    button:SetScript("OnLeave", Leave)
    button:SetScript("OnMouseDown", Press)
    button:SetScript("OnMouseUp", Release)
    button:SetScript("OnDragStart", DragStart)
    button:SetScript("OnDragStop", DragStop)
    button:SetScript("OnHide", DragStop)
    angle = db.minimapPos
    Place()
    Minimap:HookScript("OnSizeChanged", Resized)
    hooksecurefunc(Minimap, "SetMaskTexture", Masked)
end

-- Its two options, acted on only when one of them changed: shown and hidden by Show and Hide alone, locked by the
-- drag's registration while it stands (a drag held ends there); LibDBIcon's own calls while it holds the button,
-- which write db as Ferryman does, the lock's only while that button is the map's.
local function Apply(o)
    if o.minimapButton ~= shown then
        shown, db.hide = o.minimapButton, not o.minimapButton
        if lib then
            pcall(shown and lib.Show or lib.Hide, lib, ADDON)
        elseif shown then button:Show() else button:Hide() end
    end
    if o.minimapLock ~= locked then
        locked, db.lock = o.minimapLock, o.minimapLock
        if lib then
            local b0 = Ring()
            if b0 and b0:GetParent() == Minimap then pcall(locked and lib.Lock or lib.Unlock, lib, ADDON) end
            return
        end
        if locked then DragStop() end
        if not Standing() then return end
        if locked then button:RegisterForDrag() else button:RegisterForDrag("LeftButton") end
    end
end

-- At the login: the options are the switches and db carries them to the library, which shows, hides and places its
-- button from db as it registers it.
local function Build(o)
    db = ns.Ledger.Minimap()
    db.hide, db.lock = not o.minimapButton, o.minimapLock
    if Borrow() then
        shown, locked = o.minimapButton, false
    elseif type(Minimap) == "table" then
        Native()
        shown, locked = true, false
    else
        shown, locked = o.minimapButton, o.minimapLock
    end
    Apply(o)
end

-- From Entry, at every publish: those of the options build it at the login and apply them after; the first after the
-- world's entry looks at the map's shape once.
function M.OnChange(snapshot, what)
    local o = snapshot.options
    if what == "option" and next(o) then
        if not db then Build(o) elseif lib or button then Apply(o) end
    end
    if entered or not Driver.entered then return end
    entered = true
    if button then Masked() end
end

-- "Reset positions": back where it starts, at once while it stands (LibDBIcon places its button again as it shows it,
-- so only while it is on the map).
function M.Reset()
    if not db then return end
    db.minimapPos = ns.Ledger.ANGLE
    if lib then
        local o = Ring()
        if not db.hide and o and o:GetParent() == Minimap then pcall(lib.Show, lib, ADDON) end
    elseif button then
        angle = db.minimapPos
        if not dragging and Standing() then Place() end
    end
end

-- The compartment's entry: the button's hover, without the drag's line.
function Ferryman_KeyEnter(_, row) Hover(row or UIParent, false) end
function Ferryman_KeyLeave() GameTooltip:Hide() end
