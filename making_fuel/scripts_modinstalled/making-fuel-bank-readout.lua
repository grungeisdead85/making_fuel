--@ module = true
-- making-fuel-bank-readout.lua
--
-- ==========================================
-- THE SHOULDER TAP: MAKING FUEL'S ROWS
-- ==========================================
-- What Making Fuel's furnaces and workshops hold back, as rows for RM's
-- bank readout (refinish-bank-readout.lua), the panel that appears beside
-- the building sheet whenever the open building banks something.
--
-- WHY THIS EXISTS. Adaptive reactions pay whole denominations and bank
-- the remainder. On small inputs a job can complete and drop NOTHING,
-- correctly, several runs in a row. The panel sits in the player's
-- eyeline: the job finishes empty, these numbers tick up, and the
-- mechanism explains itself.
--
-- THE PANEL IS RM'S (2026-10-04). This file drew the panel itself until
-- then. Banking is not only fuel's (DF's melt keeps part bars in every
-- smelter, and those show in the same panel), so the machinery moved to
-- RM core: the frame, the bars, the flash, the resize and every lesson
-- learned building them are there now. This file keeps what is Making
-- Fuel's: which buildings bank, in what, and how each row reads. It hands
-- RM one SECTION per building through _G.refinish_bank_providers
-- (PROVIDERS, in refinish-bank-readout.lua), registered at this file's
-- load. The overlay plugin loads every module script when a world loads,
-- which is what loaded this file when it carried the widget, so nothing
-- in making_fuel.lua needs to start or stop it.
--
-- DATA SOURCE. The ghost publishes its bank at _G.refinish_fuel_bank
-- with keys BANK_<CURRENCY> under PROFILE scope. This file only ever
-- READS that table. If the ghost is not loaded the table is nil and this
-- file shows nothing, so load order cannot hurt it.
--
-- The one exception is the still's spirit, which is not the ghost's:
-- making-fuel-still.lua keeps it per still and publishes the table at
-- _G.making_fuel_spirit_carry, read here the same way, never written.
--
-- Each building shows every currency it can bank, zero included (THE
-- DISPLAY LAW, below): the retort its pyrolysis liquids, the still its
-- spirit, fractions, purses and mash, the kitchen its pitch and bitumen,
-- the mills and the farmer's workshop their straw, the glass furnaces
-- their gall.
-- ==========================================

-- ==========================================
-- WHICH FURNACES BANK, AND IN WHAT
-- ==========================================
-- Kindling appears only at the wood furnace because the split
-- reactions run there. Vanilla smelter and kiln are listed because
-- the hijacker banks their vanilla jobs into the same three pools.
-- Values are the row list for that furnace, in display order.
local ROWS_WOOD    = { 'CHARCOAL', 'ASH', 'KINDLING' }
local ROWS_GENERIC = { 'CHARCOAL', 'ASH' }

-- The smelter banks COKE and nothing else. It was on ROWS_GENERIC,
-- which showed it charcoal and ash: two rows that can never move
-- there, because a bank key is per furnace and no charring job can
-- run in a smelter. Meanwhile the one bank it does hold, filled by
-- every vanilla coking job since those went adaptive, had no row at
-- all. Metered in breeze through STEP, like every other ladder.
--
-- Ash is the second row: coking pays it as a currency and it banks
-- like the coke (coal ash, cut 2026-10-06, sat in this row before it).
local ROWS_SMELTER = { 'COKE', 'ASH' }

-- THE GLASS FURNACES bank gall (2026-10-12): clear and crystal glass
-- jobs skim off one a job, and below RM's 100% Byproduct Rate each job
-- pays its share of one into this bank (the hijacker, A FLAT BYPRODUCT
-- AT A RATE). At 100 it pays one a job and the bar sits at zero, shown
-- anyway (THE DISPLAY LAW). Both glass furnaces: gall follows the job's
-- glass, not the building (the hijacker, GLASS GALL).
local ROWS_GLASS   = { 'GALL' }

-- Enum keys are MIXED CASE, WoodFurnace not WOOD_FURNACE. A wrong
-- key here is nil, and a nil table index THROWS AT LOAD, which kills
-- the whole script silently from the overlay's point of view. That
-- is exactly how this panel failed to appear on first delivery. The
-- resolver below turns any future enum rename into a hidden row
-- instead of a dead file.
local FURNACE_ROWS = {}
local function furnace_rows(name, rows)
    local v = df.furnace_type[name]
    if v ~= nil then FURNACE_ROWS[v] = rows end
