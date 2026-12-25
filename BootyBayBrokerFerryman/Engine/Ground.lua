local ADDON, ns = ...

-- The walking data: where a point stands, how long a walk is and where it leads. This is the only
-- one of the `Ground` files that others may call. `tools/terrain/FORMAT.md` describes the data;
-- what callers know as a region is one of its pieces.
local M = {}
ns.Ground = M

local floor, sqrt, max, min, huge = math.floor, math.sqrt, math.max, math.min, math.huge
M.FAR_SNAP, M.ANCHOR_NEAR, M.SHORE = 500, 40, 1000
M.settled, M.found = 0, {}

local C, P, Gr, Sp, Tr
local data, anchorN, build = nil, 0, nil
local mass, caps, pool, own = {}, {}, {}, nil

local function Parts()
    C, P, Gr, Sp, Tr = ns.GroundCodes, ns.GroundPortals, ns.GroundGrid, ns.GroundSpread, ns.GroundTrail
end

function M.Price(cost, land, inside, swim, risk)
    local real = land / cost.vLand + inside / cost.vInside + swim / cost.vSwim
    return real, real + (cost.factor - 1) * risk / cost.vLand
end

-- Attaches a landmass's data. False and a reason when it does not fit this network, and then
-- nothing is attached. False alone when there is none yet.
function M.Load(m)
    if mass[m] then return true end
    local d = data and data[m]
    if type(d) ~= "table" then return false end
    if d.format ~= 5 or d.map ~= m then return false, "Ferryman: walking.format:" .. m end
    local L = C.New(d, m == 0 and 0 or 1)
    L.id = m
    local ok, err = d.anchorCount == anchorN and d.netBuild == build, nil
    if not ok then err = "Ferryman: walking.network:" .. m end
    -- The data and the network have to agree on where each anchor stands, because no walk may come
    -- out shorter than the straight line to the network's point.
    local Net, ax, ay = ns.Net, {}, {}
    for a = 1, Net and Net.A and anchorN or 0 do
        local nd, x, y = L.anchorNode[a], nil, nil
        if nd then
            local u, v = C.nodeUV(L, nd, 0)
            x, y = L.x0 - u * L.cell, L.y0 - v * L.cell
        end
        local am, px, py = Net.Anchor(a)
        ax[a], ay[a] = px, py
        if ok and x and (am ~= m or (x - px) * (x - px) + (y - py) * (y - py) > M.ANCHOR_NEAR * M.ANCHOR_NEAR) then
            ok, err = false, "Ferryman: walking.anchor:" .. m .. ":" .. a
        end
    end
    -- Data built for another network would give every spread the wrong anchors.
    if not ok then return false, err end
    L.ax, L.ay = ax, ay
    mass[m], caps[m] = L, { risk = true, digest = d.digest }
    return true
end

-- Keeps `walkData`, because a landmass's data can arrive later.
function M.Attach(walkData, anchors, netBuild)
    Parts()
    data, anchorN, build = walkData, anchors, netBuild
    C.Forget()
    mass, caps = {}, {}
    local err
    for m in pairs(walkData or {}) do
        local ok, e = M.Load(m)
        if not ok then err = e or err end
    end
    return err == nil, err
end

function M.Has(landmass) return mass[landmass] ~= nil end
function M.Caps(landmass) return caps[landmass] end

local function Mass(landmass)
    return mass[landmass] or error("Ferryman: walking.landmass:" .. tostring(landmass), 3)
end

-- Outside a job a call may decode only `BOUND` steps and then raises `BUSY`; the next call carries
-- on. `held` keeps the pause of the job that such a call interrupts.
M.BOUND, M.BUSY = 5, "Ferryman: walking.busy"
local held = nil
-- `Bound(nil)` lifts the bound and returns the steps left, below 0 after `BUSY`.
function M.Bound(steps)
    local left = C.left
    if steps then held, C.pause = C.pause, nil else C.pause = held end
    C.left = steps
    return left
end
local function Run(pause, fn, a, b, c, d, e, f, g, h)
    local was = C.pause
    C.pause = pause
    local r1, r2, r3, r4 = fn(a, b, c, d, e, f, g, h)
    C.pause = was
    return r1, r2, r3, r4
end

