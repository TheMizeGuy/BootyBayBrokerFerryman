local ADDON, ns = ...

-- The loop on the world map: a closed way another addon handed over, as even dots under the trip's
-- lines and every pin. MapTrail lays it, and sets its thickness when a zoom settles.
local M = {}
ns.MapLoop = M

M.LINES = 400           -- dots at most: a longer loop has them farther apart
M.DOT = 3               -- physical pixels a dot is long
M.PITCH = 8             -- physical pixels from the start of one dot to the next, at least
M.PIXELS = 3            -- physical pixels thick
M.ALPHA = 1
M.n = 0                 -- the dots laid

local sqrt, floor, min, huge = math.sqrt, math.floor, math.min, math.huge
local lines, thickOf, on, made, holder = {}, {}, {}, 0, false

local function Thickness(thick) return M.PIXELS * thick / ns.MapTrail.PIXELS end

-- A dot from (x1, y1) to (x2, y2) in canvas units, t thick, unless both ends lie past one side of the canvas.
local function Put(f, x1, y1, x2, y2, t, cw, ch)
    local lo, hi = -ns.MapTrail.MARGIN, 1 + ns.MapTrail.MARGIN
    if ns.MapPath.stitched then lo, hi = -huge, huge end       -- the stitched map shows past the host
    if x1 < lo * cw and x2 < lo * cw or x1 > hi * cw and x2 > hi * cw or y1 < lo * ch and y2 < lo * ch
        or y1 > hi * ch and y2 > hi * ch then return end
    local k = M.n + 1
    M.n = k
    if k > made then
        if not holder then      -- at the marks' level, the lowest of a pin of the client's: every one draws over a dot
            holder = CreateFrame("Frame", "FerrymanMapLoop", WorldMapFrame:GetCanvas())
            holder:SetAllPoints(f)
            M.Level(holder)
        end
        made = k
        local c, line = ns.MapTrail.COLOR.side, holder:CreateLine(nil, "BORDER")
        line:SetColorTexture(1, 1, 1, 1)
        line:SetVertexColor(c[1], c[2], c[3], M.ALPHA)
        lines[k], thickOf[k], on[k] = line, 0, true
    end
    local line = lines[k]
    line:SetStartPoint("TOPLEFT", holder, x1, -y1)
    line:SetEndPoint("TOPLEFT", holder, x2, -y2)
    if thickOf[k] ~= t then
        line:SetThickness(t)
        thickOf[k] = t
    end
    if not on[k] then
        line:Show()
        on[k] = true
    end
end

-- A dot every pitch, widened evenly until the whole way fits `LINES`. Only on a map that places
-- points by arithmetic: elsewhere each point would cost client calls.
function M.Lay(f, loop, thick, cw, ch)
    M.n = 0
    -- Read at each laying: another addon may insert frame levels below the dig sites' later.
    if holder then M.Level(holder) end
    local n, P = loop and loop.n or 0, ns.MapPath
    if n > 0 and P.Arith(loop.landmass, loop.x[1], loop.y[1]) then
        local To, m, x, y, u = P.ToCanvas, loop.landmass, loop.x, loop.y, thick / ns.MapTrail.PIXELS
        local total, ax, ay = 0, To(m, x[n], y[n])
        for i = 1, n do
            local bx, by = To(m, x[i], y[i])
            if ax and bx then total = total + sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) end
            ax, ay = bx, by
        end
        local k = min(floor(total / (M.PITCH * u)), M.LINES)
        if k > 0 then
            local pitch, len, t = total / k, M.DOT * u, Thickness(thick)
            -- `d`: the way to the next dot's start, with `x1` set to its end; `e`: to (`ax`, `ay`).
            local d, e, dots, x1, y1 = 0, 0, 0, false, 0
            ax, ay = To(m, x[1], y[1])
            for i = 2, n + 1 do
                local j = i > n and 1 or i
                local bx, by = To(m, x[j], y[j])
                if ax and bx then
                    local dx, dy = bx - ax, by - ay
                    local l = sqrt(dx * dx + dy * dy)
                    while dots < k and d <= e + l do
                        local s = l > 0 and (d - e) / l or 0
                        if x1 then
                            Put(f, x1, y1, ax + dx * s, ay + dy * s, t, cw, ch)
                            x1, dots, d = false, dots + 1, d - len + pitch
                        else
                            x1, y1, d = ax + dx * s, ay + dy * s, d + len
                        end
                    end
                    e = e + l
                elseif x1 then
                    x1, d = false, e        -- a dot begun before a break begins again after it
                end
                ax, ay = bx, by
            end
        end
    end
    for k = M.n + 1, made do
        if on[k] then
            lines[k]:Hide()
            on[k] = false
        end
    end
end

-- The dig sites' level is the lowest of the client's pins, so all of them draw over this.
function M.Level(frame)
    local level = WorldMapFrame:GetPinFrameLevelsManager():GetValidFrameLevel("PIN_FRAME_LEVEL_DIG_SITE")
    if type(level) == "number" and frame:GetFrameLevel() ~= level then
        frame:SetFrameLevel(level)
    end
end

-- Returns 1 when it called the client: MapTrail limits the calls a zoom makes in one frame.
function M.Thick(k, thick)
    local t = Thickness(thick)
    if thickOf[k] == t then return 0 end
    lines[k]:SetThickness(t)
    thickOf[k] = t
    return 1
end
