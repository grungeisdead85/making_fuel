--@ module = true
-- making-fuel-pooper.lua
-- ==========================================
-- MAKING FUEL: DUNG SPAWNER
-- ==========================================
-- Grazing livestock drop dung where they stand. That is the
-- whole script. No labour, no workshop, no reaction: the fuel
-- source is already standing in a pasture.
--
-- One pass every three days: a tame adult grazer may drop one
-- pile of dung, as big as the animal (A PILE BY THE ANIMAL). It is
-- a dice roll rather than a timer, so nothing is stamped and a
-- reload mid-cycle just carries on from whatever items are lying
-- on the ground.
--
-- SAVE PROTOCOL NOTE
--
-- This script itself stores nothing. The ITEMS it makes are a
-- different matter: dung is now a tool carrying an injected
-- subtype, so every dung pile on the map goes through the same
-- wash and restore that every other injected tool does. That is
-- handled by refinish-tool-wash.lua, not here, but it means the
-- wash payload carries a record for every dung pile at save time,
-- wet, frozen or dried, where it once carried none from this source.
-- Until 2026-10-28 this said "up to MAX_DUNG records": the Wet Dung
-- Cap held the wet piles to that number and never counted the dried
-- ones (NO CAP, below).
-- ==========================================

local repeatUtil = require('repeat-util')

local REPEAT_KEY = 'making_fuel_pooper'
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
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'POOPER'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)


-- ==========================================
-- TUNING
-- ==========================================
-- POOP_DAYS is the average gap between droppings for ONE animal.
--
-- FORTY SINCE 2026-10-09: in play, twenty made too much dung. At
-- forty, at eight dung to one charcoal, for grazers a sheep's
-- size (a pasture of cattle makes about six times as much):
--   10 grazers  ~1 charcoal every 32 days
--   30 grazers  ~1 charcoal every 11 days
--   50 grazers  ~1 charcoal every 6 days
-- census() works the figure out for a fort's own herd. The next two
-- paragraphs were written for twenty; why drops are kept rare holds.
--
-- Twenty is roughly twice a month, matched to how rarely dwarves
-- eat. DF does not simulate three meals a day because the
-- hauling would bury the game, and the same argument applies
-- here: an animal that poops realistically would bury the map in
-- items. Twice a month is plenty to make the source real.
--
-- The resulting economy, at eight dung to one charcoal, for grazers
-- a sheep's size; bigger animals drop bigger piles (A PILE BY THE
-- ANIMAL), so a pasture of cattle runs about six times these:
--   10 grazers  ~1 charcoal every 16 days
--   30 grazers  ~1 charcoal every 5 days
--   50 grazers  ~1 charcoal every 3 days
--
-- POLL_DAYS is how often the check runs. IT IS NOT A COSMETIC
-- SETTING. One in game day is about twelve real seconds at 100
-- FPS, so a daily poll would walk every item in the fort five
-- times a minute. Three days is 36 seconds apart and still gives
-- about thirteen rolls per animal in a forty day POOP_DAYS window.
-- (The item walk was the cap's count; the poll walks the units
-- alone since NO CAP, and three days still sets the roll.)
--
-- POLL_DAYS must stay below POOP_DAYS. Above it the per poll
-- chance clamps at 1 and every animal drops on every poll.
--
-- MAX_DUNG capped how many dung items may exist at once, until
-- 2026-10-28 (NO CAP, below). It read: THIS MATTERS, and it
-- matters more than it used to. A hundred grazers with no cap
-- would keep adding items forever and quietly strangle the
-- framerate, and every one of those items is now a wash record at
-- save time. At the cap the pass simply does nothing.
--
-- ---- NO CAP (2026-10-28) ----
-- The cap went, and with it the Wet Dung Cap setting. At the cap the
-- animals simply stopped dropping, which no animal does, and it
-- counted only the wet piles, so dried dung was never held: SEEN in
-- play 2026-10-28, a fort with a herd of hundreds held 12,000 dung
-- after 13 years. It was checked for every animal in a pass, so it
-- held within one pass as well as across them; it cost a walk of
-- every tool item on every poll (COUNTING WHAT IS ALREADY OUT THERE);
-- and the poll said so once at INFO (CAP) each time it was reached,
-- to answer why no more dung appeared.
-- What drops is held by what is lost now: air drying dries, rots or
-- washes away each pile by where it lies (making-fuel-air-dry.lua,
-- DUNG: DRIES OR ROTS), and what dries goes on into fuel and bricks.
-- The framerate the cap guarded is held the same way, by the losses;
-- dried dung kept out of the rain keeps until it is used.
-- ==========================================
-- POOP_DAYS IS A PLAYER SETTING. It lives in making-fuel-tuning's T,
-- where the Making Fuel page of the RM HUD writes each fort's choice
-- over the shipped default, and it is read once per poll, so a change
-- lands on the next one. MAX_DUNG was one too, the Wet Dung Cap, until
-- NO CAP. The reasoning above is for the defaults. POLL_DAYS stays
-- here: it is not a setting.
local POLL_DAYS = 3