function M.Locate(landmass, x, y, indoors, prev, prevX, prevY, pause)
    if x ~= x or y ~= y then return 0, huge, 0 end      -- NaN: no place
    local n, snap, own, sure = Run(pause, P.Locate, Mass(landmass), x, y, indoors, prev, prevX, prevY, M.found)
    return n, n > 0 and snap or huge, own, sure
end

function M.Near(landmass, r1, r2) return Run(nil, P.Near, Mass(landmass), r1, r2) end
function M.Indoors(landmass, r, pause) return Run(pause, C.pieceAttr, Mass(landmass), r) % 2 == 1 end

-- An anchor's piece, then the spot on it that the data's walks begin and end at. The network's own
-- point of a dock can lie in the water, up to `ANCHOR_NEAR` yards from it.
local function anchorRegion(a)
    for _, L in pairs(mass) do
        if L.anchorNode[a] then
            local x, y, piece = Sp.anchorPos(L, a, true)
            return piece, x, y
        end
    end
    return nil
end
function M.AnchorRegion(a, pause) return Run(pause, anchorRegion, a) end

-- Whether two points are too far apart for a spread to try the direct walk between them.
function M.Apart(landmass, x1, y1, x2, y2)
    local L, dx, dy = Mass(landmass), x1 - x2, y1 - y2
    return sqrt(dx * dx + dy * dy) > Sp.NEAR * L.CL * L.cell
end

-- Whether the spread settled a node in these regions' clusters: only from one can it reach them.
local function touches(s, n, regions)
    local L = s.L
    for i = 1, n do
        local cl = floor(regions[i] / C.PS)
        local sl = C.finish(L, C.decode(L, cl), cl)
        local sn = C.snNode[sl]
        for k = 1, C.slotN[sl] do
            local _, closed = Sp.stOf(s, floor(sn[k] / 2))
            if closed then return true end
        end
    end
    return false
end
function M.Touches(s, n, regions) C.pause = s.pause; return touches(s, n, regions) end

function M.Pair(landmass, a, b, cost)
    local L = mass[landmass]
    if L then return Tr.Pair(L, a, b, cost) end
end

-- Bit `k` of a set, packed 32 to a number. Returns whether it was set before; with `set` it is now.
local function bit(t, k, set)
    local w, b = floor(k / 32), C.P2[k % 32]
    local on = (t[w] or 0) % (2 * b) >= b
    if set and not on then t[w] = (t[w] or 0) + b end
    return on
end
-- Led ground is what a walk from some anchor reaches. `L.led` has a bit for each such node, and a
-- piece is led when it joins one inside its cluster, its only way out. `reach` holds the led pieces
-- of the clusters in `done`. `ownS` and `ownAt`: a spread from a start that no anchor leads to, and
-- that start, whose ground then counts as led.
local reach, done, queue, qn, ownS, ownAt = {}, {}, {}, 0, false, false
local function Wipe()
    for k in pairs(reach) do reach[k] = nil end
    for k in pairs(done) do done[k] = nil end
end
local function visit(cl, other)
    if floor(other / C.PS) == cl and not bit(reach, other, true) then qn = qn + 1; queue[qn] = other end
end
local function spreadIn(L, cl)
    done[cl] = true
    local sl = C.finish(L, C.decode(L, cl), cl)
    local sn, sp = C.snNode[sl], C.snPiece[sl]
    qn = 0
    for k = 1, C.slotN[sl] do
        local nd = floor(sn[k] / 2)
        if (bit(L.led, nd) or ownS and select(2, Sp.stOf(ownS, nd))) and not bit(reach, sp[k], true) then
            qn = qn + 1; queue[qn] = sp[k]
        end
    end
    for i = 1, ownAt and ownAt.n or 0 do visit(cl, ownAt[i]) end
    local i = 0
    while i < qn do
        i = i + 1
        P.eachPortal(L, queue[i], visit, cl)
        C.spend(1)
    end
end