end
furnace_rows('WoodFurnace',  ROWS_WOOD)
furnace_rows('Smelter',      ROWS_SMELTER)
furnace_rows('Kiln',         ROWS_GENERIC)
furnace_rows('MagmaSmelter', ROWS_SMELTER)
furnace_rows('MagmaKiln',    ROWS_GENERIC)
furnace_rows('GlassFurnace',      ROWS_GLASS)
furnace_rows('MagmaGlassFurnace', ROWS_GLASS)

-- WORKSHOPS BANK TOO. The still and the kitchen are workshops, not
-- furnaces. Keyed on the WORKSHOP enum, resolved the same guarded way
-- as FURNACE_ROWS, so a renamed key is a hidden row rather than a dead
-- file. Still is 15 and Kitchen 19 in the enum dump.
--
-- THE STILL banks everything distilled there: its spirit, carried
-- between barrels by making-fuel-still.lua; the six fraction liquids,
-- through the 'FRACTIONS' sentinel below; coal tar's two solid
-- fractions, which crystallise and pay boulders; and both purses, pitch
-- from the two tars and bitumen from crude oil, each tar's side named
-- by the PITCH_MAT it declares.
-- THE KITCHEN banks both purses too. Its tar boil takes tar alone
-- (class TAR_ORGANIC), which declares pitch, but its coal tar boil takes
-- any TAR_INORGANIC liquid: coal tar, which declares pitch, and crude
-- oil, which declares bitumen. Its oil sand boil mints bitumen outright
-- and banks nothing.
-- THE STILL also banks the spent mash its brewing leaves (the hijacker,
-- BREW_DRINK_FROM_PLANT, MASH_SHARE_BREW), a row since 2026-10-05.
local ROWS_STILL   = { 'SPIRIT', 'FRACTIONS', 'NAPHTHALENE', 'ANTHRACENE',
                       'PITCH', 'BITUMEN', 'MASH' }
local ROWS_KITCHEN = { 'PITCH', 'BITUMEN' }
-- THE MILLS AND THE FARMER'S WORKSHOP bank straw, measured from the plant
-- milled or the fibre plant whose thread was drawn (the hijacker, STRAW
-- BY WHAT WENT IN). Until 2026-10-05 they had no set, so their bank
-- showed only once something had banked (EVERY OTHER BANK HERE).
local ROWS_STRAW   = { 'STRAW' }
-- The quern and millstone bank sawdust ground there and shoddy as well
-- (GRIND_SAWDUST_*, MAKE_SHODDY_*).
local ROWS_MILL    = { 'STRAW', 'SAWDUST' }
-- The farmer's workshop banks compost and manure as well (MAKE_COMPOST,
-- MAKE_MANURE).
local ROWS_FARMER  = { 'STRAW', 'COMPOST', 'MANURE' }
local WORKSHOP_ROWS = {}
local function workshop_rows(name, rows)
    local v = df.workshop_type[name]
    if v ~= nil then WORKSHOP_ROWS[v] = rows end
end
workshop_rows('Still',   ROWS_STILL)
workshop_rows('Kitchen', ROWS_KITCHEN)
workshop_rows('Quern',     ROWS_MILL)
workshop_rows('Millstone', ROWS_MILL)
workshop_rows('Farmers',   ROWS_FARMER)

