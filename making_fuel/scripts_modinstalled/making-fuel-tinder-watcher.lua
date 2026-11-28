--@ module = true
-- making-fuel-tinder-watcher.lua
-- ==========================================
-- THE FUEL WOOD HOP
-- ==========================================
-- THE INVARIANT: no module fuel tool in the world carries real
-- species WOOD, ever, and no sawdust ground from one keeps the twin
-- (THE UNHOP).
--
-- The reactions that mint these tools inherit their material from a
-- reagent (PRESS_TINDER from sawdust, every SPLIT_ from the item
-- being split), which is the species' wood and the RIGHT SPECIES,
-- wrong twin: real wood must never carry FUEL (the container
-- doctrine ruling, or every wooden bed in the fort becomes furnace
-- feed), so the fuel class lives on the twin that
-- making-fuel-tinder-mat appended to the same plant. The hop is two
-- field writes, and the item arrives already knowing its plant, so
-- there is nothing to capture and no job to watch.
--
-- THE TWIN IS A MATERIAL. A hopped kindling is still a kindling:
-- it keeps its own itemdef, its own name, its own size and every
-- reaction that names it. All that changes is which material it
-- is made of, from real oak WOOD to the oak twin beside it. An
-- oak kindling still reads 'oak kindling'.
--
-- WHAT HOPS, and why each one:
--   TINDER    fire starting grade, pressed from sawdust or bark.
--   KINDLING  the split currency. Everything wooden in the fort
--             becomes this, and it is the fort's bulk fuel, so it
--             has to burn like one.
-- BRANCH is deliberately absent. A branch is raw wood off a tree,
-- not a made fuel, and it enters the economy by being split.
--
-- THE UNHOP, the hop's mirror (2026-10-29). What is made FROM a fuel
-- tool inherits the twin the same way: sawdust ground from kindling at
-- the mill (GRIND_SAWDUST_KINDLING) takes the kindling's material. The
-- twin carries FUEL and FUEL_BULK, so sawdust on it would be a bulk fuel
-- unit, credited a quarter charcoal each wherever it burned (is_bulk_fuel,
-- making-fuel-adaptive-valuation.lua) and taken by every kiln fuel slot,
-- and the wooden blocks pressed from it would be fuel too. So it goes back
-- onto its tree's real WOOD, which is what it is. Only the tools in
-- HOP_TOOLS may wear the twin; UNHOP_TOOLS lists what must come off it.
--
-- SOURCES, coal watcher doctrine: onItemCreated for the instant
-- path, plus a sweep of the TOOL vector every SWEEP_FRAMES for
-- traders, migrants and anything else the event misses. The sweep
-- spares trader owned goods until bought, same rule, same reason.
--
-- COST NOTE: kindling is numerous where tinder never was, so the
-- sweep gets an integer only early out for items already wearing
-- their twin. Without it every kindling in the fort pays a matinfo
-- decode on every sweep forever.
--
-- MEASURED 2026-09-24: 4.6 ms a second on the old 5 frame sweep,
-- 0.23 ms a call, a closure built for every tool in the fort on every
-- pass. Everything a reaction makes hops on the created event the
-- frame it exists, so the sweep is only ever catching goods bought or
-- carried in, and a bought kindling that burns a few seconds late
-- costs nothing. Hence SWEEP_FRAMES, and the hop body hoisted out of
-- its closure.
--
-- MEASURED 2026-10-02 (DFHack's own counters, print_timers): 1,840 ms
-- in one session, the largest named Lua timer RM had, with about 10,000
-- tools in the fort (the tool record alone holds 9,850) and the sweep
-- reading every one of them. So the sweep now reads the items made
-- since the last one, the trader goods waiting to be bought, and a
-- slice of the TOOL vector (THE SWEEP, the coal watcher's poll in
-- making-fuel-coal-watcher.lua, the same three parts).
-- ==========================================

local eventful   = require('plugins.eventful')
local repeatUtil = require('repeat-util')

local REPEAT_KEY = 'making_fuel_tinder_watcher'

-- The backstop sweep's cadence. See the COST NOTE above.
local SWEEP_FRAMES = 300

-- Tools of the TOOL vector the backstop reads a sweep (THE SWEEP). A
-- fixed number, so a sweep costs the same however many tools the fort
-- holds, and a whole pass takes one sweep per this many tools: 10 at
-- 10,000 tools.
local BACKSTOP_SLICE = 1000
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
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'TINDER_WATCHER'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

-- Every tool itemdef whose items must wear the fuel twin instead of
-- real wood. Add an id here and the hop covers it; nothing else in
-- this file needs to know how many there are.
local HOP_TOOLS = {
    'MAKING_FUEL_TINDER',
    'MAKING_FUEL_KINDLING',
}

-- Every tool itemdef whose items must wear real wood, never the twin,
-- whatever they were made from (THE UNHOP, header). RM's sawdust is
-- the only one: kindling is the only fuel tool anything grinds.
local UNHOP_TOOLS = {
    'REFINISH_SAWDUST_TOOL',
}

-- Which way a resolved subtype goes.
local HOP, UNHOP = 'hop', 'unhop'

-- Resolved on first need, then cached: itemdef subtype integer ->
-- HOP or UNHOP. Reset by start() so a recycle re-resolves against the
-- freshly injected itemdefs rather than last session's indices.
local hop_subtypes = nil

-- Plant index -> the mat_type of that tree's real WOOD, found on first
-- need, or false for a plant without one. A plant's materials only grow
-- at the end (making-fuel-tinder-mat.lua, APPEND ONLY), so WOOD never
-- moves within a session. Reset by start().
local wood_types = {}

-- ==========================================
-- LOG FUNNEL
-- ==========================================
-- Every line this file writes goes through log(), in the one grammar
-- the log panel reads: SYSTEM SUBSYSTEM SUBJECT TYPE | body, composed
-- by refinish-log. The identity above is declared by the module, not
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
-- SUBJECT is the correlation slot: RESOLVE for the tool lookup, TWIN
-- for a single plant, SWEEP for the poll, START and STOP.
--
-- This replaces a log() that let refinish-log guess TYPE from the
-- words (read_type) and printed to the console when RM was not loaded.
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

-- Plants already reported as having no twin, so the sweep reports each
-- one once rather than on every pass.
-- Reset by start().
local no_twin_logged = {}

-- The same, for a plant with no WOOD to unhop onto (THE UNHOP).
local no_wood_logged = {}

-- ==========================================
-- SUBTYPE RESOLUTION
-- ==========================================
-- One walk of the itemdef list builds the whole set, both ways. Returns
-- nil until at least one fuel tool resolves, so a hop attempted before
-- injection simply declines rather than caching an empty set and
-- declining forever. Only the fuel tools are counted: without them
-- there is no twin, and nothing to unhop.
local function resolve_subtypes()
    if hop_subtypes then return hop_subtypes end
    local want, found = {}, {}
    for _, id in ipairs(HOP_TOOLS) do want[id] = HOP end
    for _, id in ipairs(UNHOP_TOOLS) do want[id] = UNHOP end
    local n = 0
    for _, td in ipairs(df.global.world.raws.itemdefs.tools) do
        local way = want[td.id]
        if way then
            found[td.subtype] = way
            if way == HOP then n = n + 1 end
        end
    end
    if n == 0 then return nil end
    hop_subtypes = found
    if n < #HOP_TOOLS then
        -- ERROR: the unresolved tools stay on real wood, which carries
        -- no fuel class, so they will not burn.
        log('ERROR', ('only %d of %d fuel tools resolved; the rest will keep '
             .. 'real wood, report it.'):format(n, #HOP_TOOLS), 'RESOLVE')
    end
    return hop_subtypes
end

-- ==========================================
-- THE UNHOP
-- ==========================================
-- The plant's real WOOD, as a mat_type: 419 plus its place among the
-- plant's materials, the same arithmetic the twin's own mat_type uses.
local function wood_type_of(pi)
    local t = wood_types[pi]
    if t ~= nil then return t end
    t = false
    pcall(function()
        for mi, mat in ipairs(df.global.world.raws.plants.all[pi].material) do
            if mat.id == 'WOOD' then t = 419 + mi; return end
        end
    end)
    wood_types[pi] = t
    return t
end

-- UNHOP = put back on real wood. False = not on a twin, or a caravan's.
-- Two integer reads for anything not on a twin, as the hop's early out,
-- so the sweep's walk of every sawdust in the fort stays cheap. A
-- caravan's goods are left as they are and not kept waiting: nothing a
-- caravan brings can wear a twin this fort made.
local function unhop_body(item)
    if item.flags.trader then return false end
    local twins = _G.making_fuel_fuelwood_twin
    local twin = twins and twins[item.mat_index]
    if not twin or item.mat_type ~= twin.mat_type then return false end
    local wt = wood_type_of(item.mat_index)
    if not wt then
        -- ERROR, once per plant: this sawdust keeps the twin and burns as
        -- a fuel unit. A tree with a twin always has the WOOD it was
        -- cloned from, so this is a bug.
        if not no_wood_logged[item.mat_index] then
            no_wood_logged[item.mat_index] = true
            log('ERROR', ('no WOOD on plant %d to put sawdust back on; it'
                 .. ' keeps fuel wood, report it.'):format(item.mat_index), 'TWIN')
        end
        return false
    end
    -- The plant stays the same: a twin's mat_index IS its plant's index.
    item.mat_type = wt
    return UNHOP
end

-- ==========================================
-- THE HOP
-- ==========================================
-- True = converted. UNHOP = put back on real wood (THE UNHOP). False =
-- not ours, or already where it belongs.
--
-- The body is hoisted out of the pcall, so the sweep and the created
-- event call pcall(hop_body, item) and build no closure per item.
local function hop_body(item)
    if not df.item_toolst:is_instance(item) then return false end
    local subs = resolve_subtypes()
    -- item.subtype is a POINTER to the itemdef, not an integer.
    -- The integer is one field further in.
    local way = subs and subs[item.subtype.subtype]
    if not way then return false end
    if way == UNHOP then return unhop_body(item) end
    -- A caravan's own goods: not yet. The second answer says so, and
    -- the sweep keeps the item waiting until it is bought (THE SWEEP).
    if item.flags.trader then return false, true end

    local twins = _G.making_fuel_fuelwood_twin
    if not twins then return false end

    -- ---- EARLY OUT, NO DECODE ----
    -- For a plant material the item's mat_index IS the plant
    -- index, which is exactly how the twin map is keyed. So an
    -- item already wearing its twin is two integer reads away
    -- from being skipped, and the sweep stays affordable at
    -- kindling volumes.
    --
    -- mat_type alone would not do it: it is 419 plus the
    -- material's position WITHIN its plant, so two different
    -- plants can share the number. The pair is what identifies.
    local twin = twins[item.mat_index]
    if twin and item.mat_type == twin.mat_type then return false end

    local mi = dfhack.matinfo.decode(item)
    if not mi or not mi.material then return false end
    -- Bark strips inherit the BARK material through the press;
    -- the hop lands both on the same wood cloned twin, which is
    -- physically right, since bark tinder burns as its tree.
    local mid = mi.material.id
    if mid ~= 'WOOD' and mid ~= 'BARK' then return false end

    -- Re-read off the decoded index rather than trusting the
    -- raw field: BARK and WOOD both live on the plant, so
    -- mi.index is the authoritative plant number here.
    twin = twins[mi.index]
    if not twin then
        -- ERROR, once per plant: this tool stays on real wood and
        -- will not burn. Without the once, the 5 frame sweep would
        -- repeat it for every such tool on every pass.
        if not no_twin_logged[mi.index] then
            no_twin_logged[mi.index] = true
            log('ERROR', ('no twin for plant %d; fuel tool left as wood, '
                 .. 'report it.'):format(mi.index), 'TWIN')
        end
        return false
    end
    item.mat_type  = twin.mat_type
    item.mat_index = twin.mat_index
    return true
end

-- Whether the item hopped (true, or UNHOP when it went back to real
-- wood), and whether it is a fuel tool a caravan still owns, to be
-- tried again once bought.
local function hop(item)
    local ok, did, wait = pcall(hop_body, item)
    return ok and did or false, ok and wait or false
end

-- ==========================================
-- THE SWEEP
-- ==========================================
-- Three parts, as in the coal watcher's poll (THE POLL,
-- making-fuel-coal-watcher.lua), whose reasons hold here word for word:
--
--   NEW ITEMS. Every item made since the last sweep, read off the end
--   of world.items.all whatever its flags, so trader, migrant and
--   invader goods are seen as they arrive. items.all is kept in id
--   order (DFHack's item lookup and its created check both binary
--   search it); the read checks the order and says so once if broken.
--
--   WAITING. Fuel tools a caravan still owns, kept by id and tried
--   every sweep until bought or gone.
--
--   EVERYTHING ELSE. The walk of the TOOL vector stays as the backstop,
--   BACKSTOP_SLICE tools a sweep. It finds what the other two cannot,
--   a fuel tool something put back on real wood after it was made,
--   now within a pass instead of a sweep.
--
-- The first sweep of a session reads every tool, as every sweep used
-- to (THE OPENING SWEEP). A hop rewrites the item in place and removes
-- nothing, so no vector shifts under a walk. Until 2026-10-02 every
-- sweep walked the whole TOOL vector.
-- ==========================================
-- The sweep's state, set afresh by start().
local tail_next  = nil      -- the first id the next sweep reads as new; nil until the opening sweep
local waiting    = {}       -- id -> true: fuel tools a caravan still owns
local cursor     = 0        -- the backstop's place in the TOOL vector
local passes     = 0        -- whole backstop passes this session
local order_said = false    -- the order warning, once a session

-- The first position in items.all holding an item id of at least id.
local function first_at_or_after(all, id)
    local lo, hi = 0, #all
    while lo < hi do
        local mid = (lo + hi) // 2
        if all[mid].id < id then lo = mid + 1 else hi = mid end
    end
    return lo
end

local function sweep()
    -- n hopped onto the twin, u put back on real wood (THE UNHOP).
    local n, u = 0, 0
    pcall(function()
        local vec = df.global.world.items.other.TOOL
        local function try(item)
            local did, wait = hop(item)
            if did == UNHOP then
                u = u + 1
            elseif did then
                n = n + 1
            elseif wait then
                waiting[item.id] = true
            end
        end

        if not tail_next then
            -- ---- THE OPENING SWEEP ----
            tail_next = df.global.item_next_id
            for _, item in ipairs(vec) do try(item) end
            return
        end

        -- ---- NEW ITEMS ----
        local all = df.global.world.items.all
        local top = df.global.item_next_id
        if tail_next < top then
            local prev = -1
            for i = first_at_or_after(all, tail_next), #all - 1 do
                local item = all[i]
                local id = item.id
                if id >= top then break end
                if id < prev and not order_said then
                    -- WARNING: the read of new items may miss some; the
                    -- backstop still hops them.
                    order_said = true
                    log('WARNING', string.format('items.all is out of id order'
                        .. ' at item %d, so the read of new items can miss'
                        .. ' one; the backstop still hops it.', id), 'SWEEP')
                end
                prev = id
                try(item)
            end
            tail_next = top
        end

        -- ---- WAITING ----
        -- Taken off the list first, then tried: try() puts back any
        -- still waiting, which a walk of the list itself must not do.
        local ids = {}
        for id in pairs(waiting) do ids[#ids + 1] = id end
        waiting = {}
        for _, id in ipairs(ids) do
            local item = df.item.find(id)
            if item then try(item) end
        end

        -- ---- A SLICE OF THE BACKSTOP ----
        local n_vec = #vec
        if cursor >= n_vec then cursor = 0 end
        local stop = math.min(cursor + BACKSTOP_SLICE, n_vec)
        for i = cursor, stop - 1 do try(vec[i]) end
        cursor = stop
        if cursor >= n_vec then
            cursor = 0
            passes = passes + 1
        end
    end)
    if n > 0 then
        log('DETAIL', ('sweep hopped %d fuel tool(s) to twin wood.'):format(n),
            'SWEEP')
    end
    if u > 0 then
        log('DETAIL', ('sweep put %d sawdust back on real wood.'):format(u),
            'SWEEP')
    end
end

function start()
    -- Injection may have moved subtypes since last session, so the
    -- cache never survives a start.
    hop_subtypes = nil
    no_twin_logged, no_wood_logged, wood_types = {}, {}, {}
    tail_next, waiting, cursor, passes, order_said = nil, {}, 0, 0, false
    eventful.onItemCreated[REPEAT_KEY] = function(item_id)
        local item = df.item.find(item_id)
        if item then hop(item) end
    end
    -- Enabled here as well, not left to the coal watcher: with the
    -- sweep now a slow backstop, fresh kindling has to hop on the
    -- event. Frequency 0, the same as every sibling, so this changes
    -- nothing when the coal watcher has already asked for it.
    eventful.enableEvent(eventful.eventType.ITEM_CREATED, 0)
    repeatUtil.scheduleEvery(REPEAT_KEY, SWEEP_FRAMES, 'frames', sweep)
    log('DETAIL', 'active. No tinder and no kindling wears real wood, and no'
        .. ' sawdust wears fuel wood.', 'START')
end

function stop()
    eventful.onItemCreated[REPEAT_KEY] = nil
    repeatUtil.cancel(REPEAT_KEY)
    hop_subtypes = nil
    log('DETAIL', 'stopped.', 'STOP')
end

return _ENV