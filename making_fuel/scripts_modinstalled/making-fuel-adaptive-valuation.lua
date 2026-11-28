--@ module = true
-- making-fuel-adaptive-valuation.lua
-- ==========================================
-- MAKING FUEL: ADAPTIVE VALUATION
-- ==========================================
-- What things are worth to Making Fuel's adaptive reactions, and how a
-- banked total is written back as products. This is the module half of
-- the adaptive reaction engine: the engine (still in making-fuel-ghost
-- for now, moving to RM core in the next steps of the split) decides
-- WHEN and WHERE; this file decides HOW MUCH and IN WHAT.
--
-- Moved out of making-fuel-ghost.lua unchanged, section for section:
--   MATERIAL CLASSIFIER, CREATURE SIZE, ITEM VALUE, ITEM SPLIT COUNT,
--   CURRENCIES, THE TWO LADDERS, PRODUCT PROFILES, SLOT WRITERS, STREAMS,
--   and BANK SCOPE from THE BANK, which bank_key reads.
-- The only change is that each file level name is exported (no local),
-- because the ghost and the hijacker read them from here.
--
-- THE BOUNDARY, as the ghost uses it: the profiles by name, dial,
-- bank_key, bare, each_key, each_name, item_value, item_kindling, the
-- three slot writers, streams (each profile's stream policy, moved here
-- in step 2 so the engine names no currency or ladder), config_for
-- (what each adaptive reaction is, step 3), and value_of, tars_in and
-- fluids_of (what a held item is worth, the tars a pitch job carries,
-- and the retort's liquid yield, step 4), and write (which slot writer
-- turns a banked total into products, step 5), and traits,
-- DEFAULT_PROFILE and start_banner (step 6). With those the engine
-- names nothing of this module's: everything it needs, it asks for.
-- Step 7 added REACTION_PREFIX, CURRENCY_MATERIAL_PREFIX, bank, setting
-- and is_fuel_slot, so the engine no longer reads the tuning at all.
-- The next
-- steps turn the rest into a declared interface the engine asks a
-- module for, so the engine can live in RM and any module can bring
-- its own valuation.
-- ==========================================

-- reqscript returns a script's ENVIRONMENT, meaning its table of GLOBAL
-- functions and variables. It ignores any return value and cannot see
-- file locals, which is why making-fuel-tuning declares everything
-- global, and why this file exports its own names: the engine reads
-- them through the environment reqscript hands over. Do not "tidy"
-- either file by adding local.
--
-- Every number the valuation uses lives in making-fuel-tuning.lua; there
-- are no yield constants here. Run making-fuel-curve after changing any
-- of them to see the whole curve and the invariant checks.
local tuning = reqscript('making-fuel-tuning')
local T = tuning.T

-- The creature curve: passed by every path here that measured a creature
-- (adult_size), so it keeps the square root its range needs (SIZE CURVE,
-- making-fuel-tuning.lua). Every other item burns linear.
local CREATURE = { creature = true }

-- ==========================================
-- LOG FUNNEL
-- ==========================================
-- The ghost's own funnel, copied: this file logs under its own subsystem.
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'VALUATION'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)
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

local seen = {}
local function log_once(key, typ, msg, subject)
    if seen[key] then return end
    seen[key] = true
    log(typ, msg, subject)
end

-- ---- BANK SCOPE ----
-- Which jobs share a running balance.
--
--   'PROFILE'   one bank per CURRENCY: charcoal, ash and kindling.
--               Shared by every job that pays that thing, whether
--               as its primary or its secondary, ghost or hijacker.
--               A barrel's remainder can finish what a corpse
--               started, which is right because they produce the
--               same charcoal, and the ash a char job leaves behind
--               tops up what a MakeAsh job fell short by.
--
--   'REACTION'  a separate bank per reaction and currency. Tidier in
--               the log and strands value badly: 73 charcoal
--               reactions holding up to a quarter each and 49
--               kindling reactions holding up to a whole each is
--               roughly 67 units that can sit unpaid forever unless
--               every reaction is fed on its own until it crosses
--               its own threshold. This was the original behaviour
--               and it is why switching from corpses to furniture
--               looked like the bank had been lost: CHAR_FURNITURE
--               had simply never had one.
BANK_SCOPE = 'PROFILE'

-- ==========================================
-- MATERIAL CLASSIFIER
-- ==========================================
-- Returns class, why, layer. Verified against 279 distinct materials
-- in a live fort with zero UNKNOWN. Every flag name below was
-- confirmed PRESENT by making-fuel-mat-probe before this was written.
--
-- FOUR LAYERS, in order. First match wins.
--
--   GATE  No ignite point means it does not burn, and nothing else
--         about the material matters. 140 of 279 materials in a
--         typical fort land here.
--
--   L1    Flags. spec_heat 4181 is water's specific heat capacity and
--         DF uses it to mark wet tissue, which is heavy from water
--         rather than carbon, so density badly over-reads it.
--
--   L1.5  The mod's own materials, matched on the TOKEN. Char, dung,
--         straw and mash are organic in every sense that matters, but
--         DF files them as INORGANIC because an injected material is
--         attached to no creature or plant and has nowhere else to go.
--         Left to layer 3 they would read as mineral fuel and
--         CHAR_DUNG would take a coal multiplier.
--
--   L2    The material's id string. The only handle on tissues DF
--         gives no flag for: parchment is dried skin and behaves like
--         leather, and demon hair carries no YARN bit because it
--         cannot be sheared.
--
--   L3    matinfo.mode. Cannot fail, which is the point of having it.
--         Every material is plant, creature, inorganic or builtin.
--
--         MINERAL IS NO LONGER A BLANKET FAULT SIGNAL. It was, while
--         no reaction in the module accepted a mineral at all, and
--         the note here said so. Coal changed that: lignite and
--         bituminous are now RANKED at L2, are legitimate adaptive
--         feedstock, and never reach this layer. What still lands
--         here is unranked mineral, which includes vanilla charcoal
--         and the diamonds, the latter carrying ignite 11440 because
--         diamond is carbon and oxidises rather than melting.
--
--         So MINERAL in a live yield log still wants looking at, but
--         the question is now "which mineral, and should it have a
--         rank" rather than "which reagent is missing a gate".
-- ==========================================
MOD_MAT = {
    MAKING_FUEL_CHAR  = 'CHARRED',
    MAKING_FUEL_DUNG  = 'PLANT',
    MAKING_FUEL_STRAW = 'PLANT',
    MAKING_FUEL_MASH  = 'PLANT',

    -- Round B's dried peat. The match below is a substring find on
    -- the token, so each entry above already covers its own _DRIED
    -- form (MAKING_FUEL_DUNG matches MAKING_FUEL_DUNG_DRIED). Dried
    -- peat needs its own line because no PEAT entry exists to cover
    -- it, and its CHAR and ASH retargets are adaptive: without this
    -- it lands on L3 as MINERAL, the bug signal.
    MAKING_FUEL_PEAT_DRIED = 'PEAT',

    -- ---- VANILLA COAL, AND WHY IT IS HERE AND NOT IN BY_ID ----
    -- MEASURED, job 13: a bituminous boulder classified
    -- "MINERAL [item:L3 mode inorganic]" with COAL_BITUMINOUS sitting
    -- in BY_ID. So an inorganic's m.id is NOT its token. The token
    -- lives on the inorganic_raw; the material struct's id is
    -- something else, and every BY_ID key that has ever worked is a
    -- plant or creature TISSUE name.
    --
    -- Wet peat is the precedent and the comment above already said
    -- so: it fell to L3 as MINERAL until it was matched on the token
    -- here. Coal takes the same route.
    --
    -- Substring, so nothing else may contain these. Nothing does:
    -- checked against every material token the module and vanilla
    -- produce, and neither string appears inside another.
    LIGNITE         = 'COAL_LIGNITE',
    COAL_BITUMINOUS = 'COAL_BITUMINOUS',

    -- Wet peat is a vanilla inorganic, so no MAKING_FUEL token ever
    -- matched it and it fell to L3 as MINERAL, which values liquids
    -- at nothing. The substring match makes this line cover the
    -- dried token too, harmlessly: both land on PEAT.
    PEAT = 'PEAT',
    -- Jet is a type of lignite, the lowest rank of coal, at around 75
    -- percent carbon; lignite's own carbon on the same dry, ash free
    -- footing runs 74 to 79. So it cokes and distils as lignite: the
    -- rank figures COAL_CARBON uses are the fixed carbon a coal holds
    -- as found, not its elemental carbon. Checked: no other material
    -- token vanilla or the module produces contains JET; its only
    -- other raws hits are creature interactions (SPRAY_FIRE_JET,
    -- FIREJET), which are not materials. Vanilla gives jet no ignite
    -- point, so this row is read before the gate (classify, L0).
    JET = 'COAL_LIGNITE',
}

-- Vanilla materials the mod has tagged with its own reaction class
-- vocabulary. Read by L2.5. Keep this to tags the mod actually
-- declares in its raws: a tag DF ships with would silently
-- reclassify materials this module never meant to touch.
BY_REACTION_CLASS = {
    PEAT = 'PEAT',

    -- ---- COAL RANK, THE OPT IN ROUTE ----
    -- DF records no rank. Lignite and bituminous are byte identical
    -- in their raws but for the name, the colour and 1250 against
    -- 1346 of density, which is a 7.7 percent spread carrying an 80
    -- percent difference in vanilla's own coke yields. So rank is
    -- declared, and these are the classes another mod's coal can
    -- carry to join the ladder without this file learning its id.
    --
    -- Neither is a tag DF ships, so neither can reclassify something
    -- the module never meant to touch, which is the standing rule
    -- for this table.
    COAL_LIGNITE    = 'COAL_LIGNITE',
    COAL_BITUMINOUS = 'COAL_BITUMINOUS',

    -- Oil shale is a module inorganic carrying its own tag, seeded in
    -- shale, mudstone and siltstone. Without this line it falls to
    -- MINERAL at 0.000 fluid, which is the dead reaction peat used to
    -- be: vessels haul, nothing bottles.
    SHALE_OIL       = 'SHALE_OIL',
    COAL_ANTHRACITE = 'COAL_ANTHRACITE',

    -- The module's own anthracite. Its raw carries its identity class,
    -- ANTHRACITE, its unprefixed id, per Supply Chain Classes 0.4, the
    -- way PEAT and SHALE_OIL do. COAL_ANTHRACITE above stays as the
    -- opt in route for another mod's anthracite. Without this line
    -- ours matched neither row and no MOD_MAT substring covers it, so
    -- it fell through to L3 as MINERAL.
    ANTHRACITE      = 'COAL_ANTHRACITE',
}

