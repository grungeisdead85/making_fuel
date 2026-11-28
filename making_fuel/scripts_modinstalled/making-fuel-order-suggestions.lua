--@ module = true
-- making-fuel-order-suggestions.lua
-- ==========================================
-- FUEL SUGGESTIONS ON THE WORK ORDER CONDITIONS SCREEN
-- ==========================================
-- DF lists Suggested conditions at the foot of a work order's conditions
-- screen, each with its own add button, and for an order whose jobs burn
-- fuel one of them is refined coal: a BAR of builtin COAL, greater than
-- the order's amount. A condition on builtin coal says nothing about the
-- fort's fuel: the coal watcher's convert() leaves none in the world but
-- the menu key, a caravan's unbought goods and a bar a job holds until
-- the job lets go (making-fuel-coal-watcher.lua). This script swaps that
-- suggestion, in DF's own list, for the fuel suggestions of the order's
-- building, and DF does the rest: it draws them, and its add button
-- copies one onto the order.
--
-- Decided 2026-10-12:
--   * the refined coal suggestion is swapped for FUEL, FUEL_SMELTING and
--     FUEL_LIQUID suggestions, each with its own tier, rather than one
--     loose "fuel at least 1";
--   * what is suggested follows the building the order's jobs run at,
--     not all three on every order; FUEL not counting liquid fuel is fine;
--   * every suggestion compares greater than, the gate DF gives refined
--     coal;
--   * the suggestions live in DF's own list; a panel of DFHack's own on
--     that screen is not acceptable in their place.
--
-- For an order DF suggests refined coal greater than N:
--   smelter, glass furnace, forge (FUEL_TIERS in making-fuel-tuning.lua)
--     FUEL_SMELTING   N, bars only: the tier's own item floor
--   every other building that burns fuel
--     FUEL            N x FUEL_BULK_PER_SMELTING: a bulk job burns four
--     FUEL_SMELTING   N: one finished fuel a job
--   and, wherever a tank can be fitted (making-fuel-tank-fuel.lua)
--     FUEL_LIQUID     N: a unit of kerosene, the tank's anchor, is a job
-- N is the amount DF wrote into its own refined coal suggestion: the
-- order's total, 10 on a 10 job order (MEASURED 2026-10-12).
--
-- MEASURED 2026-10-12 (making-fuel-condition-probe.lua): a condition
-- counts stack units, not items. The fort held 247 FUEL items and 306
-- units; "at least 305" was satisfied and "at least 306" was not, DF's
-- count sitting one unit under the probe's. FUEL is the union: 306 was
-- FUEL_SMELTING's 149 and FUEL_BULK's 157.
--
-- ---- HOW DF'S LIST WORKS ----
-- MEASURED 2026-10-12, DF 53.16 (making-fuel-suggestion-probe.lua):
--   * The list is suggested_item_condition on the conditions screen
--     (df.global.game.main_interface.info.work_orders.conditions), and it
--     is a list of POINTERS to conditions, 8 bytes an entry: three
--     suggestions held 24 bytes, each entry pointing at a live 152-byte
--     condition. DFHack's map (df-structures,
--     work_orders_conditions_interfacest) declares a list of whole
--     conditions instead, so through DFHack it reads 24 bytes as 0
--     entries. Growing it through DFHack crashed DF
--     (crash_2026-10-12-10-29-11.txt): DFHack's vector code moved the
--     "entries" across in 152-byte steps and never met the end of a
--     24-byte list. NEVER touch the list through DFHack's own reference
--     to that field: not its length, its entries, resize or insert. It is
--     reached through a reference of the right type instead (THE LIST,
--     TYPED RIGHT).
--   * Each suggestion is a whole condition, DF's own allocation, laid out
--     as DFHack maps a condition: DF allocates 152 bytes for one, DFHack's
--     size, measured on 42 conditions over 23 orders with three controls
--     matching to the byte.
--   * DF builds the list when the screen opens: on reopening, the same
--     room held three new conditions at new addresses. It did not change
--     in over 3,000 frames open, nor when a suggestion was added.
--   * DF's add button COPIES the suggestion onto the order: the order's
--     new condition sat at an address the list never held, and the
--     suggestion stayed in the list.
--
-- ---- THE SWAP ----
-- Every fuel suggestion is first built in full on a condition of this
-- script's own, df.manager_order_condition_item:new() (DF's own size:
-- HOW DF'S LIST WORKS), so a write that fails, fails on a condition DF
-- has never seen. The second and later ones are then inserted after DF's
-- refined coal entry, and that entry is rewritten in place as the first,
-- every field written (write_entry), so it stays DF's own allocation. The
-- condition built for the first was only its proof, and is freed.
-- Inserting comes before rewriting, so the likeliest failure, the first
-- insert, leaves the list exactly as DF made it.
--
-- DF holds the inserted conditions from then on as it holds its own
-- suggestions: its add button copies one onto the order, and the list is
-- built afresh at the next opening. Handing DF a condition built with new
-- is the hand-over DFHack's orders plugin makes, building conditions with
-- new and giving them to an order (orders.cpp). Whether DF frees the
-- inserted ones at the rebuild is not measured; if it does not, 152 bytes
-- an opening stay allocated. Nothing is written to the order.
--
-- Only DF's fuel suggestion is swapped: a BAR of builtin COAL of any
-- variety (mat_index -1), with no class, naming no reaction and holding
-- nothing. A suggestion made from a coal REAGENT (pig iron, steel) is not
-- measured; should DF list one in the same shape, only the first such
-- entry of each build is swapped and the next is left as DF made it.
--
-- ---- WHEN ----
-- Every frame, paused or not, since the work orders screen is mostly used
-- paused ('frames' are raw FPS: Lua API.txt, dfhack.timeout): one read of
-- whether the conditions screen is open and, while it is, a look at its
-- handful of suggestions. Each build is swapped once. The entry this
-- script rewrote is remembered by address, and a build counts as new when
-- that entry is gone from the list or no longer carries its class (a new
-- condition can be handed the address of a freed one). A swap that fails
-- is said once and not tried again until the screen next opens.
--
-- Started and stopped by making_fuel.lua with the module's other
-- background scripts.
-- ==========================================

