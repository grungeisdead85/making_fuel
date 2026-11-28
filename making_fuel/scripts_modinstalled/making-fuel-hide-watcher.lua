--@ module = true
-- making-fuel-hide-watcher.lua
-- ==========================================
-- MAKING FUEL: HIDE STACKS
-- ==========================================
-- Vanilla butchery pays ONE skin per animal, flat, whatever its size.
-- A groundhog and a sperm whale hand over the same hide. This file
-- makes that skin carry the animal's real amount, and makes every job
-- that uses a stacked skin take its share and no more.
--
-- The currency IS the skin DF makes. Nothing is invented, so the hide
-- art, rot, the rotten prefix, miasma and the refuse pile's own fresh
-- and rotten raw hide settings (refuse fresh_raw_hide and
-- rotten_raw_hide in df-structures) are all DF's own.
--
--   BUTCHERY   the skin DF made carries the count in
--              material_amount.Leather, which DF renders as
--              "dingo skin [3]". A big animal splits at CAP_HIDES a
--              stack, so several tanners can work a giant at once and
--              whatever nobody reaches rots.
--
--   REMAINDER  a job that uses a stack eats the whole item. MEASURED
--              2026-09-11: vanilla tanning took "water buffalo cow
--              skin [4]" and returned one leather. So when a job
--              completes and the stack it held is gone, whatever the
--              reaction did not ask for comes back as a new stack where
--              the job ran. Tanning, parchment and any mod's reaction
--              ask for one, so each takes exactly one skin.
--
-- ---- THE ADAPTIVE ENGINE'S JOBS ARE ALREADY RIGHT ----
-- RM's engine (refinish-reaction-adaptive.lua, the pile code) reads a
-- corpse piece's count from material_amount, raises its ghost
-- reaction's reagent to the whole pile, and credits all of it: this
-- module's ash, char and retort burn a stack whole and pay for every
-- skin in it. Handing anything back there would pay twice. So the share
-- is read from the REACTION's reagent quantity, which is what DF
-- consumes by (the engine's own measurement), never from the job item
-- filter, which only governs seeking and which the engine leaves alone.
-- A reagent raised to the whole pile leaves nothing to hand back.
--
-- ==========================================
-- WHY NOT A GLOB ANY MORE (2026-09-26)
-- ==========================================
-- The currency was a GLOB of a per species inorganic, because a glob
-- has a dimension and vanilla never paid a skin's count. That took five
-- scripts and a sprite redirect, and the redirect was the dead end: DF
-- draws every glob except fat from ONE texture entry, so dressing skin
-- globs as hides dressed tallow, paste and press cake as hides in the
-- same frame. Once the remainder is handed back the count does pay, and
-- nothing needs inventing.
--
-- Retired with it: making-fuel-hide-sprite, -hide-mats, -hide-rot and
-- -hide-chain, and making_fuel_reactions_hide.json. Skins read as DF
-- names them again; the rename to "rawhide" went with hide-mats.
--
-- ==========================================
-- MEASURED IN THE FIRST TESTS (2026-09-26)
-- ==========================================
--   eventful's completion fires with the consumed stack already gone,
--   as making-fuel-hide-chain's pay_process relied on, and the hand
--   back works.
--
--   A stack run through a reaction comes back with its rot timer at
--   zero, every time. So rot_timer does not carry a skin's decay: DF
--   keeps that progress somewhere else, or resets the timer when the
--   stack is handled. A stack being worked stays fresh until it is
--   finished, and CAP_HIDES is what bounds that to ten runs. The carry
--   is still written, and the remainder line still logs it, in case
--   the field that holds the decay turns up.
--
-- ==========================================
-- WHAT THE LOOPS COST, AND WHY THEY ARE SHAPED THIS WAY
-- ==========================================
-- MEASURED 2026-09-26: 5 to 10 ms a second, top of the profiler nearly
-- all the time. The butchery poll ran EVERY FRAME and walked every item
-- in the fort every 120, and the remainder look had the dispatcher hand
-- it every reaction job every 10 frames. Neither needed to.
--
--   BUTCHERY runs on DFHack's item created event, the pattern the coal
--   and tinder watchers already use: a butchered skin is handled the
--   moment it exists, and nothing runs while nothing is made. Per the
--   Lua API the event misses only traders, migrants, invaders and
--   spider webs, none of which bring a fresh skin. A tail scan every
--   BACKSTOP_FRAMES is the insurance, and there is no full sweep at
--   all: DFHack's item::find is a binary search of world.items.all by
--   id (df-structures, StructType.pm), so the vector is ordered by id
--   and a new item is always at its tail.
--
--   REMAINDER watches the STACKS, not the jobs. A fort holds a few dozen
--   stacks and far more jobs, and an item attached to a job carries a
--   JOB specific ref pointing at it (DFHack's Job::attachJobItem,
--   reverse engineered from DF). So each look asks the stacks whether
--   they are in a job, and reads a job only when one is.
--
-- ==========================================
-- THE CURVE
-- ==========================================
--     skins = round((adult_size / HIDE_ANCHOR) ^ (2/3)), never below 1
--
-- The exponent is NOT a tuning dial. Hide is a SURFACE and mass is a
-- VOLUME, and surface scales as mass to the two thirds.
--
-- HIDE_ANCHOR is the dial: the adult_size that yields exactly one skin.
-- Whole skins only, rounded, and never below one, because vanilla pays
-- a wolf a skin and so must this.
--
--   creature            adult_size    curve   skins   stacks at 10
--   RAT                        100     0.07       1        1
--   WOLF                      4000     0.86       1        1
--   SHEEP                     5000     1.00       1        1
--   LLAMA                    18000     2.35       2        1
--   HORSE                    50000     4.64       5        1
--   WATER_BUFFALO           100000     7.37       7        1
--   DRAGON                 2500000    63.00      63        7
--   GIANT_SPERM_WHALE     20000000   251.98     252       26
--
-- adult_size lives on the CASTE. It is not the item's volume:
-- getVolume returns 350 for every corpse whatever the animal was.
-- ==========================================

local repeatUtil = require('repeat-util')
local eventful   = require('plugins.eventful')

-- ---- LOG IDENTITY, DECLARED HERE ----
-- RM core does not know this module exists and must never have to.
-- Guarded reqscript: without refinish-log the line falls back to the
-- same grammar, unsanitised, and the script still loads.
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'HIDE_WATCHER'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

local REPEAT_KEY = 'making_fuel_hide_watch'
local JOB_KEY    = 'making_fuel_hide_remainder'

-- ---- CADENCE ----
-- BUTCHERY is event driven. This is only how often the tail scan checks
-- that the event missed nothing; it visits only items made since its
-- last look, which is nearly always none.
local BACKSTOP_FRAMES = 100

-- REMAINDER. A reaction job holds a stack far longer than this between
-- claiming it and completing, so a look every 30 frames catches every
-- stack a job takes, and the share read again at completion covers a
-- reagent raise that lands after the last look.
local LOOK_FRAMES = 30

-- A stack that vanished is kept this many looks, so the completion
-- event still finds its record whichever runs first. After that it is
-- reported as gone with no completion seen.
local GRACE_LOOKS = 10

-- ==========================================
-- TUNING
-- ==========================================

-- adult_size that yields exactly one skin. MEASURED against the world's
-- own creature list: a sheep is 5000, so a sheep is one skin and
-- nothing a fort farms comes out worse than vanilla. Raise it to make
-- leather scarcer, lower it to make leather common. The ratio between
-- two animals is set by their sizes, not by this number.
-- MUST match T.HIDE_ANCHOR in making-fuel-tuning.lua, as HIDE_EXPONENT
-- and SANE_MAX_SKINS below must match theirs: the valuation counts a
-- hide's skins with tuning.skins_for to price each stack as its share
-- of the hide (bug run 2026-10-06). Change one, change both.
local HIDE_ANCHOR = 5000

-- Surface over volume. Do not turn this into a dial. If hides feel
-- wrong, move HIDE_ANCHOR.
local HIDE_EXPONENT = 2 / 3

-- Skins per stack. A giant splits into stacks of this many, so several
-- tanners can work it at once and whatever nobody reaches rots on its
-- own schedule. Every farm animal is ten or fewer, so it only touches
-- giants: a dragon is 7 stacks, a whale 26.
--
-- One stack per animal was tried and reverted, 2026-09-26. Only one job
-- can hold an item, so a whale's 252 went to a single tanner, and since
-- the rot timer resets each time a stack goes through a reaction, that
-- tanner could keep all 252 fresh indefinitely. At ten the reset buys
-- ten runs at most.
local CAP_HIDES = 10

-- Backstop against a raws mod with an absurd adult_size. Not a balance
-- figure. A giant sperm whale wants 252.
local SANE_MAX_SKINS = 2500

-- ==========================================
-- STATE
-- ==========================================
local armed   = false   -- false means preview: report, change nothing
local running = false
local seen    = {}      -- corpsepiece id -> true, already handled

-- item id -> true for every skin carrying two or more: the stacks on the
-- remainder watch. Built by the start walk and kept by whatever writes a
-- count, so the remainder look visits these and nothing else. Not named
-- `stacks`: handle_skin and split already use that for a list of counts,
-- and a local of the same name would take the write.
local watched = {}

-- job id -> { bid = holding building id, recs = { [item id] = what the
-- stack was, and the reagent it fills } }. Kept across stop and start,
-- because a data cycle restarts this file and a job mid tan must still
-- get its remainder. Cleared only when the world goes.
local snap  = {}
local looks = 0

-- ==========================================
-- LOG FUNNEL
-- ==========================================
-- One grammar, SYSTEM SUBSYSTEM SUBJECT TYPE | body, composed by
-- refinish-log. The panel filters on TYPE, so each call site states it:
--   DETAIL   debugging material, Debug only
--   INFO     what a player might check, Info and up
--   YIELD    the module made something, Info and up
--   WARNING and ERROR, everywhere
-- SUBJECT: SKIN for a butchered skin, REMAINDER for one handed back,
-- START and STOP. Every line reaches the log on disk; filtering is the
-- panel's job. The status and curve output answers a typed command, so
-- it prints.
local function log(typ, msg, subject)
    if not _G.refinish_log_event then return end
    local line
    if rlog then
        line = rlog.compose(LOG_SYS, LOG_SUB, subject, typ, msg)
    else
        line = string.format('%s %s %s %s | %s', LOG_SYS, LOG_SUB,
            tostring(subject or '-'), tostring(typ or 'UNTYPED'), tostring(msg))
    end
    _G.refinish_log_event(line)
end

local function try(fn, dflt)
    local ok, v = pcall(fn)
    if ok and v ~= nil then return v end
    return dflt
end

-- ==========================================
-- HANDS OFF THIS ONE
-- ==========================================
-- Every skin this file makes is marked the instant it exists, in the
-- same call, so neither the created event nor the backstop can see it
-- and pay for it again.
-- Public so anything else that makes a raw skin can do the same.
function ignore(item_id)
    seen[item_id] = true
end

-- ==========================================
-- THE COUNT ON A SKIN
-- ==========================================
-- material_amount.Leather holds it. DF's own butchery writes nothing
-- there, so 0 is one skin, and a single skin is left at 0 so it looks
-- exactly like vanilla's. Two or more renders as [N].
local function count_of(it)
    local n = try(function() return it.material_amount.Leather end, 0)
    if n < 1 then n = 1 end
    return n
end

local function set_count(it, n)
    return pcall(function() it.material_amount.Leather = (n >= 2) and n or 0 end)
end

local function token_of(it)
    return try(function() return tostring(dfhack.matinfo.decode(it):getToken()) end, '')
end

local CORPSEPIECE = df.item_type.CORPSEPIECE

-- A skin straight off the butcher: a raw hide with no count written.
-- Matched on the MATERIAL TOKEN, never on a flag: DF sets no resource
-- flag on skin at all. in_job does not stop it: a count is safe to
-- write onto a skin a job has already claimed.
local function is_fresh_skin(it)
    local ok = false
    pcall(function()
        if it:getType() ~= CORPSEPIECE then return end
        if it.flags.rotten then return end
        if it.material_amount.Leather ~= 0 then return end
        if not token_of(it):find(':SKIN$') then return end
        ok = true
    end)
    return ok
end

-- ==========================================
-- CURVE
-- ==========================================
-- Returns whole skins, and the raw curve value for the log.
local function skins_for(adult_size)
    if not adult_size or adult_size <= 0 then return 1, 0 end
    local raw = (adult_size / HIDE_ANCHOR) ^ HIDE_EXPONENT
    local n = math.floor(raw + 0.5)
    if n < 1 then n = 1 end
    if n > SANE_MAX_SKINS then n = SANE_MAX_SKINS end
    return n, raw
end

-- Counts per stack, largest first: 252 is twenty five of 10 and one of 2.
local function split(n)
    local stacks, left = {}, n
    while left > 0 do
        local k = math.min(left, CAP_HIDES)
        stacks[#stacks + 1] = k
        left = left - k
    end
    return stacks
end

-- ==========================================
-- READING THE ANIMAL OFF THE HIDE
-- ==========================================
-- A corpsepiece carries its own race and caste, so this polls for skins
-- instead of hooking the butcher job: the hide knows what it came off.
local function animal_of(it)
    local race, caste = try(function() return it.race end), try(function() return it.caste end)
    if not race or race < 0 then return nil end
    local cr = try(function() return df.global.world.raws.creatures.all[race] end)
    if not cr then return nil end
    if not caste or caste < 0 or caste >= #cr.caste then caste = 0 end
    local size = try(function() return cr.caste[caste].misc.adult_size end)
    if not size then return nil end
    return { race = race, caste = caste, name = tostring(cr.creature_id), size = size }
end

-- ==========================================
-- MAKING A SKIN
-- ==========================================
-- The SKIN material's place in the creature's own list, found by name.
-- A generic corpse piece is built from it: create-item reads the
-- partlayer as that position.
local function skin_position(race)
    local found = nil
    pcall(function()
        for i, m in ipairs(df.global.world.raws.creatures.all[race].material) do
            if tostring(m.id):upper() == 'SKIN' then found = i return end
        end
    end)
    return found
end

local function citizen()
    return try(function()
        local c = dfhack.units.getCitizens(true)
        return c and c[1]
    end)
end

-- One raw skin of n, built the way pay_process built its rawhide, which
-- worked in play: hackWish writes the body data in the order create-item
-- knows works, and then the fixes. MEASURED 2026-09-12 against a skin
-- DF's own butchery made: hackWish's comes out as LEATHER (corpse flag
-- leather, Leather=1), and leather never rots. Written to match DF's
-- exactly: not leather, rottable, blood coloured, no amounts, and no
-- unrottable tissue, so nothing is left behind when it rots away.
--
-- holder is a building to put it in, pos where to put it otherwise.
-- rot and rotten carry an old stack's decay onto the new one.
local function mint(race, caste, n, holder, pos, rot, rotten)
    local skin = skin_position(race)
    if not skin then return nil, 'no SKIN material on race ' .. tostring(race) end
    local unit = citizen()
    if not unit then return nil, 'no citizen to build against' end

    local accessors = {
        get_unit        = function() return unit end,
        get_item_type   = function() return true, CORPSEPIECE, -1 end,
        -- ok, mattype, matindex, caste, bodypart, partlayer, generic
        get_mat         = function() return true, -1, race, caste, 1, skin, true end,
        get_quality     = function() return true, df.item_quality.Ordinary end,
        get_description = function() return true, '' end,
        get_count       = function() return true, 1 end,
    }
    local made = nil
    local ok, err = pcall(function()
        made = reqscript('modtools/create-item').hackWish(accessors,
            { count = 1, pos = pos or unit.pos })
    end)
    if not ok or not made or not made[1] then
        return nil, tostring(err or 'hackWish made nothing')
    end
    local it = made[1]
    -- Before anything else, so no butchery poll can pay for it.
    seen[it.id] = true

    for _, fix in ipairs({ { 'leather', false }, { 'rottable', true },
                           { 'use_blood_color', true } }) do
        pcall(function() it.corpse_flags[fix[1]] = fix[2] end)
    end
    pcall(function()
        for i in ipairs(it.material_amount) do it.material_amount[i] = 0 end
    end)
    pcall(function()
        it.largest_unrottable_tissue.mat_type  = -1
        it.largest_unrottable_tissue.mat_index = -1
    end)

    set_count(it, n)
    if n >= 2 then watched[it.id] = true end
    if rot and rot > 0 then pcall(function() it.rot_timer = rot end) end
    if rotten then pcall(function() it.flags.rotten = true end) end
    if holder then pcall(function() dfhack.items.moveToBuilding(it, holder) end) end
    return it
end

local function where(it)
    local holder = try(function() return dfhack.items.getHolderBuilding(it) end)
    local pos = nil
    pcall(function()
        local x, y, z = dfhack.items.getPosition(it)
        if x then pos = xyz2pos(x, y, z) end
    end)
    return holder, pos
end

local function name_of(it)
    return try(function() return dfhack.items.getDescription(it, 0) end, '?')
end

-- ==========================================
-- BUTCHERY: ONE SKIN BECOMES THE ANIMAL'S AMOUNT
-- ==========================================
-- The extra stacks are made first, so one that cannot be made folds its
-- count back onto DF's own skin instead of being lost.
local function handle_skin(it)
    seen[it.id] = true

    local animal = animal_of(it)
    if not animal then
        log('WARNING', string.format('#%d: could not read race/caste. Left as one skin.',
            it.id), 'SKIN')
        return
    end

    local n, raw = skins_for(animal.size)
    local stacks = split(n)
    log('DETAIL', string.format('%s size %d -> curve %.2f -> %d skin(s) in %d stack(s)',
        animal.name, animal.size, raw, n, #stacks), 'SKIN')
    if n == 1 then return end

    if not armed then
        -- INFO: preview mode only runs when typed, and this is what it
        -- is run for.
        log('INFO', string.format('  PREVIEW: would write %d on #%d and make %d more stack(s).',
            stacks[1], it.id, #stacks - 1), 'SKIN')
        return
    end

    -- A stack that cannot be made stops the rest: whatever refused one
    -- refuses them all, so everything left goes onto DF's skin, said once.
    local holder, pos = where(it)
    local rot = try(function() return it.rot_timer end, 0)
    local first, made = stacks[1], 1
    for i = 2, #stacks do
        local extra, why = mint(animal.race, animal.caste, stacks[i], holder, pos, rot, false)
        if extra then
            made = made + 1
        else
            local rest = 0
            for k = i, #stacks do rest = rest + stacks[k] end
            first = first + rest
            log('ERROR', string.format('  a stack could not be made (%s). The %d left went onto #%d.',
                tostring(why), rest, it.id), 'SKIN')
            break
        end
    end
    if not set_count(it, first) then
        log('ERROR', string.format('  the count could not be written on #%d. It stays one skin.',
            it.id), 'SKIN')
        return
    end
    if first >= 2 then watched[it.id] = true end
    log('YIELD', string.format('%s: %d skin(s) in %d stack(s), "%s" first.',
        animal.name, n, made, name_of(it)), 'SKIN')
end

-- ==========================================
-- BUTCHERY: THE CREATED EVENT, AND THE TAIL AS A BACKSTOP
-- ==========================================
-- Every item DF makes passes through here once. Nearly all of them fail
-- the first test, a bare type check, and cost one lookup. The skins this
-- file makes are already in `seen` when their event arrives.
local function created(item_id)
    if not running or seen[item_id] then return end
    local it = df.item.find(item_id)
    if not it or it:getType() ~= CORPSEPIECE then return end
    if is_fresh_skin(it) then handle_skin(it) end
end

local function on_created(item_id)
    pcall(created, item_id)
end

-- ---- THE TAIL ----
-- world.items.all is ordered by id, so walking backward to the high
-- water mark visits only what was made since the last look. Candidates
-- are collected before any are handled, because making an item inserts
-- into world.items.all.
local last_item_id = -1

local function scan_tail(todo)
    local items = df.global.world.items.all
    local high = last_item_id
    for i = #items - 1, 0, -1 do
        local it = items[i]
        local id = it.id
        if id <= last_item_id then break end
        if id > high then high = id end
        if not seen[id] and it:getType() == CORPSEPIECE and is_fresh_skin(it) then
            todo[#todo + 1] = it
        end
    end
    last_item_id = high
end

local function backstop()
    if not dfhack.isMapLoaded() then return end
    local todo = {}
    pcall(scan_tail, todo)
    for _, it in ipairs(todo) do pcall(handle_skin, it) end
end

-- ==========================================
-- REMAINDER: WHAT A JOB DID NOT ASK FOR COMES BACK
-- ==========================================
-- The reaction behind a job, by code. The index is remembered and
-- checked against the code on every use, because the reaction list
-- changes on a data cycle and the ghost engine cuts and sweeps clones.
-- No reaction object is ever held between looks.
local rxn_at = {}
local function reaction_named(code)
    local list = df.global.world.raws.reactions.reactions
    local i = rxn_at[code]
    if i and i < #list and list[i].code == code then return list[i] end
    -- ONE LOOKUP, NOT ONE WALK: RM's reaction index answers by code with
    -- the position, checked on use (refinish-resolve.lua, REACTIONS); a
    -- walk of the array cost 38 ms with 103,543 reactions (walk probe,
    -- 2026-09-30) and stays as the fallback.
    local f = _G.refinish_find_reaction
    if f then
        local ok, r, at = pcall(f, code)
        if ok then
            if r then rxn_at[code] = at end
            return r
        end
    end
    for j, r in ipairs(list) do
        if r.code == code then rxn_at[code] = j return r end
    end
    return nil
end

-- How many units the job's reaction consumes from reagent ri. nil when
-- it cannot be read.
local function share_of(job, ri)
    return try(function()
        return reaction_named(job.reaction_name).reagents[ri].quantity
    end)
end

-- One stack found in a job. Only a reaction consumes a skin, so any other
-- job (a haul, a dump) is left alone, and so is an item filling no
-- reagent slot. The share is rewritten each look, because the engine
-- raises a managed job's reagent after the stack arrives.
local function record(it)
    local ref = dfhack.items.getSpecificRef(it, df.specific_ref_type.JOB)
    local job = ref and ref.data.job
    if not job or job.job_type ~= df.job_type.CustomReaction then return end
    local idx = -1
    for _, iref in ipairs(job.items) do
        if iref.item and iref.item.id == it.id then
            idx = iref.job_item_idx
            break
        end
    end
    if idx < 0 then return end
    local ri = job.job_items.elements[idx].reagent_index
    local s = snap[job.id]
    if not s then
        s = { recs = {}, bid = try(function() return dfhack.job.getHolder(job).id end) }
        snap[job.id] = s
    end
    local r = s.recs[it.id]
    if not r then
        local _, pos = where(it)
        r = { n = count_of(it), race = it.race, caste = it.caste, pos = pos,
              name = name_of(it), ri = ri }
        s.recs[it.id] = r
    end
    local q = share_of(job, ri) or 1
    r.share = (q < 1) and 1 or q
    r.rot, r.rotten = it.rot_timer, it.flags.rotten
end

-- Every LOOK_FRAMES, unpaused. Each stack is asked whether it is in a
-- job, and only a stack in a job costs more than a lookup. Then every
-- record is checked against its stack: one that left its job without
-- being consumed is dropped, and one that vanished waits for the
-- completion event.
local function look()
    looks = looks + 1
    for id in pairs(watched) do
        local it = df.item.find(id)
        if not it then
            watched[id] = nil
        elseif it.flags.in_job then
            pcall(record, it)
        end
    end
    for job_id, s in pairs(snap) do
        for item_id, r in pairs(s.recs) do
            local it = df.item.find(item_id)
            if it then
                local ref = dfhack.items.getSpecificRef(it, df.specific_ref_type.JOB)
                local job = ref and ref.data.job
                if not job or job.id ~= job_id then s.recs[item_id] = nil end
            else
                r.gone = r.gone or looks
                if looks - r.gone > GRACE_LOOKS then
                    s.recs[item_id] = nil
                    log('WARNING', string.format('job %d ended with #%d "%s" gone and no'
                        .. ' completion seen. Nothing handed back.', job_id, item_id, r.name),
                        'REMAINDER')
                end
            end
        end
        if next(s.recs) == nil then snap[job_id] = nil end
    end
end

local function poll_look()
    if not dfhack.isMapLoaded() or df.global.pause_state then return end
    pcall(look)
end

-- The completed job is a copy; its items are already consumed. A stack
-- that still exists was not eaten (a preserved reagent, or a job that
-- ended without using it), and nothing is owed for it.
local function hand_back(job, s, id, r)
    local left = r.n - math.min(r.n, r.share)
    if left < 1 then
        log('DETAIL', string.format('job %d took all %d of #%d "%s". Nothing to hand back.',
            job.id, r.n, id, r.name), 'REMAINDER')
        return
    end
    if not armed then
        log('INFO', string.format('  PREVIEW: job %d used %d of #%d "%s", would hand back %d.',
            job.id, r.share, id, r.name, left), 'REMAINDER')
        return
    end
    if not r.race then
        log('ERROR', string.format('job %d used #%d "%s", but its race was not read. %d skin(s) lost.',
            job.id, id, r.name, left), 'REMAINDER')
        return
    end
    local holder = try(function() return dfhack.job.getHolder(job) end)
                   or (s.bid and try(function() return df.building.find(s.bid) end))
    local it, why = mint(r.race, r.caste, left, holder, r.pos, r.rot, r.rotten)
    if not it then
        log('ERROR', string.format('job %d used #%d "%s"; the %d left could not be made (%s).',
            job.id, id, r.name, left, tostring(why)), 'REMAINDER')
        return
    end
    local rot_back = try(function() return it.rot_timer end, '?')
    log('YIELD', string.format('job %d used %d of #%d "%s": handed back #%d "%s", rot timer %s'
        .. ' written, %s read back.', job.id, r.share, id, r.name, it.id, name_of(it),
        tostring(r.rot), tostring(rot_back)), 'REMAINDER')
end

local function on_done(job)
    if not running then return end
    local s = snap[job.id]
    if not s then return end
    snap[job.id] = nil
    for id, r in pairs(s.recs) do
        if not df.item.find(id) then
            -- A reagent raise that landed after the last look is read here
            -- if the reaction still exists. The larger share wins, so a
            -- whole burn is never paid twice.
            local q = share_of(job, r.ri)
            if q and q > r.share then r.share = q end
            pcall(hand_back, job, s, id, r)
        end
    end
end

-- ==========================================
-- LIFECYCLE
-- ==========================================
function start(arm)
    armed = arm and true or false
    if not running then
        -- One walk at start. Every skin already here is marked handled, so
        -- starting in an established fort, or after a load, pays nothing
        -- twice; every stack goes on the remainder watch; and the walk
        -- sets the tail's high water mark.
        local n, n_stacks = 0, 0
        pcall(function()
            for _, it in ipairs(df.global.world.items.all) do
                if it.id > last_item_id then last_item_id = it.id end
                if it:getType() == CORPSEPIECE and token_of(it):find(':SKIN$') then
                    seen[it.id] = true
                    n = n + 1
                    if it.material_amount.Leather >= 2 then
                        watched[it.id] = true
                        n_stacks = n_stacks + 1
                    end
                end
            end
        end)

        -- Butchery: the created event, and the tail as its backstop.
        -- Both events are enabled here rather than trusting another file
        -- to have done it: a hook on an event nobody enabled is never
        -- called, and fails without a word.
        pcall(function() eventful.enableEvent(eventful.eventType.ITEM_CREATED, 0) end)
        eventful.onItemCreated[REPEAT_KEY] = on_created
        repeatUtil.scheduleEvery(REPEAT_KEY, BACKSTOP_FRAMES, 'frames', backstop)

        -- Remainder: completion, and the look over the stacks.
        pcall(function() eventful.enableEvent(eventful.eventType.JOB_COMPLETED, 0) end)
        eventful.onJobCompleted[JOB_KEY] = on_done
        -- ---- AND EVERY UNIT OF A WORK ORDER ----
        -- DFHack reports a work order's job once, at the order's last unit;
        -- RM's job units service reports every unit on the tick it finishes,
        -- to this same handler (refinish-job-units.lua). Without the service,
        -- DFHack's report is the only one, as before.
        local units = _G.refinish_job_units_api
        if units and units.subscribe then units.subscribe(JOB_KEY, on_done) end
        repeatUtil.scheduleEvery(JOB_KEY, LOOK_FRAMES, 'frames', poll_look)

        running = true
        log('DETAIL', string.format('%d existing skin(s) marked as already handled, %d'
            .. ' stack(s) on the remainder watch.', n, n_stacks), 'START')
    end
    -- INFO when started in preview, which is only ever typed.
    log(armed and 'DETAIL' or 'INFO', armed
        and 'ARMED. Butchery pays stacked skins; jobs hand back what they did not use.'
        or 'PREVIEW. Reporting only, nothing will change.', 'START')
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    repeatUtil.cancel(JOB_KEY)
    eventful.onItemCreated[REPEAT_KEY] = nil
    eventful.onJobCompleted[JOB_KEY] = nil
    local units = _G.refinish_job_units_api
    if units and units.unsubscribe then units.unsubscribe(JOB_KEY) end
    running = false
    armed   = false
    log('DETAIL', 'stopped.', 'STOP')
end

-- Item ids and job ids belong to one world. A new world starts clean, or
-- an old id could hide a fresh skin and the high water mark could skip
-- the new world's items.
dfhack.onStateChange.making_fuel_hide_watcher = function(code)
    if code == SC_WORLD_UNLOADED then
        seen, watched, snap, rxn_at = {}, {}, {}, {}
        last_item_id, looks = -1, 0
    end
end

function status()
    local n_seen, n_stacks, n_jobs = 0, 0, 0
    for _ in pairs(seen) do n_seen = n_seen + 1 end
    for _ in pairs(watched) do n_stacks = n_stacks + 1 end
    for _ in pairs(snap) do n_jobs = n_jobs + 1 end
    print(string.format('running %s, armed %s, anchor %d, %d a stack', tostring(running),
        tostring(armed), HIDE_ANCHOR, CAP_HIDES))
    print(string.format('  %d skin(s) marked handled, %d stack(s) watched, %d job(s) holding one',
        n_seen, n_stacks, n_jobs))
end

-- The curve for every kind of animal on the map, without touching the game.
function curve()
    local done = {}
    for _, u in ipairs(df.global.world.units.active) do
        local race = u.race
        if not done[race] then
            done[race] = true
            local cr = df.global.world.raws.creatures.all[race]
            local size = try(function() return cr.caste[0].misc.adult_size end)
            if size then
                local n, raw = skins_for(size)
                print(string.format('  %-24s size %-10d curve %7.2f  %4d skin(s) in %d stack(s)',
                    tostring(cr.creature_id), size, raw, n, #split(n)))
            end
        end
    end
end

-- ==========================================
-- CLI
-- ==========================================
-- The guard is not optional. `--@ module = true` only makes the file
-- reqscript-able; it does NOT stop the body running.
if dfhack_flags and dfhack_flags.module then return end

local cmd = ...
if cmd == 'on' then
    start(true)
elseif cmd == 'preview' then
    start(false)
elseif cmd == 'off' then
    stop()
elseif cmd == 'status' then
    status()
elseif cmd == 'curve' then
    curve()
else
    print('usage: making-fuel-hide-watcher preview | on | off | status | curve')
end