BY_ID = {
    PARCHMENT = 'LEATHER', SKIN      = 'LEATHER',
    HAIR      = 'HAIR',    SCALE     = 'HAIR',
    NAIL      = 'BONE',    CHITIN    = 'BONE',  CARTILAGE = 'BONE',
    SEED      = 'PLANT',   LEAF      = 'PLANT', FRUIT     = 'PLANT',
    MILL      = 'PLANT',   DRINK     = 'PLANT', STRUCTURAL = 'PLANT',
    FAT       = 'FAT',     TALLOW    = 'FAT',   SOAP      = 'FAT',
    WOOD      = 'WOOD',
    -- The fuel wood twin, a tree's wood on a material of its own that
    -- kindling and tinder hop onto (making-fuel-tinder-mat.lua), and its
    -- older id. Copied without the flag arrays, it carries WOOD only
    -- while RM's stockpile windows lend it, with an item of it lying
    -- loose. So L1 read it as wood with a window open and it fell to L3
    -- as plant matter with the window shut: the same cedar kindling [5]
    -- priced 0.493 one run and 0.148 the next (2026-10-05). It is wood,
    -- window or no window.
    MAKING_FUEL_FUELWOOD = 'WOOD', MAKING_FUEL_TINDER = 'WOOD',
}

-- GLOBAL, not local, and the only function in this file that is.
-- The hijacker prices vanilla's smelter coke off the same curve,
-- which means it needs the same rank split between lignite and
-- bituminous. That split is everything below plus MOD_MAT and
-- BY_REACTION_CLASS above, and a second copy of it in the hijacker
-- would drift the first time either is tuned.
--
-- reqscript hands back a script's ENVIRONMENT. A local is not in
-- it and a global is, so this one word is the whole export.
function classify(mi)
    if not mi or not mi.material then return 'WOOD', 'no matinfo', 0 end
    local m = mi.material

    local ig, sp = nil, 0
    pcall(function() ig = m.heat.ignite_point end)
    pcall(function() sp = m.heat.spec_heat or 0 end)

    -- ---- L0: A DECLARED COAL, BEFORE THE GATE ----
    -- Vanilla gives jet no ignite point, though jet is a lignite and
    -- burns like coal, so the gate below called it INERT and the engine
    -- suspended every job that held it (in play, 2026-09-29: "INERT
    -- REFUSED: job 1124 holds jet, which does not burn"). A coal this
    -- file names in MOD_MAT is a coal whatever its raws say about
    -- burning, so the COAL_ rows are matched first, on the same token
    -- test L1.5 uses. Only those rows: everything else still has to
    -- burn to be priced.
    local coal_tok = ''
    pcall(function() coal_tok = tostring(mi:getToken()):upper() end)
    for name, cls in pairs(MOD_MAT) do
        if cls:sub(1, 5) == 'COAL_' and coal_tok:find(name, 1, true) then
            return cls, 'coal ' .. name, 1
        end
    end

    -- ---- GATE ----
    if not ig or ig <= 0 or ig >= 60000 then
        return 'INERT', 'no ignite point', 0
    end

    local function bit(n)
        local v = false
        pcall(function() v = m.flags[n] end)
        return v == true
    end

    -- ---- L0.9: FAT, BEFORE WET TISSUE CAN SWALLOW IT ----
    -- FAT_TEMPLATE and TALLOW_TEMPLATE both carry SPEC_HEAT 4181,
    -- which is the identical value MUSCLE_TEMPLATE carries, because
    -- DF uses water's specific heat to mark anything mostly water and
    -- fat qualifies. Checked in material_template_default.txt, lines
    -- 219 and 1902 against muscle's 270.
    --
    -- So the wet tissue test immediately below has been swallowing
    -- every fat since it was written, and BY_ID's FAT, TALLOW and
    -- SOAP rows have never once been reached. They were dead code.
    --
    -- Measured in play: water buffalo fat classified FLESH, which
    -- splits OIL_BONE three quarters and AMMONIA one quarter, while
    -- RETORT_GLOB declares a single vessel. So the ammonia had
    -- nowhere to go and the reaction named "render tallow oil"
    -- produced no tallow at all.
    --
    -- Read from BY_ID rather than repeating the list, so there stays
    -- one place that decides what counts as a fat.
    --
    -- Deliberately NOT fixed by loosening the 4000 threshold: 4181 is
    -- genuinely right for fat, it just is not the whole story about
    -- it. Only the ordering was wrong.
    local early_id = ''
    pcall(function() early_id = tostring(m.id):upper() end)
    if BY_ID[early_id] == 'FAT' then
        return 'FAT', 'id ' .. early_id, 1
    end

    -- ---- L1: FLAGS ----
    if sp >= 4000                      then return 'FLESH',   'wet tissue', 1 end
    if bit('BONE') or bit('TOOTH')
       or bit('HORN') or bit('HOOF')
       or bit('SHELL') or bit('PEARL') then return 'BONE',    'skeletal', 1 end
    if bit('LEATHER')                  then return 'LEATHER', 'leather', 1 end
    if bit('SILK') or bit('YARN')
       or bit('FEATHER')               then return 'HAIR',    'fibre', 1 end
    if bit('WOOD')                     then return 'WOOD',    'wood', 1 end
    if bit('THREAD_PLANT')
       or bit('STRUCTURAL_PLANT_MAT')  then return 'PLANT',   'plant', 1 end

    -- ---- L1.5: THE MOD'S OWN MATERIALS ----
    -- Matched on getToken rather than m.id, because getToken is proven
    -- to work on every material type here while m.id on an injected
    -- inorganic is not something this file has verified.
    local tok = ''
    pcall(function() tok = tostring(mi:getToken()):upper() end)
    for name, cls in pairs(MOD_MAT) do
        if tok:find(name, 1, true) then return cls, 'mod ' .. name, 1 end
    end

    -- ---- L2: MATERIAL ID ----
    local id = ''
    pcall(function() id = tostring(m.id):upper() end)
    if BY_ID[id] then return BY_ID[id], 'id ' .. id, 2 end

    -- ---- L2.5: THE MOD'S REACTION CLASS VOCABULARY ----
    -- The last chance before the fallback, and specifically for
    -- VANILLA materials the mod has tagged. Peat carries
    -- REACTION_CLASS:PEAT in inorganic_making_fuel.txt, so the tag
    -- that already tiers it for reagents also classifies it here,
    -- and nothing has to substring match a token.
    --
    -- material.reaction_class is a vector of strings on the
    -- material struct, confirmed against df.material.xml. Exact
    -- match, not find, so a class named PEATLAND could never
    -- collide with peat.
    --
    -- Anything tagged here stays OUT of L3, which is the point:
    -- L3 landing on MINERAL remains a bug signal meaning a reagent
    -- is missing a gate, exactly as its comment says.
    local rc_hit = nil
    pcall(function()
        for _, rc in ipairs(m.reaction_class) do
            -- .value, not tostring(). These are string POINTERS and
            -- tostring gives an address, so this layer matched
            -- nothing and peat fell through to MINERAL unnoticed.
            local name = nil
            pcall(function() name = tostring(rc.value):upper() end)
            name = name or ''
            if BY_REACTION_CLASS[name] then
                rc_hit = { BY_REACTION_CLASS[name], name }
                return
            end
        end
    end)
    if rc_hit then
        return rc_hit[1], 'class ' .. rc_hit[2], 2.5
    end

    -- ---- L3: MODE ----
    local mode_s = tostring(mi.mode)
    if mode_s == 'plant'    then return 'PLANT', 'mode plant', 3 end
    if mode_s == 'creature' then return 'FLESH', 'mode creature', 3 end
    return 'MINERAL', 'mode ' .. mode_s, 3
end

-- ==========================================
-- CREATURE SIZE
-- ==========================================
-- adult_size off the caste, NOT size_info.size_cur.
--
-- size_cur is per individual and only meaningful on creatures that
-- lived: a river otter reads 816 against adult 1000. Anything SPAWNED
-- reads a flat 7000 regardless of species, so a demon rat leg and a
-- dragon leg came out within a factor of two of each other.
--
-- The cost is that a runt and a giant of one species char identically,
-- which is a rounding error next to a dragon charring like a rat.
-- ==========================================
function adult_size(item)
    local s = nil
    pcall(function()
        s = df.global.world.raws.creatures.all[item.race]
              .caste[item.caste].misc.adult_size
    end)
    return s
end

-- ==========================================
-- ITEM VALUE
-- ==========================================
-- Charcoal value of one item, dispatched on the ITEM rather than the
-- reaction, because the greedy reactions take several item types in a
-- single job and only the item knows which path applies.
--
-- Returns value, size, class, density, path. Returns nil for anything
-- with no readable size; the caller skips those rather than counting
-- them as zero.
-- ==========================================
-- ---- IS THIS A BULK FUEL UNIT ----
-- FUEL IS WORK (making-fuel-tuning.lua, THE FUEL UNIT): every unit of
-- bulk fuel does a quarter of a smelting job, so it is credited at
-- T.FUEL_UNIT_WORK, flat, never by its size. A unit is anything whose
-- material carries the bulk fuel class (dried dung, mash, straw and
-- peat, and the fuel wood twin kindling and tinder wear), a fresh form
-- that dries one for one into one (T.BULK_FUEL_FRESH), or a kindling or
-- tinder still on its real wood in the frame before the twin hop.
--
-- Until 2026-10-06 a unit was priced by its volume like any item, so a
-- dense wood's kindling charred into more than it burns for (almond
-- 0.33 of a charcoal against the slot's 0.25), a dried peat boulder into
-- 0.45, and a dried dung pile into 0.003: the same unit of work at a
-- hundred different prices.
local BULK_FORMS = { MAKING_FUEL_KINDLING = true, MAKING_FUEL_TINDER = true }

local function is_bulk_fuel(item, mi, mat_token)
    if mat_token and (T.BULK_FUEL_FRESH or {})[mat_token] then return true end
    local yes = false
    pcall(function()
        if item:getType() == df.item_type.TOOL then
            local def = dfhack.items.getSubtypeDef(item:getType(), item:getSubtype())
            if def and BULK_FORMS[def.id] then yes = true end
        end
    end)
    if yes then return true end
    local cls = T.FUEL_BULK_CLASS
    pcall(function()
        for _, rc in ipairs(mi.material.reaction_class) do
            -- .value: these are string POINTERS (see classify).
            local name = nil
            pcall(function() name = tostring(rc.value) end)
            if name == cls then yes = true; return end
        end
    end)
    return yes
end

function item_value(item)
    if not item then return nil end

    local mi = nil
    pcall(function() mi = dfhack.matinfo.decode(item) end)
    local class, why, layer = classify(mi)

    local density = nil
    pcall(function() density = mi.material.solid_density end)

    -- The material token, for the moisture factor. Resolved the same
    -- way classify does it at L1.5, on getToken rather than m.id,
    -- because getToken is proven on every material type here.
    --
    -- Read a second time rather than threaded out of classify, so the
    -- classifier's signature stays the three values every caller
    -- already expects. It is one pcall on an mi already in hand.
    local mat_token = nil
    pcall(function() mat_token = tostring(mi:getToken()):upper() end)

    local itype = -1
    pcall(function() itype = tonumber(item:getType()) end)

    -- ---- WHOLE CORPSE ----
    -- getVolume lies: 350 for a rabbit and for a sperm whale.
    if itype == df.item_type.CORPSE then
        local size = adult_size(item)
        if not size or size <= 0 then return nil end
        -- No density on the flesh path. A corpse's material is
        -- whichever tissue dominates, so the same dwarf reads BONE on
        -- one corpse and SKIN on another, at 500 and 1000, and density
        -- would make identical creatures differ by 2x on nothing.
        return tuning.yield(size, 'FLESH', nil, CREATURE), size, 'FLESH', nil, 'corpse'
    end

    -- ---- CORPSE PIECE ----
    -- adult_size is the whole creature, so an arm would read as a
    -- whole dwarf. body_part_status marks every part the piece does
    -- NOT have as missing, so what is left is the piece.
    --
    -- ADDITIVITY. The whole creature is compressed FIRST and the
    -- fraction applied after, so a creature's parts sum to exactly the
    -- creature. Raising each piece to the exponent separately, which
    -- is what this used to do, made a river otter toe at relsize
    -- 3/9687 worth 0.0072 against the whole otter's 0.408, when its
    -- share is 0.00013. That is 57x, and it made butchering strictly
    -- better than charring the body.
    if itype == df.item_type.CORPSEPIECE then
        local total, present = 0, 0
        pcall(function()
            local rs     = item.body.body_part_relsize
            local status = item.body.components.body_part_status
            for k = 0, #rs - 1 do
                total = total + rs[k]
                local gone = true
                pcall(function() gone = status[k].missing end)
                if not gone then present = present + rs[k] end
            end
        end)
        local size = adult_size(item)
        if not size or size <= 0 or total <= 0 or present <= 0 then
            return nil
        end
        local frac  = present / total

        -- ---- A SKIN STACK IS ITS SHARE OF THE HIDE ----
        -- making-fuel-hide-watcher.lua splits one butchered hide into
        -- skins (a giant sperm whale's into 252, in stacks of ten) and
        -- writes each stack's count in material_amount.Leather. Every
        -- stack still carries the whole creature's body, so each one
        -- priced as the WHOLE hide: one rotten whale skin composted into
        -- 8417 heaps (bug run 2026-10-06). A stack is its count over the
        -- hide's skins (tuning.skins_for, the watcher's own curve), so a
        -- hide's stacks sum to the hide. A count of 0 is DF's own unsplit
        -- hide, which is all of it.
        if mat_token and mat_token:find(':SKIN$') then
            local count = 0
            pcall(function() count = tonumber(item.material_amount.Leather) or 0 end)
            if count > 0 then
                local skins = tuning.skins_for(size)
                frac = frac * math.min(count, skins) / skins
            end
        end

        -- ---- BUTCHERED OR NOT, R9 ----
        -- The whole corpse branch above hardcodes FLESH for a reason
        -- written there: a corpse's material is whichever tissue
        -- dominates, so the same dwarf reads BONE on one and SKIN on
        -- another. This branch inherited the hardcode without
        -- inheriting the reason, and half of it does not apply.
        --
        -- A corpse piece is two different items wearing one type.
        -- DF says which, and the flag is corpse_flags.unbutchered.
        -- Measured, 30 pieces in one fort, and it partitions cleanly:
        --
        --   12 WITHOUT it, butchered in game from two buffalo:
        --      bone [14], horn [2], hoof [4], skull, skin, nervous
        --      tissue. One tissue each, by construction.
        --   18 WITH it, whole pieces:
        --      8 dwarf and 10 dragon parts. A head, a leg, a tail.
        --      Several tissues wearing whichever one covers them,
        --      which is why a dwarf arm reads DWARF:SKIN and a dwarf
        --      head reads DWARF:HAIR. Neither is made of that.
        --
        -- DF's own vocabulary agrees with the classifier on the
        -- butchered set: corpse_flags carried bone on the bone stacks,
        -- horn on horns AND hooves, skull on skulls, rottable on skin
        -- and nerve. Every one matches what classify() returns from
        -- the material, so the material is trustworthy here.
        --
        -- UNREADABLE MEANS UNBUTCHERED. The flag failing to read keeps
        -- today's FLESH, which changes nothing. Guessing the other way
        -- would reprice a mixed piece off a covering tissue.
        local butchered = false
        pcall(function()
            butchered = (item.corpse_flags.unbutchered == false)
        end)

        -- ---- AND THE CLASS HAS TO BE A TISSUE ----
        -- Belt and braces on top of the flag. A butchered piece could
        -- still classify to something no creature is made of, and the
        -- costly case is INERT: dragon scale reads ignite 60001 and
        -- heatdam 60001, and CLASS.INERT and FLUID_CLASS.INERT are
        -- both 0.000, so accepting it would make the piece worth
        -- exactly nothing. A fireproof creature surviving the retort
        -- is a real thing, it belongs to the unbuilt non-burning
        -- components system, and it is not being decided here.
        -- MINERAL is refused for the same reason. It used to be
        -- refused partly because MINERAL appearing at all was a fault
        -- signal; coal retired that, but nothing a butcher produces
        -- is a mineral either way, so the refusal stands on the
        -- tissue whitelist below rather than on the old ruling.
        local PIECE_CLASSES = {
            FLESH = true, BONE = true, LEATHER = true,
            HAIR  = true, FAT  = true,
        }

        local pclass = 'FLESH'
        if butchered and PIECE_CLASSES[class] then
            pclass = class
        elseif butchered then
            -- Butchered, so the material should have been readable,
            -- and it was not a tissue. Worth one line: this is the
            -- evidence the components system will want, and collecting
            -- it now costs nothing.
            log_once('piececlass:' .. tostring(mat_token), 'DETAIL', string.format(
                    'PIECE: butchered %s classifies %s, which is not a'
                    .. ' tissue a creature is made of, so it keeps'
                    .. ' FLESH. Reason given was "%s".',
                    tostring(mat_token), tostring(class),
                    tostring(why)), 'CLASSIFY')
        end

        -- Density stays nil exactly as it was. The class factors are
        -- calibrated without a moisture correction, and handing one in
        -- here would charge for the same water twice. Changing the
        -- class is one change; changing the basis would be two.
        local whole = tuning.yield(size, pclass, nil, CREATURE)
        -- The whole size and the share ride back as extra returns so
        -- the retort fluid limb can price the whole creature and take
        -- the share, keeping pieces additive there too. Curving
        -- size * frac would hand every piece the exponent again.
        return whole * frac, size * frac, pclass, nil,
               'piece:' .. tostring(pclass), nil, size, frac
    end

    -- ---- REMAINS ----
    -- Flat 200 across cap hopper, olm, cave swallow and bat, so it
    -- lies exactly the way a corpse does. The size probe tagged it
    -- VARIABLE SIZE, but that tag is a prediction from it being
    -- creature derived; the eight measurements all read 200.
    --
    -- Falls back to getVolume if race and caste are unreadable, and
    -- says which path it took, because remains carrying race is the
    -- one assumption here that has not been confirmed in game.
    if itype == df.item_type.REMAINS then
        local size = adult_size(item)
        if size and size > 0 then
            return tuning.yield(size, 'FLESH', nil, CREATURE), size, 'FLESH', nil,
                   'remains:caste'
        end
        pcall(function() size = tonumber(item:getVolume()) end)
        if not size or size <= 0 then return nil end
        log_once('remains_fallback', 'DETAIL',
            'remains have no readable race or caste, falling back'
            .. ' to getVolume, which reads a flat 200 for every vermin.',
            'CLASSIFY')
        return tuning.yield(size, 'FLESH', nil, CREATURE), size, 'FLESH', nil,
               'remains:volume'
    end

    -- ---- EVERYTHING ELSE ----
    -- getVolume is honest for furniture, crafts, tools, instruments,
    -- bones, hides and plant matter, and it scales with stack size.
    local size = nil
    pcall(function() size = tonumber(item:getVolume()) end)
    if not size or size <= 0 then return nil end

    -- A bulk fuel unit is its work, a quarter charcoal each, not its
    -- size (IS THIS A BULK FUEL UNIT, above). The size still rides back
    -- for the paths that measure material: heaps, and the retort's
    -- liquids.
    if is_bulk_fuel(item, mi, mat_token) then
        local units = 1
        pcall(function() units = math.max(1, tonumber(item.stack_size) or 1) end)
        return units * T.FUEL_UNIT_WORK, size, class, density,
               'item:bulk ' .. tostring(why), mat_token
    end

    -- mat_token turns on factor_moisture, which divides out the water
    -- so the curve reads DRY mass. Without it, fresh dung at density
    -- 700 out-yielded its own dried cake at 400, and DRY_DUNG was a
    -- reaction that destroyed value.
    --
    -- Only this path gets it. The flesh paths above pass no density
    -- and must not pass a token either: FLESH is 0.125 precisely
    -- BECAUSE wet tissue is mostly water, so correcting for moisture
    -- there would charge for the same water twice.
    -- Sixth return feeds the retort's fluid curve, which needs the
    -- same moisture correction the solid curve gets. The flesh paths
    -- above deliberately return five: FLESH is priced for water in
    -- its class factor, and handing its token onward would charge
    -- for the same water twice.
    return tuning.yield(size, class, density, { mat_token = mat_token }),
           size, class, density,
           'item:L' .. tostring(layer) .. ' ' .. tostring(why),
           mat_token
end

-- ==========================================
-- ITEM SPLIT COUNT
-- ==========================================
-- How many kindling one item splits into. Fractional; the remainder
-- banks exactly the way charcoal does.
--
-- Only ever sees the item path, because every SPLIT reaction takes a
-- wooden item. No corpse is ever split.
-- ==========================================
function item_kindling(item)
    if not item then return nil end
    -- BY WORK, NOT BY SIZE (2026-10-06). The count is the item's own
    -- char value, density included, over the fuel unit (tuning
    -- split_units): every kindling is a quarter of a smelting job
    -- whatever its wood, so a dense log splits into more kindling and a
    -- light one into fewer, and split then char is SPLIT_EFFICIENCY of
    -- charring whole. Counted by volume, a feather tree log split into
    -- as many kindling as an oak and burned for eight times its wood.
    -- Sawdust and bark pressed into tinder come through here too.
    local v, size = nil, nil
    pcall(function() v, size = item_value(item) end)
    if not v or v <= 0 then return nil end
    return tuning.split_units(v), size
end

-- ==========================================
-- CURRENCIES
-- ==========================================
-- The three things a bank can hold. A profile's PRIMARY currency is
-- the profile itself, which is why the two sets of names match; its
-- SECONDARY is looked up in streams_for below.
--
-- BANK_CHARCOAL and BANK_ASH are the exact keys the hijacker uses
-- for MakeCharcoal and MakeAsh. Same keys, same pools: vanilla
-- output and module output are one currency.
-- ==========================================
CURRENCY_CHARCOAL = 'CHARCOAL'
CURRENCY_ASH      = 'ASH'
CURRENCY_KINDLING = 'KINDLING'
CURRENCY_COMPOST  = 'COMPOST'
CURRENCY_MANURE   = 'MANURE'
CURRENCY_SHODDY   = 'SHODDY'
CURRENCY_SAWDUST  = 'SAWDUST'
CURRENCY_COKE     = 'COKE'

-- Coal's ash, and a currency rather than a fixed byproduct for the
-- same reason coke is: the incombustible fraction of a boulder is a
-- property of the coal, and a flat one bar per job pays a lignite and
-- a bituminous the same. Wood ash banks; ash is ash.
CURRENCY_ASH_COAL = 'ASH_COAL'

-- ==========================================
-- THE TWO LADDERS
-- ==========================================
-- Wood and coal pack identically: a middle rung that IS the
-- currency, a top rung holding four of it, and a bottom rung worth a
-- quarter each.
--
--   charcoal:  1 char boulder = 4 charcoal,  1 charcoal = 4 cinder
--   coke:      1 green coke   = 4 coke,      1 coke     = 4 breeze
--
-- So one writer serves both and only the constants and the ledger
-- names differ. That is also the answer to why tuning carries a
-- SEPARATE pair of coal constants when both are 4 today: the shape
-- is shared, the numbers are not, and coal can be re-tuned without
-- moving charcoal.
--
-- Constants are named rather than inlined so dial() reports a
-- missing one by name instead of failing as arithmetic on a nil.
LADDER_WOOD = {
    per_top = 'CHARCOAL_PER_BOULDER',
    per_sub = 'CINDERS_PER_CHARCOAL',
    names   = { 'charcoal', 'boulder', 'cinder' },
}
LADDER_COAL = {
    per_top = 'COKE_PER_GREEN_COKE',
    per_sub = 'BREEZE_PER_COKE',
    names   = { 'coke', 'green coke', 'breeze' },
}

-- ---- LEDGER NAME FOR AN `each` PRODUCT ----
-- The two derive_config sites read a product's name for the ledger.
-- They read mat_id and fell back to the item TYPE when it was absent,
-- so the coal ash slot, which is declared with a mat_token rather
-- than a mat_id, printed as "bar". MEASURED, job 20:
--   out 0 coke, 2 green coke, 0 breeze, 1 gypsum, 1 brimstone, 1 bar
--
-- mat_token is COLON DELIMITED and the material key is the last
-- segment: PLANT_MAT:MAKING_FUEL_COAL_HOST:ASH_COAL is ASH_COAL.
--
-- The qualifier flip mirrors the bank readout's: the reactions spell
-- these qualifier-last and English wants them first, so ASH_COAL
-- reads "coal ash" and not "ash coal". Same table, same reason, and
-- it is mirrored rather than shared because this file must name a
-- product even when the readout is not loaded.
EACH_QUAL = { WOOD = true, COAL = true, PLANT = true,
                    BONE = true, SHALE = true, PEAT = true,
                    TALLOW = true }

-- ---- A MATERIAL'S BARE NAME ----
-- An id without the module's prefixes, for everywhere an id becomes a
-- key or a name: MAKING_FUEL_ on everything the module injects, and
-- MKGFUEL_ on the stones inorganic_making_fuel.txt adds to the world.
-- So the raws bitumen still banks as BITUMEN and still reads
-- "bitumen", and a bank saved under that key still pays out.
function bare(id)
    local s = tostring(id or '')
    s = s:gsub('^MAKING_FUEL_', '')
    s = s:gsub('^MKGFUEL_', '')
    return s
end

-- The MATERIAL KEY, uppercase and underscored, which is what a bank
-- and a FRACTION_SPLIT row are keyed on. each_name below returns the
-- display string and the two must not be confused: a currency of
-- 'oil lubricating' is how BANK_oil lubricating@4 came to exist.
function each_key(p)
    local raw = p.mat_id
    if not raw or raw == '' then
        local tok = p.mat_token
        if tok and tok ~= '' then raw = tok:match('([^:]+)$') end
    end
    return bare(raw)
end

function each_name(p)
    local raw = p.mat_id
    if not raw or raw == '' then
        local tok = p.mat_token
        if tok and tok ~= '' then raw = tok:match('([^:]+)$') end
    end
    raw = bare(raw or p.type or '?')

    local base, qual = raw:match('^(.*)_([A-Z]+)$')
    if qual and EACH_QUAL[qual] then raw = qual .. '_' .. base end

    return (raw:lower():gsub('_', ' '))
end

-- Keyed on the CURRENCY rather than the profile, because one job now
-- feeds two banks: a char job deposits charcoal AND ash.
--
-- ---- THE KEY IS PER FURNACE ----
-- 'BANK_<currency>@<building id>', and 'BANK_<currency>' when no
-- building can be identified, so nothing is ever lost to a missing
-- holder.
--
-- WHY. The bank was read at projection and OVERWRITTEN at settle with
-- that job's own carry. Two retorts running at once on the same
-- currency both read the same balance, both wrote payouts against it,
-- and whichever settled last erased the other's debit. Under the old
-- one package per job rule the error was about one package and
-- nobody would ever have seen it; with overflow banks the error is
-- the whole balance, which can be dozens.
--
-- A furnace runs one job at a time, so keying on the building closes
-- the race at its source rather than guarding it.
--
-- The same format is written in the ghost, the hijacker and the
-- readout. It has to match in all three: the ghost and the hijacker
-- share pools deliberately, so vanilla MakeCharcoal and module
-- charring are one currency at one furnace, and the readout must look
-- at the furnace whose sheet is open.
function bank_key(base_code, currency, job)
    if BANK_SCOPE == 'REACTION' then
        return base_code .. ':' .. tostring(currency)
    end
    local bid = nil
    pcall(function()
        local b = job and dfhack.job.getHolder(job)
        if b then bid = b.id end
    end)
    if bid then
        return 'BANK_' .. tostring(currency) .. '@' .. tostring(bid)
    end
    return 'BANK_' .. tostring(currency)
end

-- ==========================================
-- PRODUCT PROFILES
-- ==========================================
-- What a reaction's products mean and how a banked total is split
-- across them. The profile is read off the FIRST product in the
-- JSON, which is the PRIMARY stream; every other slot is a fixed
-- position the writers below count on.
--
-- CHARCOAL   primary charcoal, secondary ash.
--              [0] charcoal bar  [1] char boulder  [2] cinder
--              [3] ash bar
--            Whole charcoal packs into boulders four at a time so a
--            sperm whale is boulders rather than fifty-eight bars,
--            and the sub-charcoal remainder pays out as cinders at a
--            quarter each. Ash is what the kiln fire left behind:
--            ASH_FROM_CHARRING of the charcoal value, whole bars
--            only, the fraction banked.
--
-- ASH        primary ash, secondary charcoal. The mirror image:
--              [0] ash bar
--              [1] charcoal bar  [2] char boulder  [3] cinder
--            An open burn leaves ash plus whatever smothered before
--            it finished, CHARCOAL_FROM_ASHING of the ash value, paid
--            down the same charcoal ladder as everything else.
--
-- KINDLING   one product, whole units only. There is no sub-kindling
--            item, so anything under 1.0 simply banks. No secondary.
--
-- RETORT     CHARCOAL with liquids. Any charcoal reaction that also
--            declares LIQUID_MISC_INORGANIC products at count 0:
--              [0..3] the charcoal layout above
--              [4..]  one liquid per bucket, matched by mat_id
--            The charcoal and ash streams are scaled by
--            RETORT_CHARCOAL_SHARE; each liquid is its own currency
--            on its own curve (fluid_yield), split across the
--            liquids by class (FLUID_SPLIT). ONE ITEM PER BUCKET:
--            the ghost never raises a liquid's count past 1, it
--            writes the product's DIMENSION instead, so whatever DF
--            does with several liquids in one container is never
--            asked of it.
--
-- The fractions live in making-fuel-tuning.lua under THE TWO BURNS
-- and THE RETORT. A reaction that does not declare its secondary
-- slot pays its primary only and is named once at start.
-- ==========================================
PROFILE_CHARCOAL = 'CHARCOAL'
PROFILE_ASH      = 'ASH'
PROFILE_KINDLING = 'KINDLING'
-- Compost and manure (MAKE_COMPOST, MAKE_MANURE, at the farmer's
-- workshop) and shoddy (the MAKE_SHODDY reactions, at the mill): everything
-- heaped, measured by volume, paid in heaps from a bank of their own each.
-- Told apart by their one product's material, COMPOST, MANURE or SHODDY.
-- See heap_value.
PROFILE_COMPOST  = 'COMPOST'
PROFILE_MANURE   = 'MANURE'
PROFILE_SHODDY   = 'SHODDY'
-- Sawdust ground at the mill (GRIND_SAWDUST_LOG, GRIND_SAWDUST_BRANCH,
-- GRIND_SAWDUST_KINDLING): the wood ground, by volume, or a kindling by its
-- work, paid in sawdust from its own bank. Told apart by its one product,
-- RM's sawdust tool. See ground_value.
PROFILE_SAWDUST  = 'SAWDUST'
-- The coal side of the charcoal profile. Same shape, same slot
-- order, same liquid handling; a different pair of ladder constants
-- and no retort share. Told apart by the first product's MATERIAL
-- KEY, because nothing else about the two layouts differs. The type
-- does not separate them either: a coal bar is declared as builtin
-- BAR_COAL or as BAR carrying a PLANT_MAT token, and the module's own
-- reactions use the second so the watcher never has to swap a builtin
-- bar that was only minted to be replaced.
PROFILE_COKE     = 'COKE'
-- Banked consumption: one tar in, credit banked, a pitch boulder
-- paid when the purse crosses one whole pitch.
PROFILE_PITCH    = 'PITCH'
-- ---- DRAIN ----
-- A reaction with NO feed: only preserved vessels in, banked liquid
-- out. It exists so a fort can empty a retort's banks without waiting
-- for another burn, and so a small input does not have to drag extra
-- containers along to release what is already owed.
--
-- Its liquid slots carry no fixed material. The ghost points each one
-- at whichever bank at that furnace is fullest, per job. That is only
-- possible because DF re-reads a product's material at completion
-- rather than caching it at job creation, which was measured: a slot
-- authored OIL_BONE and rewritten to AMMONIA mid job minted ammonia.
PROFILE_DRAIN    = 'DRAIN'

-- A tuning dial read at call time, so a tuning change only ever
-- needs the recycle it needs anyway. A missing dial is named rather
-- than left to fail as "arithmetic on a nil value" somewhere below.
function dial(name)
    local v = T[name]
    if type(v) ~= 'number' then
        error('making-fuel-tuning is missing ' .. tostring(name))
    end
    return v
end

-- ==========================================
-- SLOT WRITERS
-- ==========================================
-- Each takes a bank total already credited with this job's share,
-- writes whole products into the ghost from slot `at` onward, and
-- reports what it wrote and what that costs the bank.
--
-- Returns paid, out. `out` is a list of { n, name }, so the ledger
-- can say exactly what the products were set to.
--
-- LENGTH CHECKS, NOT TRUTHINESS. Indexing past the end of a DF
-- vector throws, so `if ghost.products[1] then` is not a guard, it
-- is the crash. A slot that does not exist is not written and is
-- NOT charged: nothing is paid for a product the reaction cannot
-- make, so that value waits in the bank for a reaction that can.
-- ==========================================

-- A packing ladder: the currency bar at `at`, the packed top rung at
-- `at + 1`, the sub unit at `at + 2`. Whole units pack into the top
-- rung `per_top` at a time and the remainder pays as sub units at
-- 1/`per_sub` each, when PAY_CINDERS allows and the reaction has a
-- slot for them.
--
-- `ladder` selects which pair of constants and which ledger names.
-- Omitted means LADDER_WOOD, so every existing caller is unchanged.
function write_ladder(ghost, at, projected, ladder)
    ladder = ladder or LADDER_WOOD
    local per_top = dial(ladder.per_top)
    local per_sub = dial(ladder.per_sub)
    local n = #ghost.products
    if at >= n then return 0, {} end

    -- EPSILON goes INTO the floor, not around it. Without it a dwarf
    -- corpse computing 0.99999 floors to nothing and the whole
    -- charcoal it earned disappears. The clamps catch the case where
    -- epsilon rounds projected past its own value.
    local whole = math.floor(projected + T.EPSILON)
    if whole < 0 then whole = 0 end
    local remainder = projected - whole
    if remainder < 0 then remainder = 0 end

    -- No top rung slot means every whole unit goes out as a bar.
    local packed, bars = 0, whole
    if at + 1 < n then
        packed = math.floor(whole / per_top)
        bars   = whole % per_top
    end
    local subs = 0
    if T.PAY_CINDERS and at + 2 < n then
        subs = math.floor(remainder * per_sub)
    end

    pcall(function() ghost.products[at].count = bars end)
    local out = { { n = bars, name = ladder.names[1] } }
    if at + 1 < n then
        pcall(function() ghost.products[at + 1].count = packed end)
        table.insert(out, { n = packed, name = ladder.names[2] })
    end
    if at + 2 < n then
        pcall(function() ghost.products[at + 2].count = subs end)
        table.insert(out, { n = subs, name = ladder.names[3] })
    end

    -- The sub unit is a real product, so its value leaves the bank
    -- with it. Only the dust below one carries forward.
    return whole + (subs / per_sub), out
end

-- One whole-unit product at `at`: ash bars and kindling. Neither has
-- a sub-unit item, so anything under 1.0 banks.
-- Fixed per cycle: writes exactly n at the slot, every cycle the
-- stream runs. Dimension and to_container are already authored on
-- the clone, so a liquid slot mints its jugful and a boulder slot
-- its boulder with no further help.
function write_each(ghost, at, n, name)
    pcall(function() ghost.products[at].count = n end)
    return n, { { n = n, name = name } }
end

function write_whole_units(ghost, at, projected, name)
    if at >= #ghost.products then return 0, {} end
    local whole = math.floor(projected + T.EPSILON)
    if whole < 0 then whole = 0 end
    pcall(function() ghost.products[at].count = whole end)
    return whole, { { n = whole, name = name } }
end

-- ==========================================
-- STREAMS
-- ==========================================
-- What one job pays, per currency. Every profile has a primary
-- stream worth the whole haul; the two burn profiles add a secondary
-- worth a tuned fraction of it. Each stream draws on its own bank
-- and writes its own slots, so the two never touch.
--
--   currency   which bank it draws on
--   at         first product slot it writes, nil for bank only
--   share      this stream's fraction of the charcoal haul, OR
--   credit     an absolute value for streams on their own curve
--   kind       'ladder' writes the charcoal ladder, 'units' one
--              whole-unit slot, 'liquid' one bucket by dimension
--
-- `fluids` is the per-currency liquid value the retort valuation
-- summed for this job, empty for every non-retort reaction.
-- ==========================================

-- ==========================================
-- STREAMS PER PROFILE
-- ==========================================
-- What one job pays for each profile but DRAIN: the currency, the
-- product slot, the share, and how it is written (units, ladder,
-- each, liquid). Moved verbatim out of the engine's streams_for, which
-- keeps only DRAIN, since picking banks to pour and rewriting the
-- ghost's products is the engine's work, not the module's.
--
-- fluids: [currency] = value this job measured for each liquid, for
-- the retort's liquid slots. pitch_cur, pitch_n: the pitch job's
-- currency and count, read by the engine from what it holds.
-- ==========================================
function streams(cfg, fluids, pitch_cur, pitch_n)
    -- ---- PITCH ----
    -- The boil's haul is definitionally one package of one tar,
    -- discovered by the valuation loop and passed in as pitch_cur.
    -- Credits are denominated in PITCH units, 1/threshold per tar,
    -- so write_whole_units pays a boulder exactly when the purse
    -- crosses one and the bank bar counts down to the next pitch.
    -- is per SIDE, BANK_PITCH or BANK_BITUMEN, named by the product
    -- the tar declares, kept apart from the production tar banks so
    -- credit never share a pocket, and a payout's material always
    -- derives from the tar that run actually consumed. No tar
    -- sighted this poll writes nothing and touches nothing.
    if cfg.profile == PROFILE_PITCH then
        if not pitch_cur then return {} end
        -- pitch_cur carries the PURSE currency itself, PITCH or
        -- BITUMEN, named by the product side upstream; pitch_n is
        -- how many qualifying tars this cycle holds, so a two tar
        -- fractionation credits two thirds. One threshold serves
        -- both sides by directive. Byproducts pay once per cycle
        -- through the each writer and touch no bank.
        local per = dial('TAR_UNITS_PER_PITCH')
        local out = {
            { currency = pitch_cur, at = cfg.pitch_slot or 0,
              credit = (pitch_n or 1) / per, kind = 'units',
              name = string.lower(pitch_cur) },
        }
        -- ---- THE FRACTIONS ----
        -- credit, not share: share is multiplied by haul, and a
        -- fractionation has no haul because its feedstock is
        -- witnessed inside a jug rather than valued as an item.
        -- pitch_n is the package count this cycle holds, so two jugs
        -- of crude credit twice one jug, which is the scaling that
        -- was missing.
        for _, fr in ipairs(cfg.fractions or {}) do
            table.insert(out, { currency = fr.currency, at = fr.at,
                credit = fr.share * (pitch_n or 0),
                kind = fr.kind, name = fr.name })
        end

        for _, e in ipairs(cfg.each or {}) do
            table.insert(out, { currency = e.name, at = e.at,
                kind = 'each', n = 1, name = e.name,
                nobank = true })
        end
        return out
    end

    if cfg.profile == PROFILE_KINDLING then
        return {
            { currency = CURRENCY_KINDLING, at = 0, share = 1,
              kind = 'units', name = 'kindling' },
        }
    end

    if cfg.profile == PROFILE_COMPOST then
        return {
            { currency = CURRENCY_COMPOST, at = 0, share = 1,
              kind = 'units', name = 'compost' },
        }
    end

    if cfg.profile == PROFILE_MANURE then
        return {
            { currency = CURRENCY_MANURE, at = 0, share = 1,
              kind = 'units', name = 'manure' },
        }
    end

    if cfg.profile == PROFILE_SHODDY then
        return {
            { currency = CURRENCY_SHODDY, at = 0, share = 1,
              kind = 'units', name = 'shoddy' },
        }
    end

    if cfg.profile == PROFILE_SAWDUST then
        return {
            { currency = CURRENCY_SAWDUST, at = 0, share = 1,
              kind = 'units', name = 'sawdust' },
        }
    end

    if cfg.profile == PROFILE_ASH then
        local s = {
            { currency = CURRENCY_ASH, at = 0, share = 1,
              kind = 'units', name = 'ash' },
        }
        if cfg.secondary_at then
            table.insert(s, {
                currency = CURRENCY_CHARCOAL, at = cfg.secondary_at,
                share = dial('CHARCOAL_FROM_ASHING'), kind = 'ladder' })
        end
        return s
    end

    -- CHARCOAL, COKE, and the default for anything unrecognised. A
    -- retort is a charcoal reaction with liquid slots, and its
    -- charcoal and ash are scaled by the retort share.
    --
    -- ---- COKE TAKES THE RETORT SHARE, LIKE EVERYTHING ELSE ----
    -- This used to exempt coke, on the grounds that coal had no
    -- furnace route to be measured against. That is no longer true:
    -- the hijacker prices vanilla's smelter coking on this same
    -- curve, so coal now has exactly the pair wood has always had.
    --
    -- The share is what stops a retort dominating the furnace it
    -- sits beside. Without it the retort pays identical coke AND
    -- captures the tar and ammonia, which makes the smelter dead
    -- content and the choice between them no choice at all.
    --
    -- The old note also argued the volatiles were already deducted
    -- twice, by CARBON_RECOVERY and by FLUID_CLASS. That is just as
    -- true of wood, which takes the share anyway, so it was never an
    -- argument about coke. The share is a design lever, not volatile
    -- accounting.
    --
    -- At 0.750, on the size balance (making-fuel-tuning, COKE, A SIZE
    -- BALANCE, 2026-09-28): a bituminous boulder is worth 10.9 coke at
    -- the smelter and 8.2 at the retort, and lignite 5.0 against 3.75.
    -- The smelter gives a third more solid fuel and burns fuel to do
    -- it; the retort runs cold and keeps the liquids. On the old wood
    -- curve bituminous paid 7 green coke, and in play that made more
    -- coke than the boulder's own size.
    --
    -- Everything below this line is shared. Coke differs by two
    -- fields now and reuses the liquid handling untouched, which is
    -- why there is no second copy of it.
    local coke  = (cfg.profile == PROFILE_COKE)
    local scale = cfg.liquid_slots
                  and dial('RETORT_CHARCOAL_SHARE') or 1
    local s = {
        { currency = coke and CURRENCY_COKE or CURRENCY_CHARCOAL,
          at = 0, share = scale, kind = 'ladder',
          ladder = coke and LADDER_COAL or nil },
    }
    if cfg.secondary_at then
        table.insert(s, {
            currency = CURRENCY_ASH, at = cfg.secondary_at,
            share = scale * dial('ASH_FROM_CHARRING'), kind = 'units',
            name = 'ash' })
    end

    -- ---- ASH, THE COKE SIDE'S SECONDARY ----
    -- The same shape as wood's ash above and for the same reason: one
    -- whole-unit stream off the primary's value, banked, everything
    -- under one carried. It is a separate line only because the coke
    -- ladder's ash slot sits after its liquids, where SECONDARY_SLOT's
    -- fixed positions cannot reach it, so the position is found by type
    -- in derive_config instead. Plain ash, banked with wood's ash at the
    -- same building: coal ash, its own material until 2026-10-06, was cut.
    --
    -- NOT scaled by the retort share. The share prices the volatiles
    -- the retort keeps instead of burning, and ash is what neither
    -- route can burn: a boulder's mineral fraction is the same whether
    -- it cokes in a smelter or a retort.
    if cfg.ash_at then
        table.insert(s, {
            currency = CURRENCY_ASH, at = cfg.ash_at,
            share = dial('ASH_FROM_COKING'), kind = 'units',
            name = 'ash' })
    end

    -- Coke's reagent byproducts. One per cycle, no bank, exactly as
    -- the pitch chain pays its non residue slots. Empty on every
    -- other profile, so this line costs nothing anywhere else.
    for _, e in ipairs(cfg.each or {}) do
        table.insert(s, { currency = e.name, at = e.at, kind = 'each',
                          n = 1, name = e.name, nobank = true })
    end

    -- ---- LIQUIDS ----
    -- One stream per currency that either has a slot on this
    -- reaction or was valued off what walked in. A slot with no
    -- value this job still gets its bank read, so a stranded
    -- balance from another feedstock pays out here.
    if cfg.liquid_slots then
        local seen_cur = {}
        for cur, at in pairs(cfg.liquid_slots) do
            seen_cur[cur] = true
            table.insert(s, { currency = cur, at = at, credit = (fluids or {})[cur] or 0,
                              kind = 'liquid', name = string.lower(cur) })
        end
        for cur, v in pairs(fluids or {}) do
            if not seen_cur[cur] and v > 0 then
                table.insert(s, { currency = cur, at = nil, credit = v,
                                  kind = 'liquid', name = string.lower(cur) })
            end
        end
    end
    return s
end

-- ==========================================
-- WHAT EACH ADAPTIVE REACTION IS
-- ==========================================
-- Given one reaction the engine has found to be adaptive (every product
-- count zero, not every probability zero), say what it is: its profile
-- and the slots that profile pays into. Moved out of the engine's
-- derive_config in step 3 of the ghost split. The engine keeps what is
-- not this module's to decide: which reactions are adaptive, which are
-- keyed on a creature (their reagent types), the bookkeeping of what the
-- module authored, and storing the result.
--
-- Returns cfg, problem:
--   nil                          adaptive, but no chain recognises it
--   cfg                          the reaction's config
--   cfg, { no_secondary = true } recognised, no secondary slot declared
--   cfg, { bad_layout = text }   recognised, the wrong product in its
--                                secondary slot (its secondary is not
--                                paid; the text names the fault)
--
-- The secondary slot is read from its fixed position and CHECKED, per
-- SECONDARY_SLOT below; see JIT CONFIGURATION in the ghost for why the
-- slots are derived rather than listed by hand.
-- ==========================================

-- Where each profile keeps its secondary, and what must be declared
-- there. Slot numbers are DF's zero-based product positions; the
-- JSON table is Lua one-based, so slot 3 is prods[4].
-- The ash chain's secondary is the charcoal bar, now declared as BAR
-- carrying a PLANT_MAT token rather than the builtin BAR_COAL. Both
-- are accepted, but alt is only honoured when alt_key matches too, so
-- a plain BAR of something else is still a fault rather than being
-- paid as charcoal.
SECONDARY_SLOT = {
    [PROFILE_CHARCOAL] = { at = 3, wants = 'BAR_ASH'  },
    [PROFILE_ASH]      = { at = 1, wants = 'BAR_COAL',
                           alt = 'BAR', alt_key = 'CHARCOAL' },
}

function config_for(r)
    local prods = r.products or {}
    local first = prods[1] or {}
    local problem = nil

    -- ---- PROFILE FROM THE PRIMARY ----
    -- A coal bar is declared two ways and both are this same
    -- chain. BAR_COAL is DF's builtin, which the coal watcher
    -- then has to replace; BAR carrying a PLANT_MAT token
    -- mints the module's own coal directly and skips that
    -- swap. So the TYPE no longer separates the chains and the
    -- MATERIAL KEY does, read through each_key, which already
    -- handles mat_id and the last mat_token segment.
    --
    -- A plain BAR of anything else still falls through to no
    -- profile, so this cannot quietly adopt an unrelated bar.
    local profile   = nil
    local first_key = each_key(first)
    if first.type == 'BAR_COAL' or first.type == 'BAR' then
        if first_key == 'COKE' then
            profile = PROFILE_COKE
        elseif first_key == 'CHARCOAL'
            or first.type == 'BAR_COAL' then
            profile = PROFILE_CHARCOAL
        end
    elseif first.type == 'BAR_ASH' then
        profile = PROFILE_ASH
    elseif #prods == 1
       and (first.subtype == 'MAKING_FUEL_KINDLING'
            or first.subtype == 'MAKING_FUEL_TINDER') then
        -- Tinder is kindling's twin unit, the same quarter of a smelting
        -- job, so pressing sawdust or bark into it pays the way a split
        -- does: by the work that went in (2026-10-06). At a fixed count a
        -- light wood's sawdust pressed into tinder worth more than it.
        profile = PROFILE_KINDLING
    elseif #prods == 1 and first.type == 'TOOL'
       and each_key(first) == 'COMPOST' then
        profile = PROFILE_COMPOST
    elseif #prods == 1 and first.type == 'TOOL'
       and each_key(first) == 'MANURE' then
        profile = PROFILE_MANURE
    elseif #prods == 1 and first.type == 'TOOL'
       and each_key(first) == 'SHODDY' then
        profile = PROFILE_SHODDY
    elseif #prods == 1 and first.type == 'TOOL'
       and first.subtype == 'REFINISH_SAWDUST_TOOL' then
        profile = PROFILE_SAWDUST
    end
    -- ---- DRAIN, RECOGNISED BY SHAPE ----
    -- Every reagent preserved, meaning nothing is consumed,
    -- and every product a container bound liquid. No other
    -- reaction in the module looks like that, so it needs no
    -- naming convention and cannot be triggered by accident.
    --
    -- The slots are kept as an ORDERED LIST rather than the
    -- currency keyed map the retorts use, because a drain's
    -- currencies are not known until the banks are read.
    -- ---- DRAIN, RECOGNISED BY ITS PRODUCTS ----
    -- Every product a container bound liquid. Checked against
    -- all 429 reactions in the module: RETORT_DRAIN is the only
    -- one, so the products alone are enough.
    --
    -- The earlier version also required every reagent to be
    -- preserved. That has to go, because the drain key is now
    -- CONSUMED by the job rather than returned. Consuming it is
    -- what makes the reaction settle at all: the key enters the
    -- ordinary ledger, vanishes on completion, and settle sees
    -- it go. No witness, no special case.
    if not profile then
        local all_liquid = (#prods > 0)
        for _, p in ipairs(prods) do
            if p.type ~= 'LIQUID_MISC_INORGANIC'
               or not p.to_container then
                all_liquid = false
            end
        end
        if all_liquid then profile = PROFILE_DRAIN end
    end

    local cfg_pitch_slot = nil
    if not profile then
        -- FRACTIONATION. Any adaptive reaction with a
        -- product that derives through PITCH_MAT is the
        -- pitch chain, wherever that product sits and
        -- whatever rides beside it: the residue banks by
        -- side, every other product pays once per cycle.
        -- The get_material block stays DF's derivation
        -- instruction AND the signature.
        for i, p in ipairs(prods) do
            if p.type == 'BOULDER'
               and (p.get_material_product or {}).product_code
                   == 'PITCH_MAT' then
                profile = PROFILE_PITCH
                cfg_pitch_slot = i - 1
                break
            end
        end
    end

    if not profile then
        return nil
    else
        local cfg = { profile = profile }
        if profile == PROFILE_PITCH then
            cfg.pitch_slot = cfg_pitch_slot
            -- ---- FRACTIONS BANK, THEY DO NOT PAY FLAT ----
            -- Every non residue slot used to pay exactly one
            -- per cycle, which made a still a liquid printer:
            -- one package of coal tar came out as three
            -- fractions plus a third of a pitch, 3.33 from
            -- 1.00. A still separates a liquid. It cannot
            -- make more of it.
            --
            -- A slot listed in FRACTION_SPLIT now credits its
            -- real share of what walked in and banks the rest,
            -- so the reaction conserves. A slot with no entry
            -- keeps the old flat behaviour, so an unlisted
            -- reaction is wrong rather than dead.
            local split = (T.FRACTION_SPLIT or {})[r.key] or {}
            cfg.each      = {}
            cfg.fractions = {}
            for i, p in ipairs(prods) do
                if i - 1 ~= cfg.pitch_slot then
                    local key   = each_key(p)
                    local share = split[key]
                    local nm    = string.lower(each_name(p))
                        :gsub('_', ' ')
                    if share then
                        table.insert(cfg.fractions, {
                            at       = i - 1,
                            currency = key,
                            share    = share,
                            name     = nm,
                            kind     = (p.type ==
                                'LIQUID_MISC_INORGANIC')
                                and 'liquid' or 'units',
                        })
                    else
                        table.insert(cfg.each,
                            { at = i - 1, name = nm })
                    end
                end
            end
        end

        -- ---- DRAIN SLOTS, IN ORDER ----
        -- Position matters here and the currency does not, so
        -- this is a list. The fullest bank goes in the first
        -- slot, the next in the second, and so on.
        if profile == PROFILE_DRAIN then
            cfg.drain_slots = {}
            for i, p in ipairs(prods) do
                if p.type == 'LIQUID_MISC_INORGANIC' then
                    table.insert(cfg.drain_slots, i - 1)
                end
            end
        end

        -- ---- LIQUID SLOTS ----
        -- Any zero-count liquid product makes this a retort.
        -- Keyed by the material WITHOUT the module prefix,
        -- which is how FLUID_SPLIT names them.
        for i, p in ipairs(prods) do
            if p.type == 'LIQUID_MISC_INORGANIC'
               and (p.count or 1) == 0 and p.mat_id then
                local cur = bare(p.mat_id)
                cfg.liquid_slots = cfg.liquid_slots or {}
                cfg.liquid_slots[cur] = i - 1
            end
        end

        -- ---- COKE: THE FIXED SLOTS ----
        -- Slots 0, 1 and 2 are the ladder, and the liquid
        -- slots pay off their own banks. Anything else on a
        -- coke reaction is a byproduct of a REAGENT rather
        -- than of the coal, the gypsum and brimstone off the
        -- fluxed pair being the whole reason this exists, so
        -- it pays one per cycle and touches no bank. Same
        -- shape PROFILE_PITCH uses for its byproducts.
        --
        -- NOT OPTIONAL. A reaction only becomes adaptive
        -- here if EVERY product is count 0, so a slot with no
        -- spec behind it would sit at zero and mint nothing
        -- for the rest of the fort's life.
        if profile == PROFILE_COKE then
            cfg.each = {}
            for i, p in ipairs(prods) do
                local at = i - 1
                local liquid = false
                for _, la in pairs(cfg.liquid_slots or {}) do
                    if la == at then liquid = true end
                end
                if at > 2 and not liquid then
                    -- ---- ASH IS NOT A REAGENT BYPRODUCT ----
                    -- A reagent's byproduct pays one per cycle,
                    -- no bank. Ash comes off the COAL, scales
                    -- with it, and banks like every other
                    -- measured output. Matched on the BAR_ASH
                    -- type; coal ash, matched here by its
                    -- material key, was cut 2026-10-06.
                    if p.type == 'BAR_ASH' then
                        cfg.ash_at = at
                    else
                        local nm = each_name(p)
                        table.insert(cfg.each,
                            { at = at, name = string.lower(nm) })
                    end
                end
            end
        end

        -- ---- SECONDARY SLOT, CHECKED ----
        local slot = SECONDARY_SLOT[profile]
        if slot then
            local declared = prods[slot.at + 1]
            if not declared then
                problem = { no_secondary = true }
            elseif declared.type == slot.wants
                or (slot.alt
                    and declared.type == slot.alt
                    and each_key(declared) == slot.alt_key) then
                cfg.secondary_at = slot.at
            else
                -- Names the MATERIAL as well as the type. A
                -- bare "slot 1 is BAR" does not say which bar,
                -- and which bar is the whole question once
                -- coal can be declared as a plain BAR.
                local dk = each_key(declared)
                problem = { bad_layout = string.format(
                    '%s (slot %d is %s%s, wanted %s)',
                    tostring(r.key), slot.at,
                    tostring(declared.type),
                    dk ~= '' and (' of ' .. dk) or '',
                    slot.wants) }
            end
        end

        return cfg, problem
    end
end

-- ==========================================
-- TARS IN A PITCH JOB'S JUGS
-- ==========================================
-- Moved out of the engine's preserved slot loop in step 4 of the ghost
-- split. A pitch job's feedstock is never attached: tars ride inside
-- preserved jugs, so this searches an item's CONTENTS. Every qualifying
-- tar is returned once; the purse is named by the PRODUCT side each tar
-- declares, target id minus the module prefix. Read with the .value
-- accessor; a tostring on these entries prints a pointer.
--
-- seen is the engine's per job set of tar ids already counted; this
-- marks what it returns so a tar in two jugs is never counted twice.
-- Returns a list of { cur, id, stack, dim, detail }.
-- ==========================================
function tars_in(item, seen)
    local hits = {}
    pcall(function()
        local inside = dfhack.items.getContainedItems(item)
        if not inside then return end
        for _, cc in ipairs(inside) do
            if cc:getType() == df.item_type.LIQUID_MISC
               and cc.mat_type == 0 and cc.mat_index >= 0
               and not seen[cc.id] then
                local m = df.global.world.raws.inorganics
                    .all[cc.mat_index]
                local rp = m.material.reaction_product
                for i = 0, #rp.id - 1 do
                    if rp.id[i].value == 'PITCH_MAT' then
                        local ti = rp.material.mat_index[i]
                        local tgt = df.global.world.raws
                            .inorganics.all[ti].id
                        local cur = bare(tgt)
                        seen[cc.id] = true
                        local sz = 1
                        pcall(function()
                            sz = cc.stack_size or 1
                        end)
                        local dm = nil
                        pcall(function()
                            dm = cc.dimension
                        end)
                        table.insert(hits, {
                            cur = cur, id = cc.id, stack = sz, dim = dm,
                            detail = string.format('tar #%d %s -> %s purse',
                                cc.id, m.id, string.lower(cur)),
                        })
                        break
                    end
                end
            end
        end
    end)
    return hits
end

-- ==========================================
-- WHAT ONE HELD ITEM IS WORTH
-- ==========================================
-- Moved out of the engine's preserved slot loop in step 4. The value of
-- one attached item for a job of this profile, with what the engine
-- needs to know about it. Returns
--   v, size, class, density, path, mat_token, whole_size, piece_share
-- whole_size and piece_share only for a corpse piece.
-- ==========================================
-- ---- HEAPS: WHAT GOES IN, BY VOLUME ----
-- Compost and manure both come as heaps and are measured the same way, so
-- a heap of either is the same amount of material on the field (manure was
-- three piles of 75 a run until 2026-10-06, a whole fertilizing for an
-- eighth of a heap's material). Everything heaped counts, the rotten item
-- or the dung and the sawdust alike: what is left after rotting (the
-- share, T.COMPOST or T.MANURE), counted in the heap's own unit, the size
-- of its tool, read from its itemdef the way RM's measured stacks read
-- theirs (refinish-reaction-outputs.lua). So the count is what the material
-- makes, and conserves. A unit set apart from the item (10000 against a
-- pile of 75, 2026-10-06) made most of what rotted vanish. A corpse or
-- corpse piece is sized the way item_value sizes it, since getVolume reads
-- 350 for any corpse piece; anything else by its volume, a stack's whole
-- volume included.
local HEAP_TOOL = 'REFINISH_HEAP_TOOL'   -- RM's heap (refinish-core-payload.lua, THE HEAP); this module's own until 2026-10-07

-- A tool's own size, by id, from its itemdef: the unit a measured product
-- is counted in. Kept once found; a tool not injected yet answers nil.
local tool_sizes = {}

local function tool_size(id)
    if tool_sizes[id] then return tool_sizes[id] end
    pcall(function()
        for _, td in ipairs(df.global.world.raws.itemdefs.tools) do
            if td.id == id then
                if (td.size or 0) > 0 then tool_sizes[id] = td.size end
                return
            end
        end
    end)
    return tool_sizes[id]
end
local function heap_value(item, spec, path)
    local size, class, density, ipath, mat_token, whole_size, piece_share
    pcall(function()
        local _
        _, size, class, density, ipath, mat_token, whole_size, piece_share = item_value(item)
    end)
    local vol = size
    -- ---- A CREATURE IS CURVED, AS ON EVERY OTHER CREATURE PATH ----
    -- A corpse, corpse piece or remains is sized by its whole creature,
    -- which runs from a rat to a whale about 3000x. Read linearly, one
    -- rotten whale skin made 8417 heaps (bug run 2026-10-06). The creature
    -- is compressed here the way tuning.yield compresses it under
    -- ctx.creature (SIZE_EXPONENT about ANCHOR_VOLUME), and a piece's
    -- share is taken after, so a creature's pieces still sum to it.
    -- Everything else (dung, sawdust, plant matter, meat) keeps its
    -- plain volume.
    local function curved(v)
        return T.ANCHOR_VOLUME * ((v / T.ANCHOR_VOLUME) ^ T.SIZE_EXPONENT)
    end
    if whole_size and piece_share then
        vol = curved(whole_size) * piece_share
    elseif size and (ipath == 'corpse' or tostring(ipath or ''):find('^remains')) then
        vol = curved(size)
    end
    if not vol or vol <= 0 then
        pcall(function() vol = tonumber(item:getVolume()) end)
    end
    if not vol or vol <= 0 then return nil end
    local unit = tool_size(HEAP_TOOL)
    if not unit then return nil end
    return vol * ((spec or {}).share or 0.5) / unit, vol, class, density, path, mat_token
end

-- ---- GROUND SAWDUST: THE WOOD, BY VOLUME ----
-- A log or a stack of branches ground at the mill, counted in sawdust's own
-- size (RM's sawdust tool, read from its itemdef). Wood is never a creature,
-- so its volume is read plainly; T.GRIND.share is what survives the
-- mill (7/8 since 2026-10-06: no process ends with as much as went in).
--
-- ---- A BULK FUEL UNIT GRINDS BY ITS WORK (2026-10-29) ----
-- Kindling ground at the mill (GRIND_SAWDUST_KINDLING) is not counted by
-- its size. A kindling is a quarter of a smelting job whatever its wood,
-- at one nominal size (IS THIS A BULK FUEL UNIT), so a dense log splits
-- into more of them and a light one into fewer (item_kindling). Counted by
-- size, every kindling would grind into seven sawdust whatever its wood, so
-- the densest vanilla wood, split and ground, would make 102 sawdust where
-- its log ground whole makes 56, and that sawdust would char into 1.59
-- times what the log does. So a unit grinds into the sawdust its work
-- buys in the same wood (tuning ground_units, GROUND COUNT): a log through
-- kindling makes SPLIT_EFFICIENCY of the log ground whole, 49 to 56, at
-- every density. The sawdust comes out on the kindling's material, the
-- fuel wood twin, and the tinder watcher puts it back on real wood the
-- frame it exists (making-fuel-tinder-watcher.lua, THE UNHOP).
local SAWDUST_TOOL = 'REFINISH_SAWDUST_TOOL'

local function ground_value(item)
    local vol = nil
    pcall(function() vol = tonumber(item:getVolume()) end)
    if not vol or vol <= 0 then return nil end
    local unit = tool_size(SAWDUST_TOOL)
    if not unit then return nil end
    local v, class, density, mat_token = nil, nil, nil, nil
    pcall(function()
        local _
        v, _, class, density, _, mat_token = item_value(item)
    end)
    -- BY ITS WORK (A BULK FUEL UNIT GRINDS BY ITS WORK, above): the test
    -- item_value prices a unit by, so the two cannot disagree about what a
    -- unit is, and v is then the unit's work.
    local mi = nil
    pcall(function() mi = dfhack.matinfo.decode(item) end)
    if v and v > 0 and is_bulk_fuel(item, mi, mat_token) then
        return tuning.ground_units(v, unit, class, density, { mat_token = mat_token }),
               vol, class, density, 'ground:work', mat_token
    end
    return vol * ((T.GRIND or {}).share or 1.0) / unit, vol, class, density, 'ground', mat_token
end

function value_of(item, profile)
    if profile == PROFILE_COMPOST then
        return heap_value(item, T.COMPOST, 'compost')
    end
    if profile == PROFILE_MANURE then
        return heap_value(item, T.MANURE, 'manure')
    end
    if profile == PROFILE_SHODDY then
        return heap_value(item, T.SHODDY, 'shoddy')
    end
    if profile == PROFILE_SAWDUST then
        return ground_value(item)
    end
    if profile == PROFILE_KINDLING then
        -- Kindling leaves mat_token nil on purpose: split wood
        -- is dry by definition and nil is the fluid curve's
        -- neutral.
        local v, size = item_kindling(item)
        return v, size, 'WOOD', nil, 'split'
    end
    return item_value(item)
end

-- ==========================================
-- THE RETORT'S LIQUID SIDE OF ONE ITEM
-- ==========================================
-- Moved out of the engine's preserved slot loop in step 4. The liquid a
-- retort gets from one item: its own curve, split across liquids by
-- class. Size and class are the ones value_of already read; frac is the
-- part of a stack this cycle consumes. Returns [currency] = amount.
-- ==========================================
-- A feed's liquids: its own row in tuning's FLUID_SPLIT_BY_MAT when its
-- material token carries one (first match wins), else its class's row in
-- FLUID_SPLIT. Flesh arrives with no token and always takes its class's.
local function split_for(class, mat_token)
    local tok = mat_token and tostring(mat_token) or nil
    if tok then
        for _, row in ipairs(T.FLUID_SPLIT_BY_MAT or {}) do
            if tok:find(row[1], 1, true) then return row[2] end
        end
    end
    return T.FLUID_SPLIT[class] or {}
end

function fluids_of(size, class, density, mat_token, whole_size, piece_share, frac)
    local out = {}
    -- ctx carries the moisture correction; see fluid_yield.
    -- Flesh arrives with a nil token by design and pays the
    -- old curve exactly.
    --
    -- Corpse pieces price the WHOLE creature and take the
    -- piece share, the additive form the solid limb already
    -- uses. Curving the pre-cut size re-inflates a piece by
    -- the exponent, x7 on a skull, and paid butchery over
    -- charring whole corpses.
    local fl
    if whole_size and piece_share then
        fl = tuning.fluid_yield(whole_size, class, density,
                 { mat_token = mat_token, creature = true }) * piece_share * frac
    else
        -- A whole corpse or remains arrives as FLESH with no token (the
        -- creature paths of item_value), which marks it a creature here;
        -- a meat item carries its material's token and burns linear.
        local creature = (mat_token == nil and class == 'FLESH') or nil
        fl = tuning.fluid_yield(size, class, density,
                 { mat_token = mat_token, creature = creature }) * frac
    end
    if fl > 0 then
        for cur, share in pairs(split_for(class, mat_token)) do
            out[cur] = fl * share
        end
    end
    return out
end

-- ==========================================
-- WRITING A BANKED TOTAL AS PRODUCTS
-- ==========================================
-- Moved out of the engine's apply_banked_yield in step 5 of the ghost
-- split: which slot writer a stream of each kind uses. ladder packs a
-- total down the ladder (charcoal, cinders, char); each writes a fixed
-- count; anything else pays whole units. The engine keeps liquid, which
-- is containers and vessels. Returns paid, wrote, as the writers do.
-- ==========================================
function write(spec, ghost, projected)
    if spec.kind == 'ladder' then
        -- spec.ladder is nil on every wood path, which selects
        -- LADDER_WOOD inside the writer.
        return write_ladder(ghost, spec.at, projected, spec.ladder)
    elseif spec.kind == 'each' then
        return write_each(ghost, spec.at, spec.n or 1, spec.name)
    end
    return write_whole_units(ghost, spec.at, projected, spec.name)
end

-- ==========================================
-- WHAT THE ENGINE ASKS OF EACH PROFILE
-- ==========================================
-- Step 6 of the ghost split: the engine branches on these traits
-- instead of naming profiles.
--   carries_tars  the feedstock rides inside preserved jugs as tars:
--                 values come from tars_in, not from the attached
--                 items, and a job swaps to its ghost only once a tar
--                 is visible, pinned to that tar.
--   drains        the job pours banks rather than burning feed: its
--                 streams are picked from what the banks hold, the key
--                 it consumes is not reported as inert feedstock, and
--                 its preserved containers enter the completion ledger.
-- A profile not listed has neither. DEFAULT_PROFILE is what a job with
-- no config is treated as, which the poll should never send.
-- ==========================================
TRAITS = {
    [PROFILE_PITCH] = { carries_tars = true },
    [PROFILE_DRAIN] = { drains = true },
}
DEFAULT_PROFILE = PROFILE_CHARCOAL

function traits(profile)
    return TRAITS[profile] or {}
end

-- ==========================================
-- THE START-UP LINE
-- ==========================================
-- Moved out of the engine's start() in step 6: the count of adaptive
-- reactions by kind and the numbers they run on, which are this
-- module's profiles and dials. configs is the engine's JIT_CONFIG.
-- ==========================================
function start_banner(configs)
    local n_char, n_ash, n_split, n_retort = 0, 0, 0, 0
    for _, c in pairs(configs or {}) do
        if     c.profile == PROFILE_KINDLING then n_split  = n_split  + 1
        elseif c.profile == PROFILE_ASH      then n_ash    = n_ash    + 1
        elseif c.liquid_slots                then n_retort = n_retort + 1
        else                                       n_char   = n_char   + 1 end
    end
    return string.format(
        'Started. %d char, %d ash, %d retort and %d split reactions'
        .. ' adaptive. Anchor %d volume = %.2f charcoal or ash,'
        .. ' %.2f liquid units in the retort at %.2f of the'
        .. ' charcoal. Charring leaves %.3f ash per charcoal,'
        .. ' ashing leaves %.3f charcoal per ash.',
        n_char, n_ash, n_retort, n_split, T.ANCHOR_VOLUME,
        T.ANCHOR_YIELD, dial('FLUID_ANCHOR_UNITS'),
        dial('RETORT_CHARCOAL_SHARE'),
        dial('ASH_FROM_CHARRING'), dial('CHARCOAL_FROM_ASHING'))
end

-- ==========================================
-- THE ENGINE'S VIEW OF THIS MODULE
-- ==========================================
-- Step 7 of the ghost split: the last things the engine took from this
-- module directly, now asked for.
--   REACTION_PREFIX           this module's adaptive reactions carry it
--   CURRENCY_MATERIAL_PREFIX  a liquid currency CUR is the inorganic
--                             named this plus CUR (a drain pours it)
--   bank()                    the module's bank, opened by making_fuel
--                             through refinish-persist-banks
--   setting(name)             a setting the engine reads, raw: EPSILON,
--                             LIQUID_STANDARD, LIQUID_STANDARD_DEFAULT,
--                             INERT_SUSPENDS_JOB
--   is_fuel_slot(e)           whether a job filter is one of this
--                             module's fuel slots, which the engine
--                             never repairs or counts as its own
-- ==========================================
REACTION_PREFIX          = 'MAKING_FUEL_RXN_'
CURRENCY_MATERIAL_PREFIX = 'MAKING_FUEL_'

function bank()
    _G.refinish_fuel_bank = _G.refinish_fuel_bank or {}
    return _G.refinish_fuel_bank
end

function setting(name)
    return T[name]
end

function is_fuel_slot(e)
    return tuning.is_fuel_slot ~= nil and tuning.is_fuel_slot(e) == true
end