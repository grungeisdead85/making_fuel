-- making-fuel-cremate-watcher.lua
-- =====================================================================
-- CREMATION
-- =====================================================================
-- Three reactions the player queues natively, CREMATE_CITIZEN,
-- CREMATE_PET and CREMATE_OUTSIDER. This file does the one thing DF
-- cannot: it picks the corpse.
--
-- WHY DF CANNOT DO IT, measured rather than assumed
--
-- Nothing on a corpse ITEM separates a citizen from an invader.
-- `dead_dwarf` looks like it should and does not: it is true for a
-- dwarf citizen, a pet sheep AND an amphibian man spearman, and false
-- only for a wild animal. It is the inverse of `butcherable`, which is
-- what a butcher will take. `ANY_DEAD_DWARF`, the job item vector,
-- holds the same three. `ANY_BUTCHERABLE` holds all nine corpses in
-- the fort including the citizen and the pet. See L16 and L17 in the
-- register; every one of those was read off a live fort.
--
-- What DOES separate them lives on the UNIT, reached through the
-- corpse's `unit_id`:
--
--   dfhack.units.isCitizen(unit, true)   a LIVING citizen
--   is_dead_citizen(unit), below         a DEAD citizen
--   dfhack.units.isPet(unit)             true on a dead pet
--   is_sentient(unit), below             a sentient of any people
--
-- A body whose unit is no longer in the world is judged off the item
-- instead (A BODY WHOSE UNIT IS GONE, below).
--
-- The API describes isCitizen as "non-dead", and it means it. MEASURED
-- 2026-10-06 (making-fuel-cremate-probe): on a citizen killed with
-- exterminate, isCitizen answered false with the second parameter and
-- without, while isOwnGroup answered true, so the corpse lay on the pyre
-- and was never keyed. An earlier note here said the second parameter
-- made it answer on a corpse; that no longer holds. The dead are asked
-- is_dead_citizen's questions instead, and that is now the whole reason
-- this feature is possible at all.
--
-- ---- THE OUTSIDERS, A THIRD KIND (2026-10-21) ----
-- Seen in play: the corpse reactions (ASH_CORPSE, CHAR_CORPSE,
-- RETORT_CORPSE) never take the body of a real sentient that died on
-- the map and was not the fort's own, so every such body had to be
-- dumped. MEASURED 2026-10-18 on goblin and human thieves: one human's
-- corpse (item 46830) was reachable from all three wood furnaces,
-- unforbidden, and carried dead_dwarf as a citizen's body does (L16),
-- and the corpse reaction still read red. Their body part twins are
-- read the same way, by inference. Those reagents leave allow_buryable
-- off, which by inference is what refuses them (turning the bit on in
-- RAM would settle it). The goblin that burned in testing was made with
-- create-item, which by the same inference never set the flag.
-- Cremation never asks DF's search: it picks the body and attaches it,
-- and cremating a citizen, whose body carries the same flag, worked in
-- play (2026-10-06). So the outsiders came here as a third kind rather
-- than as a change to those reactions, which would have had to let
-- citizens and pets through and light their menus white.
--
-- HOW IT WORKS, and it is the rot watcher's shape because that shape
-- is proven and has been debugged hard
--
--   1. A key exists at a furnace exactly while a cremateable corpse is
--      reachable from it. The reaction's reagent asks for the key's
--      class, so the menu reads white when there is something to burn
--      and red when there is not. No key, no lie. A pyre that takes
--      from linked piles has its keys in the first of them, the only
--      place DF looks (KEYS FOLLOW THE LINKS, tend_keys), and counts and
--      burns only the bodies lying in them (A LINKED PYRE BURNS FROM ITS
--      PILES).
--   2. When a job is queued, the filter is SEALED to the chosen corpse,
--      its exact type and material, and the corpse is attached. DF
--      re-tests the live filter on delivery, so the seal is what makes
--      the corpse acceptable on arrival. The key stops matching the
--      moment the seal lands, which is its protection.
--   3. If there is nothing to burn, the filter is sealed SHUT and DF
--      cancels the job itself, the way a furnace out of ore does.
--
-- THE KEY IS NEVER CONSUMED. It is a menu light, not a reagent. The
-- corpse is what the reaction eats.
--
-- ITS OWN ITEMDEF, `MAKING_FUEL_CREMATE_KEY`. The drain key watcher
-- sweeps every `DRAIN_KEY` tool it does not recognise as one of its
-- retorts, and the rot watcher owns `ROT_KEY`. Sharing an itemdef with
-- either would have that watcher delete this one on its next poll.
--
-- ONE KEY PER KIND, so each menu lights on its own. A fort with a dead
-- sheep and no dead dwarves reads white on the pet reaction and red on
-- the citizen one, which is the truth. Two keys while there were two
-- kinds; the outsiders brought a third (2026-10-21).
--
-- NO CLEANUP HERE. The engine sweeps materials and reactions by
-- prefix. Keys are ITEMS, so they are purged at session start instead:
-- a per retort style material is minted after `ledger.write()` every
-- session without exception, so a key that survived a data cycle
-- carries an index the ledger never recorded and can never fix. Purged
-- by TOOL SUBTYPE, which matches whatever the material became.
--
-- Nothing is silent: every state prints once on entry and once on exit.
-- =====================================================================

--@ module = true

local repeatUtil = require('repeat-util')
local eventful   = require('plugins.eventful')

-- ---------------------------------------------------------------------
-- CONSTANTS
-- ---------------------------------------------------------------------
-- ---- TWO SPEEDS ----
-- Measured 2026-09-13: 358 ms of every wall second, because
-- tend_keys() rode the job poll's one frame cadence and walked every
-- item in the fort five times per frame.
--
-- The jobs are sealed at POSTING, through onJobInitiated, which fires
-- before any hauler is dispatched, so the seal race described below is
-- won outright (AT POSTING). The key invariant moves to 100 frames,
-- matching the drain key watcher, which holds the same kind of
-- invariant over the same kind of sweep for 1.1 ms/sec.
local REPEAT_KEY  = 'making-fuel-cremate-watcher'
-- Ten frames, the same as the rot watcher and for the same reason
-- (2026-09-26). At one frame this poll cost 13.3 ms a second and made
-- the dispatcher walk the whole job list every frame. With the seal
-- landing at posting, the poll only does what can wait: refilling a
-- repeating job between cycles, the key-taken fallback, and pruning.
local POLL_FRAMES = 10
local KEY_KEY     = 'making-fuel-cremate-watcher-keys'
local KEY_FRAMES  = 100

local PREFIX      = 'MAKING_FUEL_'
local RXN_PREFIX  = 'MAKING_FUEL_RXN_'
local KEY_TOOL    = 'MAKING_FUEL_CREMATE_KEY'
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
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'CREMATE_WATCHER'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

