--@ module = true
-- making-fuel-binder-watcher.lua
-- ==========================================
-- MAKING FUEL: BINDER AND CRYSTAL STACKS
-- ==========================================
-- Binder and crystals are tools. Binder is declared size 500 (250 until
-- 2026-10-07, when binder jobs were too cheap: a boulder lasted forty
-- of them), so a boulder holds twenty, and twenty separate items per
-- boulder is too many: each boulder comes out as four stacks of five.
-- Crystals stay 250.
--   binder (MAKING_FUEL_BINDER): clay, bitumen, pitch or glue, drawn one at a
--     time by the briquette presses, the vessel seal and varnish, seven
--     at a time by asphalt.
--   crystals (MAKING_FUEL_CRYSTALS): naphthalene or anthracene, one to a
--     dye. They come straight out of coal tar at the still, paid from the
--     fraction bank a crystal at a time, so there is no source boulder
--     to measure: whatever one job pays is merged into one stack per
--     material instead. Crystals only stack: nothing in them needs a
--     twin.
--
-- THIS FILE DOES THREE THINGS
--
--   1. GENERATES THE BINDER TWINS. A binder's role is a reaction class
--      on its material, and the presses gate on it: BINDER for inert
--      binders, which bind and add no fuel, and BINDER_CARBON for
--      carbonising binders, which burn into the briquette and so take
--      fewer fines. A press written for one ratio cannot take the other
--      kind, so volatiles never mix with inerts.
--      No material that can be mined carries a role. Every material a
--      binder is made from gets a twin that carries it instead,
--      generated at the token call the way the tree dyes are, so a
--      modded source gets one too. A twin has its source's own name,
--      colour, value, weight, heat and strength. Its only product is
--      its source's SEAL_MAT, when the source has one, pointed at the
--      source: a vessel sealed with bitumen binder is sealed with
--      bitumen. Nothing that fires clay or melts bitumen takes a twin,
--      since those ask for FIRED_MAT and the BITUMEN class.
--      Pitch is never mined, so it carries BINDER_CARBON itself
--      (making_fuel_materials.json) and needs no twin. Nor is glue: it
--      carries BINDER itself, boiled from hides and bones at the kitchen
--      (making_fuel_reactions_boil.json), and a boil's binders come out
--      as one stack, since its product names its own material (2.).
--      The sources, by the gate each binder reaction uses to take them:
--        clay     any inorganic with a FIRED_MAT product   BINDER
--        bitumen  any inorganic with the BITUMEN class     BINDER_CARBON
--      Two kinds of twin, by what the source is:
--        LISTED (stone clay), for a soil source: five of vanilla's six
--          clays. DF's Stone/clay stockpile list holds stone materials
--          only, so a soil clay binder had nowhere to be filed (in play,
--          2026-09-28). This twin is class SOIL, which makes it IS_STONE
--          and nothing else, so it is listed there in its own right.
--          Being stone, it would also be listed in every other stone list
--          (a stone pile's Other stone, beside the real clay under Clay),
--          so it is handed to the window service's hide: kept in finished
--          goods only, with no label, since there it is the real entry.
--        HIDDEN, for a stone source: kaolinite, bitumen. Handled as
--          every other RM twin is. It has no stone flag of its own, and
--          is claimed with RM's stockpile window service, which lends it
--          its source's flags while a binder is loose, keeps every
--          pile's entry for it equal to its source's, and hides it from
--          the stockpile settings and the material picker. It files
--          wherever its source files.
--      Both kinds carry the menu tag binder. A work order condition's
--      Material list draws each row from the material's name and lists a
--      twin of either kind beside its source (in play 2026-10-15: "Clay"
--      twice), so RM puts the tag on the twins' names while a work
--      order's conditions are open: "Clay (binder)"
--      (refinish-menu-orders.lua). In the stockpile settings the tag
--      shows only on rows edited out, never on a listed twin's own row in
--      finished goods.
--
--   2. STACKS WHAT A MAKING JOB PRODUCES. A reaction that makes binder
--      authors one binder per stack (count 4). When the job finishes,
--      each new binder's stack is set from what went in: the source
--      reagent's measured volume over one binder's measured volume,
--      shared across the stacks, any remainder going to the first
--      stacks so nothing is lost. A 10000 boulder over 500 is 20, so
--      four stacks of 5. Nothing here is a constant: a mod that
--      resizes boulders or the binder moves the stacks with it.
--
--   3. MOVES EACH BINDER ONTO ITS TWIN as the job finishes, the way
--      kindling moves onto the fuel wood twin. Binders made before the
--      twins existed are moved once per session, at the first poll
--      after the twins are injected.
--
-- USING NEEDS NOTHING. MEASURED in play (2026-09-28): a press took 1
-- binder off a stack of 10 and left 9. DF draws from a stack by itself,
-- so the hand back this file carried in its first build is gone.
--
-- ALSO MEASURED (RM_Hide_Wing_Lessons.md): a TOOL item can carry a
-- stack ("dingo skin skins [5]"), and only one job can hold an item,
-- which is why a boulder gives four stacks rather than one, so several
-- presses can draw at once.
--
-- WHICH REACTIONS: read from the raws, never listed here. A reaction
-- with a binder PRODUCT is a maker, classified per reaction code on
-- first sight and cached, so a runtime clone is recognised by what it
-- makes.
--
-- HOW IT SEES A JOB: RM's dispatcher hands this file the custom
-- reaction jobs every 10 frames. While a job runs, a memo records the
-- source reagent's volume and DF's next item number, so the binders
-- the job makes can be told from the ones already in the workshop. On
-- eventful's JOB_COMPLETED, which fires for a completion
-- and never for a cancel, the memo is acted on and dropped. A memo not
-- seen for GRACE_POLLS polls is dropped too: its job was cancelled.
-- The grace, rather than dropping at once, is because a poll can land
-- between a job leaving the list and the completion event firing.
-- ==========================================

local eventful   = require('plugins.eventful')
local repeatUtil = require('repeat-util')
local utils      = require('utils')

local REPEAT_KEY  = 'making_fuel_binder_watcher'
local EVENT_KEY   = 'making_fuel_binder_watcher'
local BINDER_ID   = 'MAKING_FUEL_BINDER'
local CRYSTALS_ID = 'MAKING_FUEL_CRYSTALS'
-- Every tool this file stacks, and what a stack of it is called in the
-- log. A making reaction is recognised by producing one of these.
local STACKED = { BINDER_ID, CRYSTALS_ID }
local NOUN    = { [BINDER_ID] = 'binders', [CRYSTALS_ID] = 'crystals' }
local EVERY       = 10   -- frames between polls
local GRACE_POLLS = 20   -- polls a vanished job's memo is kept (200 frames)

-- ==========================================
-- LOG FUNNEL
-- ==========================================
-- The one grammar every Making Fuel line uses: SYSTEM SUBSYSTEM
-- SUBJECT TYPE | body, composed by refinish-log. Guarded reqscript, so
-- a missing composer costs the formatting, never the script.
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'BINDER'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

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

-- ==========================================
-- THE BINDER ITEMDEF
-- ==========================================
-- A tool's subtype is its position in world.raws.itemdefs.tools. RM
-- keeps that true, but injection can move it between data cycles, so
-- each cached subtype is checked against its id on every use and looked
-- up again when it no longer matches.
local subtypes = {}   -- [tool id] = subtype

local function subtype_of(id)
    local defs = df.global.world.raws.itemdefs.tools
    local st, still = subtypes[id], false
    pcall(function() still = st ~= nil and defs[st].id == id end)
    if still then return st end
    subtypes[id] = nil
    for i, d in ipairs(defs) do
        if d.id == id then subtypes[id] = i; break end
    end
    return subtypes[id]
end

local function binder_st() return subtype_of(BINDER_ID) end

-- A tool of exactly this subtype.
local function is_tool(it, st)
    if not st or not it then return false end
    local ok, yes = pcall(function()
        return it:getType() == df.item_type.TOOL and it:getSubtype() == st
    end)
    return ok and yes
end

local function is_binder(it) return is_tool(it, binder_st()) end

-- ==========================================
-- THE BINDER TWINS
-- ==========================================
-- See header, 1 and 3.
local function has_class(m, cls)
    for _, rc in ipairs(m.reaction_class) do
        if rc.value == cls then return true end
    end
    return false
end

local function has_product(m, id)
    local rp = m.reaction_product
    for i = 0, #rp.id - 1 do
        if rp.id[i].value == id then return true end
    end
    return false
end

-- The sources, and the role each one's binder needs at the press.
local SOURCES = {
    { class = 'BINDER',        test = function(m) return has_product(m, 'FIRED_MAT') end },  -- clay
    { class = 'BINDER_CARBON', test = function(m) return has_class(m, 'BITUMEN') end },       -- bitumen
}

-- A twin's key joins the module prefix at injection, so the sandy clay
-- twin is MAKING_FUEL_BINDER_SANDY_CLAY. Runtime materials, the twins
-- among them, are never sources: they are skipped by prefix, and a twin
-- could not match anyway, carrying no products and only its role.
local MODULE_PREFIX = 'MAKING_FUEL_'
local KEY_PART      = 'BINDER_'
local CLAIM_OWNER   = 'MAKING_FUEL_BINDER'
local HIDE_OWNER    = 'MAKING_FUEL_STONE_CLAY'
local MODES = { 'IMPACT', 'COMPRESSIVE', 'TENSILE', 'TORSION', 'SHEAR', 'BENDING' }

-- The role a raws inorganic's binder needs, or nil when no binder is
-- made from it.
local function role_of(inorg)
    local id = tostring(inorg.id)
    if id:sub(1, #MODULE_PREFIX) == MODULE_PREFIX or id:sub(1, 9) == 'REFINISH_' then
        return nil
    end
    for _, src in ipairs(SOURCES) do
        if src.test(inorg.material) then return src.class end
    end
    return nil
end

-- The one place a twin's key is made: the generator writes it and the
-- lookup reads it. Uppercase, as the module validator requires.
local function twin_key(source_id)
    return KEY_PART .. tostring(source_id):upper()
end

-- ---- A SOURCE'S COLOUR, THROUGH ITS PATTERN ----
-- A material's state_color is DF's color_pattern (df-structures,
-- df.material.xml): an index into world.raws.descriptors.patterns, not
-- into the colour list. A pattern lists its colours, so a source's
-- colour token is the first colour of its solid pattern. Read as a
-- colour index, as it used to be, it only worked while pattern and
-- colour lists lined up: seven clays from other people's mods, patterned
-- at 429 to 445, ran past the colour list and failed their binder twins
-- on every load of that world (2026-09-30).
--
-- A source whose pattern cannot be read at all still gets its twin, in
-- the stand in colour below, and the log says so once.
local COLOR_STAND_IN = { BINDER = 'BRASS', BINDER_CARBON = 'BLACK' }  -- CLAY is BRASS in vanilla
local color_stand_in_logged = {}

local function solid_color_token(m, source_id, class)
    local d = df.global.world.raws.descriptors
    local token = nil
    pcall(function()
        local pat = d.patterns[m.state_color.Solid]
        local ci = pat and #pat.colors > 0 and pat.colors[0] or nil
        local c = ci and d.colors[ci] or nil
        token = c and c.id or nil
    end)
    if token then return token end
    local stand_in = COLOR_STAND_IN[class] or 'BRASS'
    if not color_stand_in_logged[source_id] then
        color_stand_in_logged[source_id] = true
        -- DETAIL: cosmetic; the twin is made and works as a binder.
        log('DETAIL', ('%s: its colour could not be read (pattern %s); its'
            .. ' binder twin wears %s.'):format(tostring(source_id),
            tostring(m.state_color.Solid), stand_in), 'TWINS')
    end
    return stand_in
end

-- One material entry in the shape of the module's own SOIL materials
-- (making_fuel_materials.json, CHAR), every value read off the live
-- source. The colour is the source's solid colour by descriptor token,
-- found through its pattern (solid_color_token, above).
-- A hidden twin takes SOIL too: its preset clears every stone and item
-- flag and sets IS_STONE alone, and material_flags switches that one
-- off, since the injector applies them last.
-- The source's SEAL_MAT, pointed at the source itself, or nothing.
local function seal_of(inorg)
    local yes = false
    pcall(function() yes = has_product(inorg.material, 'SEAL_MAT') end)
    if yes then return { { id = 'SEAL_MAT', mat_id = tostring(inorg.id) } } end
    return {}
end

local function twin_entry(inorg, class, hidden)
    local m = inorg.material
    local e = {
        key = twin_key(inorg.id),
        name = m.state_name.Solid,
        material_class = 'SOIL',
        color = solid_color_token(m, inorg.id, class),
        fallback_colors = {},
        value = m.material_value,
        solid_density = m.solid_density,
        heat = {
            spec_heat = m.heat.spec_heat, melting_point = m.heat.melting_point,
            boiling_point = m.heat.boiling_point, ignite_point = m.heat.ignite_point,
            heatdam_point = m.heat.heatdam_point, colddam_point = m.heat.colddam_point,
            mat_fixed_temp = m.heat.mat_fixed_temp,
        },
        strength = { yield = {}, fracture = {}, max_edge = m.strength.max_edge },
        reaction_classes = { class },
        reaction_products = seal_of(inorg),
        material_flags = hidden and { IS_STONE = false } or {},
        inorganic_flags = {},
    }
    for _, mode in ipairs(MODES) do
        e.strength.yield[mode] = m.strength.yield[mode]
        e.strength.fracture[mode] = m.strength.fracture[mode]
    end
    return e
end

-- Called by making_fuel.lua at the token call, with the material list
-- it hands the engine. Appends one twin per source.
function generate_binder_twins(mats, prefix)
    if prefix and prefix ~= MODULE_PREFIX then
        log('ERROR', ('binder twins expect the prefix %s and were given %s; this'
            .. ' file would not find them.'):format(MODULE_PREFIX, tostring(prefix)), 'TWINS')
        return 0
    end
    local listed, hidden = {}, {}
    for _, inorg in ipairs(df.global.world.raws.inorganics.all) do
        local ok, err = pcall(function()
            local class = role_of(inorg)
            if class then
                local stone = inorg.material.flags.IS_STONE and true or false
                mats[#mats + 1] = twin_entry(inorg, class, stone)
                local list = stone and hidden or listed
                list[#list + 1] = inorg.material.state_name.Solid
            end
        end)
        if not ok then
            log('ERROR', ('binder twin of %s FAILED: %s'):format(tostring(inorg.id),
                tostring(err)), 'TWINS')
        end
    end
    log('DETAIL', ('binder twins generated: %d listed as stone clay (%s), %d hidden'
        .. ' behind their source (%s).'):format(#listed, table.concat(listed, ', '),
        #hidden, table.concat(hidden, ', ')), 'TWINS')
    return #listed + #hidden
end

-- Is this material one a binder is made from?
local function is_source(mt, mi)
    if mt ~= 0 or not mi or mi < 0 then return false end
    local yes = false
    pcall(function() yes = role_of(df.global.world.raws.inorganics.all[mi]) ~= nil end)
    return yes
end

-- A source's twin, cached per source index. Nothing is cached while
-- the twin is not injected, so the next call looks again.
local twins = {}
local function twin_of(mt, mi)
    if not is_source(mt, mi) then return nil end
    local t = twins[mi]
    if t then return t end
    local info = nil
    pcall(function() info = dfhack.matinfo.find('INORGANIC:' .. MODULE_PREFIX
        .. twin_key(df.global.world.raws.inorganics.all[mi].id)) end)
    if not info then return nil end
    twins[mi] = { mt = info.type, mi = info.index }
    return twins[mi]
end

-- Onto the twin: the tinder watcher's own move, the two fields set.
local function to_twin(it)
    local mt, mi = nil, nil
    pcall(function() mt, mi = it.mat_type, it.mat_index end)
    local t = twin_of(mt, mi)
    if not t then return false end
    return (pcall(function() it.mat_type = t.mt; it.mat_index = t.mi end))
end

-- Binders made before the twins existed, moved once per session at the
-- first poll where every one of them finds its twin. If some never do
-- within SWEEP_POLLS, that is logged and the sweep stops looking.
local SWEEP_POLLS = 100   -- 1000 frames
local swept, sweep_polls, sweep_moved = false, 0, 0
local function sweep_old_binders()
    if not binder_st() then return end
    sweep_polls = sweep_polls + 1
    local moved, pending = 0, 0
    pcall(function()
        for _, it in ipairs(df.global.world.items.other.TOOL) do
            if is_binder(it) and is_source(it.mat_type, it.mat_index) then
                if to_twin(it) then moved = moved + 1 else pending = pending + 1 end
            end
        end
    end)
    -- A pass can move some and wait on others, so the count is kept
    -- across passes and logged once, when the sweep ends.
    sweep_moved = sweep_moved + moved
    if pending > 0 and sweep_polls < SWEEP_POLLS then return end
    swept = true
    if sweep_moved > 0 then
        log('DETAIL', ('%d binder stack(s) made before the twins moved onto them.')
            :format(sweep_moved), 'TWINS')
    end
    if pending > 0 then
        log('WARNING', ('%d binder stack(s) found no twin to move onto, so they will'
            .. ' not file or press.'):format(pending), 'TWINS')
    end
end

-- The hidden twins, handed to RM's stockpile window service (header,
-- 1). select is called at every scan, so it walks only the stone
-- sources found at start, and a pair joins once its twin is injected.
local stone_sources, soil_sources = {}, {}
local function claim_hidden()
    stone_sources, soil_sources = {}, {}
    for i, inorg in ipairs(df.global.world.raws.inorganics.all) do
        pcall(function()
            if role_of(inorg) then
                local list = inorg.material.flags.IS_STONE and stone_sources or soil_sources
                list[#list + 1] = i
            end
        end)
    end
    local wapi = _G.refinish_window_api
    if not (wapi and wapi.claim) then
        log('WARNING', 'RM\'s stockpile window service is not running, so binders on'
            .. ' hidden twins will not be filed.', 'TWINS')
        return
    end
    wapi.claim(CLAIM_OWNER, function()
        local out = {}
        for _, si in ipairs(stone_sources) do
            local t = twin_of(0, si)
            if t then out[#out + 1] = { twin = { t.mt, t.mi }, source = { 0, si } } end
        end
        return out
    end, { item_types = { 'TOOL' }, menu_tag = 'binder' })
    -- The listed twins (header, 1): stone for good, so every stone list
    -- would show them; the service keeps their rows in finished goods only.
    -- Tagged binder (header, 1): on their names while a work order's
    -- conditions are open (refinish-menu-orders.lua), and on their rows
    -- edited out of other stockpile lists. In finished goods they are the
    -- real entries, and their rows stay unlabelled there (EDITING ROWS
    -- OUT, refinish-stockpile-windows.lua).
    if wapi.hide then
        wapi.hide(HIDE_OWNER, function()
            local out = {}
            for _, si in ipairs(soil_sources) do
                local t = twin_of(0, si)
                if t then out[#out + 1] = { t.mt, t.mi } end
            end
            return out
        end, { keep_in = { 'finished_goods.mats' }, menu_tag = 'binder' })
    else
        log('WARNING', 'RM\'s stockpile window service cannot hide, so the stone clay'
            .. ' twins show in every stone list.', 'TWINS')
    end
end

local function mat_name(mt, mi)
    local s = nil
    pcall(function() s = dfhack.matinfo.decode(mt, mi):toString() end)
    return s or 'binder'
end

-- ==========================================
-- WHICH REACTIONS
-- ==========================================
-- [reaction code] = false, or { rx, maker, source }. maker: the
-- reaction has a stacked tool as a product (st, its subtype; tool, its
-- id), and source is the code of the reagent that product takes its
-- material from, which is the one measured. A reaction is only ever
-- cached as not a maker once every stacked itemdef exists, so a job seen
-- before injection finishes is classified again on the next poll.
local classes = {}

local function classify(code)
    local c = classes[code]
    if c ~= nil then return c end
    local sts, all = {}, true
    for _, id in ipairs(STACKED) do
        local st = subtype_of(id)
        if st then sts[st] = id else all = false end
    end
    if not next(sts) then return false end
    c = false
    do
        -- ---- ONE LOOKUP, NOT ONE WALK ----
        -- MEASURED 2026-09-30: this walked the reactions array for the
        -- code, 38 ms with 103,543 reactions (walk probe), and a code is
        -- looked at again until every stacked itemdef exists; this loop
        -- peaked at 94 to 125 ms (profiler). RM's reaction index
        -- (refinish-resolve.lua, REACTIONS) answers by code, checked on
        -- every use. The walk stays as the fallback.
        local rx, looked = nil, false
        local f = _G.refinish_find_reaction
        if f then
            local ok, r = pcall(f, code)
            if ok then rx, looked = r, true end
        end
        if not looked then
            for _, r in ipairs(df.global.world.raws.reactions.reactions) do
                if r.code == code then rx = r break end
            end
        end
        if rx then
            local k = { rx = rx }
            pcall(function()
                for _, p in ipairs(rx.products) do
                    if df.reaction_product_itemst:is_instance(p)
                            and p.item_type == df.item_type.TOOL
                            and sts[p.item_subtype] then
                        k.maker = true
                        k.st, k.tool = p.item_subtype, sts[p.item_subtype]
                        -- A product that names its own material (the
                        -- still's crystals) has no reagent to measure.
                        local rc = nil
                        pcall(function() rc = p.get_material.reagent_code end)
                        if rc and rc ~= '' then k.source = rc else k.fixed = true end
                    end
                end
            end)
            if k.maker then c = k end
        end
    end
    if c or all then classes[code] = c end
    return c
end

-- ==========================================
-- THE MEMO
-- ==========================================
-- [job id] = { code, bld (building id), last (poll it was last seen),
--              source_vol, next_id (item_next_id at the last poll that
--              found the workshop) }
local memo = {}
local polls = 0

-- A job's filter list: job_items.elements on current DF, job_items on
-- older builds. Guarded either way.
local function filters(job)
    local list = job.job_items
    local ok, el = pcall(function() return list.elements end)
    if ok and el then return el end
    return list
end

-- The reaction reagent a job item was fetched for, or nil. Fuel the
-- access layer attached has no reagent behind it, so it never counts.
local function reagent_of(job, rx, ref)
    local r = nil
    pcall(function()
        local ji = filters(job)[ref.job_item_idx]
        if ji and ji.reagent_index >= 0 then r = rx.reagents[ji.reagent_index] end
    end)
    return r
end

local function memo_job(job, k)
    local m = memo[job.id]
    if not m then
        m = { code = job.reaction_name, source = k.source,
              st = k.st, tool = k.tool, fixed = k.fixed }
        memo[job.id] = m
    end
    m.last = polls
    local bld = nil
    pcall(function() bld = dfhack.job.getHolder(job) end)
    if bld then m.bld = bld.id end

    -- ---- A MAKER: THE SOURCE'S VOLUME ----
    -- Summed over the items fetched for the source reagent. Read every
    -- poll until the items arrive; kept once read, since the items are
    -- consumed by the time the job completes.
    if k.source then
        local vol, n = 0, 0
        for _, ref in ipairs(job.items) do
            local r = reagent_of(job, k.rx, ref)
            if r and r.code == k.source then
                local v = nil
                pcall(function() v = ref.item:getVolume() end)
                if v and v > 0 then vol = vol + v; n = n + 1 end
            end
        end
        if n > 0 then m.source_vol = vol end
    end

    -- ---- A MAKER: WHERE THIS JOB'S OUTPUT STARTS ----
    -- A workshop runs one job at a time, so whatever of this job's tool
    -- is in it at the last poll is not this job's output. DF numbers
    -- every new item from item_next_id upward, so the mark read here
    -- draws that line: the output, made at completion, is the tools in
    -- the workshop numbered at or above the last poll's mark.
    --
    -- MEASURED 2026-10-02 (section probe, binder: a maker job memoed):
    -- 0.820 ms a call, one maker job every poll, 7.86 ms/sec. Nearly all
    -- of it was the old way of drawing the line: a walk of every item
    -- in the workshop, every poll, keeping the ids of this job's tool.
    -- The mark is one global read. It finds the same output, with one
    -- difference: an older tool carried into the workshop between the
    -- last poll and completion was counted as output by the walk, and
    -- is not by the mark, since it was numbered before it.
    if bld then m.next_id = df.global.item_next_id end
end

-- ==========================================
-- MAKING: SET THE STACKS
-- ==========================================
local function stack_output(m, bld)
    local noun = NOUN[m.tool] or 'items'
    if not bld then
        log('WARNING', ('%s finished with no workshop found; its %s stay'
            .. ' one each.'):format(m.code, noun), 'MAKE')
        return
    end
    local made = {}
    pcall(function()
        for _, ci in ipairs(bld.contained_items) do
            local it = ci.item
            -- No mark only if no poll found the workshop. Every such
            -- tool in it counts then, as with the old empty snapshot.
            if is_tool(it, m.st) and (not m.next_id or it.id >= m.next_id) then
                made[#made + 1] = it
            end
        end
    end)
    if #made == 0 then
        -- A banked product (the still's crystals) pays nothing on most
        -- runs, so for it an empty run is normal and says nothing.
        if m.fixed then return end
        log('WARNING', ('%s finished and none of its %s were found in the'
            .. ' workshop.'):format(m.code, noun), 'MAKE')
        return
    end
    -- ---- A FIXED-MATERIAL PRODUCT: MERGE WHAT THE JOB PAID ----
    -- No source to measure (header): each material's new items become
    -- one stack, the first holding them all and the rest removed. One
    -- item is already a stack of one, so only a real merge is logged.
    if not m.source and m.fixed then
        local groups, order = {}, {}
        for _, it in ipairs(made) do
            local key = nil
            pcall(function() key = it.mat_type .. ':' .. it.mat_index end)
            if key then
                if not groups[key] then groups[key] = {}; order[#order + 1] = key end
                table.insert(groups[key], it)
            end
        end
        for _, key in ipairs(order) do
            local g = groups[key]
            if #g > 1 then
                local total = 0
                for _, it in ipairs(g) do
                    local n = 1
                    pcall(function() n = it.stack_size end)
                    total = total + n
                end
                pcall(function() g[1].stack_size = total end)
                for i = 2, #g do pcall(function() dfhack.items.remove(g[i]) end) end
                local mt, mi = -1, -1
                pcall(function() mt, mi = g[1].mat_type, g[1].mat_index end)
                log('YIELD', ('%s: %d %s %s merged into one stack.'):format(m.code,
                    total, mat_name(mt, mi), noun), 'MAKE')
            end
        end
        return
    end
    if not m.source_vol then
        log('WARNING', ('%s: the source was never measured, so %d %s'
            .. ' stay one each.'):format(m.code, #made, noun), 'MAKE')
        return
    end
    -- One item's own volume, read before any stack is set.
    local unit = nil
    pcall(function() unit = made[1]:getVolume() end)
    if not unit or unit <= 0 then
        log('WARNING', ('%s: one of its %s read no volume, so %d stay one'
            .. ' each.'):format(m.code, noun, #made), 'MAKE')
        return
    end
    local total = math.floor(m.source_vol / unit)
    local each = math.floor(total / #made)
    local extra = total - each * #made
    local sizes, kept = {}, {}
    local mt, mi = -1, -1
    pcall(function() mt, mi = made[1].mat_type, made[1].mat_index end)
    for i, it in ipairs(made) do
        local n = each + (i <= extra and 1 or 0)
        if n > 0 then
            pcall(function() it.stack_size = n end)
            sizes[#sizes + 1] = n
            kept[#kept + 1] = it
        else
            -- A source too small to fill every stack: the empty one goes.
            pcall(function() dfhack.items.remove(it) end)
        end
    end
    -- Each stack onto its source's twin (header, 3). Only the ones kept:
    -- a removed item is never touched again.
    if is_source(mt, mi) then
        local moved = 0
        for _, it in ipairs(kept) do
            if to_twin(it) then moved = moved + 1 end
        end
        if moved < #kept then
            log('WARNING', ('%s: %d of %d binder stack(s) found no twin, so they will'
                .. ' not file or press.'):format(m.code, #kept - moved, #kept), 'TWINS')
        end
    end
    log('YIELD', ('%s: %d of source at %d each made %d %s %s, in stacks'
        .. ' of %s.'):format(m.code, m.source_vol, unit, total, mat_name(mt, mi),
        noun, table.concat(sizes, ', ')), 'MAKE')
end

-- ==========================================
-- COMPLETION
-- ==========================================
local function on_completed(job)
    local m = nil
    pcall(function() m = memo[job.id] end)
    if not m then return end
    memo[job.id] = nil
    local ok, err = pcall(function()
        local bld = m.bld and df.building.find(m.bld) or nil
        stack_output(m, bld)
    end)
    if not ok then log('ERROR', 'completion failed: ' .. tostring(err), 'COMPLETE') end
end

-- ==========================================
-- WHO WALKS THE LIST
-- ==========================================
-- RM's dispatcher walks the job list for every subscriber and hands
-- this file only custom reaction jobs. serve() is the work either way;
-- poll() is this file's own walk, kept for an RM without a dispatcher.
local CUSTOM = df.job_type.CustomReaction
local function is_custom(_, job_type) return job_type == CUSTOM end

local function serve(jobs)
    polls = polls + 1
    -- SECTION CLOCK (refinish-section-probe): where a poll's time goes.
    -- MEASURED 2026-10-02 (DFHack's own counters, print_timers, now that
    -- the dispatcher names its subscribers): 2,673 ms in one session of
    -- about five minutes, the third costliest loop RM has. Each job is
    -- a lap of its own, so a lap's count over the polls says how many
    -- jobs a poll is handed, and how many of them make binder or
    -- crystals. Off, each costs one global read.
    local sc = _G.refinish_section_clock
    local t0 = sc and sc.now()
    if not swept then sweep_old_binders() end
    if sc then t0 = sc.lap('binder: old binder sweep', t0) end
    for _, job in ipairs(jobs) do
        local k = classify(job.reaction_name)
        if sc then t0 = sc.lap('binder: a job classified', t0) end
        if k then
            memo_job(job, k)
            if sc then t0 = sc.lap('binder: a maker job memoed', t0) end
        end
    end
    for id, m in pairs(memo) do
        if polls - (m.last or polls) > GRACE_POLLS then memo[id] = nil end
    end
    if sc then sc.lap('binder: memo trimmed', t0) end
end

local function ready()
    return dfhack.isMapLoaded() and _G.refinish_active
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
            if job.job_type == CUSTOM then jobs[#jobs + 1] = job end
        end
        serve(jobs)
    end)
    if not ok then log('ERROR', 'POLL ERROR: ' .. tostring(err), 'POLL') end
end

function start()
    memo, classes, polls = {}, {}, 0
    twins, swept, sweep_polls, sweep_moved = {}, false, 0, 0
    claim_hidden()
    eventful.onJobCompleted[EVENT_KEY] = on_completed
    eventful.enableEvent(eventful.eventType.JOB_COMPLETED, 0)
    -- ---- AND EVERY UNIT OF A WORK ORDER ----
    -- DFHack reports a work order's job once, at the order's last unit;
    -- RM's job units service reports every unit on the tick it finishes,
    -- to this same handler (refinish-job-units.lua). Without the service,
    -- DFHack's report is the only one, as before.
    local units = _G.refinish_job_units_api
    if units and units.subscribe then units.subscribe(EVENT_KEY, on_completed) end
    -- The dispatcher when RM has one; this file's own loop otherwise.
    -- Whichever runs, the other is cleared.
    local api = _G.refinish_dispatch_api
    if api and api.subscribe and api.subscribe(REPEAT_KEY,
            { every = EVERY, jobs = is_custom, fn = on_dispatch, paused = true }) then
        repeatUtil.cancel(REPEAT_KEY)
    else
        repeatUtil.scheduleEvery(REPEAT_KEY, EVERY, 'frames', poll)
    end
    -- The watcher starts before RM injects the module's tools, so the
    -- binder itemdef is normally missing here. Expected once at startup;
    -- it is looked up again on every use.
    log('DETAIL', ('active. Stacking binder and moving it onto its twin as it is'
        .. ' made; %d hidden twin(s) claimed%s.'):format(#stone_sources, binder_st()
        and '' or '; ' .. BINDER_ID .. ' not injected yet, looked up on first use'), 'START')
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    local api = _G.refinish_dispatch_api
    if api and api.unsubscribe then api.unsubscribe(REPEAT_KEY) end
    eventful.onJobCompleted[EVENT_KEY] = nil
    local units = _G.refinish_job_units_api
    if units and units.unsubscribe then units.unsubscribe(EVENT_KEY) end
    memo = {}
    local wapi = _G.refinish_window_api
    if wapi and wapi.unclaim then wapi.unclaim(CLAIM_OWNER) end
    if wapi and wapi.unhide then wapi.unhide(HIDE_OWNER) end
    log('DETAIL', 'terminated.', 'STOP')
end