local repeatUtil = require('repeat-util')
local REPEAT_KEY = 'making_fuel_order_suggestions'

-- ---- LOG IDENTITY, DECLARED HERE ----
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'ORDER_SUGGESTIONS'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

-- Class names, the bulk rate and the tiers, from the file that owns them.
-- Read at each swap, never copied, so a swap suggests whatever T holds
-- then. Without the file the shipped values stand in.
local tuning = nil
pcall(function() tuning = reqscript('making-fuel-tuning') end)
local function T() return (tuning and tuning.T) or {} end

-- ---- THE STATE ----
-- Kept in _G, so the console's status command, which runs the file
-- afresh, sees what the running watch holds. nil while stopped.
--   w           the conditions screen: DF's own struct, at a fixed place,
--               so found once
--   entry       the address of the entry this build's swap rewrote, or
--               nil until a build is swapped
--   class       the class that entry was given
--   failed      a swap failed this opening: said once, not tried again
--               until the screen next opens
--   swaps       builds swapped this session
--   said        reasons already said this session (once(), below)
local STATE_KEY = 'making_fuel_order_suggestions_state'

-- A list longer than this is not a suggestion list.
local MAX_ENTRIES = 32

-- ==========================================
-- LOG FUNNEL
-- ==========================================
-- Every line goes through RM's funnel to the log on disk, in the grammar
-- the log panel reads. TYPE: DETAIL for a swap made and for an order with
-- nothing to swap, WARNING when the screen or its list is not what this
-- script was built against, ERROR for a failed swap or a fault in the
-- watch. No console prints: a print only answers a typed command.
-- ==========================================
local function log(typ, msg, subject)
    if not _G.refinish_log_event then return end
    local line
    if rlog then
        line = rlog.compose(LOG_SYS, LOG_SUB, subject, typ, msg)
    else
        -- The composer failed to load. Same grammar, unsanitised.
        line = string.format('%s %s %s %s | %s', LOG_SYS, LOG_SUB,
            tostring(subject or '-'), tostring(typ or 'UNTYPED'), tostring(msg))
    end
    _G.refinish_log_event(line)