-- Guarded like the log composer. Without the tuning file there is no
-- interval, and the poll says so and drops nothing rather than guess
-- one.
local tuning = nil
pcall(function() tuning = reqscript('making-fuel-tuning') end)
local function poop_days()
    return tuning and tuning.T and tuning.T.POOP_DAYS
end
local settings_missing_said = false


-- ==========================================
-- WHAT A DUNG PILE IS
-- ==========================================
-- A TOOL, made of the injected dung material.
--
-- The three item types this went through, and why it landed
-- here:
--
--   POWDER  spawns loose but cannot be HAULED loose. DF moves
--           powder into a bag, there is no bag step for
--           something lying in a field, and it sits where it
--           lands forever.
--
--   BLOCKS  hauls correctly and reads as a bare material name,
--           which is what powder was giving. But a block draws
--           whatever the material's stone graphics say and has
--           no itemdef of its own, so there is nowhere to hang
--           a sprite.
--
--   TOOL    has its own itemdef, so it can carry its own
--           sprite through the donor system in
--           refinish-tool-graphics.lua. NO_DEFAULT_JOB on that
--           itemdef keeps it out of the craftsdwarf's make-tool
--           menu, which otherwise would let a player mould dung
--           piles out of any material in the fort.
--
-- Tools are not dimension bearing, exactly as blocks were not.
-- Since 2026-10-05 a dung item is a PILE: a stack of dung, as many
-- as the animal dropped (A PILE BY THE ANIMAL). A reagent slot draws
-- exactly its quantity from stacks (RM_Stacked_Tools.md), so eight
-- dung to one charcoal is still a plain quantity of 8, counted in
-- dung, and a fuel slot takes piles whole and hands back what is
-- over (making-fuel-access.lua, THE HAND-BACK).
--
-- Both halves are injected by the module, so neither exists
-- until Making Fuel has loaded.
-- ==========================================
local MAT_DUNG  = 'INORGANIC:MAKING_FUEL_DUNG'
-- The tool is the pile form, MAKING_FUEL_PILE since 2026-10-06: manure,
-- compost and shoddy are piles too, so its id names the form rather than
-- the dung. It used to be MAKING_FUEL_DUNG, the same word as the material
-- above: a different thing.
local TOOL_DUNG = 'MAKING_FUEL_PILE'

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
-- SUBJECT is the correlation slot: POLL and DROP for the poll (and
-- CAP, until NO CAP), CREATE for a single dung item, START and STOP.
-- The prints in census() answer a command typed at the console.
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
-- MATERIAL AND ITEMDEF LOOKUP
-- ==========================================
-- Both resolved fresh on every poll rather than cached.
--
-- Not because indices move at runtime; RM injects in a sorted,
-- deterministic order, so they do not. It is that two lookups a
-- poll cost nothing, and it means the script keeps working if
-- anything is ever inserted ahead of DUNG in the module JSON
-- between versions. That second point is worth more now than it
-- was: adding one tool key re-sorts every tool that follows it
-- alphabetically, so DUNG's subtype is not a fixed number
-- across versions of the module.
-- ==========================================
local function find_mat()
    return dfhack.matinfo.find(MAT_DUNG)
