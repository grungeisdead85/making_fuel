-- making-fuel-air-dry.lua  (v7)
-- =====================================================================
-- AIR DRYING
-- Mash cakes, straw bales and peat boulders convert to their dried
-- materials after DRY_DAYS wherever they sit. Dung piles dry or rot by
-- where they lie, and freeze in the cold (v6), and the rain takes them by
-- how much of it falls (v7). The kiln DRY reactions remain the pay-fuel
-- fast path.
--
-- v7 (2026-10-29) measures the rain. A rain gauge reads DF's weather
-- every in-game hour and keeps, cell by cell of DF's weather grid, how
-- long it has rained, with the fort (THE RAIN GAUGE). A pile under the
-- open sky takes the rain its own cell measured since the last poll, at a
-- chance per day of rain set from field figures (THE RAIN'S CHANCES), so
-- the climate decides how much washes away. v6 looked at the weather once
-- a poll, three days apart: a poll that met a rainy instant rained on a
-- pile for the whole poll, and one that met a dry instant rained on
-- nothing, however much had fallen. A crust now forms in two drying days,
-- as a pat's does in the sun (CRUST_DAYS); dried dung left on grass or
-- moss out of the sky keeps rotting there (MOSS, in THE RULES); a pile
-- seen for the first time counts only the time it has lain there (THE
-- SPAN, in THE DRYING COUNT). The poll's DUNG line counts dung as well as
-- piles and names the piles a job holds, and rain_census() reads out the
-- gauge: the rain cell by cell, what it does to dung, and what this
-- session lost against what that rain predicts.
--
-- v6 (2026-10-28) gives dung rules of its own, and retires the pooper's
-- cap on wet dung (making-fuel-pooper.lua). A pile under the open sky
-- can wash away in the rain until it has crusted; one on grass or moss
-- out of the sky, as in a cavern pasture, rots at a rate the player sets;
-- one anywhere else dries; one in the cold is frozen dung until it thaws,
-- and neither dries nor rots meanwhile; dried dung left out in the rain
-- slowly washes away. Dung dries by a count of its own drying days, kept
-- with the fort, rather than by its age. See DUNG: DRIES OR ROTS. Mash,
-- straw and peat dry as they did.
--
-- v5 (2026-10-13) dries peat into the peat tool. Dried peat is a tool
-- since then (making_fuel_tools.json, PEAT), so it stacks and bins as
-- no boulder can, and a boulder cannot turn into a tool in place: a
-- peat boulder that has dried is replaced by one peat tool of dried
-- peat, where it lay. The same replacement turns every dried peat
-- boulder a save still holds into the tool (sweep_dried_boulders),
-- once startup has finished at every module start (making_fuel.lua),
-- and by every poll. See THE PEAT TOOL and AFTER STARTUP, NOT DURING
-- IT, below.
--
-- Runs on the module's proven loop: repeat-util scheduleEvery in
-- 'days' mode, the pooper's scheduler and guards.
--
-- v4 staggers by TRUE ITEM AGE. start() probes whether items carry
-- an age field in this build and logs the mode. In age mode, an
-- item dries when its own age crosses the threshold: piles placed
-- at different times dry at different times, and drying survives
-- reloads because the item remembers, not this script. The age
-- unit is measured: the heartbeat prints the oldest wet age next
-- to the threshold, and its reading gave 120 a day (AGE_PER_DAY).
-- Without an age field, the v3 poll-clock runs
-- instead (synchronized, resets on reload) and says so. Dung left age
-- mode in v6: its age runs on through rain and frost, which hold its
-- drying back, so it keeps a count of its own (THE DRYING COUNT, in
-- DUNG: DRIES OR ROTS), started from its age.
--
-- Expected on first age-mode poll: everything already older than
-- the threshold dries at once, because it genuinely is that old.
-- Stagger shows from then on.
-- =====================================================================

--@ module = true

local repeatUtil = require('repeat-util')

local REPEAT_KEY = 'making-fuel-air-dry'
local POLL_DAYS  = 3

-- ---- THE DRYING TIME IS A PLAYER SETTING ----
-- It lives in making-fuel-tuning's T as DRY_DAYS, where the Making
-- Fuel page of the RM HUD writes each fort's choice, and it is
-- read once per poll so a change lands on the next one. Guarded like
-- the log composer: with no tuning file there is no drying time, and
-- the poll says so and dries nothing rather than guess one.
-- The shipped default is 28 days since 2026-10-09. It was 14, and in
-- play wet fuel dried too fast.
local tuning = nil
pcall(function() tuning = reqscript('making-fuel-tuning') end)
local function dry_days()
    return tuning and tuning.T and tuning.T.DRY_DAYS
end
local dry_missing_said = false

-- The share of wet dung on grass or moss out of the sky that rots before
-- it dries (v6): DUNG_ROT_MOSS in T, Dung Rot on Moss on the settings
-- page, read once per poll like the drying time. Since v7 dried dung left
-- there keeps rotting at the same pace. Without it no dung rots on moss;
-- the poll says so once (DUNG: DRIES OR ROTS).
local function dung_rot_moss()
    return tuning and tuning.T and tuning.T.DUNG_ROT_MOSS
end

-- wet inorganic id -> dried inorganic id
--
-- No MAKING_FUEL_DUNG since v6 (2026-10-28): dung dries or rots by its
-- own rules and its own count (DUNG: DRIES OR ROTS), and the poll walks
-- it beside these. It was the first row of this map.
local WET = {
    MAKING_FUEL_MASH  = 'MAKING_FUEL_MASH_DRIED',
    MAKING_FUEL_STRAW = 'MAKING_FUEL_STRAW_DRIED',
    PEAT              = 'MAKING_FUEL_PEAT_DRIED',
}

-- Tool swaps, run alongside the material swap. A tool's art lives on
-- its itemdef and cannot vary by material, so a dried cake only
-- LOOKS dried if the item changes subtype too. Keyed by the wet
-- tool. A tool with no entry keeps its shape, which is why a raw
-- dung pile still wears wet art: there is no dried pile itemdef.
-- Peat has no entry: wet peat is a boulder, not a tool, so it is
-- replaced by the peat tool instead (THE PEAT TOOL, below).
--
-- These are TOOL ids. WET above holds MATERIAL ids, and they are the
-- same words: a different thing each time. Change one and leave the
-- other.
local TOOL_SWAP = {
    MAKING_FUEL_STRAW      = 'MAKING_FUEL_STRAW_DRIED',
}

-- Age units per calendar day. MEASURED 2026-10-09 from the heartbeat:
-- the oldest wet item's age rose 360 on each poll, three game days
-- apart, so 120 a day, and DRY_DAYS counts true game days. Not ticks:
-- a day is 1200 ticks, which this comment guessed before the reading.
local AGE_PER_DAY = 120

local clock = {}     -- item id -> accumulated days (clock mode only)
local polls = 0
local age_mode = false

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
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'AIR_DRY'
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
-- SUBJECT is the correlation slot: POLL for the drying pass, DRY for
-- a single item, START for the lifecycle, SWEEP for the dried peat
-- boulders turned into peat (v5), DUNG for the dung rules (v6), GAUGE
-- for the rain gauge (v7).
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

-- Materials are resolved on every poll, not at start(): start ran
-- at the token call, before the engine injected anything, so the
-- module inorganics genuinely did not exist yet. Same lesson the
-- pooper's deferral comment records. Module start hooks have run
-- after the injects since (refinish-module-engine.lua, MODULES
-- START), but saved items keep the save's material indices until the
-- ledger remap after them, so the first poll waits for that (AFTER
-- STARTUP, NOT DURING IT); the poll still resolves its own.
local function resolve_map()
    local m = {}
    for wet, dry in pairs(WET) do
        local wi = dfhack.matinfo.find('INORGANIC:' .. wet)
        local di = dfhack.matinfo.find('INORGANIC:' .. dry)
        if wi and di then m[wi.index] = di.index end
    end
    return m
end

-- Tool key to subtype number, resolved fresh every poll. Adding one
-- tool key re-sorts every tool after it alphabetically, so these
-- numbers are not stable across versions of the module and must
-- never be cached across sessions. Prefer the struct's own subtype
-- field over the array position, the pooper's rule.
local function tool_subtypes()
    local want, by_id = {}, {}
    for wet, dry in pairs(TOOL_SWAP) do want[wet] = true want[dry] = true end
    for i, td in ipairs(df.global.world.raws.itemdefs.tools) do
        local ok, id = pcall(function() return td.id end)
        if ok and want[id] then
            local ok2, sub = pcall(function() return td.subtype end)
            by_id[id] = (ok2 and type(sub) == 'number' and sub >= 0) and sub or i
        end
    end
    local m = {}
    for wet, dry in pairs(TOOL_SWAP) do
        if by_id[wet] and by_id[dry] then m[by_id[wet]] = by_id[dry] end
    end
    return m
end

-- Write the dried material, and the dried subtype when one exists.
-- item_toolst.subtype may hold a pointer to the itemdef rather than
-- a plain number, so the write matches whatever is already in the
-- field instead of assuming which.
local function convert(it, mi, map, tmap)
    it.mat_index = map[mi.index]
    if not next(tmap) then return end
    if it:getType() ~= df.item_type.TOOL then return end
    local ok, sub = pcall(function() return it:getSubtype() end)
    if not ok or not tmap[sub] then return end
    local target = tmap[sub]
    local ok2, err = pcall(function()
        if type(it.subtype) == 'number' then
            it.subtype = target
        else
            it.subtype = df.global.world.raws.itemdefs.tools[target]
        end
    end)
    if not ok2 then
        -- WARNING: the item took its dried material but kept the wet
        -- tool, so its name and material disagree.
        log('WARNING', 'subtype write failed on item ' .. it.id .. ': ' .. tostring(err), 'DRY')
    end
    -- THE TOOL WASH'S KEPT RECORD (refinish-tool-wash.lua, THE RULE IT
    -- RESTS ON): an item that changed which owned tool it is gets listed,
    -- so the next opening of the options screen reads it again, and a
    -- save from that menu carries its dried tool. The table exists only
    -- while the tool wash keeps a record.
    local touched = _G.refinish_tool_wash_touched
    if ok2 and touched then touched[it.id] = true end
end