end

-- ---- SAID ONCE ----
-- A watch that passes an opening by and a watch that has stopped working
-- look the same from outside, so each reason for doing nothing is said,
-- once a session per key, rather than left silent or said every frame.
local function once(st, key, typ, msg, subject)
    if st.said[key] then return end
    st.said[key] = true
    log(typ, msg, subject)
end

-- ==========================================
-- THE TIERS
-- ==========================================
-- FUEL_LIQUID is making-fuel-tank-fuel.lua's CLASS_ANY, the union of the
-- light and heavy liquid fuels. It is a local there, so it is named here.
local LIQUID_CLASS = 'FUEL_LIQUID'

local function classes()
    return {
        smith  = T().FUEL_SMITH_CLASS or 'FUEL_SMELTING',
        fuel   = T().FUEL_CLASS or 'FUEL',
        liquid = LIQUID_CLASS,
    }
end

-- ---- THE GATE: GREATER THAN ----
-- Decided 2026-10-12: every fuel suggestion compares "greater than", the
-- gate DF's own refined coal suggestion carries. Read by name off the
-- comparison enum (df-structures df.workquota.xml, logic_condition_type:
-- NONE -1, AtLeast 0, AtMost 1, GreaterThan 2), with 2 standing in should
-- the name not resolve. DF's refined coal suggestion read compare_type 2
-- (making-fuel-suggestion-probe.lua, 2026-10-12).
local GREATER_THAN = 2
pcall(function()
    local v = df.logic_condition_type.GreaterThan
    if type(v) == 'number' then GREATER_THAN = v end
end)

-- ---- WHERE A TANK CAN BE FITTED ----
-- Mirrored from making-fuel-tank-fuel.lua, where NO_TANK and tankable()
-- are locals: every furnace but these, plus the metalsmith's forge.
-- Names as building_name gives them there and in making-fuel-access.lua.
local NO_TANK = {
    WoodFurnace       = true,
    MagmaSmelter      = true,
    MagmaGlassFurnace = true,
    MagmaKiln         = true,
    MagmaForge        = true,
    MAKING_FUEL_RETORT = true,
}

local function tankable(name, is_furnace)
    if not name or NO_TANK[name] then return false end
    if is_furnace then return true end
    return name == 'MetalsmithsForge'
end

-- ==========================================
-- WHICH BUILDING
-- ==========================================
-- The building an order's jobs run at, named the way building_name names
-- a building in making-fuel-access.lua and making-fuel-tank-fuel.lua, so
-- FUEL_TIERS and NO_TANK read it alike: furnace_type or workshop_type
-- names in mixed case, a custom building by its raw code. Each returns
-- the name and whether the building is a furnace, or nil.

-- One name for any building, vanilla or custom, as making-fuel-tank-fuel
-- names it. The building's CLASS picks the enum, or a workshop entry
-- silently captures a furnace. The custom def is found by its id
-- (df.building_def.find), as making-fuel-drain-key.lua finds the retort.
local function building_name(b)
    local name, furnace = nil, false
    pcall(function()
        local cls = b:getType()
        if cls == df.building_type.Furnace then
            furnace = true
            if b.type == df.furnace_type.Custom then
                name = df.building_def.find(b.custom_type).code
            else
                name = tostring(df.furnace_type[b.type])
            end
        elseif cls == df.building_type.Workshop then
            if b.type == df.workshop_type.Custom then
                name = df.building_def.find(b.custom_type).code
            else
                name = tostring(df.workshop_type[b.type])
            end
        end
    end)
    return name, furnace