-- The kinds, and everything that differs between them. Adding one is
-- a row here, its key material (making_fuel_materials.json) and its
-- reaction (making_fuel_reactions_ash.json); nothing below knows how
-- many there are. The outsiders came in exactly that way (2026-10-21).
-- This note used to say "a row here and a reaction", which left out
-- the key material: without it every kind waits on it forever
-- (ensure_resolved), not only the new one.
--
-- `pick` is handed the corpse's UNIT and answers whether this kind
-- claims it. THE ROWS NEVER OVERLAP: kinds_for keeps every row that
-- answers yes, so a body two rows claimed would light both menus and
-- either reaction could take it. A unit cannot be both a citizen and a
-- pet, and the outsider row refuses both by asking their questions.
-- This note used to say a body claimed twice went to whichever row was
-- checked first; kinds_for never worked that way.
--
-- `pick_item`, on the rows that have one, is handed the body ITEM
-- instead, when the body's unit is gone from the world (A BODY WHOSE
-- UNIT IS GONE). The same rule holds: the outsider row refuses what the
-- citizen row claims.
--
-- `class` is the raws token the reagent asks for and the key material
-- carries. The workshop prints the reagent's reads words instead
-- (making_fuel_reactions_ash.json), and an abort seal asks for those
-- too, read from the reaction (slot_class), so this is the fallback for
-- when the reaction cannot be read. It has to be stated here rather
-- than derived.
--
-- It used to be pulled out of `rxn` with a pattern, on the assumption
-- that the reaction key and the class would always share a name. They
-- do not: the class changed to CITIZEN and PET for the workshop text
-- while the reaction keys stayed CREMATE_CITIZEN and CREMATE_PET. The
-- pattern kept returning the old word and the only place it showed
-- was the cancellation message, which would have read "needs
-- CREMATE_CITIZEN" under a workshop line reading "CITIZEN".
--
-- `mat` is the material KEY and is a different thing again. Renaming a
-- class does not touch it. If it is ever wrong the watcher says
-- "cremation key materials not injected yet" forever, which is loud.
-- ---- A DEAD CITIZEN ----
-- What isCitizen asks once it has ruled the dead out: a member of the
-- fort's group (isOwnGroup), carrying none of the flags that make a group
-- member no citizen, the ones isCitizen itself refuses (raider, invader,
-- merchant, diplomat, visitor, resident), nor tame, since an animal is
-- never a citizen. Only a dead unit is asked; the living still go through
-- isCitizen. A flag name is kept only if this DF has it, checked once at
-- load, so a renamed flag drops out of the test instead of throwing on
-- every unit.
local NOT_CITIZEN = {}
local function not_citizen(group, names)
    for _, f in ipairs(names) do
        local ok, bit = pcall(function() return df[group][f] end)
        if ok and bit ~= nil then
            NOT_CITIZEN[#NOT_CITIZEN + 1] = { group == 'unit_flags1' and 'flags1' or 'flags2', f }
        end
    end
end
not_citizen('unit_flags1', { 'marauder', 'invader_origin', 'active_invader', 'forest',
                             'merchant', 'diplomat', 'tame' })
not_citizen('unit_flags2', { 'visitor', 'visitor_uninvited', 'underworld', 'resident' })

local function is_dead_citizen(u)
    if not dfhack.units.isDead(u) then return false end
    for _, nf in ipairs(NOT_CITIZEN) do
        if u[nf[1]][nf[2]] then return false end
    end
    return dfhack.units.isOwnGroup(u) == true
end

-- ---- A SENTIENT (2026-10-21) ----
-- A creature whose caste raws carry CAN_SPEAK or CAN_LEARN, the two
-- halves of DF's [INTELLIGENT]: DFHack's own test (is_sentient in
-- gui/sandbox.lua) and the line its isAnimal draws (Units.cpp). In
-- vanilla that is every civilised race, the animal people (their
-- variation adds both, c_variation_default.txt) and the trolls, ogres,
-- kobolds, gremlins and the like (vanilla_raws_reference, creature
-- files).
--
-- Read off the RAWS through casteFlagSet, not off the unit's own caste
-- flags, because what is judged is what the body was, and raws do not
-- change when a unit dies or is raised. casteFlagSet answers false for a
-- race or caste it cannot find instead of throwing, which matters inside
-- a walk one throw would end (ONE REMAINS WALK). The birth race is asked
-- too (enemy.normal_race, which DFHack's isDwarf also reads), so a body
-- in a changed form is judged by the people it was born to.
--
-- The flags are looked up once at load and kept only if this DF has
-- them, the way NOT_CITIZEN keeps its names, so a renamed flag drops out
-- of the test instead of throwing on every body.
local SENTIENT_FLAGS = {}
for _, name in ipairs({ 'CAN_SPEAK', 'CAN_LEARN' }) do
    local ok, flag = pcall(function() return df.caste_raw_flags[name] end)
    if ok and flag ~= nil then SENTIENT_FLAGS[#SENTIENT_FLAGS + 1] = flag end
end

local function sentient_caste(race, caste)
    for _, flag in ipairs(SENTIENT_FLAGS) do
        if dfhack.units.casteFlagSet(race, caste, flag) then return true end
    end
    return false
end

local function is_sentient(u)
    return sentient_caste(u.race, u.caste)
        or sentient_caste(u.enemy.normal_race, u.enemy.normal_caste)
end

-- The citizen and pet questions, named so the outsider row can ask them
-- too and refuse whatever they claim (THE ROWS NEVER OVERLAP, above).
local function is_citizen(u)
    return dfhack.units.isCitizen(u, true) == true or is_dead_citizen(u)
end

local function is_pet(u)
    return dfhack.units.isPet(u) == true
end

-- ---- A BODY WHOSE UNIT IS GONE (2026-10-21) ----
-- MEASURED 2026-10-21 (making-fuel-cremate-probe): corpse 19369, a
-- dwarf's, named unit 4829, and no such unit was left in the world, so
-- the picks had nothing to ask and no row could ever take it. The body
-- item carries what the rows need (item_body_component, df.item.xml in
-- df-structures): its race and caste, its birth race and caste, and its
-- historical figure. A body without a unit is judged off the item, by
-- each row's pick_item:
--   citizen   its historical figure is a MEMBER of the fort's group,
--             the link isOwnGroup reads off the unit's figure
--             (Units.cpp). NOT_CITIZEN's flags live on the unit and
--             cannot be read here, so a group member who came as a
--             visitor would read as a citizen.
--   outsider  sentient by its raws (A SENTIENT, above), not a citizen
--   pet       never: a pet's owner is held on the unit, and nothing on
--             the item says whose animal it was
-- A unit gone from the world is taken to be gone for good (not
-- measured), so the verdict is kept like a dead unit's (ONE VERDICT PER
-- DEAD UNIT, below). A body with no unit id at all (-1) is judged every
-- time, since -1 is no one's id and the verdicts are kept by id.
local MEMBER = df.histfig_entity_link_type.MEMBER

local function hf_citizen(it)
    local hf = df.historical_figure.find(it.hist_figure_id)
    if not hf then return false end
    local group = df.global.plotinfo.group_id
    for _, link in ipairs(hf.entity_links) do
        if link.entity_id == group and link:getType() == MEMBER then return true end
    end
    return false
end

local function item_sentient(it)
    return sentient_caste(it.race, it.caste)
        or sentient_caste(it.normal_race, it.normal_caste)
end

local KINDS = {
    {
        name  = 'citizen',
        rxn   = RXN_PREFIX .. 'CREMATE_CITIZEN',
        mat   = PREFIX .. 'CREMATE_CITIZEN',
        class = 'CITIZEN',
        pick  = is_citizen,
        pick_item = hf_citizen,
    },
    {
        name  = 'pet',
        rxn   = RXN_PREFIX .. 'CREMATE_PET',
        mat   = PREFIX .. 'CREMATE_PET',
        class = 'PET',
        pick  = is_pet,
        -- No pick_item: a pet's owner is held on the unit
        -- (A BODY WHOSE UNIT IS GONE).
    },
    -- ---- OUTSIDERS ----
    -- Every sentient that is neither of the fort's own kinds: invaders,
    -- thieves, merchants, diplomats, visitors, residents who never became
    -- citizens, and wild sentients that wandered in and died. Alive or
    -- dead, as the citizen row is, because a severed limb is a corpse
    -- piece too. A sentient pet (a tame gremlin) stays a pet.
    {
        name  = 'outsider',
        rxn   = RXN_PREFIX .. 'CREMATE_OUTSIDER',
        mat   = PREFIX .. 'CREMATE_OUTSIDER',
        class = 'OUTSIDER',
        pick  = function(u)
            return is_sentient(u) and not is_citizen(u) and not is_pet(u)
        end,
        pick_item = function(it)
            return item_sentient(it) and not hf_citizen(it)
        end,
    },
}

-- All three reactions live at the wood furnace, the pyre. Matched on the
-- furnace_type enum by NAME, because the enum keys are mixed case and
-- a wrong key is nil, and a nil table index throws at load and kills
-- the whole file from the overlay's point of view.
local SITE_FURNACES = { 'WoodFurnace' }

-- ---------------------------------------------------------------------
-- SESSION STATE
-- ---------------------------------------------------------------------
-- All dropped in start(). A data cycle deletes the materials these
-- indices point at, and start() runs again on the next cycle.
local said         = {}    -- log-once keys
local mat_index    = {}    -- kind name -> inorganic index
local key_subtype  = nil
local filled       = {}    -- job id -> item id attached
local attach_fail  = {}    -- job id -> true, so a failure prints once
local purged       = false

-- ---- THE KEY SERVICE ----
-- The ledger of minted keys and the cached list of host buildings are
-- RM's, in refinish-reaction-keys.lua, shared by the rot, cremate and drain
-- watchers. Guarded: without it no key is tended, the menus read red,
-- and the key poll says so once.
local keys = nil
pcall(function() keys = reqscript('refinish-reaction-keys') end)
local L            = keys and keys.ledger() or nil
                           -- slot 'building id:kind name' -> keys, in
                           --   RM's key service. See THE LEDGER.

-- Where a pyre's keys stand is RM's answer (key_tile, WHERE A KEY
-- STANDS in refinish-reaction-keys.lua). An RM from before it has no
-- key_tile, and the keys stand on the centre as they always did, with
-- links unseen.
local function key_spot(b)
    if keys and keys.key_tile then return keys.key_tile(b) end
    return xyz2pos(b.centerx, b.centery, b.z)
end

-- ---- A LINKED PYRE BURNS FROM ITS PILES (2026-10-21) ----
-- A pyre that takes from linked piles counts and burns only the bodies
-- lying in them, as DF's own jobs at a linked workshop take only from
-- its piles (WHAT A LINKED BUILDING TAKES, refinish-reaction-keys.lua).
-- Its rows then light only while a body of their kind lies in one of
-- them. A pyre with no links counts and burns any body that can be
-- walked to it, as before. An RM from before these helpers sees no
-- links, and every pyre is the second kind.
local function piles_of(b)
    if keys and keys.linked_piles then return keys.linked_piles(b) end
    return {}
end

local function takes(piles, it)
    if #piles == 0 then return true end
    return keys.may_take(piles, it)
end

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
-- SUBJECT is the correlation slot: KEY for the menu keys, MENU for a
-- menu opening or closing, JOB for a single cremation, RESOLVE and SITE
-- for what the watcher waits on, POLL, START and STOP.
--
-- once() and clear() say a state once and its recovery once. Each call
-- states its TYPE and SUBJECT like any log line: the state is usually a
-- fault, and its recovery usually DETAIL. clear() with no message
-- only resets the state.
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
local function once(k, typ, msg, subject)
    if not said[k] then said[k] = true log(typ, msg, subject) end
end
local function clear(k, typ, msg, subject)
    if said[k] then said[k] = nil if msg then log(typ, msg, subject) end end
end

-- ---------------------------------------------------------------------
-- LOOKUPS
-- ---------------------------------------------------------------------
-- Resolved fresh and A MISS IS NEVER CACHED. Materials and itemdefs
-- inject AFTER this script starts, so a cached nil would poison the
-- entry for the whole session and the watcher would silently never
-- work again.
local function find_material(id)
    local idx = nil
    pcall(function()
        local mi = dfhack.matinfo.find('INORGANIC:' .. id)
        if mi then idx = mi.index end
    end)
    return idx
end

-- Resolution is RM's job now; see the note in the rot watcher.
local resolve = reqscript('refinish-resolve')

-- ---- EPOCH CACHED RESOLVERS ----
-- The tool subtype and both key material indices were rebuilt every
-- frame: one itemdefs walk that tostring'd every tool definition,
-- plus a raws search per kind. They change only when the injected
-- data does, and _G.refinish_ram_loaded is the flag that says so.
--
-- Misses are never cached. Injection lands after this script starts,
-- so a stored nil would defer forever; only hits are kept, and the
-- deferral lines below fire until they arrive.
local last_epoch = nil

-- ---- RESOLVED EVERY POLL, CACHED IN THE CORE ----
-- Same correction as the rot watcher: the local epoch compared
-- against _G.refinish_ram_loaded could not see a wash it was gated
-- out of, so a stale index survived a data cycle. mat_index is now
-- rebuilt from the core cache each poll rather than remembered, and
-- stays a table because is_key_of reads it per item inside a walk.
local function ensure_resolved()
    key_subtype = resolve.tool_subtype(KEY_TOOL)
    if not key_subtype then
        -- DETAIL: every startup waits here until the module injects.
        once('tool', 'DETAIL', KEY_TOOL .. ' itemdef not injected yet;'
             .. ' deferring.', 'RESOLVE')
        return false
    end
    clear('tool', 'DETAIL', KEY_TOOL .. ' itemdef resolved.', 'RESOLVE')

    local ready = true
    for _, k in ipairs(KINDS) do
        mat_index[k.name] = resolve.material_index('INORGANIC:' .. k.mat)
        if not mat_index[k.name] then ready = false end
    end
    if not ready then
        once('mat', 'DETAIL', 'cremation key materials not injected yet;'
             .. ' deferring.', 'RESOLVE')
        return false
    end
    clear('mat', 'DETAIL', 'cremation key materials resolved.', 'RESOLVE')

    return true
end

-- ---------------------------------------------------------------------
-- SITES
-- ---------------------------------------------------------------------
-- What KIND of building this is, finished or not. A kind never
-- changes, which is what lets sites() cache the answer.
local function pyre_kind(b)
    if b:getType() ~= df.building_type.Furnace then return false end
    local name = df.furnace_type[b.type]
    for _, want in ipairs(SITE_FURNACES) do
        if name == want then return true end
    end
    return false
end

-- The walk of every building is RM's site cache, in refinish-reaction-keys.lua:
-- redone only when the building count moves or ten polls have passed,
-- and every other poll finds each pyre by id.
local SITES = keys and keys.sites(pyre_kind) or nil

local function sites()
    return SITES and SITES.finished() or {}
end

-- Matched on TOOL SUBTYPE alone for the purge and the stray sweep, so a
-- key whose material went stale across a data cycle is still found.
-- Matched on subtype AND material (is_key_of) to say which kind it is.
local function is_any_key(it)
    if not key_subtype then return false end
    if it:getType() ~= df.item_type.TOOL then return false end
    return it:getSubtype() == key_subtype
end

-- ---- TYPE FIRST. NOT AN OPTIMISATION CHOICE ----
-- is_any_key asks getType, which is virtual and implemented by every
-- item class. mat_index and mat_type are fields only item_actualst
-- subclasses carry, and reading them on a corpse THROWS. This walk
-- visits every item in the fort, so it meets one immediately.
--
-- Reordering these to put the cheap integer compares first was
-- wrong, and it failed SILENTLY here where the rot watcher failed
-- loudly: keys_at wraps its walk in its own pcall, so the throw was
-- swallowed, the returned list came back empty, and this file would
-- have minted a duplicate key every poll the moment any citizen or
-- pet remains became reachable.
local function is_key_of(it, kind)
    local idx = mat_index[kind.name]
    if not idx then return false end
    if not is_any_key(it) then return false end
    if it.mat_index ~= idx then return false end
    return it.mat_type == 0
end

-- Hidden, unforbidden, never an artifact, unclaimed. Measured on the
-- rot key: claiming it with in_job reds the menu, because the scanner
-- does not count claimed items. So the seal is its protection, not a
-- claim.
local function dress(it)
    pcall(function()
        it.flags.hidden   = true
        it.flags.forbid   = false
        it.flags.artifact = false
        it.flags.dump     = false
        it.flags.in_job   = false
    end)
end

-- ---------------------------------------------------------------------
-- WHAT CAN BE CREMATED
-- ---------------------------------------------------------------------
-- A corpse or a body part whose unit this kind claims. Whose body it
-- is, is the unit lookup's question alone; nothing on the item can
-- answer it. Whether it is a body at all, the item can (SHORN HAIR AND
-- WOOL ARE NOT REMAINS, below).
local function corpse_unit(it)
    local u = nil
    pcall(function() u = df.unit.find(it.unit_id) end)
    return u
end

-- ---- SHORN HAIR AND WOOL ARE NOT REMAINS (2026-10-21) ----
-- Seen in play: "cremate a pet" took pet wool. A fleece is a corpse
-- piece, the same item type as a severed limb, and its unit_id is the
-- animal it came off, so isPet answers for it as it does for a dead
-- pet's body. The item is what tells them apart: a fleece carries the
-- strand flags (corpse_flags.hair_wool, and .yarn when the material is
-- wool) and none of a body's, where a body part keeps its skin, bone
-- and the rest. That is the shape DFHack's create-item gives a hair
-- piece (modtools/create-item.lua), and it is the shape of the real
-- thing: MEASURED 2026-10-21 (making-fuel-cremate-probe), all 15 alpaca
-- and sheep fleeces the probe printed carried hair_wool and yarn and
-- nothing else, a pet sheep's among them, and "cremate a pet" went red
-- once this test was in. A whole corpse with hair keeps its body flags
-- (a giant's and a grizzly's read unbutchered, bone and tooth beside
-- hair_wool), so it still burns.
-- Butchered hair has the same shape and is no one's remains either.
-- Body parts, severed whole or rotted down to bone, still burn.
local BODY_FLAGS = { 'unbutchered', 'leather', 'bone', 'shell', 'tooth',
                     'horn', 'pearl', 'skull', 'rottable' }

local function strands_only(it)
    local cf = it.corpse_flags
    if not (cf.hair_wool or cf.yarn) then return false end
    for _, f in ipairs(BODY_FLAGS) do
        if cf[f] then return false end
    end
    return true
end

-- ---- A FORBIDDEN BODY IS LEFT ALONE (2026-10-21) ----
-- A body the player forbade is not remains to this file: it lights no
-- menu and no job is sealed to it, as DF's own jobs never take a
-- forbidden item. fill() used to clear the forbid on the body it chose,
-- which overrode the player: SEEN 2026-10-21, the bodies forbidden and
-- dumped away from the fort counted as reachable remains, and the
-- outsider row would have unforbidden one and burned it.

-- Same pcall reasoning as is_any_key: find_remains wraps its walk,
-- so this is caught one level up and costs no closure per item.
local function is_remains(it)
    local ty = it:getType()
    if ty ~= df.item_type.CORPSE and ty ~= df.item_type.CORPSEPIECE then
        return false
    end
    local f = it.flags
    return not f.in_job and not f.artifact and not f.construction
       and not f.in_building and not f.garbage_collect
       and not f.forbid
       and not (ty == df.item_type.CORPSEPIECE and strands_only(it))
end

-- ---- ONE VERDICT PER DEAD UNIT ----
-- The walks below asked every kind's pick of every body's unit again at
-- every poll, bone by bone. A dead unit's answers cannot change, so they
-- are decided once and kept for the session; start() clears them, and
-- false keeps "none". A living unit's are asked every time: its
-- severed limb is a corpse piece too, and a visitor can become a citizen.
local verdicts = {}   -- dead unit id -> { [kind name] = true }, or false

-- A BODY WHOSE UNIT IS GONE (above): each row's pick_item, asked of the
-- item. The verdict is kept for a unit id that names no unit, never for
-- -1.
local function item_kinds(it, uid)
    local kinds = {}
    for _, k in ipairs(KINDS) do
        if k.pick_item and k.pick_item(it) then kinds[k.name] = true end
    end
    local out = next(kinds) and kinds or nil
    if uid >= 0 then verdicts[uid] = out or false end
    return out
end

local function kinds_for(it)
    local uid = it.unit_id
    local v = verdicts[uid]
    if v ~= nil then return v or nil end
    local u = corpse_unit(it)
    if not u then return item_kinds(it, uid) end
    local kinds = {}
    for _, k in ipairs(KINDS) do
        if k.pick(u) then kinds[k.name] = true end
    end
    local out = next(kinds) and kinds or nil
    if dfhack.units.isDead(u) then verdicts[uid] = out or false end
    return out
end

-- ---- PUBLISHED: WHOSE BODY THIS IS (2026-10-21) ----
-- The rot watcher asks this before it takes a rotted corpse or piece,
-- and leaves what a kind here claims to its cremation (BODIES ARE
-- CREMATED, NOT COMPOSTED, in making-fuel-rot-watcher.lua). Answers the
-- kinds that claim the item, kind name -> true, or nil. It answers whose
-- body it is, not whether it can be taken now: the job, the place and
-- the rest are the asker's own tests. Shorn hair and wool are no one's
-- (SHORN HAIR AND WOOL ARE NOT REMAINS, above). The verdicts kept above
-- serve both files, so a dead body is judged once for the two.
--
-- A GLOBAL, NOT reqscript: reqscript costs about 2 ms a call, and this is
-- asked once per rotten body per walk. Published at load, so a reload of
-- this file publishes its new function. It reads no injected data, only
-- units and creature raws, so it answers between a stop and the next
-- start as well.
--
-- Guarded whole, because the asker is inside a walk of DF's item vectors
-- and a throw would end it. pcall is handed claim_of and the item, so no
-- closure is built per call (NO pcall INSIDE AN ITEM LOOP, below).
local function claim_of(it)
    local ty = it:getType()
    if ty ~= df.item_type.CORPSE and ty ~= df.item_type.CORPSEPIECE then
        return nil
    end
    if ty == df.item_type.CORPSEPIECE and strands_only(it) then return nil end
    return kinds_for(it)
end

local function claims(it)
    local ok, kinds = pcall(claim_of, it)
    return ok and kinds or nil
end

_G.making_fuel_cremate_api = { claims = claims }

-- ---- WHERE THE REMAINS ARE LOOKED FOR ----
-- MEASURED 2026-09-30 (walk probe, loaded world): both walks below went
-- through world.items.all, 24,039 items, 9.6 ms a key poll. DF's own
-- CORPSE and CORPSEPIECE vectors held every corpse and corpse piece
-- (25 of 25), and the same walk over those two cost 0.067 ms, 0.036 ms
-- with the verdicts kept. That world held no citizen's or pet's remains,
-- so THE VECTOR CHECK tests the choice every session.
local REMAINS_VECTORS = { 'CORPSE', 'CORPSEPIECE' }

-- ---- THE VECTOR CHECK ----
-- Once a session, the first collect also walks items.all the old way,
-- with the same tests, and logs SUSPECT for every cremateable body it
-- finds that REMAINS_VECTORS did not hold: the poll cannot see those.
-- The old cost once a session, not every 100 frames. start() rearms it.
local remains_checked = false

local function check_vectors(found)
    local held, missed, types = {}, {}, {}
    for _, r in ipairs(found) do held[r.it.id] = true end
    local ok, err = pcall(function()
        for _, it in ipairs(df.global.world.items.all) do
            if is_remains(it) and not it.flags.in_inventory and not held[it.id]
               and kinds_for(it) then
                missed[#missed + 1] = '#' .. it.id
                local t = tostring(df.item_type[it:getType()])
                types[t] = (types[t] or 0) + 1
            end
        end
    end)
    if not ok then
        log('ERROR', 'vector check failed: ' .. tostring(err), 'KEY')
        return
    end
    if #missed == 0 then
        log('DETAIL', ('vector check: all %d cremateable item(s) are in CORPSE and'
            .. ' CORPSEPIECE.'):format(#found), 'KEY')
        return
    end
    local tl = {}
    for t, c in pairs(types) do tl[#tl + 1] = t .. ' ' .. c end
    -- SUSPECT: the poll walks REMAINS_VECTORS only, so these are never taken.
    log('SUSPECT', ('vector check: %d cremateable item(s) outside CORPSE and'
        .. ' CORPSEPIECE, which the poll does not see: %s (e.g. %s).'):format(#missed,
        table.concat(tl, ', '), table.concat(missed, ' ', 1, math.min(5, #missed))), 'KEY')
end

-- Reachability, not list order. The rot watcher learned this the hard
-- way: the first matching item in the world list once sat across a
-- canyon and the job flickered forever. Items inside containers are
-- skipped, since hauling out of a container is a separate DF flow this
-- file does not manage.
local function find_remains(kind, b)
    local home = xyz2pos(b.centerx, b.centery, b.z)
    local piles = piles_of(b)
    local hit = nil
    pcall(function()
        for _, name in ipairs(REMAINS_VECTORS) do
            for _, it in ipairs(df.global.world.items.other[name]) do
                if is_remains(it) and not it.flags.in_inventory then
                    local kinds = kinds_for(it)
                    if kinds and kinds[kind.name] and takes(piles, it)
                       and dfhack.maps.canWalkBetween(it.pos, home) then
                        hit = it
                        return
                    end
                end
            end
        end
    end)
    return hit
end

-- ---- ONE REMAINS WALK ----
-- MEASURED 2026-09-24: the key poll cost 5.92 ms a call. For one pyre
-- and two kinds it walked world.items.all five times: once per kind for
-- keys, once per kind for remains, once more for strays. Now one walk
-- collects every remains item on the ground, with each item's kinds
-- decided once, and each pyre and kind tests reachability against that
-- list. The keys come off the ledger below and need no walk at all.
-- ---- NO pcall INSIDE AN ITEM LOOP ----
-- A pcall allocates a closure on every call, and the old predicate ran
-- once per item per walk: at five walks a frame that was the bulk of
-- this file's 358 ms/sec. Nothing is less protected for it: the whole
-- walk runs under one pcall, so a throw is still caught, one level up,
-- once per walk instead of once per item.
-- The walk is over REMAINS_VECTORS (WHERE THE REMAINS ARE LOOKED FOR).
local function collect_remains()
    local out = {}
    pcall(function()
        for _, name in ipairs(REMAINS_VECTORS) do
            for _, it in ipairs(df.global.world.items.other[name]) do
                if is_remains(it) and not it.flags.in_inventory then
                    local kinds = kinds_for(it)
                    if kinds then out[#out + 1] = { it = it, kinds = kinds } end
                end
            end
        end
    end)
    if not remains_checked then
        remains_checked = true
        check_vectors(out)
    end
    return out
end

local function reachable(remains, kind, p, piles)
    for _, r in ipairs(remains) do
        if r.kinds[kind.name] and takes(piles, r.it)
           and dfhack.maps.canWalkBetween(r.it.pos, p) then
            return true
        end
    end
    return false
end

-- ---- THE LEDGER ----
-- Every key in play this session was minted HERE, so the ledger holds the
-- ids per slot and a key is found again by df.item.find, wherever it
-- is. The session purge in tend_keys is the one key walk left: these
-- keys' indices cannot be trusted across a data cycle (see SESSION
-- PURGE), so every session starts from none and mints what is owed.
local function slot_of(bid, kind) return bid .. ':' .. kind.name end

-- The ledger itself is RM's, in refinish-reaction-keys.lua. These names stay so
-- tend_keys reads as it did.
local function track(s, id) L.track(s, id) end
local function ledger_keys(s) return L.at(s) end
local function busy(it) return keys.busy(it) end
local function at(it, p) return keys.at_pos(it, p) end
local function scrap(it) return L.scrap(it) end

local function mint(kind, b, p)
    local maker = nil
    for _, u in ipairs(df.global.world.units.active) do
        if dfhack.units.isCitizen(u) then maker = u break end
    end
    if not maker then
        once('citizen', 'WARNING', 'no living citizen to credit the mint; deferring.', 'KEY')
        return nil
    end
    clear('citizen', 'DETAIL', 'citizen available.', 'KEY')

    local ok, made = pcall(dfhack.items.createItem, maker,
        df.item_type.TOOL, key_subtype, 0, mat_index[kind.name])
    local it = ok and made or nil
    if type(it) == 'table' and it[1] ~= nil then it = it[1] end
    if not it then
        log('ERROR', ('%s key mint FAILED (%s).'):format(kind.name, tostring(made)), 'KEY')
        return nil
    end
    dress(it)
    if not dfhack.items.moveToGround(it, p) then
        log('WARNING', ('%s key minted but could not be placed. Report this line.')
            :format(kind.name), 'KEY')
        return nil
    end
    return it
end

-- Exactly one key of each kind at each site that can reach something
-- of that kind. None anywhere else.
local function tend_keys()
    -- Resolution, deferral and the once/clear lines all moved into
    -- ensure_resolved so the fast job poll can share them.
    if not ensure_resolved() then return end
    if not L then
        -- ERROR: the cremation menus read red and nothing says why.
        once('keys', 'ERROR', 'refinish-reaction-keys did not load, so no cremation key'
             .. ' is tended and the cremation menus read red.', 'KEY')
        return
    end

    -- ---- SESSION PURGE ----
    -- Every key from before the last data cycle carries a material
    -- index the ledger never recorded, because these are minted from a
    -- poll and a poll always lands after ledger.write(). None of them
    -- are trusted. A key held by a job in flight is left alone: that
    -- job either completes or is cancelled. It goes into pending, and
    -- is scrapped below once its job lets go of it.
    --
    -- The TOOL vector, not items.all: every key is a tool. Collected
    -- first and removed after, because removing inside the walk mutates
    -- the vector under the iterator and skips the next entry, which is
    -- how the rot watcher's sweep once let one of two strays through.
    if not purged then
        purged = true
        local doomed, carried = {}, 0
        pcall(function()
            for _, it in ipairs(df.global.world.items.other.TOOL) do
                if is_any_key(it) then
                    if it.flags.in_job then
                        L.pend(it.id)
                        carried = carried + 1
                    else
                        doomed[#doomed + 1] = it
                    end
                end
            end
        end)
        for _, it in ipairs(doomed) do pcall(dfhack.items.remove, it) end
        if #doomed > 0 or carried > 0 then
            log('DETAIL', ('session start: %d key(s) from a previous data cycle'
                 .. ' scrapped, %d left to the job holding it. They mint'
                 .. ' again where they are owed.'):format(#doomed, carried), 'KEY')
        end
    end

    -- Old keys a job was holding at the purge: consumed, gone and
    -- forgotten; let go of by a cancelled job, scrapped.
    L.settle(scrap)

    local where = sites()
    if #where == 0 then
        once('site', 'DETAIL', 'no completed wood furnace yet; keys mint when one exists.', 'SITE')
    else
        clear('site', 'DETAIL', ('%d pyre(s) watched.'):format(#where), 'SITE')
    end

    -- ONE walk for every site and kind. See ONE REMAINS WALK.
    local remains = collect_remains()

    local here = {}   -- slot -> true, for every site and kind standing
    for _, b in ipairs(where) do
        -- ---- KEYS FOLLOW THE LINKS (2026-10-21) ----
        -- home is where the pyre works, and what the remains must be
        -- walkable to. spot is where its keys stand: home, or the first
        -- tile of its first linked pile, since a linked workshop looks
        -- only in its piles (WHERE A KEY STANDS in
        -- refinish-reaction-keys.lua, measured there). A key off its
        -- spot is scrapped and minted again on it, so the keys follow a
        -- link made or undone within a poll.
        local home = xyz2pos(b.centerx, b.centery, b.z)
        local spot = key_spot(b)
        local piles = piles_of(b)
        for _, k in ipairs(KINDS) do
            local s = slot_of(b.id, k)
            here[s] = true

            -- The ledger's keys for this site and kind, split by where
            -- they are. A key that has left its tile cannot light this
            -- site's menu honestly, so it goes, unless a job still
            -- holds it.
            local held = {}
            for _, x in ipairs(ledger_keys(s)) do
                if at(x, spot) then
                    held[#held + 1] = x
                elseif not busy(x) then
                    scrap(x)
                end
            end

            if reachable(remains, k, home, piles) then
                if #held == 0 then
                    local it = mint(k, b, spot)
                    if it then
                        track(s, it.id)
                        -- Clearing the close key is what lets the pair
                        -- alternate. Without it the second closing of
                        -- the same menu would be SILENT, which is
                        -- worse than the spam it replaces. Cancel a
                        -- job and this is the path that runs.
                        clear('shut:' .. b.id .. ':' .. k.name)
                        log('DETAIL', ('%s remains %s building %d; its menu opens,'
                             .. ' its key at %d,%d,%d.'):format(k.name, #piles > 0
                             and 'lie in the linked piles of' or 'are reachable from',
                             b.id, spot.x, spot.y, spot.z), 'MENU')
                    end
                else
                    dress(held[1])
                    for i = 2, #held do scrap(held[i]) end
                end
            elseif #held > 0 then
                for _, x in ipairs(held) do scrap(x) end
                -- ONCE, keyed on the building and the kind. The ledger
                -- forgets a key the moment its remove takes, so this
                -- branch no longer runs again for the same key the way
                -- the world walk did while DF's deferred delete kept
                -- finding it, but the line stays once all the same.
                -- dfhack.items.remove is DEFERRED: the item is flagged
                -- and collected later, and the first live run printed
                -- this line 96 times. The removal is idempotent and
                -- harmless to repeat; the LINE is not.
                once('shut:' .. b.id .. ':' .. k.name, 'DETAIL',
                     ('no %s remains %s building %d; its menu closes.'):format(k.name,
                     #piles > 0 and 'in the linked piles of' or 'reachable from', b.id),
                     'MENU')
            end
        end
    end

    -- ---- STRAYS ----
    -- A key whose pyre no longer stands: left by a demolished furnace.
    L.strays(here, function(it)
        if not busy(it) then scrap(it) end
    end)
end

-- ---------------------------------------------------------------------
-- THE JOBS
-- ---------------------------------------------------------------------
-- Matched by PREFIX, not equality: the ghost renames a job's reaction
-- to a per job clone at pickup, so a name test would stop matching the
-- moment the swap lands.
local function kind_of_job(name)
    for _, k in ipairs(KINDS) do
        if name:sub(1, #k.rxn) == k.rxn then return k end
    end
    return nil
end

local function attached(job)
    local it = nil
    pcall(function()
        for _, ref in ipairs(job.items) do
            if ref.role == df.job_role_type.Hauled
               or ref.role == df.job_role_type.Reagent then
                it = ref.item
                return
            end
        end
    end)
    return it
end

-- The seal MIRRORS the chosen item: its type, subtype and exact
-- material. DF re-tests the live filter when the hauled item arrives,
-- so a filter matching nothing cancels the job on delivery, and a
-- filter shaped like this corpse accepts this corpse. The key stops
-- matching at the same instant, which is what protects it.
local function seal_to(job, it)
    return pcall(function()
        local vec = job.job_items.elements or job.job_items
        if #vec == 0 then error('job has no item filter') end
        local mi = dfhack.matinfo.decode(it)
        vec[0].item_type      = it:getType()
        vec[0].item_subtype   = it:getSubtype()
        vec[0].mat_type       = mi and mi.type or -1
        vec[0].mat_index      = mi and mi.index or -1
        vec[0].reaction_class = ''
        vec[0].quantity       = 1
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
        for _, rx in ipairs(df.global.world.raws.reactions.reactions) do
            if rx.code == code then
                local c = tostring(rx.reagents[0].reaction_class)
                if c ~= '' then cls = c end
                return
            end
        end
    end)
    return cls
end

-- Abort seal: a filter nothing matches, with quantity restored to one
-- so DF's own search runs, fails, and cancels the job itself. Measured
-- on the rot watcher: a zeroed quantity left the job idling engaged
-- forever, because DF saw nothing missing and never searched.
local function seal_shut(job, kind)
    pcall(function()
        local vec = job.job_items.elements or job.job_items
        if #vec > 0 then
            vec[0].item_type      = -1
            vec[0].item_subtype   = -1
            -- The SAME class the reaction asks for in this slot
            -- (slot_class: its reads words), so the cancellation
            -- reads the same words the workshop does. It fails
            -- because the key has been withdrawn, not because the
            -- class is unknown to anything.
            vec[0].reaction_class = slot_class(job, kind.class)
            vec[0].mat_type       = -1
            vec[0].mat_index      = -1
            vec[0].quantity       = 1
        end
    end)
end

local function fill(job, kind, b)
    local it = find_remains(kind, b)
    if not it then
        -- INFO: it answers why the job the player queued cancelled.
        -- At a pyre with linked piles, the piles are where it looked.
        once('none:' .. job.id, 'INFO',
             ('job %d: no %s remains %s; it will cancel itself.'):format(job.id,
             kind.name, #piles_of(b) > 0 and 'in its linked piles' or 'reachable'),
             'JOB')
        seal_shut(job, kind)
        return
    end
    clear('none:' .. job.id, 'DETAIL', 'reachable remains found.', 'JOB')

    local ok_s, err_s = seal_to(job, it)
    if not ok_s then
        attach_fail[job.id] = true
        seal_shut(job, kind)
        log('ERROR', ('job %d seal FAILED: %s'):format(job.id, tostring(err_s)), 'JOB')
        return
    end

    local on_site = false
    pcall(function()
        on_site = it.pos.z == b.z
            and dfhack.buildings.containsTile(b, it.pos.x, it.pos.y)
    end)
    local role = on_site and df.job_role_type.Reagent
                          or df.job_role_type.Hauled

    -- Attached as it lies. A forbidden body never gets here (A FORBIDDEN
    -- BODY IS LEFT ALONE), and the player's forbid is never cleared.
    local ok, err = pcall(function()
        dfhack.job.attachJobItem(job, it, role, 0, -1)
    end)
    if not ok then
        attach_fail[job.id] = true
        seal_shut(job, kind)
        log('ERROR', ('job %d attach FAILED: %s'):format(job.id, tostring(err)), 'JOB')
        return
    end

    filled[job.id] = it.id
    -- A linked item in transit does not count toward the quantity, so
    -- with it attached the demand drops to zero and DF has nothing
    -- left to seek. This is R25: leaving the demand up is exactly how
    -- a burn fetched a second item it never consumed.
    pcall(function()
        local vec = job.job_items.elements or job.job_items
        vec[0].quantity = 0
    end)
    log('DETAIL', ('job %d sealed to %s remains, item %d, %s.'):format(
        job.id, kind.name, it.id, on_site and 'on site' or 'to be hauled'), 'JOB')
end

-- ---------------------------------------------------------------------
-- THE POLL
-- ---------------------------------------------------------------------
-- ---- THE SLOW HALF: THE KEY INVARIANT ----
-- Every item, building and raws walk in this file lives here, at 100
-- frames, pause gated. A paused fort creates no corpses and builds
-- no furnaces, so nothing this computes can change while it waits.
local function poll_keys()
    if not dfhack.isMapLoaded() then return end
    if not _G.refinish_active then return end
    if dfhack.world.ReadPauseState() then return end
    local ok, err = pcall(tend_keys)
    if not ok then log('ERROR', 'KEY POLL ERROR: ' .. tostring(err), 'KEY') end
end

-- ---- THE FAST HALF: THE JOBS ----
-- ---- WHO WALKS THE LIST ----
-- RM's dispatcher walks the job list for every subscriber and hands this
-- file its cremation jobs, every 10 frames, which most looks is none. A
-- new job never waits for it: it is served at posting (AT POSTING,
-- below). This file used to walk the whole list itself every frame.
-- serve() is the work either way; on_dispatch() is the dispatcher's
-- door to it, and poll() is this file's own loop, kept for an RM
-- without a dispatcher. See THE JOB POLL RIDES THE DISPATCHER in
-- start().

-- The gates every tick passes first, whoever scheduled it. is_any_key
-- needs key_subtype, which this hands over for the price of a few nil
-- checks once it is resolved.
local function ready()
    return dfhack.isMapLoaded() and _G.refinish_active
       and not dfhack.world.ReadPauseState() and ensure_resolved()
end

-- The dispatcher's predicate: true for a reaction name this file serves.
local function is_cremate_job(name)
    -- The dispatcher offers every job that is not a reaction as '', which
    -- is most of the list: one comparison turns those away.
    if name == '' then return false end
    return kind_of_job(tostring(name)) ~= nil
end

-- One cremation job's service, for the poll and for posting alike.
-- Returns the job's id, read once, first: removeJob frees the job, and
-- the old loop read job.id again after it to clear the memo. nil for a
-- job this file does not serve.
local function serve_one(job)
    local kind = kind_of_job(tostring(job.reaction_name))
    if not kind then return nil end
    local id = job.id
    local rg = attached(job)

    if rg and is_any_key(rg) then
        -- DF's fetcher beat the seal to the key. Kill the
        -- job so the key survives; the player re-queues.
        log('WARNING', ('job %d took the KEY before the seal landed;'
             .. ' cancelling it to save the key.'):format(id), 'JOB')
        pcall(dfhack.job.removeJob, job)
        filled[id] = nil
    elseif rg then
        -- Already holding its corpse. Nothing to do.
    elseif filled[id] then
        -- ---- BURNED, NOT STRIPPED ----
        -- A filled job with nothing attached was reported as DF stripping
        -- the item. Job 14181, 2026-10-16, cremating a pet: at 10:53:01
        -- this said STRIPPED, the adaptive engine logged the same job
        -- BURNED in the same second (in: a pet's left lower leg, size 33),
        -- and the next tick found no pet remains left and sealed the job
        -- shut. The reaction had consumed the corpse, and the job, a
        -- repeating one, came back empty for its next cycle: the false
        -- alarm the rot watcher met first (BURNED, NOT STRIPPED in
        -- making-fuel-rot-watcher.lua, job 2301). Only an item still in the
        -- world but off the job is a strip, so the item is looked for, as
        -- the rot watcher looks for its rot. The next tick fills the job
        -- again, or seals it shut when nothing is left, as before.
        --
        -- One test past the rot watcher's: an item marked for deletion
        -- counts as gone. garbage_collect is DF's DELETEME and removed its
        -- HIDDEN, no position (df-structures, df.item.xml); DFHack's
        -- Items::remove sets both (Items.cpp), and DF deletes an item still
        -- carrying them on the next frame (RM_Native_Item_Creation_Reference.md,
        -- birth state). So a consumed corpse may still answer to its id for
        -- a frame after its job comes back. By inference, not seen.
        local item_id = filled[id]
        filled[id] = nil
        local it = item_id and df.item.find(item_id)
        if it and not (it.flags.garbage_collect or it.flags.removed) then
            log('ERROR', ('job %d: DF STRIPPED attached item %d, which is still in'
                .. ' the world. Report.'):format(id, item_id), 'JOB')
        else
            log('DETAIL', ('job %d: its remains (item %s) are gone, burned by the job.')
                :format(id, tostring(item_id)), 'JOB')
        end
    elseif not attach_fail[id] then
        -- The job's OWN workshop. find_remains tests
        -- reachability from the building it is handed, so
        -- taking the first furnace in the world list would
        -- answer for the wrong one.
        local b = dfhack.job.getHolder(job)
        if b then fill(job, kind, b) end
    end
    return id
end

-- One tick of service for the cremation jobs in `jobs`, and the per job
-- memos pruned to them.
local function serve(jobs)
    local seen = {}
    for _, job in ipairs(jobs) do
        local id = serve_one(job)
        if id then seen[id] = true end
    end

    for id in pairs(filled) do
        if not seen[id] then filled[id] = nil end
    end
    for id in pairs(attach_fail) do
        if not seen[id] then attach_fail[id] = nil end
    end
end

-- ---- AT POSTING ----
-- A cremation job is sealed and filled the moment DF posts it, before
-- any hauler is dispatched, so the key is never a legal pick. The name
-- is tested first because every job in the fort passes through here.
-- Unlike the poll, the pause is not a gate: if the event fires while
-- the game is paused, serving then is what keeps the race closed.
-- Everything stays inside pcall: an error escaping into eventful breaks
-- every other listener in the process.
local function on_posted(job)
    pcall(function()
        if not is_cremate_job(job.reaction_name) then return end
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
-- cremation jobs first, so a job removed while being served cannot
-- break the walk.
local function poll()
    if not ready() then return end
    local ok, err = pcall(function()
        local jobs = {}
        local link = df.global.world.jobs.list.next
        while link do
            local job = link.item
            if job and is_cremate_job(job.reaction_name) then jobs[#jobs + 1] = job end
            link = link.next
        end
        serve(jobs)
    end)
    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

-- ---------------------------------------------------------------------
-- CONTRACT
-- ---------------------------------------------------------------------
-- Every cache is dropped here. start() runs again on every data cycle,
-- after the sweep has deleted the materials mat_index points at.
--
-- stop() deliberately removes nothing. The engine's prefix sweep owns
-- the materials and reactions, and the keys are handled by the session
-- purge on the next start rather than here, so a shutdown that races
-- the sweep cannot double free anything.
function start()
    said, mat_index, filled, attach_fail = {}, {}, {}, {}
    key_subtype, purged = nil, false
    verdicts, remains_checked = {}, false
    if L then L.reset() end
    if SITES then SITES.reset() end
    -- ---- THE JOB POLL RIDES THE DISPATCHER ----
    -- RM's dispatcher walks the job list for every subscriber and hands
    -- this file only its own jobs, on the steady tier, every 10 frames.
    -- With no dispatcher (an RM without refinish-loop-dispatch), or a
    -- subscription it refuses, this file's own loop runs at the same
    -- cadence. Whichever runs, the other is cleared, so a start after a
    -- start can never leave both serving the same jobs.
    local api = _G.refinish_dispatch_api
    if api and api.subscribe and api.subscribe(REPEAT_KEY,
            { tier = 'steady', jobs = is_cremate_job, fn = on_dispatch }) then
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
    -- Once immediately, so the session purge and the first menu
    -- verdict do not wait 100 frames.
    poll_keys()
    log('DETAIL', 'active. Queue "cremate a citizen", "cremate a pet" or'
        .. ' "cremate an outsider" at a wood furnace.', 'START')
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    eventful.onJobInitiated[REPEAT_KEY] = nil
    -- Out of the dispatcher as well as repeat-util: whichever start()
    -- chose, stop() clears both.
    local api = _G.refinish_dispatch_api
    if api and api.unsubscribe then api.unsubscribe(REPEAT_KEY) end
    repeatUtil.cancel(KEY_KEY)
    mat_index, filled, attach_fail = {}, {}, {}
    key_subtype = nil
    log('DETAIL', 'stopped.', 'STOP')
end

if dfhack_flags and dfhack_flags.module then return end
start()