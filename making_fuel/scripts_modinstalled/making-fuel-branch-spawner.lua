--@ module = true
-- making-fuel-branch-spawner.lua
-- ==========================================
-- MAKING FUEL: THE COMPLETED FELL
-- ==========================================
-- Vanilla pays one log per TRUNK tile and deletes the rest of the
-- tree. Proven by fell forensics: five species exact to the tile,
-- including a thick trunked ginkgo whose thick tiles paid one log
-- each like any other trunk tile.
--
-- This script completes the fell. While a FellTree job runs it
-- reads the standing tree's actual body, and when the tree drops it
-- drops the canopy in kind:
--
--   heavy branch tiles  ->  logs        limb wood, real timber
--   light branch tiles  ->  branches
--   twig tiles          ->  branches    twigs converted to branches
--
-- Counts are LINEAR in the tree's own tiles, per the pins in
-- making-fuel-tuning.lua. Sources are the map's endowment: a rich
-- forest is rich because its trees measure rich, and a map of
-- scrags starves you honestly. The value law governs conversions
-- downstream, never what the world grows.
--
-- NOTHING HERE COUNTS LOGS. The old scan re-rolled strangers' logs
-- inside a 9x9 box and missed late fallers on tall trees. Both
-- problems are structurally impossible now, because the mint reads
-- the tree, not the ground.
--
-- Body access idiom is Lua_API.txt on two dimensional arrays,
-- body:_displace(z).value:_displace(i). Tile bits are df.veg.xml,
-- Bay12 original names. Both carried from making-fuel-fell-probe,
-- where a 300 tree census and every live fell read clean.
-- ==========================================

local repeatUtil = require('repeat-util')
local utils      = require('utils')

local REPEAT_KEY = 'making_fuel_branch_spawner'
-- ---- LOG IDENTITY, DECLARED HERE ----
-- RM core does not know this module exists and must never have to.
-- The onus is on the module to hand RM correct information, so the
-- system and subsystem are stated here rather than inferred anywhere
-- else.
--
-- Guarded reqscript: a bare top level one is a hard load time
-- dependency and has taken a module down before. Without it the log
-- falls back to the same grammar, unsanitised, and the script still
-- loads.
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'BRANCH_SPAWNER'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

-- ==========================================
-- LOG FUNNEL
-- ==========================================
-- Every line this file writes goes through log(), in the one grammar
-- the log panel reads: SYSTEM SUBSYSTEM SUBJECT TYPE | body, composed
-- by refinish-log. The identity is declared by the module, not
-- inferred anywhere: RM core does not know this module exists.
--
-- The panel filters on TYPE and nothing else, so each call site states
-- its own:
--   DETAIL   debugging material, shown in Debug only
--   INFO     what a player might check during play, Info and up
--   YIELD    the module made something, Info and up
--   faults, and the few confirmations a player wants at a glance
--   (COMPLETE, SYSTEM, ONLINE and the like), show in Quiet as well
-- TYPE comes first so no call site can drop it unnoticed: a nil TYPE
-- still renders, as UNTYPED, which shows at every Log Detail level
-- instead of being guessed at.
--
-- SUBJECT is the correlation slot: FELL for a finished tree, SETTLE
-- for where its pieces came to rest, TIMING for where its time went,
-- POLL, START and STOP.
--
-- A tree's canopy is a YIELD: the player ordered the fell and this is
-- what it paid. WARNING when the drop came up short of the count, when
-- a piece found no column to rest in (SETTLING), or when the tree could
-- not be read at all.
--
-- This replaces a log() that let refinish-log guess TYPE from the
-- words (read_type) unless a call site said otherwise, and printed to
-- the console when RM was not loaded.
--
-- Every line reaches the log on disk. Filtering is the panel's job
-- alone, so there is no level check here.
--
-- No console prints. A print only appears as the direct answer to a
-- command typed into the DFHack console, and nowhere else.
-- ==========================================
local function log(typ, msg, subject)
    if not _G.refinish_log_event then return end
    local line
    if rlog then
        line = rlog.compose(LOG_SYS, LOG_SUB, subject, typ, msg)
    else
        -- The composer failed to load. Same grammar, unsanitised.
        line = string.format('%s %s %s %s | %s', LOG_SYS, LOG_SUB,
            tostring(subject or '-'), tostring(typ or 'UNTYPED'),
            tostring(msg))
    end
    _G.refinish_log_event(line)
end

-- ==========================================
-- TUNING
-- ==========================================
-- fell_drops and the per tile pins live in the tuning file, single
-- source of truth. No number in this file decides a quantity.
-- ==========================================
local tuning = nil
pcall(function() tuning = reqscript('making-fuel-tuning') end)

local function have_tuning()
    return tuning and tuning.T and tuning.fell_drops
end