end

local function find_tool()
    local defs = df.global.world.raws.itemdefs.tools
    for i, td in ipairs(defs) do
        local ok, id = pcall(function() return td.id end)
        if ok and id == TOOL_DUNG then
            -- The struct's own subtype field is what DF reads, so
            -- prefer it. It is the same number as the array
            -- position while injection is healthy; if the two ever
            -- disagree, the struct is the one that matters.
            local ok2, sub = pcall(function() return td.subtype end)
            if ok2 and type(sub) == 'number' and sub >= 0 then
                return sub
            end
            return i
        end
    end
    return nil
end


-- ==========================================
-- WHO POOPS
-- ==========================================
-- Tame adult grazers that are alive and on the map.
--
-- isGrazer is the right test rather than a hand written species
-- list: it reads the GRAZER token, so it picks up modded animals
-- and anything anyone adds without this file knowing about
-- them.
--
-- Babies are excluded because they are still nursing, and caged
-- animals because dung inside a cage cannot be hauled out.
-- ==========================================
local function is_pooper(unit)
    if not unit then return false end
    if not dfhack.units.isActive(unit) then return false end
    if not dfhack.units.isAlive(unit) then return false end
    if not dfhack.units.isTame(unit) then return false end
    if not dfhack.units.isAdult(unit) then return false end
    if not dfhack.units.isGrazer(unit) then return false end
    if unit.flags1.caged then return false end
    -- A unit being hauled or in a cage has no meaningful floor
    -- position to drop onto.
    if unit.pos.x < 0 then return false end
    return true
end


-- ==========================================
-- A PILE BY THE ANIMAL
-- ==========================================
-- What an animal drops scales with what it eats, and that scales with
-- its body mass to the three quarter power, the allometric rule for
-- intake and metabolism. A sheep or a goat (50000 cm3 in vanilla's
-- raws) drops one dung a pile, as every grazer did before 2026-10-05.
-- Anything else drops (size / 50000) ^ 0.75 of that: alpaca 1.3,
-- reindeer 2.1, llama 2.6, donkey 3.8, horse 5.6, cow 6.5, yak 7.2,
-- water buffalo 9.5, elephant 31.6. The fraction is a chance at one
-- more, so a cow's piles average 6.45 and nothing is rounded away. An
-- animal smaller than a sheep makes a whole pile only that often: a
-- rabbit (500) fills one on 3 rolls in 100, and its other rolls drop
-- nothing.
--
-- Read off the animal's own body, so a modded grazer is sized with no
-- list. size_info.size_cur is in TENTHS of the raws' cm3 (DFHack's
-- unit viewer: "internal measure is cubic centimeters divided by 10"),
-- so it is multiplied by 10 before it meets the raws' 50000. Read
-- without that, on 2026-10-05, every animal came out a tenth its size:
-- water buffalo piles of 1 and 2, sheep piling on 18 rolls in 100. A
-- unit whose size cannot be read drops a sheep's pile. One pile is one
-- item: the cap counted piles (until NO CAP), the fuel counts dung.
-- ==========================================
local PILE_REF = 50000   -- a sheep's body, cm3: one dung a pile

-- What one animal's pile holds now, by its size: 0 when a small
-- animal's roll misses.
local function pile_units(unit)
    local size = nil
    pcall(function() size = unit.body.size_info.size_cur * 10 end)
    if not (type(size) == 'number' and size > 0) then return 1 end
    local u = (size / PILE_REF) ^ 0.75
    local n = math.floor(u)
    if math.random() < (u - n) then n = n + 1 end
    return n
end