-- The nearest spot of ground as region, x, y and yards, or nil. The data names a piece for each
-- sixteenth of a cell; the spot lies a tenth of a fine cell inside it. `led`: led ground only.
local own16 = {}
local function nearest(L, x, y, maxYards, led)
    local G, cell = L.G, L.cell
    local u, v = (L.x0 - x) / cell, (L.y0 - y) / cell
    local R0, C0, sub = floor(u / G), floor(v / G), G / 4
    local best, bu, bv, bd, pause = nil, 0, 0, huge, C.pause
    for ring = 0, floor(maxYards / (cell * G)) + 1 do
        if best and (ring - 1) * G * cell > bd then break end
        for dR = -ring, ring do
            -- Gives the frame back after each row. A bound does not count rows, because a look that
            -- keeps nothing would be refused at every call. The pause is put back because a call
            -- made meanwhile may have changed it.
            if led then C.spend(C.CHUNK) elseif pause and not C.left then C.work = 0; pause(); C.pause = pause end
            for dC = -ring, ring do
                if max(dR, -dR, dC, -dC) == ring then
                    local R, Cc = R0 + dR, C0 + dC
                    local sl, q, cl, first, npc = C.cellAt(L, R, Cc)
                    if sl and led and not done[cl] then
                        spreadIn(L, cl)
                        sl, q, cl, first, npc = C.cellAt(L, R, Cc)   -- the slot may have gone to another cluster
                    end
                    if sl then
                        if npc > 1 then P.readRaster(L.d.blocks, C.cRas[sl * 144 + q + 1] % C.P2[23], C.bitsFor(npc), own16)
                        else for k = 0, 15 do own16[k] = 0 end end
                        for k = 0, 15 do
                            local r0, c0 = R * G + floor(k / 4) * sub, Cc * G + k % 4 * sub
                            local pu, pv = max(r0 + 0.1, min(r0 + sub - 0.1, u)), max(c0 + 0.1, min(c0 + sub - 0.1, v))
                            local dd = sqrt((pu - u) * (pu - u) + (pv - v) * (pv - v)) * cell
                            local gid = first + own16[k]
                            if (dd < bd or (dd == bd and gid < best)) and (not led or bit(reach, gid)) then
                                best, bu, bv, bd = gid, pu, pv, dd
                            end
                        end
                    end
                end
            end
        end
    end
    if not best or bd > maxYards then return nil end
    return best, L.x0 - bu * cell, L.y0 - bv * cell, bd
end
function M.Nearest(landmass, x, y, maxYards, pause)
    if x == x and y == y then return Run(pause, nearest, Mass(landmass), x, y, maxYards) end
end

-- Two answers: whether none of these regions is led ground, and whether some are not. Both are
-- false until `L.led` is known.
function M.Cut(landmass, n, regions, pause)
    local L, cut, some, was = mass[landmass], true, n == 0, C.pause
    if not (L and L.led) then return false, false end
    C.pause, ownS, ownAt = pause, false, false
    Wipe()
    for i = 1, n do
        local cl = floor(regions[i] / C.PS)
        if not done[cl] then spreadIn(L, cl) end
        local led = bit(reach, regions[i])
        cut, some = cut and not led, some or not led
    end
    C.pause = was
    return cut, some
end

-- Searches. The object comes from `GroundSpread`; the pause it was given slices its work.
function M.Acquire(pause)
    for i = 1, 2 do
        pool[i] = pool[i] or Sp.New()
        if not pool[i].busy then
            -- Busy only once it is filled: a job cancelled while it fills must not hold it.
            local big = 0
            for _, L in pairs(mass) do if L.N > big then big = L.N end end
            for _, L in pairs(mass) do if L.N == big then Sp.grow(pool[i], L, pause) end end
            pool[i].busy, pool[i].pause = true, pause
            return pool[i]
        end
    end
    return nil
end
function M.Release(s) s.busy = false end

function M.Begin(s, landmass, direction, cost)
    assert(direction == 1 or direction == -1, "Ferryman: walking.direction")
    C.pause, C.fine = s.pause, false
    Sp.Begin(s, Mass(landmass), direction, cost)
end
function M.AddSource(s, region, x, y) C.pause = s.pause; Sp.AddSource(s, region, x, y) end
function M.SetPoint(s, n, regions, x, y) Sp.SetPoint(s, n, regions, x, y) end
function M.Advance(s, units)     -- a search's first call gives the frame back before its start, its sources' joins made
    C.pause = s.pause
    if not s.started and C.pause and not C.left then C.work = 0; C.pause() end
    return Sp.Advance(s, units)