-- Custom furnaces are matched on their building_def code instead of
-- the subtype enum. Only the retort banks today.
-- The retort's last entry is dynamic: 'LIQUID' is a sentinel that
-- EXPANDS at render time into one row per PYROLYSIS liquid, ALL of
-- them, always, zero or not, in table order so the panel reads the
-- same every time you open it. The still's 'FRACTIONS' does the same
-- for its fraction liquids. Neither is ever a bank key itself.
-- COKE joined the solid rows when coal went adaptive. Its ladder is
-- the coal one, green coke and breeze rather than char and cinders,
-- but the row is the same shape: a bank that fills between whole
-- bars. RM's panel sizes itself to the rows this file hands it, so
-- adding it here resizes the panel with no other edit.
-- The retort shows only what its own burns credit. The distillations,
-- whose fractions and purses it used to show, now run at the still:
-- see WORKSHOPS BANK TOO above.
local ROWS_RETORT = { 'CHARCOAL', 'ASH', 'COKE', 'LIQUID' }
local CUSTOM_ROWS = {
    MAKING_FUEL_RETORT = ROWS_RETORT,
}
-- THE CREDITABLE SET. A row exists only for a currency something
-- actually credits: the keys of tuning's FLUID_SPLIT, mirrored here
-- per this file's resilience doctrine. Adding a currency to
-- FLUID_SPLIT means adding it here.
--
-- COAL TAR NOW BANKS. It used to be a whole package output that only
-- ever paid outright, which is why the old note here grouped it with
-- crude, creosote, benzene and aniline as never drawing a row. Coal
-- going adaptive made TAR_COAL a FLUID_SPLIT key, and a bituminous
-- boulder credits 0.96 of a package: it banks every time and paid
-- nothing, invisibly, until this row existed. Measured on job 14.
-- Ordered by ROLE, not alphabetically, because the panel is read
-- top to bottom while a chain runs: the feedstock liquids first,
-- then what fractionating them yields, then everything that comes
-- from somewhere else entirely.
--
-- The six fraction rows arrived when FRACTION_SPLIT made the stills
-- conserve. Before that they paid one per cycle and banked nothing,
-- so there was nothing to show; now they credit fractions of a
-- package every run and a missing row hides real value.
--
-- SPLIT BY WHERE THEY BANK, since the distillations moved to the
-- still. PYRO_LIQUIDS are the retort's: the keys of tuning's
-- FLUID_SPLIT, what its burns credit. FRACTION_LIQUIDS are the still's:
-- the liquid keys of FRACTION_SPLIT, what its distillations credit.
local PYRO_LIQUIDS = {
    'TAR', 'TAR_COAL', 'OIL_CRUDE',
    'VINEGAR_WOOD',
    'OIL_BONE', 'OIL_TALLOW',
}
local FRACTION_LIQUIDS = {
    'TURPENTINE', 'CREOSOTE', 'BENZENE',
    'NAPHTHA', 'KEROSENE', 'OIL_LUBRICANT',
}
-- Compound liquid names read qualifier-first in the reactions,
-- wood tar not tar wood, and the bank keys are the reversed
-- tokens. This flips them back, with the two odd ones named.
-- CRUDE is a qualifier like the rest: OIL_CRUDE reads "crude oil",
-- the same way OIL_BONE reads "bone oil". Without it the flip does
-- not fire and the row says "oil crude".
-- LUBRICATING joins CRUDE for the same reason: OIL_LUBRICANT
-- reads 'lubricating oil', not 'oil lubricating'.
local LIQUID_QUAL = { CRUDE = true, LUBRICATING = true,
                      WOOD = true, COAL = true, PLANT = true,
                      BONE = true, SHALE = true, PEAT = true,
                      TALLOW = true }
local function liquid_label(cur)
    -- Lubricant, not lubricating oil. A lubricant IS the substance;
    -- the longer form is the refinery cut's full name and it does
    -- not fit the name column beside plant vinegar. This fires
    -- BEFORE the qualifier flip, so whether LUBRICATING sits in
    -- LIQUID_QUAL below no longer matters either way.
    if cur == 'OIL_LUBRICANT' then return 'lubricant' end
    if cur == 'VINEGAR_WOOD' then return 'wood vinegar' end
    local base, qual = cur:match('^(.*)_([A-Z]+)$')
    if qual and LIQUID_QUAL[qual] then
        local s = string.lower(qual .. ' ' .. base):gsub('_', ' ')
        return s
    end
    local s = string.lower(cur):gsub('_', ' ')
    return s
end

-- ---- THE DISPLAY LAW ----
-- Every currency a furnace type can bank renders ALWAYS, zero
-- included. The row list is the documentation of what can bank
-- there; a row that appears only when nonzero teaches nothing and
-- confuses everyone. No caps, no overflow, no filtering.
local PURSES = { 'PITCH', 'BITUMEN' }
local PURSE_SET = {}
for _, p in ipairs(PURSES) do PURSE_SET[p] = true end

