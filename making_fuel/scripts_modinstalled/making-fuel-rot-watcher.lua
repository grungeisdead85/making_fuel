-- making-fuel-rot-watcher.lua  (v4)
-- =====================================================================
-- ROT TARGETING
-- CHAR_ROT is a normal furnace reaction the player queues natively.
-- Its raws reagent asks class ROT_LOCK, carried only by the rot key
-- material, so the menu reads available exactly when the key exists
-- and is reachable. This watcher does what DF cannot: it selects
-- items where item.flags.rotten is true (or vermin REMAINS) and
-- attaches them to each queued job, and it keeps the key itself out
-- of the fetcher's hands. A rotted body the cremate watcher claims is
-- not rot here: it is left to its cremation (BODIES ARE CREMATED, NOT
-- COMPOSTED, 2026-10-21).
--
-- Measured so far: a hidden key fails only when unreachable, so the
-- key lives at a completed site: a wood furnace, a retort, or a farmer's
-- workshop for compost (rot_site); at a site that takes from linked
-- piles, in the first of them, the only place DF looks (KEYS FOLLOW THE
-- LINKS, ensure_key), and such a site takes only the rot lying in them
-- (A LINKED SITE TAKES FROM ITS PILES). DF honors and re-tests the
-- live job filter on delivery, so the seal mirrors the chosen item.
-- A linked item in transit does not count toward quantity, so after
-- attaching, quantity goes to zero. Claiming
-- the key with in_job was tried and measured: the scanner does not
-- count claimed items (menu red), so the key stays unclaimed and
-- hidden (measured fine), and the seal is its protection.
--
-- Nothing is silent: every state prints once on entry and exit.
-- =====================================================================

--@ module = true

local repeatUtil = require('repeat-util')
local eventful   = require('plugins.eventful')

-- ---- TWO SPEEDS, AND WHY ----
-- Measured 2026-09-13: this file cost 527 ms of every wall second,
-- 21 full item walks a second, because ensure_key() ran on the job
-- poll's cadence. The two halves do not need the same clock.
--
-- JOBS are sealed at POSTING, through onJobInitiated, which fires
-- before any hauler is dispatched (the access layer and the hijacker
-- both measured items=0 at initiate). That wins the race with DF's own
-- fetcher outright, and that race is the only reason the job poll ever
-- ran every frame. MEASURED 2026-09-26: at one frame the poll cost
-- 12.5 ms a second, because the name test runs on every job in the
-- fort whether or not a rot job exists, and with the cremate watcher
-- it made the dispatcher walk the whole job list every frame, 18.3 ms
-- a second more. The poll now runs every 10 frames and keeps only what
-- can wait: refilling a repeating job between cycles (it idles
-- meanwhile and cannot fetch: its filter is the last item's shape at
-- quantity zero), the clone's stack size, the key-taken fallback, and
-- pruning.
--
-- KEYS go to 100 frames. The key invariant is "a key exists here
-- exactly while rot is reachable from here", and a menu light that
-- settles a second or two late is invisible in play. The drain key
-- watcher already holds its invariant at exactly this cadence and
-- measured 1.1 ms/sec doing the same class of work.
local REPEAT_KEY  = 'making-fuel-rot-watcher'
local POLL_FRAMES = 10
local KEY_KEY     = 'making-fuel-rot-watcher-keys'
local KEY_FRAMES  = 100
-- The engine composes reaction codes as prefix .. 'RXN_' .. key
-- (refinish-module-react.lua:1234), and the ghost renames a job's
-- reaction to a _GHOST_ clone at pickup, so match by prefix, not by
-- equality. v1 through v4 matched a name no job ever carried.
-- Both rot reactions, matched by prefix because the ghost renames a
-- job's reaction to a per-job clone at pickup. One key serves both:
-- they ask the same class, so the menu opens and closes for the pair
-- together.
local REACTIONS = {
    'MAKING_FUEL_RXN_CHAR_ROT',
    'MAKING_FUEL_RXN_ASH_ROT',
    'MAKING_FUEL_RXN_RETORT_ROT',
    -- Compost at the farmer's workshop. Its rotten item is reagent 0, the
    -- slot seal_to rewrites; the filler after it is fetched by DF as usual.
    'MAKING_FUEL_RXN_MAKE_COMPOST',
}