end
function M.Frontier(s) return s.front end
function M.Reached(s, id) C.pause = s.pause; return Tr.Reached(s, id) end

local function Fill(wp, n)
    local x, y, z, far = wp.x, wp.y, wp.z, wp.far
    if n == 1 then x[2], y[2], n = x[1], y[1], 2 end
    wp.n = n
    far[1], z[1] = 0, false
    for i = 2, n do
        local dx, dy = x[i] - x[i - 1], y[i] - y[i - 1]
        far[i], z[i] = far[i - 1] + sqrt(dx * dx + dy * dy), false
    end
    return n
end
-- `wp.raw`: some lines still run straight between two entrances. `wp.r` tells `Detail` which ones.
local function Raw(wp, n, lines) wp.raw = lines > 0; return Fill(wp, n) end
function M.Trail(s, id, wp)
    C.pause = s.pause
    wp.r = wp.r or {}
    return Raw(wp, Tr.Trail(s, id, wp.x, wp.y, wp.r))
end

-- Shared by `Route`, `Refine`, `Detail`, `Survey` and `Shore`: only one job may run at a time.
local function Own(pause)
    own = own or Sp.New()
    own.pause, C.pause, C.fine = pause, pause, false
    return own
end
local function Drain(s, pause, units)
    while Sp.Advance(s, units or 64) do s.hits = 0; if pause then pause() end end
end

function M.Route(landmass, x1, y1, r1, x2, y2, r2, cost, wp, pause, limit)     -- r1, r2: a region or a list { n, [1..n] }
    local s, l1, l2 = Own(pause), type(r1) == "table", type(r2) == "table"
    Sp.Begin(s, Mass(landmass), 1, cost)
    for i = 1, l1 and r1.n or 1 do Sp.AddSource(s, l1 and r1[i] or r1, x1, y1) end
    if l2 then Sp.SetPoint(s, r2.n, r2, x2, y2) else s.ptR[1], s.npt, s.ptX, s.ptY = r2, 1, x2, y2 end
    local got = false
    while not got do
        local more = Sp.Advance(s, 64)
        for i = 1, s.hits do if s.hit[i] == 0 then got = true end end
        s.hits = 0
        if pause then pause() end
        if not more or limit and s.front > limit then break end     -- limit: padded seconds, past which no walk is had
    end
    if not got then wp.n = 0; return nil end
    wp.r = wp.r or {}
    Raw(wp, Tr.Trail(s, 0, wp.x, wp.y, wp.r))
    return Tr.Reached(s, 0)
end

-- The nearest led ground to a point that is not on any: region, x, y, yards, and whether the way
-- there is swum. Nil when there is none, or when the point is on led ground. With a `start` on
-- ground that no anchor leads to, such as an island, that ground counts as led.
function M.Shore(landmass, x, y, cost, pause, start)
    local L, was = mass[landmass], C.pause
    if not L then return nil end
    if not L.led then
        local s, bits = Own(pause), {}
        Sp.Begin(s, L, 1, cost)
        for a in pairs(L.anchorNode) do Sp.AddAnchorSource(s, a) end
        Drain(s, pause)
        for nd = 0, L.N - 1 do
            local _, closed = Sp.stOf(s, nd)
            if closed then bit(bits, nd, true) end
            if nd % 512 == 511 then C.spend(4) end
        end
        L.led = bits
    end
    local isle = start and start.n > 0 and M.Cut(landmass, start.n, start, pause) and Own(pause)
    if isle then
        Sp.Begin(isle, L, 1, cost)
        for i = 1, start.n do Sp.AddSource(isle, start[i], start.x, start.y) end
        Drain(isle, pause)
    end
    C.pause, ownS, ownAt = pause, isle, isle and start
    Wipe()
    local piece, x2, y2, yards = nearest(L, x, y, M.SHORE, true)
    local water = piece and C.pieceAttr(L, piece) >= 2
    C.pause, ownS, ownAt = was, false, false
    if piece and yards > 0 then return piece, x2, y2, yards, water end
end

-- Writes into `fine` the walk between two points of one cluster. Nil when they are in two clusters,
-- or when no walk inside the cluster joins them. For the tests: what `Detail` puts in one line's place.
function M.Refine(landmass, x1, y1, r1, x2, y2, r2, fine, pause)
    Own(pause)
    local n = Gr.refine(Mass(landmass), x1, y1, r1, x2, y2, r2, fine.x, fine.y)
    return n and Fill(fine, n)