-- ---- THE FOOTERS ----
-- Tables rather than inline calls, so the row arithmetic below counts
-- them instead of carrying a hand written number that goes stale the
-- first time a line is added. That is the same reason the liquid and
-- purse counts are derived.
--
-- SOLID always. LIQUID only where liquid rows are drawn, which today
-- is the retort alone. The panel explained charcoal behaviour on every
-- furnace and said nothing at all about the liquids sitting above the
-- text, which is the half a player is most likely to misread: a bar
-- that fills and never pays looks broken until you know it is waiting
-- on a vessel.
local FOOT_SOLID = {
    'small runs fill these bars between drops',
    'large runs pay charcoal and char outright',
}
-- LENGTH IS LOAD BEARING. Usable width is the frame minus its border
-- minus the Label's left inset, 42 today (the panel is RM's now,
-- refinish-bank-readout.lua, at the same 45 wide). A longer line WRAPS, the row
-- count below does not see the extra row, and the panel comes up one
-- short and grows a scrollbar. That is exactly what the first version
-- of this table did at 47 characters. The two solid footers are 40 and
-- 41, which is the band the panel was sized to; stay in it.
--
-- A footer that wraps still draws one row too few: the panel counts
-- lines, not wrapped rows, so stay in the band.
local FOOT_LIQUID = {
    'excess liquids seek more vessels or bank',
    'drain retort fills vessels with overflow',
}

-- The still's and the kitchen's, under the LENGTH IS LOAD BEARING rule
-- above: 41 and 39, 35 and 35. The still's second line is the retort's
-- own, since the still now drains the same way (making-fuel-drain-key).
local FOOT_STILL = {
    'fractions of a unit wait for the next run',
    'drain still fills vessels with overflow',
}
local FOOT_KITCHEN = {
    'each boil credits part of a boulder',
    'crude to bitumen, the tars to pitch',
}
-- The mills' and the farmer's workshop's, under the same rule: 37.
local FOOT_STRAW = {
    'each job banks part of a straw bale',
}
-- The glass furnaces', under the same rule: 37 and 36.
local FOOT_GLASS = {
    'clear and crystal glass skim off gall',
    'a lower byproduct rate banks it here',
}

-- ---- WHICH FOOTERS, PER BUILDING ----
-- Chosen per ROW SET rather than inferred from the kinds of row drawn,
-- so each building explains its own mechanism: the solid footers talk
-- about charcoal, right at a kiln and wrong at a still. Filled in below,
-- once every set exists.
local FOOTERS = {}