-- ==========================================
-- TREE BODY COUNTING
-- ==========================================
-- Verbatim from making-fuel-fell-probe. Bit masks per df.veg.xml.
-- thick is counted for the log line but never minted: thick tiles
-- carry the trunk bit too, so vanilla already paid them.
-- ==========================================
local BIT_TRUNK   = 0x0001
local BIT_LIGHT   = 0x0020
local BIT_TWIG    = 0x0040
local BIT_THICK   = 0x0800

local function plane_first(body, z)
    local ok, first = pcall(function()
        return body:_displace(z).value
    end)
    if ok then return first end
    return nil
end

local function tile_at(first, i)
    if i == 0 then return first end
    local ok, t = pcall(function() return first:_displace(i) end)
    if ok then return t end
    return nil
end

local function tile_whole(t)
    local ok, w = pcall(function() return t.whole end)
    if ok and type(w) == 'number' then return w end
    local v = 0
    ok = pcall(function()
        if t.trunk then v = v + BIT_TRUNK end
        if t.branch_w then v = v + 0x0002 end
        if t.branch_n then v = v + 0x0004 end
        if t.branch_e then v = v + 0x0008 end
        if t.branch_s then v = v + 0x0010 end
        if t.branches then v = v + BIT_LIGHT end
        if t.leaves then v = v + BIT_TWIG end
        if t.trunk_is_thick then v = v + BIT_THICK end
    end)
    if ok then return v end
    return nil
end

-- With want_cols it also records WHERE each canopy tile sat, as
-- offsets from the anchor, so the drop lands under the wood that
-- produced it and the tree's own silhouette stamps the ground. A
-- column with five branch tiles stacked appears five times, which
-- weights the drop by where the wood actually was.
local function count_tree(ti, want_cols)
    local c = { trunk = 0, thick = 0, heavy = 0, light = 0, twig = 0 }
    local cols = nil
    if want_cols then
        cols = { heavy = {}, light = {}, twig = {} }
    end
    local per_plane = ti.dim_x * ti.dim_y
    local cx = math.floor(ti.dim_x / 2)
    local cy = math.floor(ti.dim_y / 2)
    for z = 0, ti.body_height - 1 do
        local first = plane_first(ti.body, z)
        if first ~= nil then
            for i = 0, per_plane - 1 do
                local t = tile_at(first, i)
                if t == nil then return nil end
                local w = tile_whole(t)
                if w == nil then return nil end
                if w ~= 0 then
                    local band = w % 0x20
                    local dx = (i % ti.dim_x) - cx
                    local dy = math.floor(i / ti.dim_x) - cy
                    if band % 2 == 1 then c.trunk = c.trunk + 1 end
                    if band >= 2 then
                        c.heavy = c.heavy + 1
                        if cols then
                            table.insert(cols.heavy, { dx, dy, z })
                        end
                    end
                    if math.floor(w / BIT_LIGHT) % 2 == 1 then
                        c.light = c.light + 1
                        if cols then
                            table.insert(cols.light, { dx, dy, z })
                        end
                    end
                    if math.floor(w / BIT_TWIG) % 2 == 1 then
                        c.twig = c.twig + 1
                        if cols then
                            table.insert(cols.twig, { dx, dy, z })
                        end
                    end
                    if math.floor(w / BIT_THICK) % 2 == 1 then
                        c.thick = c.thick + 1
                    end
                end
            end
        end
    end
    return c, cols
end

-- ==========================================
-- PLANT LOOKUP
-- ==========================================
-- The fell designation usually sits on the plant's anchor tile,
-- pass 1. Thick trunks put it on a neighbouring trunk tile, which
-- is what pass 3 caught on the ginkgo. Reported per fell so a
-- convention change in DF shows up in the log instead of as
-- silent misses.
-- ==========================================
local function plants_vector()
    local v = nil
    pcall(function() v = df.global.world.plants.all end)
    if not v then pcall(function() v = df.global.world.plants end) end
    return v
end

-- Pass 1: the designated tile is a tree's anchor, exact xyz.
-- Pass 2: the designated tile is one of a tree's own TRUNK tiles,
-- read from that tree's body at that offset. A fell designation
-- always sits on a trunk tile and trunk tiles belong to exactly
-- one tree, so this is identification, not guessing.
--
-- The old pass 2 matched same x,y at ANY z: a wormhole down the
-- column that once reached through the surface into the caverns
-- and reported a spore tree nobody up top could find, because it
-- was under their feet. The old pass 3 took the first overlapping
-- neighbour and handed a highwood fell to the tree beside it.
local function locate_plant(pos)
    local plants = plants_vector()
    if not plants then return nil end
    local anchor, trunkhit = nil, nil
    pcall(function()
        for _, pl in ipairs(plants) do
            local ti = pl.tree_info
            if ti ~= nil then
                if pl.pos.x == pos.x and pl.pos.y == pos.y
                    and pl.pos.z == pos.z then
                    anchor = pl
                    return
                end
                if not trunkhit then
                    local dz = pos.z - pl.pos.z
                    if dz >= 0 and dz < ti.body_height then
                        local cx = math.floor(ti.dim_x / 2)
                        local cy = math.floor(ti.dim_y / 2)
                        local dx = pos.x - pl.pos.x + cx
                        local dy = pos.y - pl.pos.y + cy
                        if dx >= 0 and dx < ti.dim_x
                            and dy >= 0 and dy < ti.dim_y then
                            local first = plane_first(ti.body, dz)
                            if first then
                                local t = tile_at(first,
                                    dy * ti.dim_x + dx)
                                local w = t and tile_whole(t)
                                if w and w % 2 == 1 then
                                    trunkhit = pl
                                end
                            end
                        end
                    end
                end
            end
        end
    end)
    if anchor then return anchor, 1 end
    if trunkhit then return trunkhit, 2 end
    return nil