end

-- ---- WHICH REACTION ----
-- One lookup, not one walk, as making-fuel-tank-fuel.lua finds its clones
-- (ONE LOOKUP, NOT ONE WALK, there): RM's resolver keeps an index of
-- reactions by code (_G.refinish_find_reaction, refinish-resolve.lua),
-- loaded once if it is not yet, and its answer is taken, found or not.
-- The walk is the fallback for a session without the resolver: 38 ms
-- over 103,543 reactions (MEASURED 2026-09-30, there), once a swap.
local resolver_tried = false
local function find_reaction(code)
    local f = _G.refinish_find_reaction
    if not f and not resolver_tried then
        resolver_tried = true
        pcall(reqscript, 'refinish-resolve')
        f = _G.refinish_find_reaction
    end
    if f then
        local ok, rxn = pcall(f, code)
        if ok then return rxn end
    end
    local hit = nil
    pcall(function()
        for _, rxn in ipairs(df.global.world.raws.reactions.reactions) do
            if rxn.code == code then
                hit = rxn
                return
            end
        end
    end)
    return hit
end

-- A reaction's building, read off reaction.building (df-structures
-- df.reaction.xml: parallel type, subtype and custom vectors), first
-- building only, which for a module reaction is its only one.
local function reaction_building(code)
    local rxn = find_reaction(code)
    if not rxn then return nil, false end
    local name, furnace = nil, false
    pcall(function()
        local bt = rxn.building
        if #bt.type == 0 then return end
        local t, sub, custom = bt.type[0], bt.subtype[0], bt.custom[0]
        if t == df.building_type.Furnace then
            furnace = true
            if sub == df.furnace_type.Custom then
                name = df.building_def.find(custom).code
            else
                name = tostring(df.furnace_type[sub])
            end
        elseif t == df.building_type.Workshop then
            if sub == df.workshop_type.Custom then
                name = df.building_def.find(custom).code
            else
                name = tostring(df.workshop_type[sub])
            end
        end
    end)
    return name, furnace
end

-- A hardcoded job names no reaction, so its building is read off the job
-- and its material. Every vanilla kiln job is a reaction (MAKE_PEARLASH,
-- MAKE_QUICKLIME, the clay goods and the glazes: vanilla_raws_reference,
-- reaction_other.txt), and the wood furnace and the magma buildings burn
-- no fuel (making-fuel-tank-fuel.lua, WHO MAY CARRY A TANK), so a
-- hardcoded job DF suggests fuel for is the smelter's (smelting ore,
-- melting metal), the glass furnace's (raw glass, and anything of green,
-- clear or crystal glass) or the forge's (anything of metal). Anything
-- else is left unnamed and takes the unlisted set, with no liquid.
local function hardcoded_building(o)
    local name, furnace = nil, false
    pcall(function()
        local jt = o.job_type
        if jt == df.job_type.SmeltOre or jt == df.job_type.MeltMetalObject then
            name, furnace = 'Smelter', true
            return
        end
        if jt == df.job_type.MakeRawGlass then
            name, furnace = 'GlassFurnace', true
            return
        end
        local mt = o.mat_type
        if mt == df.builtin_mats.GLASS_GREEN or mt == df.builtin_mats.GLASS_CLEAR
           or mt == df.builtin_mats.GLASS_CRYSTAL then
            name, furnace = 'GlassFurnace', true
            return
        end
        local info = dfhack.matinfo.decode(mt, o.mat_index)
        if info and info.material and info.material.flags.IS_METAL then
            name = 'MetalsmithsForge'
        end
    end)
    return name, furnace
end

