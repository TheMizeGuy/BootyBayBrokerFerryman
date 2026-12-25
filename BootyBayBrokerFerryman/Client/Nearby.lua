local ADDON, ns = ...

local M = {}
ns.Nearby = M

-- Whether the player, and another player who sent a report, stand at a zeppelin landing. The 1e-11
-- absorbs rounding, so that exactly 90 yards still counts.
local REACH, PLATES = 90 + 1e-11, 150
M.REACH = REACH
local function Num(n) return not issecretvalue(n) and type(n) == "number" and n > -math.huge and n < math.huge end
local function Yes(v) return not issecretvalue(v) and v == true end
local function No(v) return not issecretvalue(v) and v == false end

-- A client call that is missing or restricted gives nil here, and nil never counts as evidence.
local function Read(fn, ...)
    local ok, value = pcall(fn, ...)
    if ok then return value end
    return nil
end

local function Usable(unit)
    return No(UnitIsPVP(unit)) and No(UnitIsPVPFreeForAll(unit)) and No(UnitIsDeadOrGhost(unit)) and No(UnitOnTaxi(unit))
end

local function NoTransfer()
    local seconds, build = GetEvictionTimeRemaining(), ns.Env.Build()
    if issecretvalue(seconds) or issecretvalue(build) then return false end
    local major, minor, patch = build:match("^(%d+)%.(%d+)%.(%d+)%.%d+$")
    if not major then return false end
    major, minor, patch = tonumber(major), tonumber(minor), tonumber(patch)
    -- From client 1.60.2 on, any number means a pending transfer, even 0.
    if major > 1 or major == 1 and (minor > 60 or minor == 60 and patch >= 2) then return seconds == nil end
    return Num(seconds) and seconds <= 0
end

local function Clear()
    if ns.Senses.loading or not Yes(IsPlayerInWorld()) or not No(IsInInstance()) or not No(InCombatLockdown()) then return false end
    if not NoTransfer() or not No(C_ChatInfo.InChatMessagingLockdown())
        or not Yes(C_SocialRestrictions.CanReceiveChat()) then return false end
    -- `Enum.AddOnRestrictionType`, from combat (0) to chat (5). State 0 is inactive; a restriction
    -- that is about to start already has another state.
    for kind = 0, 5 do
        local state = C_RestrictedActions.GetAddOnRestrictionState(kind)
        if issecretvalue(state) or state ~= 0 then return false end
    end
    return Usable("player")
end

function M.Suspended() return not Read(Clear) end

local function Group()
    local home, instance = LE_PARTY_CATEGORY_HOME, LE_PARTY_CATEGORY_INSTANCE
    if not Num(home) or not Num(instance) or home == instance or not No(IsInGroup(instance)) then return false end
    local grouped = IsInGroup(home)
    if No(grouped) then return nil end
    if not Yes(grouped) then return false end
    local raid = IsInRaid(home)
    if Yes(raid) then return "RAID" end
    if No(raid) then return "PARTY" end
    return false
end

function M.GroupChannel() return Read(Group) or nil end
local function Guild() return Yes(IsInGuild()) end
function M.Guild() return Read(Guild) == true end

local function Dock(v, c)
    local net = ns.Net
    if not Num(v) or v < 1 or v % 1 ~= 0 or v > net.VesselCount or not Num(c) or c ~= 1 and c ~= 2 then return end
    local _, air, _, _, calls = net.Vessel(v)
    if not air or calls ~= 2 or ns.Senses.carried or not Clear() then return end
    local service, mask = net.Service(v)
    local _, _, faction = ns.Env.Character()
    if service ~= "yes" and service ~= "likely" or not Num(faction) or faction ~= 1 and faction ~= 2 then return end
    if mask ~= 3 and mask ~= faction then return end
    local m, x, y = net.Anchor((net.Call(v, c)))
    local map, px, py = ns.Env.Position()
    if Num(map) and map == m and Num(px) and Num(py) then
        local d = (px - x) ^ 2 + (py - y) ^ 2
        if d <= REACH ^ 2 then return m, x, y, d end
    end
end

function M.At(v, c) return Read(Dock, v, c) ~= nil end

local function Text(s) return not issecretvalue(s) and type(s) == "string" and #s > 0 and #s <= 128 and not s:find("[%c|]") end
local function FullName(unit)
    local first, last = UnitNameUnmodified(unit)
    if not Text(first) or issecretvalue(last) then return end
    if last == nil or last == "" then first, last = NameUtil.SplitPlayerNameIntoParts(first) end
    if not Text(first) or not Text(last) or string.find(first, "[%s%-]") or string.find(last, "[%s%-]") then return end
    local full = NameUtil.GetFullNameWithoutRealm(first, last)
    if Text(full) and full ~= first and full ~= last then return full end
end

local function Matches(unit, sender)
    if not Yes(UnitExists(unit)) or not Yes(UnitIsPlayer(unit)) or not Yes(UnitIsVisible(unit))
        or not Yes(UnitIsConnected(unit)) or not Yes(UnitIsFriend("player", unit)) then return end
    local full = FullName(unit)
    if not full or full == sender then return full end
    if C_NameUtil and C_NameUtil.ReplaceSurnameSeparatorWithLinkSeparator then
        local link = C_NameUtil.ReplaceSurnameSeparatorWithLinkSeparator(full)
        if Text(link) and link == sender then return full end
    end
end

local function Near(unit, m, x, y, d)
    local px, py, _, map = UnitPosition(unit)
    if issecretvalue(px) or issecretvalue(py) or issecretvalue(map) or map ~= nil and map ~= m then return false end
    if px ~= nil or py ~= nil then
        return map == m and Num(px) and Num(py) and (px - x) ^ 2 + (py - y) ^ 2 <= REACH ^ 2
    end
    -- Only the distance is known, so the farthest point the unit can stand at has to be in reach.
    local squared, checked = UnitDistanceSquared(unit)
    return Yes(checked) and Num(squared) and squared >= 0 and squared <= (REACH - math.sqrt(d)) ^ 2
end

local function Witness(sender, v, c)
    if not Text(sender) then return end
    local m, x, y, d = Dock(v, c)
    if not m then return end
    local me, group = FullName("player"), Group()
    if not me or group == false then return end
    local members = group == "RAID" and 40 or group and 4 or 0
    for i = 1, members + 2 + PLATES do
        local member = i <= members
        local unit = member and (group == "RAID" and "raid" or "party") .. i
            or i == members + 1 and "target" or i == members + 2 and "mouseover" or "nameplate" .. (i - members - 2)
        local full = Matches(unit, sender)
        if full then
            if full == me or not Usable(unit) then return end
            local phase = UnitPhaseReason(unit)
            if issecretvalue(phase) or phase ~= nil then return end
            if member then
                if not Yes(UnitInPartyShard("player")) or not Yes(UnitInPartyShard(unit)) then return end
            elseif group then
                -- A group member can also be the target or a nameplate, which must not avoid the
                -- party shard check.
                local raid = UnitInRaid(unit)
                if not No(UnitInParty(unit)) or issecretvalue(raid) or raid ~= nil then return end
            end
            if Near(unit, m, x, y, d) then return full end
            return
        end
    end
end

function M.Witness(sender, v, c) return Read(Witness, sender, v, c) end