end

local function species_of(pl)
    local sid = '?'
    pcall(function()
        sid = df.global.world.raws.plants.all[pl.material].id
    end)
    return sid
end

-- True only if THAT exact tree still stands: same anchor tile, same
-- species. A same species neighbour overlapping the fell site no
-- longer reads as the felled tree surviving.
local function plant_at_anchor(tpos, sid)
    local plants = plants_vector()
    if not plants then return false end
    local hit = false
    pcall(function()
        for _, pl in ipairs(plants) do
            if pl.tree_info ~= nil
                and pl.pos.x == tpos.x
                and pl.pos.y == tpos.y
                and pl.pos.z == tpos.z then
                hit = (species_of(pl) == sid)
                return
            end
        end
    end)
    return hit
end

local function is_cap_species(pl)
    local cap = false
    pcall(function()
        cap = df.global.world.raws.plants.all[pl.material]
            .flags.TREE_HAS_MUSHROOM_CAP
    end)
    return cap
end

-- ==========================================
-- SPAWNING
-- ==========================================
-- Direct createItem, one call per item, then moved to a footprint
-- tile. A monster chestnut mints well over a hundred items and a
-- shell out per item was the old script's cost, not this one's.
--
-- The material is the SPECIES wood, resolved at mint time because
-- a matinfo holds pointers and the memo outlives the tick it was
-- taken on. Species with no WOOD material also have no canopy in
-- practice, but the guard stays because a modded exception should
-- log, not crash.
-- ==========================================
local function wood_mat(sid)
    local mi = nil
    pcall(function()
        mi = dfhack.matinfo.find('PLANT_MAT:' .. sid .. ':WOOD')
    end)
    return mi
end

local function find_tool(id)
    local defs = df.global.world.raws.itemdefs.tools
    for i, td in ipairs(defs) do
        local ok, tid = pcall(function() return td.id end)
        if ok and tid == id then
            local ok2, sub = pcall(function() return td.subtype end)
            if ok2 and type(sub) == 'number' and sub >= 0 then
                return sub
            end
            return i
        end
    end
    return nil
end

-- Vanilla already decided where this tree fell: its own logs are on
-- the ground pointing the way. Read them, species matched, our own
-- minted items excluded through the ledger, and take the centroid
-- as the fall direction. No modelled physics and no seam: whatever
-- DF used to choose the direction, feller skill included if it is
-- in there, is inherited by reading the outcome.
--
-- Returns the log count read and a unit vector. Zero logs, or a
-- centroid hugging the anchor, reports 0,0: direction unreadable,
-- and placement falls back to under the canopy.
local function fall_vector(memo)
    local minted = _G.refinish_fuel_minted or {}
    local n, sx, sy = 0, 0, 0
    -- ---- EACH BLOCK ONCE ----
    -- The area is 25 by 25 tiles on two levels. It used to fetch the
    -- block under every tile and walk that block's whole item list for
    -- the items on that one tile, so a block was walked once for every
    -- one of its tiles in the area, up to 256 times. MEASURED
    -- 2026-09-30: 3,215 and 3,348 ms per tree, as the branches and
    -- logs of earlier fells piled into the same blocks. Now each block
    -- touching the area is walked once, and every item inside the area
    -- is counted: the same items, the same sums.
    local R = 12
    local px, py, pz = memo.pos.x, memo.pos.y, memo.pos.z
    -- ---- EVERY LEVEL THE WOOD CAN REACH (2026-10-12) ----
    -- The read covered the fell's level and the one below, the two
    -- levels EACH BLOCK ONCE speaks of. SEEN IN PLAY 2026-10-12: a
    -- willow felled beside a river walled in brick paid 4 logs (trunk 4)
    -- and the read found 3, while a log lay on a wall top a level up
    -- where the read never looked. Logs and branches also fall into
    -- canyons (seen in play). So the read now reaches the tree's own
    -- height up and down: no part of a tree comes to rest higher than
    -- it stood, and the same reach below takes in a fall over an edge.
    --
    -- Only this fell's logs are read. DF numbers items in the order it
    -- makes them, so every log this tree drops has an id at or above the
    -- next id as the job was first seen (first_item, take_memo). Older
    -- logs, a log stockpile below in the fort or an earlier fell's wood
    -- beside this one, would pull the direction, and the wider reach
    -- finds more of them. The id is checked before the item lookup, so
    -- a stockpile's thousands cost a compare each.
    local H = math.max(1, tonumber(memo.height) or 1)
    local first = memo.first_item or -1
    pcall(function()
        for z = pz - H, pz + H do
            for bx = (px - R) - (px - R) % 16, px + R, 16 do
                for by = (py - R) - (py - R) % 16, py + R, 16 do
                    local block = dfhack.maps.getTileBlock(bx, by, z)
                    if block then
                        for _, item_id in ipairs(block.items) do
                            local item = item_id >= first
                                and df.item.find(item_id) or nil
                            if item and not minted[item_id]
                                and item:getType()
                                    == df.item_type.WOOD then
                                local dx = item.pos.x - px
                                local dy = item.pos.y - py
                                local dz = item.pos.z - pz
                                if dx >= -R and dx <= R and dy >= -R
                                    and dy <= R and dz >= -H and dz <= H
                                    then
                                    local sid = nil
                                    pcall(function()
                                        local mi =
                                            dfhack.matinfo.decode(item)
                                        if mi and mi.plant then
                                            sid = mi.plant.id
                                        end
                                    end)
                                    if sid == memo.species then
                                        n = n + 1
                                        sx = sx + dx
                                        sy = sy + dy
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end)
    if n == 0 then return 0, 0, 0 end
    local cx, cy = sx / n, sy / n
    local m = math.sqrt(cx * cx + cy * cy)
    if m < 0.6 then return n, 0, 0 end
    return n, cx / m, cy / m