-- The order's own workshop first, when it is tied to one (workshop_id,
-- DF's forced building); else its reaction's building; else, for a
-- hardcoded job, what the job and its material say.
local function building_of(o)
    local b = nil
    pcall(function()
        if o.workshop_id >= 0 then b = df.building.find(o.workshop_id) end
    end)
    if b then
        local name, furnace = building_name(b)
        if name then return name, furnace end
    end
    local code = ''
    pcall(function() code = tostring(o.reaction_name or '') end)
    if code ~= '' then return reaction_building(code) end
    return hardcoded_building(o)
end

-- ==========================================
-- THE SUGGESTIONS
-- ==========================================
-- The suggestions for an order, in the order they are listed: the tiers
-- in the header, for its building. n is the amount DF wrote into its own
-- refined coal suggestion. item_type is a df.item_type name, or nil for
-- any item. Whole numbers only: compare_val is an integer, and so is
-- what the log prints.
local function specs_for(n, name, is_furnace)
    local cls = classes()
    local per = tonumber(T().FUEL_BULK_PER_SMELTING) or 4
    local tier = name and (T().FUEL_TIERS or {})[name] or nil
    n = math.floor(n)
    local specs = {}
    if tier then
        specs[#specs + 1] = { class = tier.class or cls.smith,
            item_type = tier.item_type, val = n }
    else
        specs[#specs + 1] = { class = cls.fuel,  val = math.floor(n * per) }
        specs[#specs + 1] = { class = cls.smith, val = n }
    end
    if tankable(name, is_furnace) then
        specs[#specs + 1] = { class = cls.liquid, val = n }
    end
    return specs
end

local function spec_text(specs)
    local out = {}
    for _, s in ipairs(specs) do
        out[#out + 1] = string.format('%s%s > %d', s.class,
            s.item_type and (' ' .. s.item_type) or '', s.val)
    end
    return table.concat(out, ', ')
end

-- One suggestion, every field written, in the shape DF gives a condition
-- made by hand (MEASURED 2026-10-12: any item type, any material, flags
-- 0, every other filter -1), with the class, the tier's item floor where
-- it has one, the amount, and the gate. Nothing is left to a fresh
-- entry's defaults: df-structures gives mat_type, metal_ore, reaction_id
-- and dye_color no init-value, so they are not trusted to start at -1.
-- flags1 to flags3 are bitfields, flags4 and flags5 plain integers
-- (df.workquota.xml).
local function write_entry(e, s)
    e.compare_type   = GREATER_THAN
    e.compare_val    = s.val
    e.item_type      = s.item_type and df.item_type[s.item_type] or -1
    e.item_subtype   = -1
    e.mat_type       = -1
    e.mat_index      = -1
    e.flags1.whole   = 0
    e.flags2.whole   = 0
    e.flags3.whole   = 0
    e.flags4         = 0
    e.flags5         = 0
    e.reaction_class = s.class
    e.has_material_reaction_product = ''
    e.metal_ore      = -1
    e.min_dimension  = -1
    e.contains:resize(0)
    e.reaction_id    = -1
    e.has_tool_use   = -1
    e.dye_color      = -1
end

-- ==========================================
-- THE LIST, TYPED RIGHT
-- ==========================================
-- DFHack's own reference to suggested_item_condition is used for its
-- address and nothing else (HOW DF'S LIST WORKS). The order's own
-- condition list is the type DF's suggestion list really is, a list of
-- pointers to conditions, and df.reinterpret_cast hands back a reference
-- of the same type as a reference it is given, at the address it is
-- given (DFHack's LuaWrapper.cpp, meta_reinterpret_cast: a reference as
-- the first argument lends its metatable). So the suggestion list is
-- read and grown as a pointer list, with DFHack's own pointer list code
-- (DataIdentity.h, stl_ptr_vector_identity: an insert is
-- std::vector<void*>::insert).
--
-- Its three words (first entry, end of entries, end of room) are checked
-- raw first: in order, and a whole number of 8-byte entries, as
-- measured. Anything else is not the list this script was built against,
-- and it is left alone: nil and the reason. A list with no room at all
-- is nil and no reason: DF listed nothing.
local function list_view(w)
    local _, addr = w.suggested_item_condition:sizeof()
    local p = df.reinterpret_cast('uintptr_t', addr)
    local first, last, room_end = p[0], p[1], p[2]
    if first == 0 and last == 0 then return nil end
    if not (first > 0 and first <= last and last <= room_end) then
        return nil, 'its three words are out of order'
    end
    if (last - first) % 8 ~= 0 then
        return nil, string.format('its %d bytes are not whole 8-byte entries', last - first)
    end
    if (last - first) // 8 > MAX_ENTRIES then
        return nil, string.format('it holds more than %d entries', MAX_ENTRIES)
    end
    return df.reinterpret_cast(w.wq.item_conditions, addr)
end

-- DF's fuel suggestion: a BAR of builtin COAL of any variety, with no
-- class, naming no reaction and holding nothing, the shape of every
-- refined coal suggestion measured (making-fuel-suggestion-probe.lua).
local function is_fuel_coal(c)
    local hit = false
    pcall(function()
        hit = c.item_type == df.item_type.BAR and c.item_subtype == -1
            and c.mat_type == df.builtin_mats.COAL and c.mat_index == -1
            and c.reaction_id == -1 and #c.contains == 0
            and tostring(c.reaction_class) == ''
    end)
    return hit
end

-- The swap itself (THE SWAP). Returns the address of DF's entry, now the
-- first fuel suggestion, the class it was given, the building, and what
-- was listed.
local function swap(o, view, at)
    local coal = view[at]
    local name, furnace = building_of(o)
    local specs = specs_for(coal.compare_val, name, furnace)

    -- ---- BUILT FIRST, EVERY ONE ----
    local made = {}
    local ok, err = pcall(function()
        for k = 1, #specs do
            made[k] = df.manager_order_condition_item:new()
            write_entry(made[k], specs[k])
        end
    end)
    -- Frees the built conditions from k on: none of them is in the list.
    local function free_from(k)
        for i = k, #made do pcall(function() made[i]:delete() end) end
    end
    if not ok then
        free_from(1)
        error(err, 0)
    end

    -- ---- INSERTED AFTER DF'S ENTRY, IN ORDER ----
    -- Once in the list a condition is DF's, so a failure frees only the
    -- ones not yet inserted, and the proof.
    for k = 2, #made do
        local ok_i, err_i = pcall(function() view:insert(at + k - 1, made[k]) end)
        if not ok_i then
            free_from(k)
            pcall(function() made[1]:delete() end)
            error(err_i, 0)
        end
    end

    -- ---- DF'S ENTRY BECOMES THE FIRST ----
    -- The same writes made[1] took without fault, so the proof goes after.
    write_entry(coal, specs[1])
    pcall(function() made[1]:delete() end)
    local _, addr = coal:sizeof()
    return addr, specs[1].class, name, specs
end

-- ==========================================
-- THE WATCH
-- ==========================================
local function window()
    local w = nil
    pcall(function() w = df.global.game.main_interface.info.work_orders.conditions end)
    return w
end

-- This build's swap still stands: the entry it rewrote is in the list
-- and still carries the class it was given.
local function standing(st, view)
    if not st.entry then return false end
    for i = 0, #view - 1 do
        local c = view[i]
        if c then
            local _, a = c:sizeof()
            if a == st.entry then
                return tostring(c.reaction_class) == st.class
            end
        end
    end
    return false
end

-- "Order 61 MAKING_FUEL_RXN_BOIL_BONE_GLUE", or the job type's name for
-- a hardcoded job, for the log.
local function order_text(o)
    local s = 'An order'
    pcall(function()
        local what = tostring(o.reaction_name)
        if what == '' then what = tostring(df.job_type[o.job_type]) end
        s = string.format('Order %d %s', o.id, what)
    end)
    return s
end

-- Nothing to swap: DF's list names no refined coal, as on any order that
-- burns no fuel. Said once a session per order, at DETAIL, because it is
-- also exactly how a change in DF's fuel suggestion would look: this
-- line against an order that burns fuel means is_fuel_coal no longer
-- matches what DF lists.
local function nothing_to_swap(st, o, n)
    local id = -1
    pcall(function() id = o.id end)
    once(st, 'none:' .. tostring(id), 'DETAIL', string.format('%s: DF lists %d'
        .. ' suggestion(s), none of them refined coal, so nothing is swapped. Said'
        .. ' once a session for each order.', order_text(o), n), 'SWAP')
end

local function poll()
    local st = _G[STATE_KEY]
    if not st then return end
    if not dfhack.isMapLoaded() then return end
    st.w = st.w or window()
    local w = st.w
    if not w then
        once(st, 'window', 'WARNING', 'The work order conditions screen was not found at'
            .. ' df.global.game.main_interface.info.work_orders.conditions, so no'
            .. ' suggestion is swapped this session.', 'WATCH')
        return
    end
    local open = false
    pcall(function() open = w.open and w.wq ~= nil end)
    if not open then
        -- Closed: the next opening is a new build whatever its addresses,
        -- and a swap that failed may be tried again then.
        st.entry, st.class, st.failed = nil, nil, false
        return
    end
    if st.failed then return end
    local view, why = list_view(w)
    if not view then
        if why then
            -- Said once a session: a list of an unexpected shape stays
            -- unexpected.
            once(st, 'shape', 'WARNING', 'The suggestion list is not the shape this script'
                .. ' was built against (' .. why .. '), so DF\'s own suggestions are left'
                .. ' as they are.', 'LIST')
        else
            nothing_to_swap(st, w.wq, 0)
        end
        return
    end
    if standing(st, view) then return end
    st.entry, st.class = nil, nil
    for i = 0, #view - 1 do
        local c = view[i]
        if c and is_fuel_coal(c) then
            local o = w.wq
            local ok, entry, cls, name, specs = pcall(swap, o, view, i)
            if ok then
                st.entry, st.class = entry, cls
                st.swaps = st.swaps + 1
                log('DETAIL', string.format('%s at %s: refined coal swapped for %s.',
                    order_text(o), tostring(name or 'an unnamed building'),
                    spec_text(specs)), 'SWAP')
            else
                -- Said once an opening, and not tried again until the next.
                st.failed = true
                log('ERROR', string.format('%s: the swap failed: %s',
                    order_text(o), tostring(entry)), 'SWAP')
            end
            return
        end
    end
    nothing_to_swap(st, w.wq, #view)
end

-- ==========================================
-- PUBLIC API
-- ==========================================
function start()
    _G[STATE_KEY] = { w = nil, entry = nil, class = nil, failed = false, swaps = 0,
                      said = {} }
    repeatUtil.scheduleEvery(REPEAT_KEY, 1, 'frames', function()
        local ok, err = pcall(poll)
        local st = _G[STATE_KEY]
        if not ok and st then
            -- Said once a session: a fault here would repeat every frame.
            once(st, 'watch', 'ERROR', 'The watch failed: ' .. tostring(err), 'WATCH')
        end
    end)
end

-- Entries already swapped stay in DF's list, which DF builds afresh at
-- the screen's next opening.
function stop()
    repeatUtil.cancel(REPEAT_KEY)
    _G[STATE_KEY] = nil
end

-- Console only: the answer to a typed command.
function status()
    local st = _G[STATE_KEY]
    if not st then
        print('ORDER SUGGESTIONS: not running.')
        return
    end
    print(string.format('ORDER SUGGESTIONS: running; %d build(s) swapped this session.',
        st.swaps))
end

if dfhack_flags and dfhack_flags.module then return end
local args = {...}
if args[1] == 'status' or args[1] == nil then status()
else
    print('usage: making-fuel-order-suggestions [status]')
end