local function is_rot_job(name)
    -- The dispatcher offers every job that is not a reaction as '', which
    -- is most of the list: one comparison turns those away.
    if name == '' then return false end
    for _, r in ipairs(REACTIONS) do
        if name:sub(1, #r) == r then return true end
    end
    return false
end
local KEY_MAT     = 'MAKING_FUEL_ROT_KEY'
-- ---- WHY A TOOL AND NOT A BOULDER ----
-- The key used to be minted as df.item_type.BOULDER. A boulder is a
-- construction material, so the key showed up in the stone list every
-- time the player placed a building: a seam with the module's own
-- plumbing hanging out of it.
--
-- A TOOL with no tool_use and no_default_job is inert. Nothing builds
-- with it, nothing hauls it to a stockpile job, and it still carries
-- the ROTTEN class that lights the menu.
--
-- ITS OWN ITEMDEF, deliberately, not the drain key's. The drain key
-- watcher sweeps every DRAIN_KEY tool it does not recognise as one of
-- its own retorts and removes it. Sharing the itemdef would have that
-- watcher delete this one on its next poll.
-- The same words as KEY_MAT above, a different thing: KEY_MAT is the
-- MATERIAL, this is the TOOL. Change one and leave the other.
local KEY_TOOL    = 'MAKING_FUEL_ROT_KEY'
local key_subtype = nil
-- The abort filter asks for the class the job's own reaction asks for
-- in the key slot (slot_class): its reads words, so the cancellation
-- reads "Needs non-artifact rotten item", as the workshop does. Nothing
-- carries the class at that moment because the key is withdrawn
-- when no rot is reachable, which is exactly why the search fails
-- and DF cancels the job on its own. SEAL_CLASS, the raws token the key
-- material carries, is the fallback when the reaction cannot be read.
local SEAL_CLASS  = 'ROTTEN'
-- MEASURED: in_job on the key reds the menu (two runs, one variable).
-- The scanner does not count claimed items. Stays false forever;
-- the seal and the fill are the key's protection.
local KEY_CLAIM   = false

local filled    = {}    -- job id -> item id attached
local clone_cache = {}  -- clone reaction name -> reaction object or false
local attach_failed = {} -- job id -> true, so a failure prints once
-- job id -> true once sealed shut, so a job waiting on rot is sealed once
-- and not again every poll (SEALED ONCE, in fill).
local shut      = {}
local key_index = nil
local warned    = {}    -- state -> already said

-- ---- THE KEY SERVICE ----
-- The ledger of minted keys and the cached list of host buildings are
-- RM's, in refinish-reaction-keys.lua, shared by the rot, cremate and drain
-- watchers. Guarded: without it no key is tended, the menus read red,
-- and the key poll says so once.
local keys = nil
pcall(function() keys = reqscript('refinish-reaction-keys') end)
local L          = keys and keys.ledger() or nil
local censused   = false -- has this session's census run

-- Where a site's key stands is RM's answer (key_tile, WHERE A KEY
-- STANDS in refinish-reaction-keys.lua). An RM from before it has no
-- key_tile, and the key stands on the centre as it always did, with
-- links unseen.
local function key_spot(b)
    if keys and keys.key_tile then return keys.key_tile(b) end
    return xyz2pos(b.centerx, b.centery, b.z)
end

-- ---- A LINKED SITE TAKES FROM ITS PILES (2026-10-21) ----
-- A site that takes from linked piles counts and takes only the rot
-- lying in them, as DF's own jobs at a linked workshop take only from
-- its piles (WHAT A LINKED BUILDING TAKES, refinish-reaction-keys.lua).
-- Its rows then light only while rot lies in one of them. A site with
-- no links counts and takes any rot that can be walked to it, as
-- before. An RM from before these helpers sees no links, and every site
-- is the second kind.
local function piles_of(b)
    if keys and keys.linked_piles then return keys.linked_piles(b) end
    return {}
end

local function takes(piles, it)
    if #piles == 0 then return true end
    return keys.may_take(piles, it)
end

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
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'ROT_WATCHER'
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
-- SUBJECT is the correlation slot: KEY for the menu keys, JOB for a
-- single burn job, RESOLVE and SITE for what the watcher waits on,
-- POLL and START.
--
-- once() and clear() say a state once and its recovery once. Each call
-- states its TYPE and SUBJECT like any log line: the state is usually a
-- fault, and its recovery usually DETAIL.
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

-- say once per state, and say when the state clears
local function once(state, typ, msg, subject)
    if not warned[state] then log(typ, msg, subject) warned[state] = true end
end
local function clear(state, typ, msg, subject)
    if warned[state] then log(typ, msg, subject) warned[state] = nil end
end

-- ---------------------------------------------------------------------
-- the key
-- ---------------------------------------------------------------------
local find_rot     -- defined below, used by ensure_key
local collect_rot  -- defined below, used by ensure_key
local reachable    -- defined below, used by ensure_key

-- Every completed building that can host a rot job. Wood furnace for
-- CHAR_ROT and ASH_ROT, retort for RETORT_ROT.
--
-- This used to return the FIRST wood furnace in the world list and use
-- it for everything, which was two bugs in one. A job at furnace B
-- drew its rot from furnace A's reachability, and the single key sat
-- at A whether or not the player worked at B. The rot reagent carries
-- `nearby`, so a key across the fort does not light the menu.
local ROT_BUILDINGS = { 'WoodFurnace' }
local RETORT_CODE   = 'MAKING_FUEL_RETORT'

-- What KIND of building this is, finished or not. A kind never
-- changes, which is what lets rot_buildings cache the answer.
local function rot_site(b)
    local hit = false
    pcall(function()
        -- The farmer's workshop hosts compost (MAKE_COMPOST).
        if b:getType() == df.building_type.Workshop then
            hit = b.type == df.workshop_type.Farmers
            return
        end
        if b:getType() ~= df.building_type.Furnace then return end
        if b.type == df.furnace_type.Custom then
            local def = df.building_def.find(b.custom_type)
            hit = def and tostring(def.code) == RETORT_CODE or false
            return
        end
        local name = df.furnace_type[b.type]
        for _, n in ipairs(ROT_BUILDINGS) do
            if name == n then hit = true return end
        end
    end)
    return hit
end

-- The walk of every building is RM's site cache, in refinish-reaction-keys.lua:
-- redone only when the building count moves or ten polls have passed,
-- and every other poll finds each host by id.
local SITES = keys and keys.sites(rot_site) or nil

local function rot_buildings()
    return SITES and SITES.finished() or {}
end

-- Resolved fresh and never cached on a miss: itemdefs inject AFTER
-- this script starts, so a cached nil would poison the lookup for the
-- whole session.
-- Resolution is RM's job now. The itemdefs walk that used to live
-- here is gone: refinish-module-react already keeps a cached code to
-- subtype map that the tool injector invalidates on both ends of
-- every cycle, and refinish-resolve is the front door to it.
local resolve = reqscript('refinish-resolve')

-- ---- EPOCH CACHED RESOLVERS ----
-- The material index and the tool subtype are both stable for as
-- long as the injected data is, and both were being rebuilt EVERY
-- FRAME: a raws search plus an itemdefs walk that tostring'd every
-- tool definition it passed. They are resolved once per RAM epoch
-- instead.
--
-- The epoch is _G.refinish_ram_loaded, the same flag the ghost
-- watches. It flips on every data cycle, which is exactly when an
-- index can move, so a change here means drop everything and look
-- again.
--
-- MISSES ARE STILL NEVER CACHED. Injection lands after this script
-- starts, so a nil stored now would poison the whole session. Only
-- a hit is kept, which is what the original comment above demanded
-- and what the nil checks below preserve.
--
-- Returns true when both are known, so callers can simply bail.
-- ---- RESOLVED EVERY POLL, CACHED IN THE CORE ----
-- No local epoch and no local memory of the answer. The first
-- version of this held both against _G.refinish_ram_loaded, which
-- is a boolean: this poll is gated on _G.refinish_active, so it
-- never runs during a wash, never sees the flag go false, and
-- therefore read true before a data cycle and true after it and
-- kept a stale index. That is a wrong material, silently, and a
-- stale hit looks exactly like a good one.
--
-- These are two table reads against a cache the injector and the
-- engine invalidate directly, so asking every poll costs almost
-- nothing and cannot go stale. The file locals still exist because
-- the per item predicates read them inside a walk, where an upvalue
-- beats a function call; they are simply refreshed here rather than
-- remembered.
local function ensure_resolved()
    key_index = resolve.material_index('INORGANIC:' .. KEY_MAT)
    if not key_index then
        -- DETAIL: every startup waits here until the module injects.
        once('mat', 'DETAIL', KEY_MAT .. ' not injected yet; deferring.', 'RESOLVE')
        return false
    end
    clear('mat', 'DETAIL', KEY_MAT .. ' resolved.', 'RESOLVE')

    key_subtype = resolve.tool_subtype(KEY_TOOL)
    if not key_subtype then
        once('tooldef', 'DETAIL', KEY_TOOL .. ' itemdef not injected yet;'
             .. ' deferring.', 'RESOLVE')
        return false
    end
    clear('tooldef', 'DETAIL', KEY_TOOL .. ' itemdef resolved.', 'RESOLVE')

    return true
end

-- ---- NO decode HERE ----
-- matinfo.decode() allocates a fresh table on every call, and this
-- predicate runs once per item per walk. At 20k items and five
-- walks a frame that is 100k allocations a frame, which is most of
-- the 527 ms/sec this file measured.
--
-- The raw fields answer the identical question. decode reads them
-- and wraps them; comparing them directly is the same test with no
-- table built. The cremate watcher has always matched its keys this
-- way (is_key_of), so this is the sibling's proven form, not a new
-- idea.
--
-- ---- TYPE GATE FIRST, AND IT IS NOT OPTIONAL ----
-- mat_index and mat_type are fields on item_actualst subclasses.
-- They are NOT on every item: a corpse is item_corpsest and carries
-- race and caste instead, so reading it.mat_index on one does not
-- answer false, it THROWS. This walk visits every item in the fort,
-- so it meets a corpse in the first second of any real save.
--
-- The first version of this gate read the fields directly, on the
-- reasoning that decode() reads them anyway. decode reads them
-- THROUGH the item's own accessors, which every class implements;
-- reading the raw field only works on classes that have it. That
-- cost a session: 539 throws, no rot key minted, and no rot job
-- filled, because ensure_key aborts at the first site.
--
-- getType is virtual and every item class implements it, so it is
-- always safe to ask. Two integer compares after it are then
-- guaranteed to be reading fields that exist.
--
-- BOTH TYPES ARE LET THROUGH ON PURPOSE. TOOL is what a key is.
-- BOULDER is what a key USED to be, and the migration path in
-- ensure_key depends on finding those to scrap them, so narrowing
-- this to TOOL would strand every pre-tool key in the fort and
-- light its menu forever.
local function is_key(it)
    if key_index == nil then return false end
    local ty = it:getType()
    if ty ~= df.item_type.TOOL and ty ~= df.item_type.BOULDER then
        return false
    end
    if it.mat_index ~= key_index then return false end
    return it.mat_type == 0
end

-- hidden, unforbidden, never artifact, claimed: the fetcher skips a
-- claimed item, the menu scan (measured) does not care about hidden.
local function dress_key(it)
    it.flags.hidden   = true
    it.flags.forbid   = false
    it.flags.artifact = false
    it.flags.dump     = false
    it.flags.in_job   = KEY_CLAIM
end

-- Keys are placed PER BUILDING, one at each site that can host a rot
-- job. The rot reagent carries `nearby`, so a single key at one furnace
-- leaves the menu red at every other, and the retort added by
-- RETORT_ROT is usually nowhere near the wood furnace.
--
-- Same honest-menu rule as before, applied per site: a key exists at a
-- building exactly while rot is reachable FROM THAT BUILDING.
--
-- ---- THE LEDGER AND THE CENSUS ----
-- MEASURED 2026-09-24: the key poll cost 9.85 ms a call. Each poll
-- walked world.items.all twice per site (once for its keys, once for
-- rot) and once more for strays, so two sites meant five full walks.
--
-- Every key in play this session was minted HERE, so the ledger holds the
-- ids, per building, and a key is found again by df.item.find. That is
-- the whole key count: no walk. The rot question is one walk shared by
-- every site; see ONE ROT WALK.
--
-- The Lua table does not survive a data cycle, so the first key poll
-- of each session runs a CENSUS, the one full walk left on the key
-- side. It adopts the key sitting on each site's tile, scraps every
-- other key it finds (a second key on a tile, a key off any site, and
-- any old BOULDER key, which is what a key used to be: see is_key),
-- and leaves a key a job is carrying in pending. No purge beyond that:
-- the rot key's material is declared in the JSON, so a key that
-- survived the cycle is still a good key.
-- The ledger itself is RM's, in refinish-reaction-keys.lua. These names stay so
-- ensure_key and the census read as they did.
local function track(bid, id) L.track(bid, id) end
local function ledger_keys(bid) return L.at(bid) end
local function busy(it) return keys.busy(it) end
local function at(it, p) return keys.at_pos(it, p) end
local function scrap(it) return L.scrap(it) end

local function census(sites)
    local slot = {}   -- 'x,y,z' -> building id, one per site tile
    for _, b in ipairs(sites) do
        -- Each site's key spot, not its centre: a key standing in a
        -- linked pile is that site's key (KEYS FOLLOW THE LINKS).
        local s = key_spot(b)
        slot[s.x .. ',' .. s.y .. ',' .. s.z] = b.id
    end
    local adopt, doomed, carried = {}, {}, 0
    pcall(function()
        for _, it in ipairs(df.global.world.items.all) do
            if is_key(it) then
                if it.flags.in_job then
                    L.pend(it.id)
                    carried = carried + 1
                else
                    local bid = nil
                    if it:getType() == df.item_type.TOOL
                       and not it.flags.in_inventory then
                        bid = slot[it.pos.x .. ',' .. it.pos.y .. ',' .. it.pos.z]
                    end
                    if bid and not adopt[bid] then
                        adopt[bid] = it
                    else
                        doomed[#doomed + 1] = it
                    end
                end
            end
        end
    end)
    local kept = 0
    for bid, it in pairs(adopt) do
        track(bid, it.id)
        pcall(dress_key, it)
        kept = kept + 1
    end
    -- Collected first, removed after. Removing inside the walk mutates
    -- the vector under the iterator and silently skips the next entry,
    -- which the harness caught: two strays went in, one came out. DF
    -- defers the actual delete so this may never have bitten in play,
    -- but a sweep that depends on that is a sweep that stops working
    -- the day it changes.
    for _, it in ipairs(doomed) do pcall(dfhack.items.remove, it) end
    log('DETAIL', ('census: %d key(s) adopted on their sites, %d scrapped, %d'
         .. ' left to the job carrying it.'):format(kept, #doomed, carried), 'KEY')
end

local function mint_key(b, p, mi)
    local maker = nil
    for _, u in ipairs(df.global.world.units.active) do
        if dfhack.units.isCitizen(u) then maker = u break end
    end
    if not maker then
        once('citizen', 'WARNING', 'no citizen to credit the mint; deferring.', 'KEY')
        return nil
    end
    clear('citizen', 'DETAIL', 'citizen available.', 'KEY')

    local ok, made = pcall(dfhack.items.createItem,
        maker, df.item_type.TOOL, key_subtype, mi.type, mi.index)
    local it = ok and made or nil
    if type(it) == 'table' and it[1] ~= nil then it = it[1] end
    if not it then
        log('ERROR', 'rot key mint FAILED (' .. tostring(made) .. ').', 'KEY')
        return nil
    end
    dress_key(it)
    if dfhack.items.moveToGround(it, p) then
        -- Minted into the ledger by the caller, ensure_key, the only
        -- place a rot key is ever made.
        log('DETAIL', ('rot key minted at building %d, %d,%d,%d.')
            :format(b.id, p.x, p.y, p.z), 'KEY')
    else
        log('WARNING', 'rot key minted but could not be moved. Report this line.', 'KEY')
    end
    return it
end

local function ensure_key()
    -- Resolution, deferral and the once/clear lines all moved into
    -- ensure_resolved so the fast job poll can share them. A false
    -- return means the data is not injected yet and has already
    -- said so.
    if not ensure_resolved() then return end
    if not L then
        -- ERROR: the burn menu reads red and nothing says why otherwise.
        once('keys', 'ERROR', 'refinish-reaction-keys did not load, so no rot key is'
             .. ' tended and the burn menu reads red.', 'KEY')
        return
    end

    -- BODIES ARE CREMATED, NOT COMPOSTED: whether the cremate watcher's
    -- answer is there, said once and again when it comes back.
    if _G.making_fuel_cremate_api then
        clear('cremate', 'DETAIL', 'the cremate watcher answers again; the bodies'
              .. ' it claims are left to cremation.', 'KEY')
    else
        -- WARNING: rotted bodies of every kind go to the rot reactions.
        once('cremate', 'WARNING', 'the cremate watcher is not loaded, so rotted'
             .. ' bodies are burned as rot, citizens and outsiders among them.', 'KEY')
    end

    -- mint_key still wants the matinfo, and this runs at 100 frames,
    -- so one lookup here is free where one per frame was not.
    local mi = dfhack.matinfo.find('INORGANIC:' .. KEY_MAT)
    if not mi then return end

    local sites = rot_buildings()

    -- No early return when there are no sites. The site loop below is
    -- a no-op on an empty list and the stray pass after it then
    -- withdraws every key, which is the correct answer: demolish the
    -- last rot capable building and the keys should go with it rather
    -- than lie around as clutter carrying a live reaction class.
    -- Returning here left them, which the harness caught.
    if #sites == 0 then
        once('furnace', 'DETAIL', 'no completed wood furnace or retort;'
             .. ' keys mint when one exists.', 'SITE')
    else
        clear('furnace', 'DETAIL', ('%d rot capable building(s) watched.')
              :format(#sites), 'SITE')
    end

    -- Once per session: rebuild the ledger from the world. See THE
    -- LEDGER AND THE CENSUS.
    if not censused then
        censused = true
        census(sites)
    end

    -- Keys a job was carrying at the census: let go of, they are
    -- wherever the hauler left them, which is not a site. Scrapped; the
    -- site mints its own below if rot is reachable.
    L.settle(scrap)

    -- ONE walk for every site. See ONE ROT WALK, below.
    local rot = collect_rot()

    local here = {}   -- building id -> true, for every site standing
    for _, b in ipairs(sites) do
        here[b.id] = true
        -- ---- KEYS FOLLOW THE LINKS (2026-10-21) ----
        -- home is where the site works, and what the rot must be
        -- walkable to. spot is where its key stands: home, or the first
        -- tile of its first linked pile, since a linked workshop looks
        -- only in its piles (WHERE A KEY STANDS in
        -- refinish-reaction-keys.lua, measured there). A key off its
        -- spot is scrapped and minted again on it, so the key follows a
        -- link made or undone within a poll.
        local home = xyz2pos(b.centerx, b.centery, b.z)
        local spot = key_spot(b)
        local piles = piles_of(b)

        -- The ledger's keys for this site, split by where they are. A
        -- key that has left its tile cannot serve, because the rot
        -- reagent is `nearby`: it would light the menu at whatever
        -- building it landed beside instead. Scrapped, unless a job is
        -- still carrying it.
        local held = {}
        for _, k in ipairs(ledger_keys(b.id)) do
            if at(k, spot) then
                held[#held + 1] = k
            elseif not busy(k) then
                scrap(k)
            end
        end

        if reachable(rot, home, piles) then
            if #held == 0 then
                local it = mint_key(b, spot, mi)
                if it then track(b.id, it.id) end
            else
                -- Never two at one site. One key is one menu light, so
                -- the first wins and the rest go.
                dress_key(held[1])
                for i = 2, #held do scrap(held[i]) end
            end
        else
            -- A key a job is carrying is spared here too, as it is by the
            -- two other ways a key goes (off its tile, and strays).
            for _, k in ipairs(held) do
                if not busy(k) then
                    scrap(k)
                    log('DETAIL', ('building %d: no rot %s; key withdrawn, its burn'
                         .. ' menu reads red.'):format(b.id, #piles > 0
                         and 'in its linked piles' or 'reachable'), 'KEY')
                end
            end
        end
    end

    -- ---- STRAYS ----
    -- A key whose site no longer stands: left by a demolished furnace.
    -- It would light a menu at a building that cannot reach any rot.
    L.strays(here, function(it)
        if not busy(it) then scrap(it) end
    end)
end

-- ---------------------------------------------------------------------
-- jobs
-- ---------------------------------------------------------------------
-- ROTTEN FIRST. The same six tests, in the order that answers fastest:
-- almost nothing in a fort is rotten, so almost every item now costs
-- one flag read instead of six and a type call.
-- This was is_rot until 2026-10-21. is_rot, below, asks it first and
-- then the one question it never asked (BODIES ARE CREMATED, NOT
-- COMPOSTED).
local function rot_candidate(it)
    local f = it.flags
    -- ---- A FORBIDDEN ITEM IS LEFT ALONE (2026-10-21) ----
    -- What the player forbade is not rot to this file: it lights no
    -- menu and no job is sealed to it, as DF's own jobs never take a
    -- forbidden item. fill() used to clear the forbid on what it chose,
    -- which overrode the player. A seventh flag read, after rotten like
    -- the rest, so the rotten-first order above still holds.
    return f.rotten   -- rotten only; remains have their own reactions
       and not f.forbid
       and not f.in_job and not f.artifact and not f.construction
       and not f.in_building and not f.garbage_collect
       and not is_key(it)
end

-- ---- BODIES ARE CREMATED, NOT COMPOSTED (2026-10-21) ----
-- A body rots like any meat, and rot_candidate asks nothing about whose
-- body an item is, so a rotted citizen, pet or outsider was as much rot
-- to it as a rotted fish. SEEN 2026-10-18: goblin corpses left for
-- burning vanished, and these reactions are the suspected takers (not
-- confirmed). A corpse or piece the cremate watcher claims is left to
-- its own cremation reaction.
--
-- The question is the cremate watcher's (kinds_for there, published as
-- _G.making_fuel_cremate_api.claims), so one file decides whose body is
-- whose and the two cannot disagree. Read off the global at each call,
-- never through reqscript, which costs about 2 ms a call. start() loads
-- that file first, because making_fuel.lua starts this one before it.
-- Asked only of a rotten corpse or corpse piece, after every cheaper
-- test, so the rest of the rot vector never pays for it.
--
-- Without the cremate watcher there is no answer and rot takes bodies
-- as it always did, said once at the key poll (ensure_key): nothing
-- else could burn them.
local function claimed_body(it)
    local api = _G.making_fuel_cremate_api
    if not (api and api.claims) then return false end
    local ty = it:getType()
    if ty ~= df.item_type.CORPSE and ty ~= df.item_type.CORPSEPIECE then
        return false
    end
    return api.claims(it) ~= nil
end

local function is_rot(it)
    return rot_candidate(it) and not claimed_body(it)
end

-- How many rotted bodies the last walk left for cremation, said each
-- time the count moves (ONE ROT WALK, below). start() sets it back.
local left_said = 0
local function trace_left(n)
    if n == left_said then return end
    left_said = n
    log('DETAIL', ('%d rotted body(ies) claimed by the cremate watcher, left'
        .. ' for cremation.'):format(n), 'KEY')
end

-- ---- WHERE THE ROT IS LOOKED FOR ----
-- MEASURED 2026-09-30 (walk probe, loaded world): both walks below went
-- through world.items.all, 24,039 items for 28 rotten ones, 14.7 ms a
-- key poll. DF keeps world.items.other.ANY_CAN_ROT current itself: every
-- item of a type that can rot, 561 there. It held all 28, and the same
-- walk over it cost 0.41 ms. ANY_REFUSE held all 28 too, at 0.30 ms, but
-- by df-structures a food item joins it only once it has rotted, while
-- ANY_CAN_ROT holds it by type, rotten or not, so nothing rides on when
-- DF refiles it. THE VECTOR CHECK tests the choice every session.
local ROT_VECTOR = 'ANY_CAN_ROT'

-- ---- THE VECTOR CHECK ----
-- Once a session, the first collect also walks items.all the old way,
-- with the same tests, and logs SUSPECT for every rotten item it finds
-- that ROT_VECTOR did not hold: the poll cannot see those. The old cost
-- once a session, not every 100 frames. start() rearms it.
local vector_checked = false

local function check_vector(found)
    local held, missed, types = {}, {}, {}
    for _, it in ipairs(found) do held[it.id] = true end
    for _, it in ipairs(df.global.world.items.all) do
        if is_rot(it) and not it.flags.in_inventory and not held[it.id] then
            missed[#missed + 1] = '#' .. it.id
            local t = tostring(df.item_type[it:getType()])
            types[t] = (types[t] or 0) + 1
        end
    end
    if #missed == 0 then
        log('DETAIL', ('vector check: all %d takeable rotten item(s) are in %s.')
            :format(#found, ROT_VECTOR), 'KEY')
        return
    end
    local tl = {}
    for t, c in pairs(types) do tl[#tl + 1] = t .. ' ' .. c end
    -- SUSPECT: the poll walks ROT_VECTOR only, so this rot is never taken.
    log('SUSPECT', ('vector check: %d takeable rotten item(s) outside %s, which the'
        .. ' poll does not see: %s (e.g. %s).'):format(#missed, ROT_VECTOR,
        table.concat(tl, ', '), table.concat(missed, ' ', 1, math.min(5, #missed))), 'KEY')
end

-- Reachability, not list order: the first rotten item in the world
-- list once sat across a canyon and the job flickered forever. Items
-- inside containers are skipped; hauling out of a container is a
-- separate DF flow this watcher does not manage.
--
-- NEAREST FIRST, 2026-09-25. This took the FIRST walkable rotten item in
-- the world list, wherever it was, and sent dwarves across the map for a
-- rat corpse. Every long trip is time for the item to be eaten, carried
-- off or rot away before the dwarf arrives, which cancels the job as
-- "job item lost": seen repeatedly while testing rot with alligators in
-- the ponds, and the suspected cause of the rot cancellations since
-- (unconfirmed; the final bug test run checks it). `nearby` on the
-- reagent never limited this, because this function attaches the item
-- itself. So every rotten item is ranked by distance and the nearest
-- walkable one wins.
--
-- Distance is straight line with z levels weighted by ROT_Z_WEIGHT, not
-- path length: DF's path cost is not cheap to ask for, and the ranking
-- only decides which walkable item to try first. canWalkBetween is
-- still the test, asked nearest first, and stops at the first yes.
local ROT_Z_WEIGHT = 5
find_rot = function(b)
    local home = xyz2pos(b.centerx, b.centery, b.z)
    local piles = piles_of(b)
    local cands = {}
    for _, it in ipairs(df.global.world.items.other[ROT_VECTOR]) do
        if is_rot(it) and not it.flags.in_inventory and takes(piles, it) then
            local p = it.pos
            cands[#cands + 1] = { it = it, d = math.abs(p.x - home.x)
                + math.abs(p.y - home.y) + ROT_Z_WEIGHT * math.abs(p.z - home.z) }
        end
    end
    table.sort(cands, function(a, c) return a.d < c.d end)
    for _, c in ipairs(cands) do
        if dfhack.maps.canWalkBetween(c.it.pos, home) then return c.it end
    end
    return nil
end

-- ---- ONE ROT WALK ----
-- The key poll asks every site the same question, is any rot reachable
-- from here, and used to walk the world once per site to answer it.
-- Now one walk collects every rotten item on the ground, and each site
-- tests reachability against that list. With no rot in the fort, which
-- is the usual case, the list is empty and every site answers at once.
-- The walk is over ROT_VECTOR (WHERE THE ROT IS LOOKED FOR).
collect_rot = function()
    local out, left = {}, 0
    for _, it in ipairs(df.global.world.items.other[ROT_VECTOR]) do
        if rot_candidate(it) and not it.flags.in_inventory then
            if claimed_body(it) then left = left + 1 else out[#out + 1] = it end
        end
    end
    trace_left(left)
    if not vector_checked then
        vector_checked = true
        check_vector(out)
    end
    return out
end

-- Each site's half of the question: is anything on that list walkable
-- from here. Stops at the first yes.
reachable = function(rot, p, piles)
    for _, it in ipairs(rot) do
        if takes(piles, it) and dfhack.maps.canWalkBetween(it.pos, p) then
            return true
        end
    end
    return false
end

-- What is attached as reagent: nil, the key, or something else.
-- Roles per the DFHack Lua API: df.job_role_type. An item we attach
-- to be brought to the furnace is Hauled; DF treats it as the
-- reagent on arrival, so both roles mean "this job has its item."
local function reagent_of(job)
    for _, ref in ipairs(job.items) do
        if ref.role == df.job_role_type.Hauled
           or ref.role == df.job_role_type.Reagent then
            return ref.item
        end
    end
    return nil
end

-- The job's own filter, rewritten. Measured: DF honors the live
-- filter and RE-TESTS it when the hauled item arrives, so a filter
-- matching nothing cancels the job on delivery. The seal therefore
-- MIRRORS the chosen item, its type and exact material, satisfiable
-- by that item on arrival, while the fetcher stays idle because the
-- linked item already meets the quantity, and the key can never
-- match a filter shaped like meat. Both job_items shapes handled.
local function seal_to(job, it)
    return pcall(function()
        local jil = job.job_items
        local vec = jil.elements or jil
        if #vec == 0 then error('job has no item filter') end
        local mi = dfhack.matinfo.decode(it)
        vec[0].item_type = it:getType()
        vec[0].item_subtype = it:getSubtype()
        vec[0].mat_type = mi and mi.type or -1
        vec[0].mat_index = mi and mi.index or -1
        vec[0].reaction_class = ''
        vec[0].quantity = 1
    end)
end

-- The class the job's own reaction asks for in the key slot, reagent 0,
-- as RM built it: its reads words (READS, refinish-module-react.lua).
-- fallback when the reaction cannot be found or asks for no class: an
-- empty class here would match any item and the abort would take one.
local function slot_class(job, fallback)
    local cls = fallback
    pcall(function()
        local code = tostring(job.reaction_name)
        -- ---- ONE LOOKUP, NOT ONE WALK (2026-10-31) ----
        -- This walked every reaction in the world on each call, and a job
        -- waiting on rot came here every poll. MEASURED: this watcher at
        -- 27.3 ms/sec, 15.3 ms a call, while job 505917 waited with no rot
        -- reachable, at 8,100 reactions and more with every ghost cut. The
        -- walk is read as that cost (the section probe has no laps here);
        -- the next profile confirms it. RM's reaction index answers by
        -- code, as sync_clone below asks it; the walk stays only for a
        -- session where the index is missing.
        local rx = nil
        local f = _G.refinish_find_reaction
        if f then
            local ok, r = pcall(f, code)
            if ok then rx = r end
        else
            for _, r in ipairs(df.global.world.raws.reactions.reactions) do
                if r.code == code then rx = r break end
            end
        end
        if rx then
            local c = tostring(rx.reagents[0].reaction_class)
            if c ~= '' then cls = c end
        end
    end)
    return cls
end

-- Abort seal: a filter nothing matches, WITH quantity restored to
-- one, so DF's own search runs, fails, and cancels the job itself
-- the way a furnace out of ore does. Measured: a zeroed quantity
-- left the job idling engaged forever after the last burn, because
-- DF saw nothing missing and never searched.
local function seal_shut(job)
    pcall(function()
        local jil = job.job_items
        local vec = jil.elements or jil
        if #vec > 0 then
            -- Clear the mirrored item type too, not just the material.
            -- The mirror seal wrote the attached item's type, so a job
            -- aborted after burning meat announced "Needs non-artifact
            -- ROTTEN meat" while the workshop panel said "item". Back
            -- to ANY, and the two agree.
            vec[0].item_type = -1
            vec[0].item_subtype = -1
            vec[0].reaction_class = slot_class(job, SEAL_CLASS)
            vec[0].mat_type = -1
            vec[0].mat_index = -1
            vec[0].quantity = 1
        end
    end)
end

-- Whole stacks in one burn, using the module's own machinery: the
-- ghost swaps each job onto a PRIVATE clone of the reaction, and a
-- per-job reaction means a per-job quantity. Measured today: the
-- reagent quantity is an exact requirement, so it is written to the
-- linked stack's exact size, every poll, whatever the stack is.
-- Pre-swap the base reaction (quantity 1) runs as before, so at
-- worst one unit burns before the clone exists.
local function sync_clone(job, it)
    local name = job.reaction_name
    if not name:find('GHOST', 1, true) then return end
    local rx = clone_cache[name]
    if rx == nil then
        -- ONE LOOKUP, NOT ONE WALK: RM's reaction index answers by code
        -- (refinish-resolve.lua, REACTIONS); a walk of the array cost
        -- 38 ms with 103,543 reactions (walk probe, 2026-09-30) and stays
        -- as the fallback.
        rx = false
        local f, looked = _G.refinish_find_reaction, false
        if f then
            local ok, r = pcall(f, name)
            if ok then rx, looked = r or false, true end
        end
        if not looked then
            for _, r in ipairs(df.global.world.raws.reactions.reactions) do
                if r.code == name then rx = r break end
            end
        end
        clone_cache[name] = rx
    end
    if not rx then return end
    local sz = 1
    pcall(function() sz = it.stack_size or 1 end)
    pcall(function()
        if rx.reagents[0].quantity ~= sz then
            rx.reagents[0].quantity = sz
            log('DETAIL', ('job %d clone quantity set to %d: the whole stack burns '
                .. 'as one.'):format(job.id, sz), 'JOB')
        end
    end)
end

local function fill(job, b)
    local it = find_rot(b)
    if not it then
        -- INFO: it answers why the job the player queued cancelled.
        -- At a site with linked piles, the piles are where it looked.
        once('norot', 'INFO', ('job %d: no rot %s; it will cancel itself.'):format(job.id,
             #piles_of(b) > 0 and 'in its linked piles' or 'reachable'), 'JOB')
        -- ---- SEALED ONCE (2026-10-31) ----
        -- A job waiting on rot comes back here every poll until DF cancels
        -- it or rot turns up. Its filter was sealed on the first. Nothing
        -- rewrites the filter of a rot job holding nothing (the ghost's
        -- repair runs only on jobs holding items), so it is not written
        -- again.
        if not shut[job.id] then
            seal_shut(job)
            shut[job.id] = true
        end
        return
    end
    clear('norot', 'DETAIL', 'reachable rot found.', 'JOB')
    shut[job.id] = nil

    local ok_s, err_s = seal_to(job, it)
    if not ok_s then
        attach_failed[job.id] = true
        seal_shut(job)
        log('ERROR', ('job %d seal FAILED: %s'):format(job.id, tostring(err_s)), 'JOB')
        return
    end

    -- Already on the building's tiles: Reagent. Elsewhere: Hauled.
    local on_site = it.pos.z == b.z
        and dfhack.buildings.containsTile(b, it.pos.x, it.pos.y)
    local role = on_site and df.job_role_type.Reagent
                          or df.job_role_type.Hauled

    -- Attached as it lies. A forbidden item never gets here (A FORBIDDEN
    -- ITEM IS LEFT ALONE, above), and the player's forbid is never
    -- cleared.
    local ok, err = pcall(function()
        dfhack.job.attachJobItem(job, it, role, 0, -1)
    end)
    if ok then
        filled[job.id] = it.id
        -- Measured on job 321: a linked item still in transit does not
        -- count toward the quantity, and DF fetched a second matching
        -- item through the mirrored filter. With the item attached,
        -- the quantity drops to zero so there is nothing left to seek;
        -- the reaction consumes the linked item on completion.
        pcall(function()
            local jil = job.job_items
            local vec = jil.elements or jil
            vec[0].quantity = 0
        end)
        -- Same frame, not next poll. A refill can hand the job a
        -- different stack size than the one it started with, and a
        -- clone still demanding the old count for even one frame is
        -- a cancellation: measured on a 2 stack of rotten turtle
        -- replaced by a 1 stack.
        sync_clone(job, it)
        log('DETAIL', ('job %d sealed to and filled with item %d (%s), %s.'):format(
            job.id, it.id, df.item_type[it:getType()],
            on_site and 'on site' or 'to be hauled'), 'JOB')
    else
        attach_failed[job.id] = true
        seal_shut(job)
        log('ERROR', ('job %d attach FAILED: %s'):format(job.id, tostring(err)), 'JOB')
    end
end

-- ---- THE SLOW HALF: THE KEY INVARIANT ----
-- Everything that walks items, buildings or raws lives here, at 100
-- frames. Pause gated because a paused fort mints nothing, moves
-- nothing and demolishes nothing, so every answer this computes
-- while paused is the answer it already has.
local function poll_keys()
    if not dfhack.isMapLoaded() then return end
    if not _G.refinish_active then return end
    if dfhack.world.ReadPauseState() then return end
    local ok, err = pcall(ensure_key)
    if not ok then log('ERROR', 'KEY POLL ERROR: ' .. tostring(err), 'KEY') end
end

-- ---- THE FAST HALF: THE JOBS ----
-- Job list only. It calls find_rot through fill() for a job that has
-- nothing attached yet, which is a walk, but that is a transient
-- state: once the item is attached the walk stops.
--
-- ---- WHO WALKS THE LIST ----
-- RM's dispatcher walks the job list for every subscriber and hands
-- this file its rot jobs, every 10 frames, which most looks is none. A
-- new job never waits for it: it is served at posting (AT POSTING,
-- below). This file used to walk the whole list itself every frame.
-- serve() is the work either way; on_dispatch() is the dispatcher's
-- door to it, and poll() is this file's own loop, kept for an RM
-- without a dispatcher. See THE JOB POLL RIDES THE DISPATCHER in
-- start().

-- The gates every tick passes first, whoever scheduled it. is_key needs
-- key_index, which ensure_resolved hands over for the price of two nil
-- checks once it has been resolved.
local function ready()
    return dfhack.isMapLoaded() and _G.refinish_active
       and not dfhack.world.ReadPauseState() and ensure_resolved()
end

-- One rot job's service, for the poll and for posting alike. Returns the
-- job's id, read once, first: removeJob frees the job, and the old loop
-- read job.id again after it to clear the memo.
local function serve_one(job)
    local id = job.id
    local rg = reagent_of(job)
    if rg and is_key(rg) then
        -- The fetcher beat the seal to the key. Kill the
        -- job so the key survives; the player re-queues.
        log('WARNING', ('job %d took the KEY before the seal landed; '
            .. 'cancelling it to save the key.'):format(id), 'JOB')
        pcall(dfhack.job.removeJob, job)
        filled[id] = nil
    elseif rg then
        sync_clone(job, rg)
    elseif filled[id] then
        -- ---- BURNED, NOT STRIPPED ----
        -- A filled job with no reagent left was reported as DF stripping
        -- the item, every time (jobs 2549, 2314, 2302, 2677, 2301). Job 2301,
        -- 2026-09-30, shows what happened: working at 21:44:00, and at
        -- 21:44:12 the adaptive engine logged it BURNED (in: 1 rotten rat
        -- remains, out: 1 cinder) in the same second this said STRIPPED.
        -- The reaction had consumed the item, and the job, a repeating one,
        -- came back empty for its next cycle. Only an item still in the
        -- world but off the job is a strip. The next tick fills the job
        -- again, or seals it shut when no rot is left, as before.
        local item_id = filled[id]
        filled[id] = nil
        if item_id and df.item.find(item_id) then
            log('ERROR', ('job %d: DF STRIPPED attached item %d, which is still in'
                .. ' the world. Report.'):format(id, item_id), 'JOB')
        else
            log('DETAIL', ('job %d: its rot (item %s) is gone, burned by the job.')
                :format(id, tostring(item_id)), 'JOB')
        end
    elseif not attach_failed[id] then
        -- The job's OWN workshop, not the first wood
        -- furnace in the world list. find_rot tests
        -- reachability from the building it is given, so
        -- the old call could hand a retort job a rotten
        -- item that only the wood furnace could reach.
        local b = dfhack.job.getHolder(job)
        if b then fill(job, b) end
    end
    return id
end

-- One tick of service for the rot jobs in `jobs`, and the per job
-- memos pruned to them.
local function serve(jobs)
    local seen = {}
    for _, job in ipairs(jobs) do
        seen[serve_one(job)] = true
    end
    for id in pairs(filled) do
        if not seen[id] then filled[id] = nil end
    end
    for id in pairs(attach_failed) do
        if not seen[id] then attach_failed[id] = nil end
    end
    for id in pairs(shut) do
        if not seen[id] then shut[id] = nil end
    end
end

-- ---- AT POSTING ----
-- A rot job is sealed and filled the moment DF posts it, before any
-- hauler is dispatched, so the key is never a legal pick. The name is
-- tested first because every job in the fort passes through here.
-- Unlike the poll, the pause is not a gate: if the event fires while
-- the game is paused, serving then is what keeps the race closed.
-- Everything stays inside pcall: an error escaping into eventful breaks
-- every other listener in the process.
local function on_posted(job)
    pcall(function()
        if not is_rot_job(job.reaction_name) then return end
        if not (dfhack.isMapLoaded() and _G.refinish_active and ensure_resolved()) then
            return
        end
        serve_one(job)
    end)
end

-- The dispatcher's door: the list comes already walked and filtered.
local function on_dispatch(jobs)
    if not ready() then return end
    local ok, err = pcall(serve, jobs)
    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

-- This file's own loop, for an RM without the dispatcher. Collects the
-- rot jobs first, so a job removed while being served cannot break the
-- walk.
local function poll()
    if not ready() then return end
    local ok, err = pcall(function()
        local jobs = {}
        local link = df.global.world.jobs.list.next
        while link do
            local job = link.item
            if job and is_rot_job(job.reaction_name) then jobs[#jobs + 1] = job end
            link = link.next
        end
        serve(jobs)
    end)
    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

function start()
    filled, warned, attach_failed, clone_cache, shut = {}, {}, {}, {}, {}
    key_index, key_subtype = nil, nil
    if L then L.reset() end
    if SITES then SITES.reset() end
    censused = false
    vector_checked = false
    left_said = 0
    -- ---- THE CREMATE WATCHER, LOADED FIRST ----
    -- making_fuel.lua starts this file before the cremate watcher, and
    -- the first key poll below runs at once, so that file is loaded here
    -- to publish its answer before that poll (BODIES ARE CREMATED, NOT
    -- COMPOSTED). Loaded, not started: making_fuel.lua starts it. A load
    -- is a script lookup, about 2 ms, once a start. Guarded: without it,
    -- rot takes bodies as it always did, and ensure_key says so.
    pcall(reqscript, 'making-fuel-cremate-watcher')
    -- ---- THE JOB POLL RIDES THE DISPATCHER ----
    -- RM's dispatcher walks the job list for every subscriber and hands
    -- this file only its own jobs, on the steady tier, every 10 frames.
    -- With no dispatcher (an RM without refinish-loop-dispatch), or a
    -- subscription it refuses, this file's own loop runs at the same
    -- cadence. Whichever runs, the other is cleared, so a start after a
    -- start can never leave both serving the same jobs.
    local api = _G.refinish_dispatch_api
    if api and api.subscribe and api.subscribe(REPEAT_KEY,
            { tier = 'steady', jobs = is_rot_job, fn = on_dispatch }) then
        repeatUtil.cancel(REPEAT_KEY)
    else
        repeatUtil.scheduleEvery(REPEAT_KEY, POLL_FRAMES, 'frames', poll)
    end
    -- ---- AND AT POSTING ----
    -- Enabled here rather than trusting another file to have done it: a
    -- hook on an event nobody enabled is never called, and fails without
    -- a word.
    eventful.onJobInitiated[REPEAT_KEY] = on_posted
    pcall(function() eventful.enableEvent(eventful.eventType.JOB_INITIATED, 0) end)
    repeatUtil.scheduleEvery(KEY_KEY, KEY_FRAMES, 'frames', poll_keys)
    -- The key invariant runs once immediately so the menu is honest
    -- from the first frame rather than up to 100 frames later.
    poll_keys()
    log('DETAIL', 'active. Queue "burn rotten refuse" at a wood furnace.', 'START')
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    eventful.onJobInitiated[REPEAT_KEY] = nil
    -- Out of the dispatcher as well as repeat-util: whichever start()
    -- chose, stop() clears both.
    local api = _G.refinish_dispatch_api
    if api and api.unsubscribe then api.unsubscribe(REPEAT_KEY) end
    repeatUtil.cancel(KEY_KEY)
    filled, warned, attach_failed, clone_cache, shut = {}, {}, {}, {}, {}
    key_index, key_subtype = nil, nil
end

return _ENV