end

-- ==========================================
-- SETTLING: WHERE THE WOOD COMES TO REST (2026-10-12)
-- ==========================================
-- The fall picks each piece's column; the ground picks its level.
-- Every piece used to be put on the stump's own level whatever was
-- there, so wood laid down toward higher ground went INSIDE it. SEEN
-- IN PLAY 2026-10-12: a willow felled beside a river walled in brick
-- left its branches inside the walls on the fell's level and the wall
-- tops a level up bare, while a vanilla log lay on a wall top.
--
-- A piece starts where it stood in the tree, its canopy tile's height
-- above the anchor, in the column the fall laid it in, and comes down
-- that column until something holds it:
--   floor, ramp, stairs   it lies there: any tile a creature can stand on
--   a wall                it lies on top
--   another tree          canopy (branches, twigs, cap tops) does not
--                         catch it; a trunk or a cap's body refuses the
--                         column
-- Rising ground puts it on the surface, and a roof between it and the
-- ground holds it on the roof. A piece that gets back down to the
-- stump's level with nothing under it is let go there, on the level
-- every piece used to be put on, and DF's gravity takes it the rest of
-- the way: SEEN IN PLAY, branches and logs let go there fall into
-- canyons.
-- Water is not read: a piece comes down through it like air.
--
-- A column solid at the piece's own height (a cliff or wall taller than
-- where that wood stood: the tree struck its face), or holding another
-- tree's trunk, refuses the piece, and it steps back along its line
-- toward the stump a tile at a time until a column takes it, so wood
-- that strikes a cliff piles at its foot. The stump's own column takes
-- anything: the tree was standing in it.
--
-- Tile classes come from the tiletype alone: its shape, the shape's
-- basic shape and walkable flag, and its material (df-structures,
-- df.d_basics.xml). stone-tint.lua reads df.tiletype.attrs the same way
-- in play.
-- ==========================================
local class_of_tt = {}   -- tiletype -> 'rest', 'wall', 'trunk' or 'fall'

-- A tiletype that cannot be read stays 'fall': a piece comes down
-- through it. Read that way throughout, the map lets every piece go at
-- the stump's level as before, and the settle line counting them all as
-- let go names the fault.
local function tile_class(tt)
    local c = class_of_tt[tt]
    if c then return c end
    c = 'fall'
    pcall(function()
        local a = df.tiletype.attrs[tt]
        local s = df.tiletype_shape.attrs[a.shape]
        local basic = s.basic_shape
        local mat = a.material
        if mat == df.tiletype_material.TREE
            or mat == df.tiletype_material.MUSHROOM then
            -- Trunks are wall shapes, a trunk on a slope a ramp shape,
            -- and a cap's body the same. Branches, twigs and cap tops
            -- are floor and open shapes, fallen through.
            if basic == df.tiletype_shape_basic.Wall
                or basic == df.tiletype_shape_basic.Ramp then
                c = 'trunk'
            end
        elseif basic == df.tiletype_shape_basic.Wall then
            c = 'wall'
        elseif s.walkable then
            c = 'rest'
        end
    end)
    class_of_tt[tt] = c
    return c
end

-- Coming down column x,y from top, the level a piece rests on, or nil
-- when the column refuses it. A piece that reaches base with nothing
-- under it rests at base, flagged loose: let go there for DF to drop.
local function rest_in_column(x, y, top, base)
    for z = top, base, -1 do
        if not dfhack.maps.isValidTilePos(x, y, z) then return nil end
        -- A valid tile with no tiletype is an unallocated block: air.
        local tt = dfhack.maps.getTileType(x, y, z)
        local c = tt and tile_class(tt) or 'fall'
        if c == 'rest' then return z end
        if c == 'trunk' then return nil end
        if c == 'wall' then
            if z == top then return nil end
            return z + 1
        end
    end
    return base, true
