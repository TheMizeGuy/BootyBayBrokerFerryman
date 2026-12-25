local ADDON, ns = ...

-- Asks guild and group members for zeppelin times, and answers them. An answer is only ever a ride
-- that this player finished (`own`), never a report heard from someone else.
local PREFIX = "BBBFerry1"
local M = { Prefix = PREFIX }
ns.DockMessages = M

local floor, min, match, format = math.floor, math.min, string.match, string.format
local QUERY_AGE, SKEW, GAP, ASK_GAP, LIMIT = 10, 2, 15, 60, 16
local stops, headers, own, heard = {}, {}, false, {}
local askAt, replyAt, rideAt, blocked = 0, 0, 0, 0

local function Guard(fn, ...)
    local ok, result = pcall(fn, ...)
    return ok and result == true
end
local function On(v) return not issecretvalue(v) and v == true end
local function Off(v) return not issecretvalue(v) and v == false end
local function Text(v, n) return not issecretvalue(v) and type(v) == "string" and #v > 0 and #v <= n end
local function Positive(v) return not issecretvalue(v) and type(v) == "number" and v > 0 and v < 1e10 end
local function Ms(t) return floor(t * 1000 + 0.5) end
local function Build(v) return Text(v, 32) and match(v, "^%d+%.%d+%.%d+%.%d+$") end
local function Enabled(send)
    local o = ns.Ledger.Options()
    return On(o.planner) and On(o.arrivalTimes) and (not send or On(o.shareTimes))
end

-- Equal for the same realm, builds, route and schedule. It proves nothing about the sender.
local function Tag(s)
    local n = 0
    for i = 1, #s do n = (n * 131 + string.byte(s, i)) % 2147483647 end
    return n + 1
end

function M.Clear(retire)
    own, heard = false, {}
    if retire then
        for _, stop in pairs(stops) do stop.discarded = stop.latest end
    end
end

function M.Attach(realm, build)
    M.Clear()
    stops, headers, askAt, replyAt, rideAt, blocked = {}, {}, 0, 0, 0, 0
    local N = ns.Net
    if not (Text(realm, 10) and match(realm, "^[1-9]%d*$") and Build(build) and Build(N.build)) then return end
    for v = 1, N.VesselCount do
        local path, air, _, _, calls = N.Vessel(v)
        local service, _, p = N.Service(v)
        if air and calls == 2 and service == "yes" then
            local scope = table.concat({ realm, build, N.build, path, Ms(p), Ms(N.Ride(v, 1)), Ms(N.Ride(v, 2)),
                Ms(N.Offset(v, 1)), Ms(N.Offset(v, 2)), N.Call(v, 1), (N.Call(v, 2)) }, "/")
            for c = 1, 2 do
                local key = path .. "|" .. c .. "|" .. Tag(scope .. "/" .. c)
                local stop = { v = v, c = c, key = key, period = p, ride = Ms(N.Ride(v, 3 - c)), askAt = 0 }
                stops[v * 2 + c], headers[key] = stop, stop
            end
        end
    end
end

local function Stop(v, c)
    if Positive(v) and v % 1 == 0 and not issecretvalue(c) and (c == 1 or c == 2) then return stops[v * 2 + c] end
end
local function Here(stop) return stop and On(ns.Nearby.At(stop.v, stop.c)) end
local function Group()
    local channel = ns.Nearby.GroupChannel()
    if not issecretvalue(channel) and (channel == "PARTY" or channel == "RAID") then return channel end
end
local function Member(channel)
    return channel == "GUILD" and On(ns.Nearby.Guild()) or channel == Group()
end
local function Allowed()
    return Enabled(true) and Off(C_ChatInfo.AreOutgoingAddonChatMessagesRestricted())
        and On(C_SocialRestrictions.CanSendChat()) and Off(IsTrialAccount()) and Off(IsVeteranTrialAccount())