-- ==========================================
-- COUNTING WHAT IS ALREADY OUT THERE
-- ==========================================
-- Walks the tool items once and counts the wet dung, for census().
-- It was for the cap, on every poll, until NO CAP: the poll walks no
-- items now.
--
-- world.items.other.TOOL is a prebuilt index of just that item
-- type, far cheaper than walking every item in the fort. It is
-- read inside pcall because it is an optional index and falling
-- back to the full list is correct, only slower.
--
-- Three tests, cheapest first. Type and material are plain field
-- reads; the subtype goes through the accessor inside a pcall
-- because item_toolst.subtype may be stored as a pointer rather
-- than a number, so it is the expensive one and runs last.
-- refinish-ledger-tool.lua carries the full three way version of
-- that read if this one ever proves not enough.
-- ==========================================
local function count_dung(mat, subtype)
    local list
    local ok = pcall(function()
        list = df.global.world.items.other.TOOL
    end)
    if not ok or not list then list = df.global.world.items.all end

    local total = 0
    for _, item in ipairs(list) do
        if item:getType() == df.item_type.TOOL
           and item.mat_type == mat.type
           and item.mat_index == mat.index then
            local ok2, sub = pcall(function() return item:getSubtype() end)
            if ok2 and sub == subtype then
                total = total + 1
            end
        end
    end
    return total
end


-- ==========================================
-- POOP PASS
-- ==========================================
-- createItem returns a LIST of items, not one item, because the
-- underlying call can produce several. Indexing [1] without
-- checking would throw on failure rather than logging it.
--
-- The item is created against the unit, which drops it at the
-- unit's feet. moveToGround is called anyway as a safety net: if
-- the item ever lands in the animal's inventory instead of on
-- the floor it would be unreachable forever.
--
-- UNPROVEN, and the one thing here worth watching on the first
-- run: createItem has not been used with an injected tool
-- subtype in this module. making-fuel-branch-spawner.lua takes
-- the other road, modtools/create-item with -i TOOL:CODE, which
-- IS proven against an injected tool. If the log fills with
-- create failures, that is the swap to make.
-- ==========================================
local function drop_dung(unit, mat, subtype, n)
    local ok, made = pcall(function()
        return dfhack.items.createItem(unit, df.item_type.TOOL,
            subtype, mat.type, mat.index)
    end)

    if not ok or type(made) ~= 'table' or not made[1] then
        log('WARNING', 'create failed at unit ' .. tostring(unit.id)
            .. ': ' .. tostring(made), 'CREATE')
        return false
    end

    local item = made[1]

    -- No dimension write: tools have no dimension. The pile is its
    -- stack, n dung (A PILE BY THE ANIMAL).
    pcall(function() item.stack_size = n end)

    pcall(function()
        dfhack.items.moveToGround(item,
            { x = unit.pos.x, y = unit.pos.y, z = unit.pos.z })
    end)
    return true
end

local function poop_pass(mat, subtype, poop)
    -- Chance per animal per POLL. Scaled by how far apart the
    -- polls are, so changing POLL_DAYS retunes the frequency of
    -- the check without changing how often an animal poops.
    local chance = POLL_DAYS / poop
    if chance > 1 then chance = 1 end
    local dropped, units = 0, 0

    -- Every grazer rolls: there is no cap to stop the pass part way
    -- (NO CAP, in TUNING).
    for _, unit in ipairs(df.global.world.units.active) do
        if is_pooper(unit) and math.random() < chance then
            -- The pile, by the animal: none when a small animal misses.
            local n = pile_units(unit)
            if n > 0 and drop_dung(unit, mat, subtype, n) then
                dropped = dropped + 1
                units = units + n
            end
        end
    end

    -- Piles and dung, for the log.
    return dropped, units
end