end

-- One piece the fall put over x,y, starting at top. Columns that refuse
-- it send it back toward the stump (sx, sy) one tile at a time, the
-- stump's column last. cache holds each column's answer per height.
-- Returns the tile, whether the piece was let go loose, and whether it
-- stepped back; nil if nothing took it.
local function settle(x, y, top, base, sx, sy, cache)
    local steps = math.max(math.abs(x - sx), math.abs(y - sy))
    for s = steps, 0, -1 do
        local tx, ty = x, y
        if s < steps then
            tx = sx + math.floor((x - sx) * s / steps + 0.5)
            ty = sy + math.floor((y - sy) * s / steps + 0.5)
        end
        local key = tx .. ',' .. ty .. ',' .. top
        local hit = cache[key]
        if hit == nil then
            local ok, z, loose = pcall(rest_in_column, tx, ty, top, base)
            hit = (ok and z) and { z = z, loose = loose } or false
            cache[key] = hit
        end
        if hit then return tx, ty, hit.z, hit.loose, s < steps end
    end
    return nil
end

-- Items land under the tiles that held the wood: a random column
-- from the tier's own list, so limb logs fall near the trunk,
-- branches under the branch ring, kindling at the twig fringe, and
-- the drop reads as a felled tree rather than a stamped square.
-- Every minted item goes into the shared ledger, id to kind, so
-- the forensic can keep our wood out of vanilla's count.
--
-- ---- PILES WHERE THEY LAND (2026-10-05) ----
-- Branches that land on the same tile lie there as one pile, a stack,
-- so a felled tree still lies strewn along its fall, a pile wherever its
-- wood came down, without an item for every branch: some 20 cleared
-- trees had left over a thousand. Where each branch lands is decided
-- exactly as before; only the counting per tile is new. Since SETTLING
-- (2026-10-12) a tile is counted on its real level, x, y and z, so a
-- pile is the wood that came to rest on that one tile. A pile holds at
-- most what a dwarf already carries as one item, a log: 5000 of volume
-- against a branch's 312 (BRANCH_ITEM_VOLUME), so sixteen, and a
-- seventeenth on the tile starts a second pile. Logs never stack and
-- are dropped one by one as ever.
--
-- Returns the units placed, which mint() checks against what it
-- asked for, and the items, which are piles for branches.
local LOG_VOLUME = 5000   -- a log, making-fuel-tuning.lua: "A log is 5000"

local function pile_cap()
    local v = 312
    pcall(function() v = tuning.T.BRANCH_ITEM_VOLUME or v end)
    return math.max(1, math.floor(LOG_VOLUME / v))
end