end
local function Submit(text, channel, now)
    if channel ~= "PARTY" and channel ~= "RAID" and channel ~= "GUILD" then return false end
    if now < blocked or not Allowed() then return false end
    local result = C_ChatInfo.SendAddonMessage(PREFIX, text, channel)
    if issecretvalue(result) then return false end
    -- `Enum.SendAddonMessageResult`: 0 queued, 3 and 8 throttled, 11 addon messages locked down.
    if result == 3 or result == 8 or result == 11 then blocked = now + ASK_GAP end
    return result == 0
end
local function Share(text, now)
    local group = Group()
    local sent = group and Submit(text, group, now)
    if On(ns.Nearby.Guild()) then sent = Submit(text, "GUILD", now) or sent end
    return sent
end

local function Fresh(stop, landed, now) return landed <= now + SKEW and now < landed + stop.period end
local function Duration(stop, depart, landed)
    local off = landed - depart - stop.ride
    return depart > 0 and landed > depart and off >= -1000 * ns.Learn.RIDE_EARLY and off <= 1000 * ns.Learn.RIDE_LATE
end
local function Rode(v, d, depart, landed)
    if not (Enabled(true) and Stop(v, d) and Positive(depart) and Positive(landed)) then return false end
    local stop, now = Stop(v, 3 - d), ns.Env.Now()
    if not (Positive(now) and Here(stop) and landed <= now and Fresh(stop, landed, now)
        and Duration(stop, Ms(depart), Ms(landed))) then return false end
    if own and own.landed >= landed then return false end
    local text = format("R|%s|%.0f|%.0f", stop.key, Ms(depart), Ms(landed))
    own = { stop = stop, landed = landed, text = text }
    if now < rideAt then return false end
    rideAt, replyAt = now + GAP, now + GAP
    return Share(text, now)
end
local function Visit(v, c, now)
    if not (Positive(now) and now >= askAt and now >= blocked and Enabled(true)) then return false end
    local stop = Stop(v, c)
    if not stop or now < stop.askAt or own and own.stop == stop and Fresh(stop, own.landed, now) then return false end
    if not Here(stop) then return false end
    askAt, stop.askAt = now + GAP, now + ASK_GAP
    return Share(format("Q|%s|%.0f", stop.key, Ms(now)), now)
end

local function Read(text, channel, sender, now, emit)
    if not (Text(text, 64) and Text(channel, 5) and Text(sender, 96) and Positive(now) and Enabled(false)) then return false end
    local key, a, b = match(text, "^R|(%d+|[12]|%d+)|([1-9]%d*)|([1-9]%d*)$")
    if not key then key, a = match(text, "^Q|(%d+|[12]|%d+)|([1-9]%d*)$") end
    local stop = headers[key]
    if not stop or #a > 13 or b and #b > 13 or not Member(channel) then return false end
    local first, last = tonumber(a), b and tonumber(b)
    if last then
        if stop.discarded and last <= stop.discarded then return false end
        if not (Duration(stop, first, last) and Fresh(stop, last / 1000, now)) then return false end
    elseif now < replyAt or now < blocked or not own or own.stop ~= stop or not Fresh(stop, own.landed, now)
        or first / 1000 > now + SKEW or now - first / 1000 > QUERY_AGE or not Enabled(true) then return false end
    local who = ns.Nearby.Witness(sender, stop.v, stop.c)
    if not Text(who, 96) then return false end
    if not last then
        replyAt = now + GAP
        return Submit(own.text, channel, now)
    end
    local seen, n = last / 1000, 0
    for name, entry in pairs(heard) do
        if now >= entry.expires then heard[name] = nil else n = n + 1 end
    end
    if heard[who] and seen <= heard[who].seen or not heard[who] and n >= LIMIT then return false end
    heard[who] = { seen = seen, expires = seen + stop.period }
    -- The time as sent, not capped at `now` as below, because later reports are compared with it.
    if not stop.latest or last > stop.latest then stop.latest = last end
    emit(stop.v, stop.c, who, first / 1000 - ns.Net.Offset(stop.v, 3 - stop.c), min(now, seen), ns.Clock.PHASE_U0)
    return true
end

function M.Rode(...) return Guard(Rode, ...) end
function M.Visit(...) return Guard(Visit, ...) end
function M.Read(...) return Guard(Read, ...) end