-- A building that banks nothing but can carry a tank, the metalsmith's
-- forge, shows the tank line alone (the glass furnace did too until it
-- banked gall, 2026-10-12; its tank line now draws above its gall row,
-- as every set's does). An EMPTY set
-- rather than nil, because nil means this file shows nothing there.
local ROWS_TANK_ONLY = {}

-- Every set's footers. The five sets that existed before keep exactly
-- the footers they drew then; the still and the kitchen carry their own.
FOOTERS[ROWS_WOOD]      = { FOOT_SOLID }
FOOTERS[ROWS_GENERIC]   = { FOOT_SOLID }
FOOTERS[ROWS_SMELTER]   = { FOOT_SOLID }
FOOTERS[ROWS_RETORT]    = { FOOT_SOLID, FOOT_LIQUID }
FOOTERS[ROWS_TANK_ONLY] = {}
FOOTERS[ROWS_STILL]     = { FOOT_STILL }
FOOTERS[ROWS_KITCHEN]   = { FOOT_KITCHEN }
FOOTERS[ROWS_STRAW]     = { FOOT_STRAW }
FOOTERS[ROWS_FARMER]    = { FOOT_STRAW }
FOOTERS[ROWS_MILL]      = { FOOT_STRAW }
FOOTERS[ROWS_GLASS]     = { FOOT_GLASS }

-- ==========================================
-- WHAT A BUILDING BANKS
-- ==========================================
-- The row set for a building, or nil when it neither banks nor carries a
-- tank. pcall wrapped: a nil anywhere means show nothing, never an error.
local function rows_for(bld)
    local ok, rows = pcall(function()
        if not bld then return nil end
        local banked = nil
        if bld:getType() == df.building_type.Furnace then
            if bld.type == df.furnace_type.Custom then
                local def = df.building_def.find(bld.custom_type)
                banked = def and CUSTOM_ROWS[def.code] or nil
            else
                banked = FURNACE_ROWS[bld.type]
            end
        elseif bld:getType() == df.building_type.Workshop then
            banked = WORKSHOP_ROWS[bld.type]
        end
        if banked then return banked end
        -- Banks nothing, but a fitted tank is still worth showing: the
        -- metalsmith's forge, which is a workshop rather than a furnace
        -- (and the glass furnace until it banked gall, 2026-10-12). Read
        -- off the same table tank_line reads.
        local tanks = _G.making_fuel_tanks
        if tanks and tanks[bld.id] then return ROWS_TANK_ONLY end
        return nil
    end)
    if not ok then return nil end
    return rows
end

-- One currency's bank at one building.
local function bank_value(currency, bld)
    -- ---- THE STILL'S SPIRIT ----
    -- Not the ghost's bank: the still watcher keeps it per still and
    -- publishes the table (see DATA SOURCE).
    if currency == 'SPIRIT' then
        local carry = _G.making_fuel_spirit_carry
        return (carry and bld and tonumber(carry[bld.id])) or 0
    end

    local bank = _G.refinish_fuel_bank
    if not bank then return 0 end

    -- Banks are per building: 'BANK_<currency>@<building id>', the same
    -- key format the ghost and the hijacker write.
    if bld then
        local v = bank['BANK_' .. currency .. '@' .. tostring(bld.id)]
        if v then return tonumber(v) or 0 end
        -- A building that has never banked reads zero rather than
        -- falling through to a stale global balance.
        return 0
    end

    -- No building identified: the unscoped key, which is what a job
    -- with no holder writes.
    return tonumber(bank['BANK_' .. currency]) or 0
end

-- Purses read their own keys directly: the ghost routes by product
-- side now, BANK_PITCH and BANK_BITUMEN, and the transitional per
-- tar fold is gone with the keys it folded.
local function purse_value(cur, bld)
    return bank_value(cur, bld)
end

-- ==========================================
-- THE FUEL TANK LINE
-- ==========================================
-- The top row on a building with a burner fitted, and nothing anywhere
-- else, so a building without a tank loses no row to it. nil when there
-- is nothing to draw.
--
-- Read straight off _G.making_fuel_tanks, which making-fuel-tank-fuel
-- publishes for exactly this: no reqscript on a per frame path.
--
-- The cost of a job is MIRRORED from tuning, the same way this file
-- mirrors CINDERS_PER_CHARCOAL and BREEZE_PER_COKE rather than reading
-- them. It is FUEL_BULK_PER_SMELTING, 4 today. If that moves, this
-- moves with it.
local TANK_UNITS_PER_JOB = 4

local function tank_line(bld)
    local tanks = _G.making_fuel_tanks
    if not (tanks and bld) then return nil end
    local t = tanks[bld.id]
    if not t then return nil end

    local units = tonumber(t.units) or 0
    local jobs  = math.floor(units / TANK_UNITS_PER_JOB)

    -- ---- FULLNESS, NOT CHARGE ----
    -- The jobs field already says what the charge is worth, so the
    -- number shows how FULL the tank is: volume over capacity. It used
    -- to show the charge, and that read as over capacity whenever light
    -- fuel was in the mix. MEASURED: a tank at exactly 166 of 166 volume
    -- showed 169, because a light unit carries four charge in one volume
    -- while capacity is a volume (see HOW MUCH A TANK HOLDS in
    -- making-fuel-tank-fuel.lua).
    --
    -- Counted the way a fill counts room, floor(capacity - volume), so
    -- the panel reads full exactly when the tank refuses another unit.
    -- A mixture burns volume down in fractions, and 165.4 has no room
    -- for a whole unit, so it must read 166/166, not 165/166.
    --
    -- Capacity comes from tank-fuel's own capacity(), read off the
    -- vanilla cauldron, through the api it publishes. Without the api
    -- the charge is shown as before.
    local fill = tostring(units)
    pcall(function()
        local api = _G.making_fuel_tank_api
        local cap = api and api.capacity and api.capacity()
        if cap then
            local volume = tonumber(t.volume) or units
            local room   = math.max(0, math.floor(cap - volume))
            fill = string.format('%d/%d', cap - room, cap)
        end
    end)

    -- Same columns as a bank row: the 18 wide name, then a 12 wide
    -- field where a bank row draws its bar, then the fill. 40 of 43
    -- usable columns.
    local text = string.format('%-18s %-12s  %7s',
        'fuel tank',
        string.format('%d job%s', jobs, jobs == 1 and '' or 's'),
        fill)

    -- Red the moment the tank can no longer pay a whole job, because
    -- that is exactly when this furnace goes back to collecting solid
    -- fuel. Cyan otherwise, so the tank never reads as a bank row.
    local pen = (units >= TANK_UNITS_PER_JOB) and COLOR_LIGHTCYAN
        or COLOR_LIGHTRED
    return { t = text, p = pen }
end

-- ==========================================
-- HOW EACH ROW READS
-- ==========================================
-- ---- WHAT THE PANEL TEACHES ----
-- The bank is the REMAINDER PURSE, not the product source. A completing
-- job pays what its inputs are worth PLUS this purse, greedily in the
-- largest coins: char boulder 4, charcoal 1, cinder a quarter; ash and
-- kindling in wholes. So the purse can never hold a full coin between
-- jobs, big drops are explained by big inputs, and the footer carries
-- that whole model.
--
-- Mash and kitchen cinders are hijacker chance spawns, not bank draws.
-- They are deliberately absent; putting them here would teach a
-- mechanism that does not exist.
--
-- ---- ROWS ARE THE NEXT DROP, NOT THE POOL ----
-- A bar labelled with the pool that fills toward a different item
-- teaches nothing. Each row is named for the exact thing that will fall
-- out of the building and counts toward it. The pool names appear
-- nowhere; the player never needed them.
--
-- STEP is the row's unit in bank terms. Charcoal banks in charcoal but
-- pays in cinders at a quarter each, so a raw 0.43 charcoal shows as
-- 1.74 cinders, and 4.00 is a charcoal. COKE MIRRORS CHARCOAL: both
-- ladders bank in their middle rung and pay their fraction in the sub
-- unit, so both rows are metered in that sub unit or the number lies
-- about what the next payout will be. 0.25 is 1 / BREEZE_PER_COKE and
-- 1 / CINDERS_PER_CHARCOAL, mirrored from tuning; if either constant
-- moves, its step here moves with it. ASH, ASH_COAL and the two solid
-- fractions have no sub-unit rung, so they count toward a whole one.
-- SPIRIT counts toward one whole unit of the ethanol that will go into
-- the next vessel. Liquids and purses step in wholes.
local STEP = { CHARCOAL = 0.25, ASH = 1.0, KINDLING = 1.0, COMPOST = 1.0, MANURE = 1.0, SHODDY = 1.0, SAWDUST = 1.0,
               COKE = 0.25, ASH_COAL = 1.0,
               NAPHTHALENE = 1.0, ANTHRACENE = 1.0,
               SPIRIT = 1.0 }
local NEXT = { CHARCOAL = 'cinder',
               ASH      = 'ash',
               KINDLING = 'kindling',
               COMPOST  = 'compost',
               MANURE   = 'manure',
               SHODDY   = 'shoddy',
               SAWDUST  = 'sawdust',
               COKE     = 'breeze',
               ASH_COAL = 'coal ash',
               NAPHTHALENE = 'naphthalene',
               ANTHRACENE  = 'anthracene',
               SPIRIT      = 'ethanol',
               GALL        = 'gall' }

-- One currency as a bar row for RM's panel. The value is the bank in the
-- row's own unit, so 1.00 is one of whatever the row pays. FULL is when
-- the row holds output earned and waiting: raw at or past one cinder for
-- charcoal, one whole otherwise. That is the threshold this panel has
-- always turned rows green at, kept exactly.
local FULL_AT = { CHARCOAL = 0.25, ASH = 1.0, KINDLING = 1.0, COMPOST = 1.0, MANURE = 1.0, SHODDY = 1.0, SAWDUST = 1.0 }
local function bar_row(cur, bld)
    local step = STEP[cur] or 1.0
    local label = NEXT[cur]
        or (PURSE_SET[cur] and string.lower(cur))
        or liquid_label(cur)
    local raw = PURSE_SET[cur] and purse_value(cur, bld)
        or bank_value(cur, bld)
    return { key = 'MAKING_FUEL:' .. cur, label = label, value = raw / step,
             full = raw >= (FULL_AT[cur] or 1.0) }
end

-- The panel's title for a row set: the still is a workshop, not a
-- furnace, and banks spirit, not fuel.
local function title_for(rows)
    if rows == ROWS_STILL then return 'still bank' end
    if rows == ROWS_KITCHEN then return 'kitchen bank' end
    if rows == ROWS_STRAW or rows == ROWS_FARMER or rows == ROWS_MILL then return 'workshop bank' end
    return 'furnace bank'
end

-- ==========================================
-- THE SECTION, HANDED TO RM
-- ==========================================
-- One section for the open building, or nil: the tank line first where a
-- tank is fitted, then the set's rows in order, the dynamic sentinels
-- expanded (every pyrolysis liquid for 'LIQUID', every fraction for
-- 'FRACTIONS', zero or not, in table order so the panel reads the same
-- every time), then the set's footers. Nothing at all without the
-- ghost's bank, as the panel always behaved.
-- ---- EVERY OTHER BANK HERE (2026-10-05) ----
-- The sets above list what each furnace and workshop banks by its type,
-- zero included (THE DISPLAY LAW). A bank keyed to a building no set
-- lists showed nowhere: straw at the quern, millstone and farmer's
-- workshop, mash at the still, anything a later job banks. So after its
-- set, a building shows every other BANK_<currency>@<its id> the bank
-- holds, and only those that exist: one that banks nothing extra shows
-- nothing extra, and one with no set at all gets a section only when it
-- banks. Each reads like any row: a share of the next whole item.
-- Straw and mash were the first such banks and have sets of their own
-- since 2026-10-05 (THE MILLS AND THE FARMER'S WORKSHOP, THE STILL), so
-- no building that banks is blank until it does; this catches only what
-- a later job banks that no set lists yet.
local function other_currencies(bld, listed)
    local bank = _G.refinish_fuel_bank
    local out = {}
    if not (bank and bld) then return out end
    local suffix = '@' .. tostring(bld.id)
    pcall(function()
        for k in pairs(bank) do
            if type(k) == 'string' and k:sub(-#suffix) == suffix then
                local cur = k:match('^BANK_(.+)@%d+$')
                if cur and not listed[cur] then out[#out + 1] = cur end
            end
        end
    end)
    table.sort(out)
    return out
end

-- A building with no set of its own is titled by what it is.
local function other_title(bld)
    local t = 'workshop bank'
    pcall(function()
        if bld:getType() == df.building_type.Furnace then t = 'furnace bank' end
    end)
    return t
end

local function section(bld)
    if not _G.refinish_fuel_bank then return nil end
    local rows = rows_for(bld)
    -- listed: every currency the set shows, sentinels expanded, so the
    -- other banks below never repeat one.
    local out, listed = {}, {}
    if rows then
        local tl = tank_line(bld)
        if tl then out[#out + 1] = { key = 'MAKING_FUEL:TANK', text = tl.t, pen = tl.p } end
        for _, cur in ipairs(rows) do
            if cur == 'LIQUID' then
                for _, c in ipairs(PYRO_LIQUIDS) do
                    listed[c] = true
                    out[#out + 1] = bar_row(c, bld)
                end
            elseif cur == 'FRACTIONS' then
                for _, c in ipairs(FRACTION_LIQUIDS) do
                    listed[c] = true
                    out[#out + 1] = bar_row(c, bld)
                end
            else
                listed[cur] = true
                out[#out + 1] = bar_row(cur, bld)
            end
        end
    end
    for _, cur in ipairs(other_currencies(bld, listed)) do
        out[#out + 1] = bar_row(cur, bld)
    end
    if #out == 0 then return nil end
    -- The footers this building's set carries (WHICH FOOTERS, PER
    -- BUILDING, above), each building explaining its own mechanism.
    local foot = {}
    for _, block in ipairs((rows and FOOTERS[rows]) or {}) do
        for _, s in ipairs(block) do foot[#foot + 1] = s end
    end
    return { title = rows and title_for(rows) or other_title(bld), rows = out,
             footers = foot }
end

-- ---- REGISTERED WITH RM'S PANEL ----
-- Order 10: Making Fuel's rows come first, so at a smelter the fuel rows
-- head the panel and the part bars follow.
_G.refinish_bank_providers = _G.refinish_bank_providers or {}
_G.refinish_bank_providers.making_fuel = { order = 10, fn = section }

-- For the mock tests.
_G.making_fuel_bank_section = section