end

-- `Trail` and `Route` draw straight lines between entrances. This puts the walk on the ground in
-- their place, then straightens the way across the entrances, and calls `drawn` after each. `wp` is
-- written only once everything is found, so a cancelled job leaves it whole. `at.i`, an index into
-- `wp`, moves with its point.
local fx, fy, fa, fd, fm, dx, dy, da, dd, dm, dn, tot, s1, s2 = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local MX, MY, PA, PD, PM, ST, WK, RW = {}, {}, {}, {}, {}, {}, {}, {}
local function Piece(L, e)
    if e >= 0 then return e end
    local side = (-e - 1) % 2
    local _, _, p = C.nodePoint(L, (-e - 1 - side) / 2, side)
    return p
end
function M.Detail(landmass, wp, at, pause, drawn)
    local r, n, m = wp.r, wp.n, 0
    if not wp.raw then return 0 end
    Own(pause)
    C.fine = true     -- a finer grain for its sights, ways past them and pulls taut (GroundWalks attach and via, GroundGrid funnel)
    local L, x, y = Mass(landmass), wp.x, wp.y
    for k = 1, n - 1 do
        s1[k], s2[k] = r[2 * k - 1] and Piece(L, r[2 * k - 1]), r[2 * k] and Piece(L, r[2 * k])
        local got = s1[k] and Gr.refine(L, x[k], y[k], s1[k], x[k + 1], y[k + 1], s2[k], fx, fy, fa, fd, fm)
        dn[k], tot[k] = got and got > 2 and got - 2 or 0, got and fm[got]
        for q = 2, dn[k] + 1 do
            m = m + 1
            dx[m], dy[m], da[m], dd[m], dm[m] = fx[q], fy[q], fa[q], fd[q], fm[q]
        end
    end
    -- For `Free`, by point: the pieces it is reached and left on (`PA`, `PD`), the run-yards from
    -- its line's start (`PM`), whether a line starts there (`ST`), and whether the stretch after it
    -- is walked (`WK`).
    local w, j = 0, 0
    for k = 1, n do
        local a, b = k > 1 and s2[k - 1], k < n and s1[k]
        w = w + 1
        MX[w], MY[w], PA[w], PD[w], PM[w], ST[w], WK[w] = x[k], y[k], a or b, b or a, a and tot[k - 1] or 0, true, b and true
        RW[k] = w
        if k % 16 == 0 then C.spend(1) end
        for _ = 1, k < n and dn[k] or 0 do
            j, w = j + 1, w + 1
            MX[w], MY[w], PA[w], PD[w], PM[w], ST[w], WK[w] = dx[j], dy[j], da[j], dd[j], dm[j], false, true
        end
    end
    for k = 1, w do x[k], y[k] = MX[k], MY[k] end
    wp.raw = false
    if at then at.i = RW[at.i] end
    Fill(wp, w)
    if drawn then drawn() end
    local kept
    w, kept = ns.GroundTaut.Free(L, MX, MY, w, PA, PD, PM, ST, WK, at)    -- it pauses, and keeps wp up to at.i + 1
    if kept then
        for k = 1, w do x[k], y[k] = MX[k], MY[k] end
        Fill(wp, w)
        if drawn then drawn() end
    end
    C.fine = false
    return w - n
end

function M.Survey(landmass, x, y, n, regions, cost, rows, pause)
    local s = Own(pause)
    C.fine = true     -- its trails back from each anchor give the frame back finer (GroundTrail Reached)
    Sp.Begin(s, Mass(landmass), 1, cost)
    for i = 1, n do Sp.AddSource(s, regions[i], x, y) end
    Drain(s, pause, 48)     -- a batch of the whole spread a stretch: smaller than a plan's 64
    local count = 0
    for a = 1, anchorN do
        local _, _, land, inside, swim, risk = Tr.Reached(s, a)
        if land then count = count + 1 end
        rows[4 * a - 3], rows[4 * a - 2], rows[4 * a - 1], rows[4 * a] = land or -1, inside or -1, swim or -1, risk or -1
    end
    C.fine = false
    return count
end