-- ==========================================
-- THE PEAT TOOL (v5, 2026-10-13)
-- ==========================================
-- Dried peat is the peat tool in the dried peat material
-- (making_fuel_tools.json, PEAT; making_fuel_materials.json,
-- PEAT_DRIED), so it stacks and bins. A boulder never bins, so dried
-- peat stored as boulders took a tile each. The material is named
-- "dried", so the item reads "dried peat", and its stockpile row is
-- relabelled "dried peat" (making_fuel.lua, MATERIALS NAMED FOR THEIR
-- FORM).
--
-- Nothing else about dried peat moves. One peat boulder dries into one
-- tool, as it dried into one boulder, and every dried peat reaction
-- takes one tool where it took one boulder (CHAR_PEAT_DRIED,
-- ASH_PEAT_DRIED, RETORT_PEAT_DRIED); DRY_PEAT at the kiln makes the
-- tool. The tool is 1250 at density 904 where the boulder was 10000 at
-- 113, the same size times density, so its weight and the retort's
-- liquid are what they were (making-fuel-tuning.lua, DRY_FRACTION, cut
-- peat). The size is the bin's: four peat to a bin (DOES PEAT FIT A
-- BIN). It shipped as 2825 at 400 (2026-10-13), two to a bin.
--
-- A BOULDER CANNOT BECOME A TOOL IN PLACE. The dung, mash and straw
-- swaps write a material (and a straw bale's subtype) onto the item
-- they already are; a boulder and a tool are different item classes.
-- So a boulder is replaced: a tool is made, put where the boulder is,
-- and only then is the boulder removed (replace_with_peat).
--
-- WHERE THE TOOL GOES. Made the way RM hands items back
-- (making-fuel-access.lua, hand_back_stack; refinish-melt.lua,
-- make_bar): createItem, then into the building holding the boulder
-- (TEMP, a building item for haulers, as a workshop's products are),
-- or onto its tile, or into its container. The container move is
-- checked once made, because moveToContainer was recorded silently
-- failing on created items (RM_Native_Item_Creation_Reference.md,
-- section 3). The tool goes where the boulder was or nowhere: when it
-- cannot, it is removed and the boulder waits. Forbidden, dump and
-- hidden carry over from the boulder.
--
-- LEFT ALONE, and why (hold_reason):
--   built    part of a building or construction until taken down. A
--            wet one there still dries in place, as every wet item did
--            before v5, and is swept once it comes out.
--   job      a job holds it, and the job decides its fate.
--   carried  a unit holds it.
--   trader   a caravan's.
--   encased  frozen into ice, which a new item would not be.
--   stuck    its tool could not be placed earlier this session.
--   gone     DF is removing it already.
-- All but built and gone wait, and a later pass tries again.
--
-- COLLECT FIRST, REPLACE AFTER. Making and removing items moves the
-- entries of the vectors being walked, so a walk that replaced as it
-- went could pass items over. Every pass collects, then replaces.
-- ==========================================
local PEAT_TOOL  = 'MAKING_FUEL_PEAT'   -- the tool's full id: prefix and key
local PEAT_WET   = 'PEAT'               -- vanilla's id, kept by inorganic_making_fuel.txt
local PEAT_DRIED = WET[PEAT_WET]        -- MAKING_FUEL_PEAT_DRIED, its pair in WET

-- One line per fault per session rather than one per poll. start() and
-- a new cycle's sweep clear it.
local said = {}
local function log_once(key, typ, msg, subject)
    if said[key] then return end
    said[key] = true
    log(typ, msg, subject)
end

-- Boulders whose tool could not be placed, by item id, so a pass does
-- not make and remove a tool for each of them every time. A new
-- session tries them all again.
local stuck = {}

-- The tool and both peat materials, resolved on every call and never
-- kept: a data cycle can move all three, the reason tool_subtypes and
-- resolve_map resolve per poll. The struct's own subtype field is
-- preferred over the array position, the pooper's rule. size is the
-- tool's own, for the bin line (DOES PEAT FIT A BIN).
local function resolve_peat()
    local p = {}
    pcall(function()
        local w = dfhack.matinfo.find('INORGANIC:' .. PEAT_WET)
        local d = dfhack.matinfo.find('INORGANIC:' .. PEAT_DRIED)
        p.wet = w and w.index or nil
        p.dried = d and d.index or nil
    end)
    pcall(function()
        for i, td in ipairs(df.global.world.raws.itemdefs.tools) do
            if td.id == PEAT_TOOL then
                local ok, sub = pcall(function() return td.subtype end)
                p.sub = (ok and type(sub) == 'number' and sub >= 0) and sub or i
                p.size = td.size
                return
            end
        end
    end)
    p.ok = p.dried ~= nil and p.sub ~= nil
    return p
end

-- Why a peat boulder stays where it is, or nil when it can be replaced
-- now (LEFT ALONE, above).
local function hold_reason(it)
    local f = it.flags
    if f.removed or f.garbage_collect then return 'gone' end
    if f.in_building or f.construction then return 'built' end
    if f.in_job then return 'job' end
    if f.trader then return 'trader' end
    if f.encased then return 'encased' end
    if dfhack.items.getHolderUnit(it) then return 'carried' end
    if stuck[it.id] then return 'stuck' end
    return nil
end

-- How a due wet peat boulder dries: 'replace' with the tool now, 'swap'
-- in place when it is built into something (as before v5), 'wait' when
-- held or while the tool does not resolve, 'skip' when DF is removing it.
local function peat_how(it, p)
    local why = hold_reason(it)
    if why == 'built' then return 'swap' end
    if why == 'gone' then return 'skip' end
    if why or not p.ok then return 'wait' end
    return 'replace'
end

-- One boulder into one peat tool of dried peat, where the boulder was
-- (WHERE THE TOOL GOES). Returns true, or false and where it failed.
local function replace_with_peat(it, p)
    -- Where the boulder is, read before anything changes.
    local cont = dfhack.items.getContainer(it)
    local bld = (not cont) and dfhack.items.getHolderBuilding(it) or nil
    local x, y, z = dfhack.items.getPosition(it)
    if not (cont or bld or x) then return false, 'nowhere' end

    local made = nil
    pcall(function()
        local list = dfhack.items.createItem(df.global.world.units.active[0],
            df.item_type.TOOL, p.sub, 0, p.dried)
        made = type(list) == 'table' and list[1] or nil
        -- One tool asked for: anything more createItem hands back goes,
        -- as RM's other hand backs do (refinish-melt.lua, make_bar).
        for i = 2, (type(list) == 'table' and #list or 0) do
            pcall(function() dfhack.items.remove(list[i]) end)
        end
    end)
    if not made then return false, 'not made' end

    local placed, where = false, 'ground'
    pcall(function()
        if cont then
            where = 'container'
            dfhack.items.moveToContainer(made, cont)
            local now = dfhack.items.getContainer(made)
            placed = now ~= nil and now.id == cont.id
        elseif bld then
            where = 'building'
            placed = dfhack.items.moveToBuilding(made, bld,
                df.building_item_role_type.TEMP, false)
        else
            placed = dfhack.items.moveToGround(made, { x = x, y = y, z = z })
        end
    end)
    if not placed then
        pcall(function() dfhack.items.remove(made) end)
        stuck[it.id] = true
        return false, where
    end

    pcall(function()
        made.flags.forbid = it.flags.forbid
        made.flags.dump   = it.flags.dump
        made.flags.hidden = it.flags.hidden
    end)

    -- The boulder goes last. If it will not, the tool goes instead:
    -- both left would double the peat.
    local removed = false
    pcall(function() removed = dfhack.items.remove(it) ~= false end)
    if not removed then
        pcall(function() dfhack.items.remove(made) end)
        stuck[it.id] = true
        return false, 'boulder kept'
    end
    return true
end

-- ==========================================
-- DRIED PEAT BOULDERS BECOME PEAT (v5)
-- ==========================================
-- Every dried peat boulder in the fort, replaced by a peat tool (THE
-- PEAT TOOL, above): what a save from before v5 holds, and any boulder
-- a job, a unit or a building held when the last pass came by. Nothing
-- takes a dried peat boulder any more, so left alone they sit dead.
--
-- Global, so reqscript exposes it. sweep_after_startup calls it with
-- new_cycle set once startup has finished, at every module start and
-- whether or not air drying is on (making_fuel.lua); the poll calls it
-- after every drying pass. Returns made, waiting.
-- ==========================================
local WAIT_WORDS = {
    job       = 'in a job',
    carried   = 'carried',
    trader    = "a trader's",
    encased   = 'frozen in',
    stuck     = 'could not be placed earlier',
    container = 'in a container that would not take the tool',
    building  = 'in a building that would not take the tool',
    ground    = 'on a tile that would not take the tool',
    nowhere   = 'nowhere on the map',
    ['not made']     = 'no tool was made',
    ['boulder kept'] = 'the boulder would not go',
    error     = 'stopped by an error',
}

-- ---- DOES PEAT FIT A BIN ----
-- Binning is why dried peat became a tool. SEEN in play 2026-10-13: at
-- size 2825 a bin held 2 peat, the number this line reads off the bin's
-- capacity (dfhack.items.getCapacity, 6000) over the tool's size. A bin
-- fills by volume, not by count, so the tool was cut to 1250 to fit
-- four (THE PEAT TOOL). The first sweep of a cycle reads a bin in the
-- fort and says, at DETAIL, how many peat it takes by
-- volume. Read only: nothing is decided off it here.
local fit_said = false
-- Peat the sweeps made this cycle. The first poll's sweep runs straight
-- after the start sweep, and must not report an empty fort the start
-- sweep has just emptied.
local made_cycle = 0
local function log_bin_fit(p)
    if fit_said then return end
    fit_said = true
    local cap = nil
    pcall(function()
        cap = dfhack.items.getCapacity(df.global.world.items.other.BIN[0])
    end)
    if not cap then
        log('DETAIL', 'no bin in the fort to measure a peat against.', 'SWEEP')
    elseif not (p.size and p.size > 0) then
        log('DETAIL', ('a bin holds %d; the peat tool has no size to measure.')
            :format(cap), 'SWEEP')
    else
        log('DETAIL', ('a bin holds %d and one peat is %d, so a bin takes %d'
            .. ' peat by volume.'):format(cap, p.size, cap // p.size), 'SWEEP')
    end
end

function sweep_dried_boulders(new_cycle)
    if new_cycle then said, stuck, fit_said, made_cycle = {}, {}, false, 0 end
    if not dfhack.isMapLoaded() then return 0, 0 end
    local p = resolve_peat()
    if not p.ok then
        -- WARNING: dried peat boulders stay boulders, which nothing
        -- takes, until the tool and the material both resolve.
        log_once('peat:unresolved', 'WARNING', ('%s or %s did not resolve, so'
            .. ' no peat dries and no dried peat boulder becomes peat.')
            :format(PEAT_TOOL, PEAT_DRIED), 'SWEEP')
        return 0, 0
    end
    log_bin_fit(p)

    -- COLLECT FIRST, REPLACE AFTER.
    local todo, left, built, found = {}, {}, 0, 0
    pcall(function()
        for _, it in ipairs(df.global.world.items.other.BOULDER) do
            if it.mat_type == 0 and it.mat_index == p.dried then
                local ok_w, why = pcall(hold_reason, it)
                if not ok_w then why = 'error' end
                if why ~= 'gone' then found = found + 1 end
                if not why then
                    todo[#todo + 1] = it
                elseif why == 'built' then
                    built = built + 1
                elseif why ~= 'gone' then
                    left[why] = (left[why] or 0) + 1
                end
            end
        end
    end)

    local made = 0
    for _, it in ipairs(todo) do
        local ok_r, done, where = pcall(replace_with_peat, it, p)
        if ok_r and done then
            made = made + 1
        else
            if not ok_r then
                -- WARNING: this boulder stays; the error says why.
                log_once('sweep:error', 'WARNING', 'replacing a dried peat'
                    .. ' boulder failed: ' .. tostring(done), 'SWEEP')
            end
            local why = ok_r and where or 'error'
            left[why] = (left[why] or 0) + 1
        end
    end

    local waiting, parts = 0, {}
    for why, n in pairs(left) do
        waiting = waiting + n
        parts[#parts + 1] = ('%d %s'):format(n, WAIT_WORDS[why] or why)
    end
    table.sort(parts)
    if built > 0 then
        parts[#parts + 1] = ('%d built into something'):format(built)
    end

    made_cycle = made_cycle + made
    if found == 0 and made_cycle == 0 then
        -- Silence is a finding: said once a cycle, so a quiet sweep is
        -- not mistaken for one that never ran. Not once a sweep this
        -- cycle has made peat: its INFO line already said what happened.
        log_once('sweep:none', 'DETAIL', 'no dried peat boulders in the fort.',
            'SWEEP')
    end
    if made > 0 then
        log('INFO', ('%d dried peat boulder(s) became peat, which stacks and'
            .. ' bins.'):format(made), 'SWEEP')
    end
    if #parts > 0 then
        log('DETAIL', 'dried peat boulders left as they are: '
            .. table.concat(parts, ', ') .. '.', 'SWEEP')
    end
    return made, waiting
end

-- ==========================================
-- DUNG: DRIES OR ROTS (v6, 2026-10-28)
-- ==========================================
-- WHY. Grazers drop dung for as long as they graze, and until v6 the one
-- check on it was a cap on the wet piles the map could hold at once
-- (MAX_DUNG, making-fuel-pooper.lua, retired with v6): dried dung was
-- never counted, and at the cap the animals held it in. SEEN in play
-- 2026-10-28: a fort with a herd of hundreds held 12,000 dung after 13
-- years, used by the kiln alone. Now dung dries or rots by where it lies,
-- as a real pat does, so what drops is balanced by what is lost.
--
-- THE PAT, AS MEASURED. Its fate is decided in its first days. In the sun
-- a fresh pat skins over, and the skin thickens to a crust within about
-- 48 hours (Sinton et al. 2007, cattle faeces on pasture at Lincoln, New
-- Zealand). Rain in those days stops the crust: 14 mm in the two days
-- after one June deposition did, pats caught by heavy rain early were gone
-- within two weeks, and an extended dry spell left pats still there 9 to
-- 12 months later (Uppsala, Sweden, 1998 to 2000; Acta Veterinaria
-- Scandinavica, 2003). Crusted, a pat wears away over months: 5 to 6 at
-- Lincoln, through every season; 61 to 71 days in a South Dakota summer
-- with insects at work, 100 to 104 with them kept out (Pecenka and
-- Lundgren 2018, PMC6054869); dried to hard cakes on Australian pastures
-- without dung beetles, months, even years (CSIRO's dung beetle program).
-- HOW OFTEN IT RAINS: 11 percent of the time near-globally, nearer 8 over
-- land, below 4 in arid regions and over 30 in the tropical convergence
-- zones, read from hourly records (Trenberth and Zhang 2018).
--
-- THE RULES, at every poll, for each dung pile no job holds:
--   FROZEN   at or below FREEZE_AT a wet pile is frozen dung, the material
--            MAKING_FUEL_DUNG_FROZEN, and neither dries nor rots; it is
--            dung again at the first poll it is warmer. The material is the
--            only way to show it: dung is stone to DF (SOIL class, melting
--            point 60001), so DF never calls it frozen itself. No reaction
--            takes frozen dung: it waits for the thaw. The pile's own
--            temperature decides, as DF keeps it. How cold DF lets a pile
--            lying out in a freezing biome get is not measured yet:
--            dung_census prints the piles' temperatures.
--   SKY      on a tile open to the sky (the tile's outside flag, DF's
--            SKY_VIEW), a pile takes the rain its weather cell measured
--            since the last poll (THE RAIN GAUGE), and may wash away at a
--            chance per day of rain: RAIN_ROT_FRESH for a fresh pile,
--            falling to RAIN_ROT_CRUST as it dries through its first
--            CRUST_DAYS, the crust. The rain's time does not count toward
--            its drying. So the climate decides: the wetter the biome, the
--            more rain falls on a pile, the longer it stays uncrusted, and
--            the more washes away. Until v7 a pile was rained on only at a
--            poll that found rain falling at that instant, and then for the
--            whole poll.
--   MOSS     on grass or moss out of the sky (a tile of tiletype material
--            GRASS_LIGHT, GRASS_DARK, GRASS_DRY or GRASS_DEAD), as in a
--            cavern pasture: damp ground. The share DUNG_ROT_MOSS of a wet
--            pile there rots before it dries, spread evenly over the drying
--            time; the rest dries. Dried dung left there keeps rotting at
--            the same pace (v7): at the default, a half over 28 days, a
--            dried pile there lasts 40 days on average. Until v7 dried dung
--            kept on moss, so an untended cavern pasture gathered dried dung
--            without end. The default sits near what dung loses with no
--            insects at it: caged pats lost about 45 percent of their organic
--            matter in 42 days (Pecenka and Lundgren 2018), a third over a 28
--            day drying time at that pace. Those dried in the sun as they
--            went; damp ground is taken to keep the pace up.
--   SHELTER  anywhere else: bare or built floor out of the sky, in a
--            container, in a building. It dries.
-- Dried dung left under the open sky washes away at RAIN_ROT_DRIED a day
-- of rain. Out of the rain and off the damp it keeps.
--
-- UNDERGROUND WAS THE QUESTION. A pasture moved underground is out of the
-- rain, and if dung always dried there the balance would go with it:
-- pure air drying again. Moss is the damp, so dung on moss rots some, and
-- a floor grazed or built bare dries it all.
--
-- THE DRYING COUNT. Each wet or frozen pile has a count of its drying
-- days, kept with the fort (COUNTS, KEPT WITH THE FORT), and dries when
-- the count reaches the drying time. A pile with no count yet starts from
-- its age (AGE_PER_DAY), so a pile from before v6 keeps the drying it
-- had, as v4 dried it; in clock mode (no age field) it starts at none.
-- THE SPAN (v7): a pile seen for the first time lay through as much of the
-- time since the last poll as its age covers, and that span is all it
-- dries, and all the rain and rot it takes, this poll. v6 started it from
-- its age and then added the whole gap as well, so a pile a day old at its
-- first poll counted four days.
--
-- TIME, NOT POLLS. A poll moves each count on by the game time since the
-- last poll, scales the damp's rot by that time, and takes the rain the
-- gauge measured over it, so a poll that comes early dries and rots
-- nothing twice: scheduleEvery calls the poll at once at every start
-- (AFTER STARTUP, NOT DURING IT), and RM restarts this module at every
-- save. A gap counts at most MAX_GAP_DAYS: with Air Drying off nothing
-- dries, rots or freezes, and switched back on a season later it does not
-- catch up a season at once.
-- ==========================================
local DUNG_IDS = { wet = 'MAKING_FUEL_DUNG', frozen = 'MAKING_FUEL_DUNG_FROZEN',
                   dried = 'MAKING_FUEL_DUNG_DRIED' }

-- Water's melting point: the builtin WATER material's heat.melting_point,
-- 10000 (df_data_reference, vanilla_water_builtin_path_map.txt). DF keeps
-- an item's temperature in the same units; a fort's rooms sit at 10040
-- (RM_Hide_Wing_Lessons.md).
local FREEZE_AT = 10000

-- ---- THE RAIN'S CHANCES (v7) ----
-- A chance per day of rain on the pile, over_spans(chance, days of rain),
-- the days of rain being what its weather cell measured since the last
-- poll (THE RAIN GAUGE). Set from THE PAT's outcomes over the rain that
-- falls in them, taking rain over land at 8 percent of the time:
--   RAIN_ROT_FRESH 0.50. Heavy rain early takes an uncrusted pat within
--     two weeks. Taken as rain a quarter of the time, that is about four
--     days of rain, which at 0.50 leave one pat in 16.
--   RAIN_ROT_CRUST 0.20. Lincoln's crusted pats lasted 5 to 6 months: 13
--     days of rain at 8 percent, which at 0.20 leave one pat in 19.
--   RAIN_ROT_DRIED 0.20, the crust's: a dried pile is a crusted one dried
--     through, and nothing in THE PAT tells the two apart in the rain.
-- What that makes of piles under the open sky, by how much of the time it
-- rains, at the default 28 days' drying (MODELLED 2026-10-29, within three
-- points of a simulation of these polls; rain_outcomes works it out):
--   rain  2%:  2% wash away before they crust, 13% before they dry, and a
--              dried pile lasts 8 months on average
--   rain  8%:  7%, 44% and 2 months
--   rain 30%: 31%, 94% and 2 weeks
-- An untended open pasture of 100 grazers then holds about 555 piles at 2
-- percent rain, 135 at 8 and 31 at 30. How often DF itself rains is what
-- the gauge measures (rain_census): where it rains more or less often than
-- the world does, these outcomes move with it.
-- Until v7 these were chances per rainy poll of POLL_DAYS: 0.50 fresh,
-- 0.05 crusted and 0.02 dried, starting positions from THE PAT before DF's
-- rain was measured. At 8 percent rain they took 9 percent of piles before
-- they dried, and a dried pile under the open sky lasted 5.6 years.
local RAIN_ROT_FRESH = 0.50   -- a day of rain on a fresh pile, no crust yet
local RAIN_ROT_CRUST = 0.20   -- a day of rain on a pile with its crust whole (CRUST_DAYS)
local RAIN_ROT_DRIED = 0.20   -- a day of rain on a dried pile left out in it

-- How many drying days a pile takes to crust over: two, the 48 hours a pat
-- takes in the sun (THE PAT). Rain holds the drying back (SKY, in THE
-- RULES), so a wet spell keeps a pile uncrusted for as long as it lasts,
-- as Uppsala's June rain kept its pats. Until v7 the crust took the first
-- third of the drying time (CRUST_SHARE, 1 / 3), nine days at the default
-- 28, against the per-rainy-poll chances. MODELLED 2026-10-28 with those,
-- piles under the open sky at the default drying time, rain at a share of
-- polls: 0.05 lost 6%, 0.10 lost 12%, 0.25 lost 31%, 0.33 lost 42% and 0.50
-- lost 64%. With the crust over the whole drying time those read 13%, 24%,
-- 56%, 69% and 89%, which emptied any wet biome's pastures.
local CRUST_DAYS = 2

local DAY_TICKS    = 1200     -- a game day (DFHack World.cpp, ReadCurrentDay)
local YEAR_TICKS   = 403200   -- a game year (DFHack EventManager.cpp, ticksPerYear)
local MAX_GAP_DAYS = 2 * POLL_DAYS

-- The tiletype materials that read as grass or moss (MOSS, above), by
-- their enum names, guarded so a name this DF lacks drops out.
local GRASS = {}
for _, name in ipairs({ 'GRASS_LIGHT', 'GRASS_DARK', 'GRASS_DRY', 'GRASS_DEAD' }) do
    local ok, v = pcall(function() return df.tiletype_material[name] end)
    if ok and v ~= nil then GRASS[v] = true end
end

-- DF's rain and snow, weather_type Rain and Snow (df-structures: None,
-- Rain, Snow).
local RAIN, SNOW = 1, 2
pcall(function() RAIN, SNOW = df.weather_type.Rain, df.weather_type.Snow end)

-- ---- COUNTS, KEPT WITH THE FORT ----
-- The drying counts, item id = days, and the game time of the last poll,
-- in this fort's site data under DUNG_SITE_KEY as one line of text,
-- T<ticks>;<id>=<days>;..., written at the end of every poll and read at
-- the first poll after a start. Text of its own rather than a table
-- through saveSiteData: DFHack's JSON reader goes character by character,
-- and the tool wash measured what that costs a large record
-- (refinish-tool-wash.lua, THE RECORD'S STORAGE: ONE LAYER). An item keeps
-- its id for life and through a save, so a count follows its pile through
-- a reload. DFHack keeps site data in memory and writes it with the save
-- (Lua API, Persistent configuration storage), so a write a poll costs
-- no disk.
local DUNG_SITE_KEY = 'making_fuel_dung_drying'
local counts = nil     -- item id -> drying days; nil until read this start
local last_t = nil     -- the last poll's game time, in ticks; nil until read

-- This session's totals, for dung_census and rain_census. start() begins
-- them. The x_ totals are the chances the rain or the damp took each pile
-- with, summed pile by pile: what the rain and damp a session met predict,
-- to set against what they took (v7).
local function new_tally()
    return { dried = 0, froze = 0, thawed = 0, rain = 0, rotted = 0, dried_rain = 0,
             dried_rotted = 0, x_rain = 0, x_rotted = 0, x_dried_rain = 0,
             x_dried_rotted = 0 }
end
local session = new_tally()

local function now_ticks()
    return dfhack.world.ReadCurrentYear() * YEAR_TICKS + dfhack.world.ReadCurrentTick()
end

-- Reads the counts and the last poll's time from the fort. Returns how
-- many counts it read.
local function read_counts()
    counts, last_t = {}, nil
    local raw = nil
    pcall(function() raw = dfhack.persistent.getSiteDataString(DUNG_SITE_KEY) end)
    if type(raw) ~= 'string' or raw == '' then return 0 end
    last_t = tonumber(raw:match('^T(%d+)'))
    local n = 0
    for id, days in raw:gmatch('(%d+)=([%d%.]+)') do
        counts[tonumber(id)] = tonumber(days)
        n = n + 1
    end
    return n
end

local function write_counts(t)
    local parts = { ('T%d'):format(t) }
    for id, days in pairs(counts) do
        parts[#parts + 1] = ('%d=%.2f'):format(id, days)
    end
    local ok, err = pcall(dfhack.persistent.saveSiteDataString, DUNG_SITE_KEY,
        table.concat(parts, ';'))
    if not ok then
        -- WARNING: the counts hold for this session, but a reload starts
        -- every pile from its age again.
        log_once('dung:write', 'WARNING', 'the drying counts could not be kept with the'
            .. ' fort: ' .. tostring(err) .. '. A reload starts every pile from its age'
            .. ' again.', 'DUNG')
    end
end

-- The three dung materials, resolved on every poll and never kept, as
-- resolve_map's are. role answers a material index with 'wet', 'frozen'
-- or 'dried'. ok once wet and dried resolve; frozen is optional, and
-- without it nothing freezes (the poll says so once).
local function resolve_dung()
    local d = { role = {} }
    for role, id in pairs(DUNG_IDS) do
        local info = nil
        pcall(function() info = dfhack.matinfo.find('INORGANIC:' .. id) end)
        if info then
            d[role] = info.index
            d.role[info.index] = role
        end
    end
    d.ok = d.wet ~= nil and d.dried ~= nil
    if not d.ok then d.role = {} end
    return d
end

-- A pile left as it is this poll: a job holds it, and the job decides its
-- fate; or a caravan's; or built into something; or DF is removing it.
local function dung_held(it)
    local f = it.flags
    return f.in_job or f.trader or f.construction or f.in_building
        or f.removed or f.garbage_collect
end

-- Where a pile lies, for THE RULES: 'sky', 'moss' or 'shelter'. Only an
-- item on the ground lies on a tile: one in a container, a building or a
-- unit's hands is sheltered.
local function place_of(it)
    if not it.flags.on_ground then return 'shelter' end
    local p = it.pos
    local des = dfhack.maps.getTileFlags(p.x, p.y, p.z)
    if des and des.outside then return 'sky' end
    local tt = dfhack.maps.getTileType(p.x, p.y, p.z)
    if tt and GRASS[df.tiletype.attrs[tt].material] then return 'moss' end
    return 'shelter'
end

-- ==========================================
-- THE RAIN GAUGE (v7, 2026-10-29)
-- ==========================================
-- WHY. Until v7 the rain on a pile was one look at the weather a poll,
-- three days apart: rain_anywhere read DF's weather grid, one read so a dry
-- poll asked no tile, and rain_at the weather of the pile's own tile
-- (DFHack's getCurrentWeather). A poll that met a dry instant rained on
-- nothing, however much had fallen, and one that met rain rained on every
-- pile under the sky for the whole poll. That came out right over a long
-- run, but the miss fell on every pile on the map at once, so no number of
-- piles evened it out: with rain 5 percent of the time, in spells shorter
-- than a poll, about 62 percent of months had no poll that saw any of it.
-- And nothing measured how often DF rains, so the chances could not be set
-- against it (THE RAIN'S CHANCES).
--
-- THE GRID. DF keeps its weather as a 5 by 5 grid of world tiles,
-- df.global.current_weather[x][y], each None, Rain or Snow (df-structures,
-- cur_weather), from one world tile west and north of the map's own to
-- three east and south. A tile on the map takes the weather of the cell
-- its biome region lies in, which can be a neighbouring world tile: the
-- cell's x is the biome region's x (getTileBiomeRgn) less the map's own
-- world tile's, plus one, and the same for y; the map's world tile is its
-- corner, world.map.region_x and region_y, over 16 (DFHack Maps.cpp,
-- getCurrentWeather, which reads the same cell). It takes no account of
-- depth, so only a tile open to the sky is rained on. Only the few cells
-- under the map's own biomes matter; the rest lie off it, which is why
-- v6's "rain on the map yes" could be rain on a neighbour.
--
-- THE READING. Every GAUGE_TICKS, an in-game hour, the gauge reads all 25
-- cells. The game time since its last reading goes to the rain, or the
-- snow, of each cell that last reading found raining or snowing: game
-- time, so a reading that comes late or early counts what passed. A gap
-- longer than GAUGE_MAX_TICKS, while the gauge was not running, counts as
-- neither weather nor measured time. It runs on RM's dispatcher, unpaused
-- only, or on a 'ticks' loop of its own without one.
--
-- WHAT IT KEEPS, cell by cell, in this fort's site data under
-- GAUGE_SITE_KEY: the rain since the last poll, which the poll takes and
-- clears (gauge_take); and the fort's running totals, for rain_census: the
-- time measured, the time it rained and snowed, the rain spells begun and
-- the longest, and the rain and the time measured by season. Written at
-- every reading, so a save finds it current whenever it comes: DFHack
-- writes a save's site data at the start of the frame the save is asked
-- for, before RM stops anything, and at a map unload site data can no
-- longer be written (refinish-save-hook.lua, WHEN DFHACK WRITES ITS DATA).
-- A write is one line of about 1,500 characters into DFHack's memory, no
-- disk (COUNTS, KEPT WITH THE FORT).
--
-- DF'S OWN CADENCE is not documented: nothing found says how often DF
-- changes its weather or how long its rain lasts (the DF wiki's Weather and
-- Rain pages say only that rain falls occasionally). DF keeps a weather
-- timer, df.global.weathertimer (df-structures). For the session the gauge
-- watches it: how often it rose and fell between readings, and whether the
-- weather changed in a reading where it rose. The weather changes of the
-- map's own cells go to the log at DETAIL with the timer beside them, the
-- first GAUGE_LOG_MAX of a session, so the timer's part in DF's weather can
-- be read off a session's log.
-- ==========================================
local GAUGE_KEY       = 'making-fuel-air-dry-gauge'  -- its subscription, or its loop
local GAUGE_SITE_KEY  = 'making_fuel_rain_gauge'     -- its record in the fort's site data
local GAUGE_TICKS     = 50                -- between readings: an hour of a 1200 tick day
local GAUGE_MAX_TICKS = 10 * GAUGE_TICKS  -- the longest gap one reading counts
local GAUGE_LOG_MAX   = 60                -- the map's weather changes logged a session
local SEASON_TICKS    = YEAR_TICKS // 4   -- three months of 28 days
local CELLS           = 25                -- the 5 by 5 grid, cell x * 5 + y
local SEASONS      = { [0] = 'spring', 'summer', 'autumn', 'winter' }
local WEATHER_WORD = { [0] = 'clear', 'rain', 'snow' }

-- The gauge, read from the fort's site data at its first use after a start
-- (gauge_ready) and written at every reading. Ticks throughout:
--   t     the game time of the last reading
--   w[i]  each cell's weather at that reading, None, Rain or Snow; nil
--         until read
--   p[i]  the rain since the last poll, which the poll takes
--   n     the time measured in this fort
--   r[i]  rain, all told; s[i] snow, all told
--   k[i]  rain spells begun; l[i] the longest; u[i] the one under way
--   a[q]  the time measured in each season, 0 spring to 3 winter;
--         b[q][i] the rain in it
local G = nil
local gauge_on = nil   -- how the gauge runs this start: 'dispatcher', 'loop' or nil

-- The session's watch on DF'S OWN CADENCE, and the map's own cells, found
-- once a session (map_cells). start() begins it.
local watch = nil
local function new_watch()
    return { readings = 0, rises = 0, falls = 0, rise_t = nil, rise_sum = 0,
             rise_n = 0, changes = 0, changes_rose = 0, logged = 0, capped = false,
             timer = nil, lo = nil, hi = nil, cells = nil, order = nil }
end

local function zeros(n)
    local t = {}
    for i = 0, (n or CELLS) - 1 do t[i] = 0 end
    return t
end

local function new_gauge()
    local g = { t = nil, w = {}, p = zeros(), n = 0, r = zeros(), s = zeros(),
                k = zeros(), l = zeros(), u = zeros(), a = zeros(4), b = {} }
    for q = 0, 3 do g.b[q] = zeros() end
    return g
end

-- ---- THE GAUGE'S RECORD ----
-- One line: G1;t=<ticks>;n=<ticks>;w=<25 digits, 9 not read>;p=<25>;r=<25>;
-- s=<25>;k=<25>;l=<25>;u=<25>;a=<4>;b0=<25>;b1=<25>;b2=<25>;b3=<25>, each
-- list comma separated, in whole ticks. G1 names the layout: a record in
-- any other is not read, and the gauge starts again from nothing.
local function join(list, n)
    return table.concat(list, ',', 0, (n or CELLS) - 1)
end

local function gauge_write()
    if not G then return end
    local w = {}
    for i = 0, CELLS - 1 do w[i + 1] = tostring(G.w[i] or 9) end
    local parts = { 'G1', 't=' .. tostring(G.t or 0), 'n=' .. tostring(G.n),
        'w=' .. table.concat(w), 'p=' .. join(G.p), 'r=' .. join(G.r), 's=' .. join(G.s),
        'k=' .. join(G.k), 'l=' .. join(G.l), 'u=' .. join(G.u), 'a=' .. join(G.a, 4) }
    for q = 0, 3 do parts[#parts + 1] = ('b%d='):format(q) .. join(G.b[q]) end
    local ok, err = pcall(dfhack.persistent.saveSiteDataString, GAUGE_SITE_KEY,
        table.concat(parts, ';'))
    if not ok then
        -- WARNING: the gauge measures on for this session, but a reload
        -- starts it again from nothing.
        log_once('gauge:write', 'WARNING', 'the rain gauge could not be kept with the'
            .. ' fort: ' .. tostring(err) .. '. A reload starts it again from nothing.',
            'GAUGE')
    end
end

-- The record read back: a gauge, and 'read', 'none' or 'bad'.
local function gauge_read()
    local g = new_gauge()
    local raw = nil
    pcall(function() raw = dfhack.persistent.getSiteDataString(GAUGE_SITE_KEY) end)
    if type(raw) ~= 'string' or raw == '' then return g, 'none' end
    if raw:sub(1, 3) ~= 'G1;' then return g, 'bad' end
    local f = {}
    for key, val in raw:gmatch('(%w+)=([^;]*)') do f[key] = val end
    -- A list of exactly n numbers, 0 based, or nil.
    local function list(s, n)
        local out, i = {}, 0
        for v in (s or ''):gmatch('[^,]+') do
            out[i] = tonumber(v)
            if not out[i] then return nil end
            i = i + 1
        end
        if i ~= n then return nil end
        return out
    end
    local lists = {}
    for _, key in ipairs({ 'p', 'r', 's', 'k', 'l', 'u', 'b0', 'b1', 'b2', 'b3' }) do
        lists[key] = list(f[key], CELLS)
        if not lists[key] then return g, 'bad' end
    end
    local t, n, w, a = tonumber(f.t), tonumber(f.n), f.w, list(f.a, 4)
    if not (t and n and a and w and #w == CELLS) then return g, 'bad' end
    g.t = (t > 0) and t or nil
    g.n, g.a = n, a
    for i = 0, CELLS - 1 do
        local d = tonumber(w:sub(i + 1, i + 1))
        if d and d ~= 9 then g.w[i] = d end
    end
    g.p, g.r, g.s, g.k, g.l, g.u = lists.p, lists.r, lists.s, lists.k, lists.l, lists.u
    for q = 0, 3 do g.b[q] = lists['b' .. q] end
    return g, 'read'
end

-- The gauge, read once a start; false while no map is loaded.
local function gauge_ready()
    if G then return true end
    if not dfhack.isMapLoaded() then return false end
    local how
    G, how = gauge_read()
    if how == 'bad' then
        -- WARNING: the fort's rain measured so far is set aside.
        log_once('gauge:bad', 'WARNING', "the rain gauge's record in this fort could not"
            .. ' be read, so the gauge starts again from nothing.', 'GAUGE')
    end
    return true
end

-- The map's own world tile, the grid's cell 1,1 (THE GRID).
local function map_world_tile()
    local m = df.global.world.map
    return m.region_x // 16, m.region_y // 16
end

-- The weather cell of a map tile, 0 to 24 (x * 5 + y), or nil (THE GRID).
-- wx and wy are the map's own world tile.
local function cell_of(x, y, z, wx, wy)
    local bx, by = dfhack.maps.getTileBiomeRgn(x, y, z)
    if not bx then return nil end
    local cx, cy = bx - wx + 1, by - wy + 1
    if cx < 0 or cx > 4 or cy < 0 or cy > 4 then return nil end
    return cx * 5 + cy
end

-- DF's ground level: the map's top less the levels worldgen puts above
-- ground, (z_count - 2) - levels_above_ground, as DFHack's own scripts
-- read it (agitation-rebalance.lua, devel/export-map.lua). Biome data is
-- read from there down because, agitation-rebalance.lua's comment says, it
-- may be missing or incorrect at the very top or bottom of the map. nil
-- when it cannot be read.
local function ground_z()
    local z = nil
    pcall(function()
        z = (df.global.world.map.z_count - 2)
            - df.global.world.worldgen.worldgen_parms.levels_above_ground
    end)
    return z
end

-- The cells under the map's own biomes, found once a session from a 9 by 9
-- spread of the map's columns, each read at ground level (ground_z, the
-- map's middle without it) or the first tile under it that answers: a set,
-- and the same cells in order. The cells dung lies in under the open sky
-- join them as the polls find them (note_cell). For the readouts, the DUNG
-- line and the log: a pile always finds its own cell (rain_on).
-- SEEN 2026-10-29, the first v7 in play: read at each column's highest
-- tile, it missed the cell the rained-on dung lay in. The DUNG line read
-- no rain on the map (0.0 days) while the rain took dried piles under the
-- open sky, 4 of 13, 6 of 9 and 2 of 3 in three polls.
local function map_cells()
    if watch and watch.cells then return watch.cells, watch.order end
    local cells, order = {}, {}
    pcall(function()
        local m = df.global.world.map
        local wx, wy = map_world_tile()
        for i = 0, 8 do
            for j = 0, 8 do
                local x = (m.x_count - 1) * i // 8
                local y = (m.y_count - 1) * j // 8
                for z = math.max(0, math.min(ground_z() or (m.z_count // 2),
                        m.z_count - 1)), 0, -1 do
                    local cell = cell_of(x, y, z, wx, wy)
                    if cell then
                        if not cells[cell] then
                            cells[cell] = true
                            order[#order + 1] = cell
                        end
                        break
                    end
                end
            end
        end
    end)
    table.sort(order)
    if watch then watch.cells, watch.order = cells, order end
    return cells, order
end

-- A cell dung lies in under the open sky joins the map's cells, so the
-- readouts and the log cover it whatever the spread found (map_cells).
local function note_cell(cell)
    local cells, order = map_cells()
    if cell and not cells[cell] then
        cells[cell] = true
        order[#order + 1] = cell
        table.sort(order)
    end
end

-- The days of rain on a pile under the open sky over its span this poll
-- (THE SPAN): its cell's rain since the last poll, in the share of the gap
-- the pile lay there. A tile with no cell takes none.
local function rain_on(it, c, span)
    local p = it.pos
    local cell = cell_of(p.x, p.y, p.z, c.wx, c.wy)
    if not cell then return 0 end
    -- The cells dung lies in under the open sky, for the DUNG line,
    -- whatever the gap.
    c.sky_cells[cell] = true
    if c.gap <= 0 or span <= 0 then return 0 end
    local r = c.rain[cell] or 0
    if r <= 0 then return 0 end
    return math.min(r * span / c.gap, span)
end

-- One reading of DF's weather timer, into the session's watch (DF'S OWN
-- CADENCE). Returns whether it rose since the last reading.
local function watch_timer(timer, t)
    local W = watch
    if not (W and type(timer) == 'number') then return false end
    W.readings = W.readings + 1
    W.lo = math.min(W.lo or timer, timer)
    W.hi = math.max(W.hi or timer, timer)
    local rose = false
    if W.timer then
        if timer > W.timer then
            rose = true
            W.rises = W.rises + 1
            if W.rise_t then
                W.rise_sum = W.rise_sum + (t - W.rise_t)
                W.rise_n = W.rise_n + 1
            end
            W.rise_t = t
        elseif timer < W.timer then
            W.falls = W.falls + 1
        end
    end
    W.timer = timer
    return rose
end

-- A cell's weather changed between two readings: counted in the watch, and
-- logged for the map's own cells (DF'S OWN CADENCE).
local function watch_change(i, was, now, timer, rose)
    local W = watch
    if not W then return end
    W.changes = W.changes + 1
    if rose then W.changes_rose = W.changes_rose + 1 end
    local cells = map_cells()
    if not cells[i] then return end
    if W.logged >= GAUGE_LOG_MAX then
        if not W.capped then
            W.capped = true
            log('DETAIL', ("%d of the map's weather changes logged this session; the"
                .. ' rest are counted for rain_census, not logged.'):format(GAUGE_LOG_MAX),
                'GAUGE')
        end
        return
    end
    W.logged = W.logged + 1
    -- DETAIL: DF's weather cadence, read off a session's log.
    log('DETAIL', ('cell %d,%d: %s to %s, weather timer %s%s.'):format(i // 5, i % 5,
        WEATHER_WORD[was] or tostring(was), WEATHER_WORD[now] or tostring(now),
        tostring(timer), rose and ', risen since the last reading' or ''), 'GAUGE')
end

-- ---- ONE READING ----
local function gauge_reading()
    if not (dfhack.isMapLoaded() and _G.refinish_active) then return end
    if not gauge_ready() then return end
    local t = now_ticks()
    -- The time since the last reading, to the weather that reading found.
    if G.t and t > G.t and t - G.t <= GAUGE_MAX_TICKS then
        local dt = t - G.t
        local q = (dfhack.world.ReadCurrentTick() // SEASON_TICKS) % 4
        local bq = G.b[q]
        G.n = G.n + dt
        G.a[q] = G.a[q] + dt
        for i = 0, CELLS - 1 do
            local w = G.w[i]
            if w == RAIN then
                G.p[i] = G.p[i] + dt
                G.r[i] = G.r[i] + dt
                bq[i] = bq[i] + dt
                G.u[i] = G.u[i] + dt
                if G.u[i] > G.l[i] then G.l[i] = G.u[i] end
            elseif w == SNOW then
                G.s[i] = G.s[i] + dt
            end
        end
    end
    -- The weather now, and DF's timer beside it.
    local timer = nil
    pcall(function() timer = df.global.weathertimer end)
    local rose = watch_timer(timer, t)
    local grid = df.global.current_weather
    for x = 0, 4 do
        local col = grid[x]
        for y = 0, 4 do
            local i = x * 5 + y
            local now, was = col[y], G.w[i]
            if now ~= was then
                -- A spell begins or ends: the one under way starts again.
                if now == RAIN then G.k[i] = G.k[i] + 1 end
                G.u[i] = 0
                if was ~= nil then watch_change(i, was, now, timer, rose) end
            end
            G.w[i] = now
        end
    end
    G.t = t
    gauge_write()
end

-- The reading under its own pcall: the loop of its own has no other.
local function gauge_tick()
    local ok, err = pcall(gauge_reading)
    if not ok then
        -- ERROR: no rain is measured while this fails, so none falls on dung.
        log_once('gauge:error', 'ERROR', 'RAIN GAUGE ERROR: ' .. tostring(err), 'GAUGE')
    end
end

-- Starts the gauge: on RM's dispatcher when there is one, unpaused only,
-- or on a 'ticks' loop of its own. Returns how it runs.
local function gauge_start()
    G, watch = nil, new_watch()
    local api = _G.refinish_dispatch_api
    if api and api.subscribe and api.subscribe(GAUGE_KEY,
            { every = GAUGE_TICKS, fn = gauge_tick }) then
        repeatUtil.cancel(GAUGE_KEY)
        return 'dispatcher'
    end
    repeatUtil.scheduleEvery(GAUGE_KEY, GAUGE_TICKS, 'ticks', gauge_tick)
    return 'loop'
end

local function gauge_stop()
    local api = _G.refinish_dispatch_api
    if api and api.unsubscribe then api.unsubscribe(GAUGE_KEY) end
    repeatUtil.cancel(GAUGE_KEY)
    -- Nothing is written here: the record stands as of the last reading,
    -- and at a save or an unload a write now would miss it (WHAT IT KEEPS).
    G = nil
end

-- The rain each cell measured since the last poll, in days, never more
-- than the gap, cleared for the next poll: what the poll rains on dung.
-- nil while no map is loaded.
local function gauge_take(gap)
    if not gauge_ready() then return nil end
    local out = {}
    for i = 0, CELLS - 1 do
        out[i] = math.min(G.p[i] / DAY_TICKS, gap)
        G.p[i] = 0
    end
    gauge_write()
    return out
end

-- Is rain falling on the map now, as its own cells read (THE GRID): words
-- for the readouts.
local function rain_now()
    local _, order = map_cells()
    if #order == 0 then return 'not known: no cell of the map was found' end
    local wet = 0
    pcall(function()
        local grid = df.global.current_weather
        for _, i in ipairs(order) do
            if grid[i // 5][i % 5] == RAIN then wet = wet + 1 end
        end
    end)
    if wet == 0 then return 'no' end
    return ('yes, in %d of its %d weather cell(s)'):format(wet, #order)
end

-- The chance something with chance p over one span happens at least once
-- over n such spans (TIME, NOT POLLS). n is a fraction for a short gap.
local function over_spans(p, n)
    if p <= 0 or n <= 0 then return 0 end
    if p >= 1 then return 1 end
    return 1 - (1 - p) ^ n
end

-- One wet or frozen pile, by THE RULES. c is the poll's state: gap and
-- dry in days, moss the share, rain the gauge's days of rain by cell and
-- wx, wy the map's own world tile to find a pile's cell by (THE RAIN
-- GAUGE), the counts it writes (fresh), the piles done with this poll
-- (done), the piles to remove after the walk (rot), and the tallies (t).
local function dung_wet(it, d, c)
    local id = it.id
    -- ---- THE SPAN (v7) ----
    -- A pile with a count lay here through the whole gap. One seen for the
    -- first time starts from its age (THE DRYING COUNT), and lay here
    -- through only as much of the gap as its age covers: the rest of its
    -- age is the drying it had before. In clock mode its age is not known,
    -- so it takes the whole gap.
    local days = counts[id]
    local span = c.gap
    if days == nil then
        if age_mode then
            local age = it.age / AGE_PER_DAY
            span = math.min(age, c.gap)
            days = age - span
        else
            days = 0
        end
    end

    -- ---- FROZEN ----
    local temp = nil
    pcall(function() temp = it.temperature.whole end)
    if d.frozen and temp and temp <= FREEZE_AT then
        if it.mat_index ~= d.frozen then
            it.mat_index = d.frozen
            c.t.froze = c.t.froze + 1
        end
        c.t.frozen = c.t.frozen + 1
        c.fresh[id] = days
        return
    end
    if it.mat_index ~= d.wet then
        it.mat_index = d.wet
        c.t.thawed = c.t.thawed + 1
    end

    c.t.wet = c.t.wet + 1
    local where = place_of(it)
    c.t[where] = c.t[where] + 1

    -- ---- SKY: THE RAIN, AND THE CRUST ----
    -- The rain its cell measured over its span (rain_on), at the chance a
    -- day of rain its crust has come to. The rain's time does not dry it.
    if where == 'sky' then
        local r = rain_on(it, c, span)
        if r > 0 then
            local crust = math.min(days / CRUST_DAYS, 1)
            local q = RAIN_ROT_FRESH + (RAIN_ROT_CRUST - RAIN_ROT_FRESH) * crust
            local p = over_spans(q, r)
            c.t.x_rain = c.t.x_rain + p
            if math.random() < p then
                c.rot[#c.rot + 1] = it
                c.done[id] = true
                c.t.rain = c.t.rain + 1
                return
            end
            span = span - r
        end
    end

    -- ---- MOSS: THE DAMP ----
    -- The share over the drying days this poll counts, never past the
    -- drying time: a pile that dries at 30 days on 3 day polls would
    -- otherwise take 30 days of rot chances for 28 days of drying.
    if where == 'moss' and c.moss > 0 then
        local p = over_spans(c.moss, math.min(span, c.dry - days) / c.dry)
        c.t.x_rotted = c.t.x_rotted + p
        if math.random() < p then
            c.rot[#c.rot + 1] = it
            c.done[id] = true
            c.t.rotted = c.t.rotted + 1
            return
        end
    end

    -- ---- IT DRIES ----
    days = days + span
    if days >= c.dry then
        it.mat_index = d.dried
        c.done[id] = true
        c.t.dried = c.t.dried + 1
        return
    end
    c.fresh[id] = days
end

-- One dried pile: rain on it under the open sky, or the damp on grass or
-- moss out of the sky (v7), may take it; anywhere else it keeps (THE
-- RULES). Until v7 only the rain moved a dried pile.
local function dung_dried(it, c)
    c.t.dried_seen = c.t.dried_seen + 1
    -- THE SPAN, as a wet pile's: a dried pile newer than the gap, one a
    -- kiln dried, lay here through only its own age of it.
    local span = c.gap
    if age_mode then
        local age = it.age / AGE_PER_DAY
        if age < span then span = age end
    end
    local where = place_of(it)
    if where == 'sky' then
        c.t.dried_sky = c.t.dried_sky + 1
        local r = rain_on(it, c, span)
        if r > 0 then
            local p = over_spans(RAIN_ROT_DRIED, r)
            c.t.x_dried_rain = c.t.x_dried_rain + p
            if math.random() < p then
                c.rot[#c.rot + 1] = it
                c.t.dried_rain = c.t.dried_rain + 1
            end
        end
    elseif where == 'moss' then
        c.t.dried_moss = c.t.dried_moss + 1
        if c.moss > 0 and span > 0 then
            local p = over_spans(c.moss, span / c.dry)
            c.t.x_dried_rotted = c.t.x_dried_rotted + p
            if math.random() < p then
                c.rot[#c.rot + 1] = it
                c.t.dried_rotted = c.t.dried_rotted + 1
            end
        end
    end
end

-- ---- SWITCHED OFF, FROZEN DUNG THAWS ----
-- Only a poll thaws frozen dung, and no reaction takes it, so with Air
-- Drying switched off a frozen pile would stay frozen and useless. So when
-- the player switches it off, every frozen pile is dung again at once,
-- held or not (only a haul can hold one: no reaction takes it), and its
-- count waits in the fort's site data for Air Drying to come back on.
-- Called from stop(), which tells that switch apart from the stop at every
-- save and unload (stop, below). A switch made while RM is down stops
-- nothing (making-fuel-settings.lua, RESTARTS), so what froze before it
-- stays frozen until Air Drying is back on. Returns how many piles thawed.
local function thaw_all()
    local d = resolve_dung()
    if not (d.ok and d.frozen) then return 0 end
    local n = 0
    pcall(function()
        for _, it in ipairs(df.global.world.items.other.TOOL) do
            if it.mat_type == 0 and it.mat_index == d.frozen
               and not (it.flags.removed or it.flags.garbage_collect) then
                it.mat_index = d.wet
                n = n + 1
            end
        end
    end)
    return n
end

-- ==========================================
-- DUNG READOUT
-- ==========================================
--   :lua reqscript('making-fuel-air-dry').dung_census()
-- Reads and prints, as the answer to that typed command; changes nothing.
-- What each state holds, where its piles lie, how far the wet ones' drying
-- has come, and what this session dried, froze and lost, against what the
-- rain and damp it met predict (v7). The rain gauge has a readout of its
-- own, rain_census, below.
-- ==========================================
function dung_census()
    if not dfhack.isMapLoaded() then
        print('Dung: no map loaded.')
        return
    end
    local d = resolve_dung()
    if not d.ok then
        print('Dung: the dung materials are not injected.')
        return
    end
    if counts == nil then read_counts() end
    local dry = dry_days()
    local n = { wet = 0, frozen = 0, dried = 0, wet_u = 0, frozen_u = 0, dried_u = 0,
                sky = 0, moss = 0, shelter = 0, held = 0, dried_sky = 0, dried_moss = 0,
                dried_held = 0 }
    local bands = { 0, 0, 0, 0 }
    -- The wet and frozen piles' temperatures, lowest and highest, and the
    -- lowest under the open sky: whether DF cools a pile in the cold
    -- (FROZEN, in THE RULES).
    local lo, hi, sky_lo = nil, nil, nil
    for _, it in ipairs(df.global.world.items.other.TOOL) do
        local role = nil
        pcall(function() role = (it.mat_type == 0) and d.role[it.mat_index] or nil end)
        if role then
            local units = 1
            pcall(function() units = it.stack_size end)
            n[role] = n[role] + 1
            n[role .. '_u'] = n[role .. '_u'] + units
            if role ~= 'dried' then
                local temp = nil
                pcall(function() temp = it.temperature.whole end)
                if temp then
                    lo = math.min(lo or temp, temp)
                    hi = math.max(hi or temp, temp)
                    local ok, where = pcall(place_of, it)
                    if ok and where == 'sky' then sky_lo = math.min(sky_lo or temp, temp) end
                end
            end
            if role == 'wet' then
                if dung_held(it) then
                    n.held = n.held + 1
                else
                    local ok, where = pcall(place_of, it)
                    if ok then n[where] = n[where] + 1 end
                end
                local days = counts[it.id]
                if days and dry and dry > 0 then
                    local b = math.min(math.floor(days / dry * 4) + 1, 4)
                    bands[b] = bands[b] + 1
                end
            elseif role == 'dried' then
                if dung_held(it) then
                    n.dried_held = n.dried_held + 1
                else
                    local ok, where = pcall(place_of, it)
                    if ok and where == 'sky' then
                        n.dried_sky = n.dried_sky + 1
                    elseif ok and where == 'moss' then
                        n.dried_moss = n.dried_moss + 1
                    end
                end
            end
        end
    end
    local kept = 0
    for _ in pairs(counts) do kept = kept + 1 end
    local moss = dung_rot_moss()
    print(('Dung, wet: %d pile(s), %d dung: %d under the open sky, %d on grass or moss,'
        .. ' %d sheltered, %d held by a job.'):format(n.wet, n.wet_u, n.sky, n.moss,
        n.shelter, n.held))
    print(('Dung, frozen: %d pile(s), %d dung.%s'):format(n.frozen, n.frozen_u,
        d.frozen and '' or ' (frozen dung is not injected: nothing freezes)'))
    print(('Dung, dried: %d pile(s), %d dung: %d under the open sky, %d on grass or'
        .. ' moss, %d held by a job.'):format(n.dried, n.dried_u, n.dried_sky,
        n.dried_moss, n.dried_held))
    print(('Wet drying, of %s days: %d under a quarter, %d to a half, %d to three'
        .. ' quarters, %d nearly dry.'):format(tostring(dry or '?'), bands[1], bands[2],
        bands[3], bands[4]))
    if lo then
        print(('Wet and frozen piles at %d to %d%s; a pile freezes at %d or below.')
            :format(lo, hi, sky_lo and (', %d the lowest under the open sky'):format(sky_lo)
            or ', none under the open sky', FREEZE_AT))
    end
    print(('Rain on the map now: %s. Dung Rot on Moss: %s. Counts kept for %d pile(s).'
        .. ' rain_census() reads the rain gauge.'):format(rain_now(),
        moss and (('%d%%'):format(math.floor(moss * 100 + 0.5))) or 'not set', kept))
    print(('This session: %d dried, %d froze, %d thawed. The rain took %d wet and %d'
        .. ' dried pile(s), where the rain they met predicts %.1f and %.1f; the damp took'
        .. ' %d wet and %d dried, where it predicts %.1f and %.1f.'):format(session.dried,
        session.froze, session.thawed, session.rain, session.dried_rain, session.x_rain,
        session.x_dried_rain, session.rotted, session.dried_rotted, session.x_rotted,
        session.x_dried_rotted))
end

-- ==========================================
-- RAIN READOUT (v7)
-- ==========================================
--   :lua reqscript('making-fuel-air-dry').rain_census()
-- Reads and prints, as the answer to that typed command; changes nothing.
-- What the gauge has measured in this fort (THE RAIN GAUGE), cell by cell
-- for the map's own cells; what that rain does to dung at THE RAIN'S
-- CHANCES; what this session lost against what the rain and damp it met
-- predict; and what DF's weather timer did while the gauge watched.
--
-- HOW GOOD A SHARE IS. Rain comes in spells, and a share of the time is
-- only as good as the spells behind it: with the spells and the dry gaps
-- between them as irregular as chance, it is good to about 1.4 over the
-- square root of the spells counted, about 28 percent either way after 25
-- spells and 14 after 100. A season gives a first figure; a year takes in
-- a wet season, if the biome has one.
-- ==========================================

-- What THE RAIN'S CHANCES do to dung under the open sky at a share f of
-- the time raining and a drying time of dry days: the share of piles
-- washed away before their crust is whole, the share before they dry, and
-- a dried pile's average life in days. Rain holds the drying back (SKY),
-- so f / (1 - f) days of rain fall for each day of drying, and the chance
-- falls straight from fresh to crusted over CRUST_DAYS, summed in a
-- hundred steps. MODELLED 2026-10-29 against a simulation of these polls,
-- within three points. Global, so a typed command can ask it too:
--   :lua print(reqscript('making-fuel-air-dry').rain_outcomes(0.08, 28))
function rain_outcomes(f, dry)
    if not (f and f > 0) then return 0, 0, nil end
    if f >= 1 then return 1, 1, 0 end
    local k = f / (1 - f)
    local c_days = math.min(CRUST_DAYS, dry)
    local ls = 0
    for i = 1, 100 do
        local q = RAIN_ROT_FRESH + (RAIN_ROT_CRUST - RAIN_ROT_FRESH) * ((i - 0.5) / 100)
        ls = ls + math.log(1 - q) * c_days / 100
    end
    local crust = 1 - math.exp(k * ls)
    ls = ls + (dry - c_days) * math.log(1 - RAIN_ROT_CRUST)
    return crust, 1 - math.exp(k * ls), 1 / (-math.log(1 - RAIN_ROT_DRIED) * f)
end

local function pct(x) return ('%.1f%%'):format(x * 100) end

function rain_census()
    if not dfhack.isMapLoaded() then
        print('Rain gauge: no map loaded.')
        return
    end
    -- With Air Drying off there is no gauge running: the fort's record as
    -- it stands.
    local g = G or gauge_read()
    print(('Rain gauge: %.1f day(s) measured in this fort, a reading every %d ticks'
        .. ' (an in-game hour)%s.'):format(g.n / DAY_TICKS, GAUGE_TICKS,
        gauge_on and '' or '; not running now (Air Drying is off)'))
    print(('Chances a day of rain: %.2f on a fresh pile, %.2f once its crust is whole'
        .. ' (%d drying days), %.2f on a dried pile.'):format(RAIN_ROT_FRESH,
        RAIN_ROT_CRUST, CRUST_DAYS, RAIN_ROT_DRIED))
    local cells, order = map_cells()
    -- The grid now, laid out as DFHack's weather command prints it, with
    -- the map's own cells in brackets.
    pcall(function()
        local grid = df.global.current_weather
        local mark = { [0] = 'C', 'R', 'S' }
        print("DF's weather grid now, x across and y down, the map's own cells in"
            .. ' brackets (C clear, R rain, S snow):')
        for y = 0, 4 do
            local row = {}
            for x = 0, 4 do
                local m = mark[grid[x][y]] or '?'
                row[#row + 1] = cells[x * 5 + y] and ('[' .. m .. ']') or (' ' .. m .. ' ')
            end
            print('  ' .. table.concat(row, ' '))
        end
    end)
    -- The map's own cells, or with none found every cell that has rained.
    local list = order
    if #list == 0 then
        list = {}
        for i = 0, CELLS - 1 do
            if g.r[i] > 0 then list[#list + 1] = i end
        end
    end
    local dry = dry_days()
    for _, i in ipairs(list) do
        local share = (g.n > 0) and g.r[i] / g.n or 0
        local spells = g.k[i]
        -- Each season the gauge has measured a day or more of.
        local seasons = {}
        for q = 0, 3 do
            if g.a[q] >= DAY_TICKS then
                seasons[#seasons + 1] = ('%s %s of %.1f day(s)'):format(SEASONS[q],
                    pct(g.b[q][i] / g.a[q]), g.a[q] / DAY_TICKS)
            end
        end
        print(('Cell %d,%d: rain %s of the time, %.1f day(s) in %d spell(s), %.2f day(s)'
            .. ' each on average, the longest %.2f; snow %s.%s'):format(i // 5, i % 5,
            pct(share), g.r[i] / DAY_TICKS, spells,
            (spells > 0) and g.r[i] / spells / DAY_TICKS or 0, g.l[i] / DAY_TICKS,
            pct((g.n > 0) and g.s[i] / g.n or 0),
            (#seasons > 0) and (' By season: ' .. table.concat(seasons, ', ') .. '.') or ''))
        if spells > 0 then
            print(('  Good to about %d%% either way, from %d spell(s) (HOW GOOD A SHARE'
                .. ' IS).'):format(math.floor(141 / math.sqrt(spells) + 0.5), spells))
        end
        if dry and share > 0 then
            local crust, dried, life = rain_outcomes(share, dry)
            print(('  At this rain, under the open sky: %s of fresh piles wash away'
                .. ' before they crust and %s before they dry, and a dried pile lasts'
                .. ' %.0f day(s) on average.'):format(pct(crust), pct(dried), life))
        end
    end
    -- Every other cell the gauge has measured rain in, in brief, so no rain
    -- it saw is out of sight. A cell off the map rains on nothing here (THE
    -- GRID).
    local others = {}
    for i = 0, CELLS - 1 do
        if #order > 0 and g.r[i] > 0 and not cells[i] then
            others[#others + 1] = ('%d,%d %s'):format(i // 5, i % 5,
                pct((g.n > 0) and g.r[i] / g.n or 0))
        end
    end
    if #others > 0 then
        print('Rain in the cells off the map: ' .. table.concat(others, ', ') .. '.')
    end
    -- The tile under the mouse, as DFHack reads its weather
    -- (getCurrentWeather): open to the sky or not, the cell it takes, that
    -- cell's weather now and its rain measured, so a pile can be checked by
    -- pointing at it. getCurrentWeather is asked only for a tile with a
    -- cell in the grid: DFHack's read does not check the grid's bounds.
    local mp = nil
    pcall(function() mp = dfhack.gui.getMousePos() end)
    if mp then
        local wx, wy = map_world_tile()
        local cell = cell_of(mp.x, mp.y, mp.z, wx, wy)
        local w, open = nil, false
        if cell then
            pcall(function() w = dfhack.maps.getCurrentWeather(mp.x, mp.y, mp.z) end)
        end
        pcall(function()
            local des = dfhack.maps.getTileFlags(mp.x, mp.y, mp.z)
            open = (des and des.outside) and true or false
        end)
        local where = 'no weather cell, so it takes no rain'
        if cell then
            where = ('weather cell %d,%d, %s there now, rain %s of the time'
                .. ' measured'):format(cell // 5, cell % 5, WEATHER_WORD[w] or tostring(w),
                pct((g.n > 0) and g.r[cell] / g.n or 0))
        end
        print(('Under the mouse, %d,%d,%d: %s, %s.'):format(mp.x, mp.y, mp.z,
            open and 'open to the sky' or 'out of the sky', where))
    else
        print('Under the mouse: no map tile.')
    end
    local moss = dung_rot_moss()
    if dry and moss and moss > 0 and moss < 1 then
        print(('On grass or moss out of the sky, no rain falls: Dung Rot on Moss %s of a'
            .. ' wet pile rots before it dries, and a dried pile there lasts %.0f day(s)'
            .. ' on average.'):format(pct(moss), dry / -math.log(1 - moss)))
    end
    print(('This session: the rain took %d wet and %d dried pile(s), where the rain'
        .. ' they met predicts %.1f and %.1f; the damp took %d wet and %d dried, where'
        .. ' it predicts %.1f and %.1f.'):format(session.rain, session.dried_rain,
        session.x_rain, session.x_dried_rain, session.rotted, session.dried_rotted,
        session.x_rotted, session.x_dried_rotted))
    local W = watch
    if W and W.readings > 0 then
        print(("DF's weather timer: %s now, %s to %s this session; over %d reading(s)"
            .. ' it fell %d time(s) and rose %d%s; %d of %d weather change(s) came in a'
            .. ' reading where it rose.'):format(tostring(W.timer), tostring(W.lo),
            tostring(W.hi), W.readings, W.falls, W.rises,
            (W.rise_n > 0) and (', every %d ticks on average'):format(W.rise_sum // W.rise_n)
            or '', W.changes_rose, W.changes))
    else
        print("DF's weather timer: not watched this session.")
    end
end

-- ==========================================
-- AFTER STARTUP, NOT DURING IT
-- ==========================================
-- SEEN 2026-10-13 (session log, region6): the dried peat sweep at
-- module start said "no dried peat boulders in the fort" with 43 of
-- them on the map. A module starts at the end of startup's Step 2, and
-- the ledger remap that moves saved items onto this load's material
-- indices runs at Step 6.5, after it (refinish-startup.lua, STEP 6.5;
-- refinish-ledger.lua, MADE THIS LOAD). Until then a saved item still
-- carries the index the save gave it, which on a load whose layout
-- moved (that one remapped 58 objects) names another material or none:
-- the sweep matched none of the boulders, and the remap then put them
-- on dried peat. The first poll ran there too, because repeat-util's
-- scheduleEvery calls its function at once (the same log: poll 1 between
-- start's two lines), so it read wet items through the save's layout as
-- well, where a match can be the wrong item, and a swap written then is
-- read again by the remap as a saved index.
--
-- So the start sweep and the first poll wait for RM's dispatcher, which
-- starts with RM's services after the remap (refinish-startup.lua, RM'S
-- SERVICES START; refinish-loop-dispatch.lua, LIFECYCLE), and run once
-- on its first tick, paused included. A subscriber may unsubscribe
-- itself: the tick runs over the group lists it started with, and
-- unsubscribing builds new ones. Without the dispatcher a one frame
-- timeout stands in: the pipeline is one call, ended by the next frame.
-- ==========================================
local function after_startup(name, work)
    local api = _G.refinish_dispatch_api
    if api and api.subscribe and api.subscribe(name, { every = 1, paused = true,
            fn = function()
                api.unsubscribe(name)
                work()
            end }) then
        return
    end
    dfhack.timeout(1, 'frames', work)
end

-- The two one-shots share the dispatcher's first tick, which runs one
-- cadence in name order (refinish-loop-dispatch.lua, rebuild), so the
-- start sweep is named to sort before the first poll and runs first.
local SWEEP_KEY = 'making-fuel-air-dry-boulders'   -- the start sweep's one tick
local START_KEY = 'making-fuel-air-dry-poll'       -- the first poll's one tick
local poll_wanted = false                          -- start() sets it, stop() clears it

-- What making_fuel.lua calls at every module start: the sweep, once
-- startup has finished. Its fault is logged here, since it runs after
-- the caller's own guard has returned.
function sweep_after_startup()
    after_startup(SWEEP_KEY, function()
        local ok, err = pcall(sweep_dried_boulders, true)
        if not ok then
            -- ERROR: a save's dried peat boulders stay boulders, which
            -- nothing takes.
            log('ERROR', 'Dried peat sweep FAILED: ' .. tostring(err), 'SWEEP')
        end
    end)
end

local function poll()
    if not dfhack.isMapLoaded() then return end
    if not _G.refinish_active then return end

    local ok, err = pcall(function()
        polls = polls + 1
        local map = resolve_map()
        local tmap = tool_subtypes()
        -- Dung resolves on its own since v6, so the poll defers only when
        -- neither it nor the other wet fuels have resolved.
        local dung = resolve_dung()
        if not next(map) and not dung.ok then
            log('DETAIL', 'poll ' .. polls .. ': materials not resolved yet, deferring.', 'POLL')
            return
        end
        if not dung.ok then
            -- WARNING: dung neither dries nor rots until they resolve.
            log_once('dung:unresolved', 'WARNING', ('%s or %s did not resolve, so no dung'
                .. ' dries, rots or freezes.'):format(DUNG_IDS.wet, DUNG_IDS.dried), 'DUNG')
        elseif not dung.frozen then
            -- WARNING: dung dries and rots, but a cold pile is not held.
            log_once('dung:frozen', 'WARNING', ('%s did not resolve, so no dung freezes:'
                .. ' it dries and rots as though it were never cold.'):format(DUNG_IDS.frozen),
                'DUNG')
        end

        local dry = dry_days()
        if not dry then
            if not dry_missing_said then
                dry_missing_said = true
                -- ERROR: nothing dries until this is fixed.
                log('ERROR', 'no DRY_DAYS in making-fuel-tuning, so nothing'
                    .. ' dries. Check that the tuning file loads.', 'POLL')
            end
            return
        end

        -- ---- DUNG: THE POLL'S STATE (v6) ----
        -- The counts are read once a start (COUNTS, KEPT WITH THE FORT),
        -- and the gap since the last poll is game time, at most
        -- MAX_GAP_DAYS (TIME, NOT POLLS). A dung pile seen this poll moves
        -- its count into c.fresh, which becomes the counts after the walk.
        local c = nil
        local t_now = nil
        if dung.ok then
            if counts == nil then read_counts() end
            t_now = now_ticks()
            local gap = 0
            if last_t and t_now > last_t then
                gap = math.min((t_now - last_t) / DAY_TICKS, MAX_GAP_DAYS)
            end
            last_t = t_now
            local moss = dung_rot_moss()
            if moss == nil then
                -- WARNING: no dung rots on moss until the tuning file
                -- carries the setting.
                log_once('dung:moss', 'WARNING', 'no DUNG_ROT_MOSS in making-fuel-tuning,'
                    .. ' so no dung rots on moss.', 'DUNG')
                moss = 0
            end
            -- v7: the rain the gauge measured since the last poll, cell by
            -- cell, and the map's own world tile to find a pile's cell by
            -- (THE RAIN GAUGE).
            local wx, wy = map_world_tile()
            c = { gap = gap, dry = math.max(dry, 1), moss = moss,
                  rain = gauge_take(gap) or {}, wx = wx, wy = wy, sky_cells = {},
                  fresh = {}, done = {}, rot = {},
                  t = { wet = 0, frozen = 0, dried_seen = 0, dried_sky = 0,
                        dried_moss = 0, sky = 0, moss = 0, shelter = 0,
                        held = 0, units = 0,
                        froze = 0, thawed = 0, dried = 0, rain = 0, rotted = 0,
                        dried_rain = 0, dried_rotted = 0, x_rain = 0, x_rotted = 0,
                        x_dried_rain = 0, x_dried_rotted = 0 } }
        end

        local dried, tracking, seen, oldest = 0, 0, {}, 0
        -- ---- PEAT DRIES INTO THE PEAT TOOL (v5) ----
        -- A due peat boulder is collected in the walk and replaced after
        -- it (THE PEAT TOOL, COLLECT FIRST, REPLACE AFTER). One held where
        -- it is waits, still due, and so does every one while the tool or
        -- dried peat does not resolve: drying it into a dried peat
        -- boulder would only make an item nothing takes.
        local peat = resolve_peat()
        local peat_due, peat_waiting = {}, 0
        local BOULDER = df.item_type.BOULDER
        if peat.wet and not peat.ok then
            -- WARNING: no peat dries until the tool resolves.
            log_once('peat:unresolved', 'WARNING', ('%s or %s did not resolve,'
                .. ' so no peat dries and no dried peat boulder becomes peat.')
                :format(PEAT_TOOL, PEAT_DRIED), 'POLL')
        end
        -- ---- ONE READ PER ITEM, NOT A DECODE ----
        -- MEASURED 2026-09-30: this walk cost 36 to 73 ms a call
        -- (profiler), a matinfo.decode, which builds a table, for every
        -- one of ~24,000 items. Only inorganics can match, and an item
        -- whose class carries mat_type and mat_index answers that with
        -- two reads. Item classes like fish carry no mat_type and reading
        -- it throws (why decode was used), so whether a class carries the
        -- fields is asked once per class this poll (it._type), under a
        -- pcall. A class without them could never pass: its material is
        -- never an inorganic. mi is all convert() reads.
        local has_mat = {}   -- item class -> carries mat_type and mat_index
        local function read_mat(it) return it.mat_type, it.mat_index end
        -- The same for stack_size, which the DUNG line counts dung by (v7):
        -- a dung pile is a tool, which carries it, and anything else made of
        -- a dung material counts one.
        local has_stack = {}   -- item class -> carries stack_size
        local function read_stack(it) return it.stack_size end
        local dung_role = dung.role
        for _, it in ipairs(df.global.world.items.all) do
            local ty = it._type
            local h = has_mat[ty]
            if h == nil then
                h = (pcall(read_mat, it))
                has_mat[ty] = h
            end
            -- ---- DUNG (v6) ----
            -- By its own rules (DUNG: DRIES OR ROTS), in the same walk: one
            -- table read an item more. A dung pile is never in WET's map.
            local role = h and it.mat_type == 0 and dung_role[it.mat_index]
            if role then
                -- Every pile in the world counts its dung for the DUNG line,
                -- and one a job holds is counted as held (v7).
                local f = it.flags
                if not (f.removed or f.garbage_collect) then
                    local hs = has_stack[ty]
                    if hs == nil then
                        hs = (pcall(read_stack, it))
                        has_stack[ty] = hs
                    end
                    c.t.units = c.t.units + (hs and it.stack_size or 1)
                    if dung_held(it) then
                        c.t.held = c.t.held + 1
                    elseif role == 'dried' then
                        dung_dried(it, c)
                    else
                        dung_wet(it, dung, c)
                    end
                end
            elseif h and it.mat_type == 0 and map[it.mat_index]
               and not it.flags.in_job then
                local mi = { type = 0, index = it.mat_index }
                seen[it.id] = true
                tracking = tracking + 1
                -- Due: age mode reads the item's own age, clock mode
                -- counts this script's polls (the v3 fallback).
                local due
                if age_mode then
                    local a = it.age
                    if a > oldest then oldest = a end
                    due = a >= dry * AGE_PER_DAY
                else
                    local t = (clock[it.id] or 0) + POLL_DAYS
                    clock[it.id] = t
                    due = t >= dry
                end
                if due then
                    -- A peat boulder dries into the peat tool (PEAT DRIES
                    -- INTO THE PEAT TOOL, above); everything else swaps
                    -- in place, as before v5.
                    local how = 'swap'
                    if peat.wet and it.mat_index == peat.wet
                       and it:getType() == BOULDER then
                        local ok_h, h_how = pcall(peat_how, it, peat)
                        how = ok_h and h_how or 'wait'
                    end
                    if how == 'swap' then
                        convert(it, mi, map, tmap)
                        clock[it.id] = nil
                        dried = dried + 1
                    elseif how == 'replace' then
                        peat_due[#peat_due + 1] = it
                    elseif how == 'wait' then
                        peat_waiting = peat_waiting + 1
                    end
                end
            end
        end
        -- Forget items that left the world.
        for id in pairs(clock) do
            if not seen[id] then clock[id] = nil end
        end

        -- ---- THE DUE PEAT, REPLACED AFTER THE WALK ----
        -- A boulder that could not take its tool stays wet and due, and
        -- waits (THE PEAT TOOL, LEFT ALONE: stuck).
        local peat_made, peat_left = 0, 0
        for _, it in ipairs(peat_due) do
            local ok_r, done = pcall(replace_with_peat, it, peat)
            if ok_r and done then
                peat_made = peat_made + 1
            else
                peat_left = peat_left + 1
            end
        end
        dried = dried + peat_made

        -- ---- DUNG, AFTER THE WALK (v6) ----
        -- The piles that rotted go now, never during the walk (COLLECT
        -- FIRST, REPLACE AFTER, in THE PEAT TOOL). A count whose pile was
        -- not walked is kept while the pile is in the world (a job holds
        -- it: a haul, or a reaction that has not taken it yet) and goes
        -- once the pile does; a pile that dried or rotted this poll is
        -- done with. Then the counts are kept with the fort.
        if c then
            local gone = 0
            for _, it in ipairs(c.rot) do
                local removed = false
                pcall(function() removed = dfhack.items.remove(it) ~= false end)
                if removed then gone = gone + 1 end
            end
            for id, days in pairs(counts) do
                if c.fresh[id] == nil and not c.done[id] and df.item.find(id) then
                    c.fresh[id] = days
                end
            end
            counts = c.fresh
            write_counts(t_now)
            local t = c.t
            for k in pairs(session) do session[k] = session[k] + (t[k] or 0) end
            local piles = t.wet + t.frozen + t.dried_seen + t.held
            if piles > 0 then
                -- The rain on the map's own cells since the last poll, lowest
                -- and highest (THE GRID), so the line says whether it rained
                -- on the map rather than near it. The cells dung lies in under
                -- the open sky join the map's first (note_cell), and their own
                -- rain leads the line: what the piles under the sky took.
                local sky = {}
                for cell in pairs(c.sky_cells) do
                    note_cell(cell)
                    sky[#sky + 1] = cell
                end
                table.sort(sky)
                local s_lo, s_hi = nil, nil
                for _, i in ipairs(sky) do
                    local r = c.rain[i] or 0
                    s_lo, s_hi = math.min(s_lo or r, r), math.max(s_hi or r, r)
                end
                local on_dung = (#sky == 0) and 'no dung lies under the open sky'
                    or (#sky == 1) and ('%.1f day(s) where dung lies under the open sky,'
                        .. ' cell %d,%d'):format(s_hi, sky[1] // 5, sky[1] % 5)
                    or ('%.1f to %.1f day(s) where dung lies under the open sky, %d'
                        .. ' cells'):format(s_lo, s_hi, #sky)
                local lo, hi = nil, nil
                local _, order = map_cells()
                for _, i in ipairs(order) do
                    local r = c.rain[i] or 0
                    lo, hi = math.min(lo or r, r), math.max(hi or r, r)
                end
                local fell = (not lo) and 'not known, no cell of the map found'
                    or (hi - lo < 0.05) and ('%.1f day(s)'):format(hi)
                    or ('%.1f to %.1f day(s) across its %d weather cells'):format(lo, hi,
                        #order)
                -- DETAIL: an ambient tally every poll, as the pooper's drops are.
                -- Piles are items, and dung their stacks. Until v7 this counted
                -- piles alone, left out the ones a job held without saying so,
                -- and said only whether rain was falling anywhere on the grid at
                -- that moment.
                log('DETAIL', ('poll %d, %.1f day(s) since the last: dung on the map %d'
                    .. ' pile(s) holding %d: %d wet (%d under the sky, %d on grass or'
                    .. ' moss, %d sheltered), %d frozen, %d dried (%d under the sky, %d'
                    .. ' on grass or moss), %d held by a job. This poll %d dried out, %d'
                    .. ' froze, %d thawed; the rain took %d wet and %d dried, the damp %d'
                    .. ' wet and %d dried (%d removed). Rain on the map since the last'
                    .. ' poll: %s; %s.'):format(polls, c.gap, piles, t.units, t.wet, t.sky,
                    t.moss, t.shelter, t.frozen, t.dried_seen, t.dried_sky, t.dried_moss,
                    t.held, t.dried, t.froze, t.thawed, t.rain, t.dried_rain, t.rotted,
                    t.dried_rotted, gone, on_dung, fell), 'DUNG')
            end
        end

        -- Mash, straw and peat; dung has its own line since v6 (above).
        if age_mode then
            log('DETAIL', ('poll %d: %d wet item(s), %d dried, oldest wet age '
                .. '%d of %d.'):format(polls, tracking, dried, oldest,
                dry * AGE_PER_DAY), 'POLL')
        else
            log('DETAIL', ('poll %d: %d wet item(s) tracked, %d dried.')
                :format(polls, tracking, dried), 'POLL')
        end
        if #peat_due > 0 or peat_waiting > 0 then
            log('DETAIL', ('poll %d: %d peat boulder(s) dried into peat, %d could'
                .. ' not take the tool, %d held where they are.'):format(polls,
                peat_made, peat_left, peat_waiting), 'POLL')
        end

        -- Dried peat boulders something held until now, and any a
        -- building gave up (DRIED PEAT BOULDERS BECOME PEAT).
        sweep_dried_boulders()
    end)

    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

function start()
    clock, polls = {}, 0
    -- A new session says its once-lines again and retries every boulder
    -- a pass could not place (THE PEAT TOOL).
    said, stuck, fit_said = {}, {}, false
    -- v6: the dung counts are read from the fort again at the first poll
    -- (COUNTS, KEPT WITH THE FORT), which may be another fort's, and the
    -- session's dung totals start over.
    counts, last_t, session = nil, nil, new_tally()
    -- Probe once: does this build's item carry an age field?
    age_mode = false
    for _, it in ipairs(df.global.world.items.all) do
        local ok, v = pcall(function() return it.age end)
        age_mode = ok and type(v) == 'number'
        break
    end
    log('DETAIL', age_mode and 'age field present: true per-item staggering.'
                  or 'no age field: synchronized poll-clock mode.', 'START')
    -- The first poll waits for startup to finish (AFTER STARTUP, NOT
    -- DURING IT): scheduleEvery runs its function at once.
    poll_wanted = true
    after_startup(START_KEY, function()
        if poll_wanted then
            repeatUtil.scheduleEvery(REPEAT_KEY, POLL_DAYS, 'days', poll)
        end
    end)
    -- v7: the rain gauge, on RM's dispatcher or a loop of its own (THE
    -- RAIN GAUGE). It reads the fort's record at its first reading, and its
    -- watch on DF's weather timer starts over.
    gauge_on = gauge_start()
    log('DETAIL', ('active. Wet fuel dries in %s days, polled every %d from'
        .. ' the end of startup; dung dries or rots by where it lies, and the rain'
        .. ' on it is read every %d ticks, %s.')
        :format(tostring(dry_days() or '?'), POLL_DAYS, GAUGE_TICKS,
        (gauge_on == 'dispatcher') and "on RM's dispatcher" or 'on a loop of its own'),
        'START')
end

function stop()
    -- ---- THE PLAYER SWITCHED IT OFF ----
    -- The settings page writes Air Drying off into T before it stops this
    -- (making-fuel-settings.lua, on_change), so a running dryer that finds
    -- it off was switched off: its frozen dung thaws (SWITCHED OFF, FROZEN
    -- DUNG THAWS). The stop at every save and unload finds it on, and the
    -- stop making_fuel.lua makes at a module start with it off finds no
    -- dryer running; both leave the piles alone. A pile changed during
    -- startup is read again by the ledger's remap as a saved index (AFTER
    -- STARTUP, NOT DURING IT), which is why running is part of the test.
    local was_running = poll_wanted
    if was_running and tuning and tuning.T and tuning.T.AIR_DRY_ENABLED == false then
        local ok, n = pcall(thaw_all)
        if ok and n > 0 then
            log('INFO', ('Air Drying is off: %d frozen dung pile(s) thawed back to dung,'
                .. ' since nothing would thaw them now.'):format(n), 'DUNG')
        elseif not ok then
            -- WARNING: frozen dung stays frozen until Air Drying is back on.
            log('WARNING', 'Air Drying is off, and its frozen dung could not be'
                .. ' thawed: ' .. tostring(n), 'DUNG')
        end
    end
    -- A first poll still waiting for startup is called off with the rest.
    poll_wanted = false
    local api = _G.refinish_dispatch_api
    if api and api.unsubscribe then api.unsubscribe(START_KEY) end
    repeatUtil.cancel(REPEAT_KEY)
    -- v7: the rain gauge stops with the poll. Its record stays in the
    -- fort's site data as of its last reading (THE RAIN GAUGE, WHAT IT
    -- KEEPS).
    gauge_stop()
    gauge_on = nil
    clock = {}
    -- The dung counts are in the fort's site data as of the last poll
    -- (COUNTS, KEPT WITH THE FORT); nothing is held here once stopped.
    counts, last_t = nil, nil
end

return _ENV