local function drop_batch(memo, item_type, subtype, mi, n, cols,
        kind, fall, st)
    local minted = _G.refinish_fuel_minted
    -- ---- THE STUMP AND THE HEIGHTS (SETTLING) ----
    -- sx, sy is where the fall starts and where a refused piece walks
    -- back to. Heights count from base, the anchor's level: the tree's
    -- body plane 0 (count_tree), where its canopy tiles' z offsets
    -- start. st tallies where pieces came to rest for mint()'s settle
    -- line, and may be nil.
    local sx, sy = memo.pos.x, memo.pos.y
    local base = (memo.tpos and memo.tpos.z) or memo.pos.z
    local cache = {}

    -- Where one item lands: its column from the fall, its level from
    -- the ground (SETTLING).
    local function landing()
        local dx, dy, oz = 0, 0, 0
        if cols and #cols > 0 then
            local o = cols[math.random(#cols)]
            local ox, oy = o[1], o[2]
            oz = o[3] or 0
            if fall and (fall.ux ~= 0 or fall.uy ~= 0) then
                -- Lay the tree down. Height above the anchor
                -- becomes distance along the fall, the radial
                -- offset keeps only its perpendicular part, so
                -- limb logs land base to mid, branches along
                -- the length, twigs at the far end: the path
                -- the canopy actually travelled.
                local dot = ox * fall.ux + oy * fall.uy
                dx = math.floor(fall.ux * oz
                    + (ox - dot * fall.ux) + 0.5)
                dy = math.floor(fall.uy * oz
                    + (oy - dot * fall.uy) + 0.5)
            else
                dx, dy = ox, oy
            end
        end
        local x, y = memo.pos.x + dx, memo.pos.y + dy
        local tx, ty, tz, loose, back = settle(x, y, base + oz, base,
            sx, sy, cache)
        if st then
            if not tx then
                st.lost = st.lost + 1
            elseif loose then
                st.loose = st.loose + 1
            elseif tz > base then
                st.up = st.up + 1
                st.high = math.max(st.high, tz - base)
            else
                st.level = st.level + 1
            end
            if back then st.back = st.back + 1 end
        end
        -- Nothing took it: the stump's own tile, at the fell's level.
        if not tx then return sx, sy, memo.pos.z end
        return tx, ty, tz
    end

    -- What goes down: one item each for logs; for branches, one pile
    -- per tile, up to pile_cap() each, in the order the tiles were hit.
    local drops = {}
    if kind == 'branch' then
        local at, order = {}, {}
        for _ = 1, n do
            local x, y, z = landing()
            local k = x .. ',' .. y .. ',' .. z
            if not at[k] then
                at[k] = { x = x, y = y, z = z, n = 0 }
                order[#order + 1] = k
            end
            at[k].n = at[k].n + 1
        end
        local cap = pile_cap()
        for _, k in ipairs(order) do
            local tile, left = at[k], at[k].n
            while left > 0 do
                local take = math.min(left, cap)
                drops[#drops + 1] = { x = tile.x, y = tile.y, z = tile.z,
                    n = take }
                left = left - take
            end
        end
    else
        for _ = 1, n do
            local x, y, z = landing()
            drops[#drops + 1] = { x = x, y = y, z = z, n = 1 }
        end
    end

    local made, items = 0, 0
    for _, d in ipairs(drops) do
        local ok = pcall(function()
            local created = dfhack.items.createItem(
                df.global.world.units.active[0],
                item_type, subtype, mi.type, mi.index)
            local item = created and created[1]
            if not item then error('createItem returned nothing') end
            if d.n > 1 then item.stack_size = d.n end
            -- Refused, the item already exists wherever createItem made
            -- it, so it goes rather than lie there; the pcall counts the
            -- miss and mint()'s SHORT warning names it.
            if not dfhack.items.moveToGround(item,
                    { x = d.x, y = d.y, z = d.z }) then
                dfhack.items.remove(item)
                error('moveToGround refused')
            end
            if minted then minted[item.id] = kind end
        end)
        if ok then
            made = made + d.n
            items = items + 1
        end
    end
    return made, items
end

-- ==========================================
-- FELL LIFECYCLE
-- ==========================================
-- Memo on first sight of the job, while the tree stands. Mint when
-- the job vanishes AND the tree is gone; a job that vanishes with
-- the tree still standing was cancelled and mints nothing.
-- ==========================================
local active_fells = {}

local function take_memo(job)
    local pos = { x = job.pos.x, y = job.pos.y, z = job.pos.z }
    -- ---- TIMED: WHERE A FELLED TREE'S TIME GOES ----
    -- 2026-09-30: felling spiked this module to hundreds of ms a second
    -- in the big modded world. find (the plant search) and body (the
    -- tile read) are timed here, the rest in mint(), and all of them
    -- reach the log on a DETAIL line after the per tree YIELD line. The
    -- fall read was the one: 3.2 seconds a tree (fall_vector).
    local t_find = os.clock()
    local pl, pass = locate_plant(pos)
    local ms_find = (os.clock() - t_find) * 1000
    if not pl then
        return { pos = pos, species = '?', no_plant = true }
    end
    local t_body = os.clock()
    local c, cols = count_tree(pl.tree_info, true)
    local ms_body = (os.clock() - t_body) * 1000
    -- ---- THE FIRST ID THIS FELL CAN OWN ----
    -- Taken while the tree stands: every log it drops will carry an id
    -- at or above this one (EVERY LEVEL THE WOOD CAN REACH).
    local first_item = nil
    pcall(function() first_item = df.global.item_next_id end)
    local memo = {
        pos     = pos,
        pass    = pass,
        tpos    = { x = pl.pos.x, y = pl.pos.y, z = pl.pos.z },
        species = species_of(pl),
        cap     = is_cap_species(pl),
        dim_x   = pl.tree_info.dim_x,
        dim_y   = pl.tree_info.dim_y,
        height  = pl.tree_info.body_height,   -- the read's reach (fall_vector)
        first_item = first_item,              -- this fell's first item id
        c       = c,
        cols    = cols,
        ms_find = ms_find,
        ms_body = ms_body,
    }
    return memo
end

local function mint(memo)
    if memo.no_plant then
        log('WARNING', string.format(
            'FellTree at %d,%d,%d matched no plant, nothing minted.',
            memo.pos.x, memo.pos.y, memo.pos.z), 'FELL')
        return
    end

    -- Cancelled, not felled: THAT exact tree still standing at its
    -- own anchor. And it says so, because the silent version of
    -- this check ate a highwood fell whole.
    local t_anchor = os.clock()
    local standing = memo.tpos and plant_at_anchor(memo.tpos, memo.species)
    local ms_anchor = (os.clock() - t_anchor) * 1000
    if standing then
        log('DETAIL', string.format(
            '%s at %d,%d,%d: fell job ended, tree still standing.'
            .. ' Cancelled, nothing minted.',
            memo.species, memo.pos.x, memo.pos.y, memo.pos.z), 'FELL')
        return
    end

    if not memo.c then
        log('WARNING', string.format(
            '%s at %d,%d,%d: anatomy unreadable, vanilla logs only.',
            memo.species, memo.pos.x, memo.pos.y, memo.pos.z), 'FELL')
        return
    end

    if memo.cap and not tuning.T.CAP_TREES_MINT_BRANCHES then
        log('DETAIL', string.format(
            '%s at %d,%d,%d: cap species, cap flesh is not branch'
            .. ' wood, vanilla logs only.',
            memo.species, memo.pos.x, memo.pos.y, memo.pos.z), 'FELL')
        return
    end

    local lg, br, kd = tuning.fell_drops(
        memo.c.heavy, memo.c.light, memo.c.twig)
    lg = math.floor(lg + 0.5)
    br = math.floor(br + 0.5)
    kd = math.floor(kd + 0.5)

    -- The one clutter switch that predates this system. Limb logs
    -- are the endowment itself and carry no off switch; both
    -- branch streams honour the switch, since both drop as
    -- branches.
    local branch_off = tuning.T.BYPRODUCTS
        and tuning.T.BYPRODUCTS.BRANCH == false
    if branch_off then
        br, kd = 0, 0
    end

    -- ---- WHAT TURNED THE BRANCHES DOWN, NAMED ----
    -- Canopy Branches (BRANCH_RATE, making-fuel-tuning.lua) is already
    -- in br and kd: fell_drops scales both branch streams, never the
    -- limb logs. Whatever turned the branches down rides on this tree's
    -- lines, so a tree that drops few branches, or none, never reads as
    -- a fault (added 2026-10-12 with the setting).
    local rate = tonumber(tuning.T.BRANCH_RATE) or 1
    local share = nil
    if branch_off then
        share = 'branches switched off in tuning'
    elseif rate < 1 then
        share = 'Canopy Branches at ' .. ((rate <= 0) and 'None'
            or string.format('%d%%', math.floor(rate * 100 + 0.5)))
    end

    if lg + br + kd == 0 then
        -- A bare tree, and a canopy whose branches came to nothing (the
        -- share above, or twigs short of one bundle), are said apart.
        local bare = 'no canopy'
        if memo.c.light + memo.c.twig > 0 then
            bare = string.format('%d light and %d twig tile(s) came to no whole'
                .. ' branch%s', memo.c.light, memo.c.twig,
                share and (' (' .. share .. ')') or '')
        end
        log('DETAIL', string.format(
            '%s at %d,%d,%d: %s, vanilla logs only.',
            memo.species, memo.pos.x, memo.pos.y, memo.pos.z, bare), 'FELL')
        return
    end

    local mi = wood_mat(memo.species)
    if not mi then
        log('WARNING', string.format(
            '%s at %d,%d,%d: no WOOD material, cannot mint canopy.',
            memo.species, memo.pos.x, memo.pos.y, memo.pos.z), 'FELL')
        return
    end

    -- Vanilla's own logs point the way this tree fell; our wood
    -- follows them down the same line.
    local t_fall = os.clock()
    local fn, fux, fuy = fall_vector(memo)
    local ms_fall = (os.clock() - t_fall) * 1000
    local fall = { ux = fux, uy = fuy }

    local cols = memo.cols or {}
    local made_lg, made_br, made_kd = 0, 0, 0
    local piles_br, piles_kd = 0, 0   -- branch piles (PILES WHERE THEY LAND)
    -- Where the pieces came to rest, for the settle line (SETTLING).
    local st = { level = 0, up = 0, high = 0, loose = 0, back = 0, lost = 0 }
    local t_items = os.clock()
    if lg > 0 then
        made_lg = drop_batch(memo, df.item_type.WOOD, -1, mi,
            lg, cols.heavy, 'log', fall, st)
    end
    if br + kd > 0 then
        local sub = find_tool('MAKING_FUEL_BRANCH')
        if sub then
            -- Light tile branches land under the branch ring, twig
            -- bundled branches at the canopy fringe: one item, two
            -- placements, true silhouette.
            if br > 0 then
                made_br, piles_br = drop_batch(memo, df.item_type.TOOL, sub,
                    mi, br, cols.light, 'branch', fall, st)
            end
            if kd > 0 then
                made_kd, piles_kd = drop_batch(memo, df.item_type.TOOL, sub,
                    mi, kd, cols.twig, 'branch', fall, st)
            end
        end
    end

    local ms_items = (os.clock() - t_items) * 1000

    local dir = 'unread'
    if fux ~= 0 or fuy ~= 0 then
        local ns = ''
        if fuy < -0.38 then ns = 'N'
        elseif fuy > 0.38 then ns = 'S' end
        local ew = ''
        if fux > 0.38 then ew = 'E'
        elseif fux < -0.38 then ew = 'W' end
        if ns .. ew ~= '' then dir = ns .. ew end
    end

    local short = ''
    if made_lg ~= lg or made_br ~= br or made_kd ~= kd then
        short = string.format('  SHORT: wanted %d/%d/%d', lg, br, kd)
    end
    log(short ~= '' and 'WARNING' or 'YIELD', string.format(
        '%s at %d,%d,%d (pass %d): trunk %d vanilla | canopy'
        .. ' %d heavy %d light %d twig -> %d logs, %d branches in %d pile(s)'
        .. ' (%d bundled twigs) | fell %s, %d logs read%s%s',
        memo.species, memo.pos.x, memo.pos.y, memo.pos.z,
        memo.pass or 0, memo.c.trunk, memo.c.heavy, memo.c.light,
        memo.c.twig, made_lg, made_br + made_kd, piles_br + piles_kd, made_kd, dir,
        fn, share and (' | ' .. share) or '', short), 'FELL')
    -- DETAIL: where this tree's pieces came to rest (SETTLING), one count
    -- per piece, so it adds up to the logs and branches wanted. WARNING
    -- when a piece found no column at all and was left on the stump tile.
    log(st.lost > 0 and 'WARNING' or 'DETAIL', string.format(
        '%s at %d,%d,%d: %d on the stump level, %d higher (up to +%d),'
        .. ' %d let go in open air at the stump level, %d stepped back'
        .. ' off a refusing column%s', memo.species, memo.pos.x,
        memo.pos.y, memo.pos.z, st.level, st.up, st.high, st.loose,
        st.back, (st.lost > 0) and string.format(
            ', %d found no column and lie on the stump tile', st.lost)
        or ''), 'SETTLE')
    -- DETAIL: where this tree's time went. Kept after it found the 3
    -- second fall read (2026-09-30), so a slow step names itself.
    log('DETAIL', string.format('%s at %d,%d,%d took ms: find %.1f, body'
        .. ' %.1f, anchor %.1f, fall %.1f, items %.1f', memo.species,
        memo.pos.x, memo.pos.y, memo.pos.z, memo.ms_find or -1,
        memo.ms_body or -1, ms_anchor, ms_fall, ms_items), 'TIMING')
end

-- ---- WHO WALKS THE LIST ----
-- RM's dispatcher walks the job list for every subscriber and hands
-- this file only the tree felling jobs. serve() is the work either way;
-- poll() is this file's own walk, kept for an RM without a dispatcher.
local FELL = df.job_type.FellTree
local function is_fell(_, job_type) return job_type == FELL end

local function ready()
    return dfhack.isMapLoaded() and _G.refinish_active and have_tuning()
end

local function serve(jobs)
    local current = {}
    for _, job in ipairs(jobs) do
        current[job.id] = true
        if not active_fells[job.id] then
            active_fells[job.id] = take_memo(job)
        end
    end
    for id, memo in pairs(active_fells) do
        if not current[id] then
            active_fells[id] = nil
            -- Thirty frames: long enough for vanilla's first
            -- wave of logs to land, since they are what the
            -- fall direction is read from, short enough that
            -- hauling has not touched them yet.
            dfhack.timeout(30, 'frames', function() mint(memo) end)
        end
    end
end

local function on_dispatch(jobs)
    if not ready() then return end
    local ok, err = pcall(serve, jobs)
    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

local function poll()
    if not ready() then return end
    local ok, err = pcall(function()
        local jobs = {}
        for _, job in utils.listpairs(df.global.world.jobs.list) do
            if job.job_type == FELL then jobs[#jobs + 1] = job end
        end
        serve(jobs)
    end)
    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

function start()
    active_fells = {}
    -- Session scoped ledger of everything this script mints, item
    -- id to kind. The forensic reads it to keep minted wood out of
    -- the vanilla count. Reset here so a recycle starts clean.
    _G.refinish_fuel_minted = {}
    -- ---- THE JOB POLL RIDES THE DISPATCHER ----
    -- RM's dispatcher walks the job list once per tick for every
    -- subscriber and hands this file only the jobs it asked for. With no
    -- dispatcher (an RM without refinish-loop-dispatch), or a subscription it
    -- refuses, this file's own loop runs exactly as it did. Whichever
    -- runs, the other is cleared, so a start after a start can never
    -- leave both serving the same jobs. paused = true
    -- because the old loop ran while paused as well, so nothing about when
    -- it runs changes.
    local api = _G.refinish_dispatch_api
    if api and api.subscribe and api.subscribe(REPEAT_KEY,
            { every = 10, jobs = is_fell, fn = on_dispatch, paused = true }) then
        repeatUtil.cancel(REPEAT_KEY)
    else
        repeatUtil.scheduleEvery(REPEAT_KEY, 10, 'frames', poll)
    end
    log('DETAIL', 'active. Completing fells from tree anatomy.', 'START')
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    -- Out of the dispatcher as well as repeat-util: whichever start()
    -- chose, stop() clears both.
    local api = _G.refinish_dispatch_api
    if api and api.unsubscribe then api.unsubscribe(REPEAT_KEY) end
    active_fells = {}
    log('DETAIL', 'terminated.', 'STOP')
end