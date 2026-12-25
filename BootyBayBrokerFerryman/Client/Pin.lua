local ADDON, ns = ...

-- The game's map pin. Following: a pin that the player places, moves or tracks becomes the
-- destination. Driving: Ferryman sets the pin to each step of a trip and puts the player's own back
-- afterwards. A pin that Ferryman wrote is never followed, and a trip to a pin is never driven.
local M = {}
ns.Pin = M

M.driving = false       -- Ferryman is writing the pin for the trip on screen
M.offer = false         -- a new pin waits behind the notice "Go to the new map pin"

local abs = math.abs
local stopped, saved, back, sMap, sX, sY = false, false, false, 0, 0, 0     -- back: the player's pin is put back
local seenMap, seenX, seenY, seenTracked = false, 0, 0, false             -- the player's pin as last seen

local function Same(m1, x1, y1, m2, x2, y2)
    return m1 == m2 and abs(x1 - x2) <= 0.0005 and abs(y1 - y2) <= 0.0005
end
-- The player's pin goes back through `Env.WritePin` too, but `Env` then takes it for Ferryman's.
local function Ours()
    local E = ns.Env
    if not E.PinIsOurs() then return false end
    local uiMap, mx, my = E.Pin()
    return not (back and Same(uiMap, mx, my, sMap, sX, sY))
end
-- The player's pin as `uiMap, mx, my`: while Ferryman's stands on the map, the one put aside for it.
function M.Own()
    if not (M.driving and Ours()) then return ns.Env.Pin() end
    if saved then return sMap, sX, sY end
end
-- Only a pin placed, moved or tracked after this is followed.
function M.Seen()
    local uiMap, mx, my, tracked = ns.Env.Pin()
    seenMap, seenX, seenY, seenTracked = uiMap or false, mx, my, tracked
end

-- What the trip should do: "go", "clear", "notice" (the offer changed) or nil.
function M.Changed(dest)
    local E, was = ns.Env, M.offer
    if Ours() then return nil end
    if M.driving then M.driving, stopped, saved = false, true, false end
    local uiMap, mx, my, tracked = E.Pin()
    local first = uiMap and not (seenMap and Same(uiMap, mx, my, seenMap, seenX, seenY))
    local new = first or tracked and not seenTracked
    M.Seen()
    -- RestedXP pins where its arrow points. That pin is not followed; another addon's is.
    if first and tracked and ns.Guide.Active() and ns.Guide.Owns(uiMap, mx, my) then
        M.offer = false
        return was and "notice" or nil
    end
    local o = ns.Ledger.Options()
    if not (uiMap and o.followPin and o.planner and E.PinSupported()) then
        M.offer = false
        return not uiMap and dest and dest.kind == "pin" and "clear" or was and "notice" or nil
    end
    if not new or dest and dest.kind == "pin" and Same(uiMap, mx, my, dest.uiMap, dest.mx, dest.my) then return nil end
    if not dest or dest.kind == "pin" or dest.source == "guide" then return "go" end
    M.offer = true
    return not was and "notice" or nil
end

-- `stopped`: the player or another addon set the pin during this trip, so Ferryman leaves it alone.
function M.Adopt(dest)
    local E = ns.Env
    if M.driving or stopped or dest.kind == "pin" or dest.kind == "corpse" or not (ns.Ledger.Options().drivePin and E.PinSupported()) then
        return
    end
    local uiMap, mx, my = E.Pin()
    M.driving, saved = true, uiMap ~= nil and not Ours()
    if saved then sMap, sX, sY = uiMap, mx, my end
end

function M.Enter(leg)
    local E = ns.Env
    local pin, px, py = E.Pin()
    local taken = pin and not Ours() and not (saved and Same(pin, px, py, sMap, sX, sY))
    if not M.driving or taken then return end
    local at = leg.kind == "walk" and leg.to or leg.from
    local uiMap = E.ZoneAt(at.landmass, at.x, at.y)
    local mx, my
    if uiMap then mx, my = E.WorldToMap(uiMap, at.landmass, at.x, at.y) end
    if mx and E.WritePin(uiMap, mx, my) then back = false end
end

function M.End()
    local E = ns.Env
    if M.driving then
        E.ClearPin()
        if saved then back = E.WritePin(sMap, sX, sY) end
        M.Seen()
    end
    M.driving, M.offer, stopped, saved = false, false, false, false
end