-- ==========================================
-- THE POLL, EVERY THREE DAYS
-- ==========================================
local function poll()
    if not dfhack.isMapLoaded() then return end
    -- Gated on RM being live because the dung material and the
    -- dung itemdef only exist while injected. Spawning against a
    -- washed material would produce a default rock rather than
    -- dung, and against a missing itemdef a cauldron.
    if not _G.refinish_active then return end

    local ok, err = pcall(function()
        -- The material is looked up on the FIRST POLL, not here.
        -- start() runs at the token call, before the engine injects
        -- anything, so INORGANIC:MAKING_FUEL_DUNG genuinely does not
        -- exist yet and this reported a fault for a module that was
        -- about to be perfectly fine. Every runtime path already
        -- resolves it after injection, which is why dung has kept
        -- working the whole time this line has been complaining.
        --
        -- It defers, as its line says, since 2026-10-28. Until then the
        -- poll went on without the material, and the cap's count
        -- (count_dung) failed reading its fields.
        local mat = find_mat()
        if not mat then
            log('DETAIL', 'material not resolved yet, deferring to first poll.', 'POLL')
            return
        end

        -- Same story as the material above: tools inject with the
        -- rest of the module, after this runs, so the itemdef is not
        -- there yet either. The poll resolves both.
        local subtype = find_tool()
        if not subtype then
            log('DETAIL', 'itemdef not resolved yet, deferring to first poll.', 'POLL')
            return
        end

        -- Read once per poll, so a change on the settings page lands
        -- whole on the next one.
        local poop = poop_days()
        if not poop then
            if not settings_missing_said then
                settings_missing_said = true
                -- ERROR: no dung drops until this is fixed.
                log('ERROR', 'no POOP_DAYS in making-fuel-tuning, so no dung'
                    .. ' drops. Check that the tuning file loads.', 'POLL')
            end
            return
        end

        local dropped, units = poop_pass(mat, subtype, poop)

        if dropped > 0 then
            -- DETAIL, not YIELD: an ambient tally on every poll, about every 36
            -- real seconds, rather than a job the player ordered. At Normal it
            -- would drown everything else. It also gave the piles on the map,
            -- from the cap's count, until NO CAP; air drying's DUNG line gives
            -- every state of dung on the map each poll now. Until 2026-10-29
            -- this read "N pooped, M dung in all", which looked like the map's
            -- total; it was only this poll's drop.
            log('DETAIL', string.format('%d pile(s) dropped this poll, %d dung between'
                .. " them; air drying's DUNG line counts the map's dung.", dropped, units),
                'DROP')
        end
    end)

    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end


-- ==========================================
-- DEBUG READOUT
-- ==========================================
--   :lua reqscript('making-fuel-pooper').census()
-- ==========================================
function census()
    if not dfhack.isMapLoaded() then
        print('Pooper: no map loaded.')
        return
    end

    local mat = find_mat()
    if not mat then
        print('Pooper: dung material not injected.')
        return
    end

    local subtype = find_tool()
    if not subtype then
        print('Pooper: dung itemdef not injected.')
        return
    end

    local total = count_dung(mat, subtype)
    local poop = poop_days()
    if not poop then
        print('Pooper: no POOP_DAYS in making-fuel-tuning.')
        return
    end

    -- Each grazer's pile on average, (size / PILE_REF) ^ 0.75, so the
    -- day's dung is counted in dung, not piles.
    local grazers, per_pile = 0, 0
    for _, unit in ipairs(df.global.world.units.active) do
        if is_pooper(unit) then
            grazers = grazers + 1
            local size = nil
            pcall(function() size = unit.body.size_info.size_cur * 10 end)
            per_pile = per_pile + ((type(size) == 'number' and size > 0)
                and (size / PILE_REF) ^ 0.75 or 1)
        end
    end

    print(string.format('Pooper: %d eligible grazer(s)', grazers))
    print(string.format('  dung itemdef at subtype %d', subtype))
    -- No cap to print since NO CAP; where the piles lie, and what dried,
    -- froze and was lost, is air drying's readout.
    print(string.format('  %d wet dung pile(s) on map, no cap; air drying dries or'
        .. ' rots them (making-fuel-air-dry, dung_census)', total))
    print(string.format('  ~%.2f dung/day, ~%.1f days per charcoal',
        per_pile / poop,
        per_pile > 0 and (8 * poop / per_pile) or 0))
end

-- ==========================================
-- LIFECYCLE
-- ==========================================
-- One poll per POLL_DAYS in game days. Nothing here needs to be
-- responsive, and at three days the item walk lands about once every
-- 36 real seconds at 100 FPS. Since NO CAP the poll walks the active
-- units alone; the cap's count walked every tool item as well.
-- ==========================================
function start()
    repeatUtil.scheduleEvery(REPEAT_KEY, POLL_DAYS, 'days', poll)
    log('DETAIL', 'active. watching pastures.', 'START')
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    log('DETAIL', 'terminated.', 'STOP')
end

return _ENV