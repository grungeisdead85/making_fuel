--@ module = true
-- making_fuel.lua
-- ==========================================
-- RM MODULE TEMPLATE (ADVANCED TABLES)
-- ==========================================
-- Universal Lua shell for RM (Refinish Metal) modules that need
-- runtime logic beyond what JSON alone can express. Provides:
--
--   1. JSON loading from your mod's data/ folder
--   2. Weighted material value calculation (auto-compute from
--      a reaction's BAR reagents when value is null)
--   3. Registration with RM's module engine
--
-- HOW VALUE CALCULATION WORKS:
--   If a material in your JSON has "value": null, this template
--   will compute its value from a linked reaction's metal bar
--   reagents. The link is specified on the material itself:
--
--     { "key": "ALLOY_SHAKUDO", "value": null,
--       "value_from_reaction": "FORGE_SHAKUDO", ... }
--
--   The template finds that reaction by key, reads its BAR
--   reagents, and computes a weighted average of their material
--   values (weighted by quantity). This lets alloy values reflect
--   their component metals' values, which vary by world.
--
--   If you don't need computed values, just set explicit numeric
--   values on all your materials and the calculator never fires.
--
-- SETUP:
--   1. Copy this file into your mod's scripts folder.
--   2. Rename it to match your mod (e.g., making_fuel.lua).
--   3. Edit the CONFIGURATION section below.
--   4. Place your JSON data files in your mod's data/ folder.
--
-- REQUIREMENTS:
--   - Refinish Metal must be installed and active.
-- ==========================================

local json = require('json')
local scriptmanager = require('script-manager')


-- ==========================================
-- CONFIGURATION: edit these to match your mod
-- ==========================================

-- Must match the [ID:...] in your mod's info.txt
local MODULE_ID = "making_fuel"

-- Friendly name for RM's log output
local MODULE_NAME = "Making Fuel"

-- ---- LOG IDENTITY, DECLARED HERE ----
-- RM core does not know this module exists and must never have to,
-- so the module states its own identity rather than leaving core to
-- infer it from a prefix string.
--
-- SUBSYSTEM is MODULE because this file IS the module: it registers
-- with RM and starts and stops the background scripts. SUBJECT is
-- which background script a line is about, which is the first real
-- use of the correlation column: GHOST, HIJACKER, AIR_DRY. Scanning
-- that column tells you at a glance which parts came up and which
-- did not.
--
-- Guarded reqscript: a bare top level one is a hard load time
-- dependency and has taken a module down before. Without it the log
-- falls back to the same grammar, unsanitised, and the module still
-- loads.
local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'MODULE'
local rlog = nil
pcall(function() rlog = reqscript('refinish-log') end)

-- ---- TINT ART, REGISTERED AT LOAD ----
-- Must run BEFORE the engine injects anything, because a TINT: source
-- is resolved during the inject and a missing registration fails there,
-- leaving the slot at zero. Zero is "use DF's default item sprite",
-- which DF tints, so the whole system failing renders as correctly
-- coloured vanilla shapes and reads as working.
--
-- Here rather than in start_background_scripts for exactly that reason:
-- the background scripts start after the injects, which is too late.
-- Registering is pure data, it touches nothing in DF, so load time is
-- safe.
--
-- Guarded like the log reqscript above: art missing should cost the
-- sprites, never the module.
pcall(function() reqscript('refinish-sprite-art-vanilla') end)
pcall(function() reqscript('refinish-sprite-art-boulders') end)
pcall(function() reqscript('refinish-sprite-art-skins') end)
pcall(function() reqscript('refinish-sprite-art-construction') end)
pcall(function() reqscript('making-fuel-sprite-art') end)
-- making-fuel-sprite-art-tools.lua is gone: its patterns (gravel,
-- cinders, sawdust) moved to RM with their forms, into
-- refinish-sprite-art-forms.lua, which refinish_steel loads.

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
-- SUBJECT is the correlation slot: REGISTER while the data files load,
-- then the name of each background script as it starts (GHOST,
-- HIJACKER, AIR_DRY and the rest). A script that fails to start is an
-- ERROR. One that starts is DETAIL: the module engine's roster already
-- says the module came up, and Quiet and Info only need to hear
-- about the one that did not.
--
-- This replaces a log() that printed every line to the console as
-- well as logging it, at every load, and fell back on refinish-log's
-- guess (read_type) for the lines that gave no TYPE.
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

-- JSON file names (relative to your mod's data/ folder)
local MATERIALS_FILE = "making_fuel_materials.json"
-- The reaction set is split by menu family, loaded in THIS order and
-- concatenated. Category array order is menu tab order, so the list
-- below is load-bearing: this sequence rebuilds the original
-- category list element for element. A reaction moves between
-- families by moving its block; the loader only cares that no key
-- appears twice.
local REACTIONS_FILES = {
    "making_fuel_reactions_ash.json",
    "making_fuel_reactions_boil.json",
    "making_fuel_reactions_char.json",
    "making_fuel_reactions_coke.json",
    "making_fuel_reactions_distil.json",
    "making_fuel_reactions_other.json",
    "making_fuel_reactions_retort.json",
    "making_fuel_reactions_split.json",
}
local TOOLS_FILE = "making_fuel_tools.json"
local BUILDINGS_FILE = "making_fuel_buildings.json"

-- The plant host that carries the coal materials, and the undo
-- switch for the whole plant path. Set to nil and nothing is
-- injected, the engine skips its plants step, and the inorganic
-- coals in the materials file carry on exactly as before. One word,
-- because this path exists only to drop the "bars" suffix and is
-- not worth a broken fort.
local PLANTS_FILE = "making_fuel_plants.json"

-- Set to nil if your mod only has materials or only reactions
-- local MATERIALS_FILE = nil   -- uncomment if no materials
-- local REACTIONS_FILE = nil   -- uncomment if no reactions


-- ==========================================
-- DO NOT EDIT BELOW THIS LINE
-- ==========================================


-- ==========================================
-- JSON LOADER
-- ==========================================
-- Reads and parses a JSON file from disk.
-- Returns the parsed Lua table, or nil on failure.
-- ==========================================
local function load_json(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local content = file:read("*all")
    file:close()
    if not content or content == "" then return nil end
    local ok, parsed = pcall(json.decode, content)
    if not ok then return nil end
    return parsed
end


-- ==========================================
-- VALUE CALCULATOR
-- ==========================================
-- Computes a weighted average material value from a reaction's
-- BAR reagents. Weights are proportional to bar quantity.
--
-- Only BAR reagents contribute; non-metal inputs like
-- flux, coal, boulders, and powders don't have meaningful
-- material values for pricing purposes.
--
-- This reads live material values from the loaded world at
-- token-call time, so alloy values correctly reflect the
-- current world's metal economy.
--
-- Returns: integer value (minimum 1)
-- ==========================================
local function calculate_weighted_value(reagents)
    local inorganics = df.global.world.raws.inorganics.all

    -- Build a value lookup from every loaded inorganic
    local value_lookup = {}
    for _, mat in ipairs(inorganics) do
        value_lookup[mat.id] = mat.material.material_value
    end

    local total_quantity = 0
    local weighted_sum = 0

    for _, rgt in ipairs(reagents) do
        -- Only count metal bar reagents: they carry the
        -- meaningful value signal for alloy pricing
        if rgt.type == "BAR" and rgt.mat_id then
            local base_val = value_lookup[rgt.mat_id] or 1
            local qty = rgt.quantity or 150
            weighted_sum = weighted_sum + (base_val * qty)
            total_quantity = total_quantity + qty
        end
    end

    if total_quantity > 0 then
        return math.floor(weighted_sum / total_quantity)
    end
    return 1
end


-- ==========================================
-- BACKGROUND SCRIPT MANAGEMENT
-- ==========================================
-- ---- DUNG BRICKS (2026-10-28) ----
-- Make clay bricks with dung (making_fuel_reactions_other.json,
-- MAKE_BRICKS_DUNG_DRIED) is paid by RM's brick service by the volume of its
-- clay and dung, as vanilla's clay bricks and RM's grog bricks are
-- (refinish-bricks.lua, A MODULE'S RECIPE). The code is the one the module
-- engine builds: prefix, RXN_, key. Registered at start, withdrawn at stop.
local BRICKS_DUNG = 'MAKING_FUEL_RXN_MAKE_BRICKS_DUNG_DRIED'

local function start_background_scripts(reactions)
    -- ---- EVERY START HERE IS GUARDED ----
    -- start() is pcall wrapped, not just reqscript. An error thrown
    -- inside a background script's start used to propagate into the
    -- module's token call, so the ENGINE reported the module as
    -- crashed and it failed to call at all. One bad line in the
    -- watcher took down every reaction, every material and every tool
    -- in the module, and named none of them. (This note sat on the
    -- ghost's start; it holds for every start and stop in this file,
    -- and each one below is guarded and named for that reason.)
    -- ---- THE BANK, FIRST, AND KEPT WITH THE SAVE ----
    -- Every script below that banks value reads _G.refinish_fuel_bank,
    -- so it is opened before any of them starts. RM's bank service,
    -- refinish-persist-banks.lua, restores it from this fort's save and writes
    -- every change back through, so balances survive a quit and reload.
    -- Anything already sitting in a plain table under that name (a
    -- script that created it early) is folded in once. Without the
    -- service the bank is the plain table it always was, session scoped,
    -- and this says so.
    local ok_b, banks = pcall(reqscript, 'refinish-persist-banks')
    if ok_b and banks and banks.open then
        local B = banks.open('MAKING_FUEL_BANK')
        local old = _G.refinish_fuel_bank
        if old and old ~= B then
            for k, v in pairs(old) do
                if B[k] == nil then B[k] = v end
            end
        end
        _G.refinish_fuel_bank = B
    elseif not _G.refinish_fuel_bank then
        _G.refinish_fuel_bank = {}
        -- WARNING: a reload now loses whatever the bank holds.
        log('WARNING', 'refinish-persist-banks did not load; the fuel bank is session'
            .. ' scoped and a reload loses what it holds.', 'BANK')
    end

    -- ---- PLAYER SETTINGS FIRST ----
    -- This fort's choices from the RM HUD go into making-fuel-tuning's T
    -- before anything below starts or pays, so no script ever polls on
    -- the previous fort's values. If the settings file will not load,
    -- the module runs on T's shipped defaults and says so.
    local ok_set, set = pcall(reqscript, 'making-fuel-settings')
    if ok_set and set and set.apply_all then
        local ok_a, err_a = pcall(set.apply_all)
        if not ok_a then
            log('ERROR', "Settings FAILED to apply: " .. tostring(err_a)
                .. ". Running on tuning defaults.", 'SETTINGS')
        end
    elseif not ok_set then
        log('ERROR', "COULD NOT LOAD making-fuel-settings: " .. tostring(set)
            .. ". Running on tuning defaults.", 'SETTINGS')
    end
    -- A subsystem a player can switch off starts only when on. With no
    -- settings file everything counts as on, as it always has.
    local function on(key)
        if not (ok_set and set and set.is_on) then return true end
        return set.is_on(key)
    end

    -- ---- THE ADAPTIVE REACTION ENGINE IS RM'S ----
    -- refinish-reaction-adaptive runs this module's adaptive reactions
    -- (char, ash, split, retort, pitch, drain) once this module registers
    -- as its provider: its valuation (making-fuel-adaptive-valuation:
    -- what things are worth, how a total is written, each profile's
    -- traits, its bank and prefixes) and its reactions. Registering
    -- starts the engine for this module; every call is guarded, so a
    -- fault in the engine or the valuation costs the adaptive reactions
    -- only, never the module's reactions, materials or tools.
    local adaptive = _G.refinish_adaptive_api
    local ok_val, valuation = pcall(reqscript, 'making-fuel-adaptive-valuation')
    if not (adaptive and adaptive.register) then
        log('ERROR', 'refinish-reaction-adaptive is not loaded; adaptive'
            .. ' reactions produce nothing this session.', 'ADAPTIVE')
    elseif not ok_val then
        log('ERROR', 'COULD NOT LOAD making-fuel-adaptive-valuation: '
            .. tostring(valuation), 'ADAPTIVE')
    else
        local ok_reg, done, why = pcall(adaptive.register, 'MAKING_FUEL',
            { valuation = valuation, reactions = reactions })
        if ok_reg and done then
            log('DETAIL', 'Adaptive engine ONLINE for this module.', 'ADAPTIVE')
        else
            log('ERROR', 'Adaptive engine FAILED TO START: '
                .. tostring(ok_reg and why or done), 'ADAPTIVE')
        end
    end

    -- ---- THE SWITCHABLE THREE ----
    -- The branch spawner, the pooper and air drying are player settings
    -- (see making-fuel-settings). Switched off, each is stopped rather
    -- than merely not started: this runs at every token call, and one
    -- switched off since the last may still be running. stop() on a
    -- stopped script is harmless.

    -- Start the Kindling Spawner
    local ok_spawner, spawner = pcall(reqscript, 'making-fuel-branch-spawner')
    if ok_spawner and spawner and spawner.start then
        if on('BRANCH_SPAWNER_ENABLED') then
            local ok_s, err_s = pcall(spawner.start)
            if ok_s then
                log('DETAIL', "Branch Spawner started.", 'BRANCH_SPAWNER')
            else
                log('ERROR', "Branch Spawner FAILED to start: " .. tostring(err_s), 'BRANCH_SPAWNER')
            end
        else
            pcall(spawner.stop)
            log('DETAIL', "Branch Spawner off in settings.", 'BRANCH_SPAWNER')
        end
    end

    -- Start the Dung Spawner
    local ok_pooper, pooper = pcall(reqscript, 'making-fuel-pooper')
    if ok_pooper and pooper and pooper.start then
        if on('POOPER_ENABLED') then
            local ok_s, err_s = pcall(pooper.start)
            if ok_s then
                log('DETAIL', "Pooper started.", 'POOPER')
            else
                log('ERROR', "Pooper FAILED to start: " .. tostring(err_s), 'POOPER')
            end
        else
            pcall(pooper.stop)
            log('DETAIL', "Pooper off in settings.", 'POOPER')
        end
    end

    -- Start Air Drying. Wet fuel converts to dried with time.
    local ok_airdry, airdry = pcall(reqscript, 'making-fuel-air-dry')
    if ok_airdry and airdry and airdry.start then
        if on('AIR_DRY_ENABLED') then
            pcall(airdry.start)
            log('DETAIL', "Air Dryer started.", 'AIR_DRY')
        else
            pcall(airdry.stop)
            log('DETAIL', "Air Dryer off in settings.", 'AIR_DRY')
        end
    end

    -- ---- DRIED PEAT BOULDERS BECOME PEAT ----
    -- Dried peat is the peat tool since 2026-10-13 (making-fuel-air-dry.lua,
    -- THE PEAT TOOL), and no reaction takes a dried peat boulder any more,
    -- so the boulders a save from before still holds are replaced at every
    -- start, whether or not air drying is on. Module starts run after the
    -- injects (refinish-module-engine.lua, MODULES START), so the tool and
    -- the material exist here, but a saved boulder keeps the save's material
    -- index until the ledger remap later in startup: swept here, it matched
    -- nothing (SEEN 2026-10-13, 43 boulders left as boulders). So this only
    -- arranges the sweep, for the end of startup (making-fuel-air-dry.lua,
    -- AFTER STARTUP, NOT DURING IT), and the sweep logs what it did.
    local ok_sw, err_sw = false, 'making-fuel-air-dry did not load'
    if ok_airdry and airdry and airdry.sweep_after_startup then
        ok_sw, err_sw = pcall(airdry.sweep_after_startup)
    end
    if not ok_sw then
        -- ERROR: a save's dried peat boulders stay boulders, which
        -- nothing takes.
        log('ERROR', 'Dried peat sweep FAILED: ' .. tostring(err_sw), 'AIR_DRY')
    end

    -- Start the Rot Watcher: fills queued CHAR_ROT jobs with
    -- rotten items so the native reaction targets rot.
    local ok_rotw, rotw = pcall(reqscript, 'making-fuel-rot-watcher')
    if ok_rotw and rotw and rotw.start then
        pcall(rotw.start)
    end

    -- Start the Cremation Watcher: holds one key per kind at each
    -- pyre that can reach that kind of remains, and picks the corpse
    -- itself, because nothing on a corpse ITEM separates a citizen
    -- from an invader.
    local ok_crem, crem = pcall(reqscript, 'making-fuel-cremate-watcher')
    if ok_crem and crem and crem.start then
        pcall(crem.start)
    end

    -- Start the Drain Key Watcher: holds one drain key inside each
    -- retort whose banks carry a whole package of a liquid, and none
    -- anywhere else, so RETORT_DRAIN reads available exactly at the
    -- furnaces that have something to pour.
    local ok_dkey, dkey = pcall(reqscript, 'making-fuel-drain-key')
    if ok_dkey and dkey and dkey.start then
        pcall(dkey.start)
    end

    -- Start the Liquid Fuel Tanks directly after the drain key,
    -- because it is the same kind of script: per building reaction
    -- clones, adopted by the ghost through register_alias, shown only
    -- at the building the player has open. Both need the ghost live
    -- first, and it is by this point.
    --
    -- The fuel WAIVER does not depend on this start. It lives in
    -- making-fuel-access.lua and only reads the tank table. What needs
    -- start() is the FILL: without the fast poll no clone is ever cut
    -- and "fill fuel tank" appears in no furnace's task list.
    local ok_tank, tank = pcall(reqscript, 'making-fuel-tank-fuel')
    if ok_tank and tank and tank.start then
        local ok_s, err_s = pcall(tank.start)
        if ok_s then
            log('DETAIL', "Tank Fuel started.", 'TANK_FUEL')
        else
            log('ERROR', "Tank Fuel FAILED to start: " .. tostring(err_s), 'TANK_FUEL')
        end
    end

    -- Start the Still, beside the tanks its spirit fuels. It owns spirit
    -- from booze: a whole barrel distilled into one vessel, done at
    -- completion because the reaction itself mints nothing. It needs
    -- nothing started before it, and nothing needs it.
    local ok_still, still = pcall(reqscript, 'making-fuel-still')
    if ok_still and still and still.start then
        local ok_s, err_s = pcall(still.start)
        if ok_s then
            log('DETAIL', "Still started.", 'STILL')
        else
            log('ERROR', "Still FAILED to start: " .. tostring(err_s), 'STILL')
        end
    end

    -- Start the Hide Watcher. Butchery pays the animal's real amount on
    -- the skin DF made, as a stack ("dingo skin [3]"), and a job that
    -- uses a stack hands back whatever its reaction did not ask for, so
    -- every consumer takes its share and no more. The skin is DF's own,
    -- so its sprite, rot, rotten prefix, miasma and refuse pile
    -- settings need nothing from this module.
    --
    -- true is ARM. start(false) is the preview mode the CLI exposes,
    -- which reports every butchered animal and changes nothing.
    local ok_hwatch, hwatch = pcall(reqscript, 'making-fuel-hide-watcher')
    if ok_hwatch and hwatch and hwatch.start then
        pcall(hwatch.start, true)
    end

    -- Binder: what a binder reaction makes is set to its measured stacks
    -- when the job finishes and moved onto its source's twin, and the
    -- twins are handed to RM's window service. See
    -- making-fuel-binder-watcher.
    local ok_bind, bind = pcall(reqscript, 'making-fuel-binder-watcher')
    if ok_bind and bind and bind.start then
        pcall(bind.start)
    end

    -- Key materials: the drain keys, the rot key and the cremation keys
    -- (citizen, pet and outsider, all three under the one
    -- MAKING_FUEL_CREMATE_ prefix below) are internal markers no player
    -- should ever see, so RM's window service edits them out of every
    -- menu, keeping them
    -- nowhere. Found by id at every scan, since the drain key mints per
    -- building copies while the game runs. Their raws carry SPECIAL too,
    -- so no civilisation can take them up. The owner name is released at
    -- stop, below.
    --
    -- ---- ONLY THE NEW TAIL ----
    -- MEASURED 2026-09-30 (walk probe, 62,605 inorganics): this select
    -- read every inorganic's id at every scan, 66 ms a call, the largest
    -- cost in the service's backstop scan. Materials are only appended
    -- while the game runs (the drain key's copies land at the end), and a
    -- data cycle restarts this module, which registers a fresh closure.
    -- So the select keeps what it found and how far it read, and reads
    -- only what was appended since. What it kept is checked by id at
    -- every call; if an entry no longer carries a key prefix, or the list
    -- got shorter, it reads again from the start.
    local KEY_MAT_PREFIXES = { 'MAKING_FUEL_DRAIN_KEY', 'MAKING_FUEL_ROT_KEY',
                               'MAKING_FUEL_CREMATE_' }
    local function is_key_id(id)
        for _, p in ipairs(KEY_MAT_PREFIXES) do
            if id:sub(1, #p) == p then return true end
        end
        return false
    end
    local key_found, key_read = {}, 0   -- { 0, index } pairs; inorganics read so far
    local wapi = _G.refinish_window_api
    if wapi and wapi.hide then
        wapi.hide('MAKING_FUEL_KEYS', function()
            local all = df.global.world.raws.inorganics.all
            local n = #all
            local good = n >= key_read
            for _, e in ipairs(key_found) do
                if not good then break end
                good = is_key_id(tostring(all[e[2]].id))
            end
            if not good then key_found, key_read = {}, 0 end
            for i = key_read, n - 1 do
                if is_key_id(tostring(all[i].id)) then key_found[#key_found + 1] = { 0, i } end
            end
            key_read = n
            -- A fresh list each call, as before: the service may keep it.
            local out = {}
            for i, e in ipairs(key_found) do out[i] = { e[1], e[2] } end
            return out
        end)
    else
        log('WARNING', "RM's stockpile window service cannot hide, so the key"
            .. ' materials show in the menus.', 'KEYS')
    end

    -- ---- MATERIALS NAMED LIKE VANILLA ONES ----
    -- A fixed material named as plainly as a vanilla one would stand in every
    -- material list beside the real thing. BONE_MEAL is named "bone" so its
    -- meal reads "bone meal", and a material called bone would sit in the
    -- stone lists beside the creatures' bone. RM's window service edits it
    -- out of every menu but finished goods, where its meal files, as it keeps
    -- the stone clay binder twins (making-fuel-binder-watcher). Found once by
    -- id and checked by id at every scan, so the scan never walks the
    -- inorganics for it (ONLY THE NEW TAIL, above, is why that matters).
    local NAMED_IDS = { 'MAKING_FUEL_BONE_MEAL' }
    local named_at = {}   -- id -> inorganic index
    if wapi and wapi.hide then
        wapi.hide('MAKING_FUEL_NAMED', function()
            local all = df.global.world.raws.inorganics.all
            local out = {}
            for _, id in ipairs(NAMED_IDS) do
                local i = named_at[id]
                if not (i and i < #all and tostring(all[i].id) == id) then
                    i = nil
                    pcall(function()
                        local info = dfhack.matinfo.find('INORGANIC:' .. id)
                        if info then i = info.index end
                    end)
                    named_at[id] = i
                end
                if i then out[#out + 1] = { 0, i } end
            end
            return out
        end, { keep_in = { 'finished_goods.mats' } })
    end

    -- ---- MATERIALS NAMED FOR THEIR FORM ----
    -- Some materials are named to read right beside their form, not alone:
    -- mash's are named for their state, "fresh" and "dried", so the item
    -- reads "fresh mash", and BONE_MEAL is named "bone" so its meal reads
    -- "bone meal". Dried peat's is named "dried" since 2026-10-13, so its
    -- peat tool reads "dried peat" (making_fuel_tools.json, PEAT). A
    -- stockpile settings row shows the material alone, which read just
    -- "fresh", "dried" and "bone", so RM's window service rewrites
    -- those rows and only those (THE MENU LABEL in
    -- refinish-stockpile-windows.lua). Bone meal's row stays listed in
    -- finished goods, where the named hide above keeps it, and reads "bone
    -- meal" there. Found once by id and checked by id at every scan, like
    -- the named materials above.
    local LABELS = { MAKING_FUEL_MASH = 'fresh mash', MAKING_FUEL_MASH_DRIED = 'dried mash',
                     MAKING_FUEL_PEAT_DRIED = 'dried peat',
                     MAKING_FUEL_BONE_MEAL = 'bone meal' }
    local label_at = {}   -- id -> inorganic index
    if wapi and wapi.label then
        wapi.label('MAKING_FUEL_LABELS', function()
            local all = df.global.world.raws.inorganics.all
            local out = {}
            for id, text in pairs(LABELS) do
                local i = label_at[id]
                if not (i and i < #all and tostring(all[i].id) == id) then
                    i = nil
                    pcall(function()
                        local info = dfhack.matinfo.find('INORGANIC:' .. id)
                        if info then i = info.index end
                    end)
                    label_at[id] = i
                end
                if i then out[#out + 1] = { 0, i, text } end
            end
            return out
        end)
    end

    -- Fertilizer: RM runs its fertilize service only while a module asks
    -- (refinish-fertilize.lua, ONLY ON REQUEST). This module's manure,
    -- compost, shoddy, bone meal and ammonium sulfate carry the FERTILIZER
    -- class that service opens DF's fertilize job to. Withdrawn at stop.
    local fapi = _G.refinish_fertilize_api
    if fapi and fapi.request then
        fapi.request('MAKING_FUEL')
    else
        log('WARNING', "RM's fertilize service is not loaded, so this module's"
            .. ' fertilizers cannot go on the fields.', 'FERTILIZE')
    end

    -- Dung bricks: the reaction and its temper, dried dung, to RM's brick
    -- service (DUNG BRICKS, above). Here in the pipeline, before RM starts
    -- that service. The dung's volume is read off the pile tool, and the
    -- dung burns out in the firing, so it keeps what the clay keeps
    -- (keep 'CLAY'). Without the service the reaction makes DF's one brick.
    local bapi = _G.refinish_bricks_api
    if bapi and bapi.register then
        local ok_br, done_br, why_br = pcall(bapi.register, BRICKS_DUNG,
            { tool = 'MAKING_FUEL_PILE', keep = 'CLAY', word = 'dung' })
        if not (ok_br and done_br) then
            -- ERROR: dung bricks make DF's one brick, not eight.
            log('ERROR', 'Dung bricks not registered with the brick service: '
                .. tostring(ok_br and why_br or done_br), 'BRICKS')
        end
    else
        -- WARNING: dung bricks make DF's one brick.
        log('WARNING', "RM's brick service is not loaded, so make clay bricks"
            .. " with dung makes DF's one brick.", 'BRICKS')
    end

    -- Organic storage categories: dyes into PlantPowder (Food / Milled
    -- Plants), so a stockpile setting can address them. RM does the
    -- registering (refinish-stockpile-organic); this module only claims
    -- its materials. See making-fuel-stockpile-organic.lua.
    local ok_org, org = pcall(reqscript, 'making-fuel-stockpile-organic')
    if ok_org and org and org.start then
        pcall(org.start)
    end

    -- The Bark Dye push is gone: its one consumer, GRIND_BARK, was
    -- replaced by per-tree log and bark routes that name their
    -- materials by token (making-fuel-tree-dyes.lua), so nothing is
    -- pushed onto vanilla WOOD materials any more.

    -- Tinder twins: pushed here, popped at stop, RAM only.
    local ok_tw, err_tw = pcall(function()
        reqscript('making-fuel-tinder-mat').start()
    end)
    if not ok_tw then
        log('ERROR', "Tinder twin push FAILED: " .. tostring(err_tw), 'TINDER_MAT')
    end
    -- Aggregate stone twins are RM's now, with the gravel they serve:
    -- the module engine pushes them at one fixed step when the catalog
    -- carries GRAVEL, which this module no longer requests (2026-10-06:
    -- asphalt takes slag, which is AGGREGATE too). See refinish-material-aggregate.lua.

    -- Start the Vanilla Job Hijack
    -- Start the Coal Exterminator FIRST among the background
    -- scripts: nothing downstream may pay out builtin coal into a
    -- world where the watcher is not yet listening.
    --
    -- The menu key goes before it (making-fuel-access.lua, THE KEY IS
    -- KEPT): it is builtin coal kept from the last session, and the
    -- watcher's opening sweep converts every builtin coal bar but the
    -- published key, and nothing is published until the key is adopted.
    local ok_key, keyer = pcall(reqscript, 'making-fuel-access')
    if ok_key and keyer and keyer.adopt_key then pcall(keyer.adopt_key) end
    local ok_coal, coal = pcall(reqscript, 'making-fuel-coal-watcher')
    if ok_coal and coal and coal.start then
        local ok_s, err_s = pcall(coal.start)
        if ok_s then
            log('DETAIL', "Coal Watcher started.", 'COAL_WATCHER')
        else
            -- ERROR: builtin coal can be paid into the world unwatched.
            log('ERROR', "Coal Watcher FAILED to start: " .. tostring(err_s), 'COAL_WATCHER')
        end
        local ok_tw, tw = pcall(reqscript, 'making-fuel-tinder-watcher')
        if ok_tw and tw then
            pcall(tw.start)
            log('DETAIL', "Tinder Watcher started.", 'TINDER_WATCHER')
        end
        -- Tool tint is RM's now (refinish-sprite-tool-tint.lua): gravel
        -- and sawdust declare "tint" in their RM catalog registrations in
        -- refinish-core-payload.lua (in making_fuel_tools.json until those
        -- forms moved to RM). Cinders declared it too until RM dropped the
        -- unused cinder form, 2026-09-25.
    end

    -- Start the Menu Shaper: the poofed builtin furnace jobs
    -- (MakeCharcoal, MakeAsh) are removed from the task menus and
    -- from the manager's New Work Order list; CHAR_LOG and ASH_LOG
    -- carry those names in module diction now. The hijacker below
    -- still pays any vanilla order that already exists.
    local ok_shaper, shaper = pcall(reqscript, 'making-fuel-menu-shaper')
    if ok_shaper and shaper and shaper.start then
        pcall(shaper.start)
        log('DETAIL', "Menu Shaper started.", 'MENU_SHAPER')
    end

    -- Start the Order Suggestions: on a work order's conditions screen,
    -- DF's refined coal suggestion is swapped, in DF's own list, for the
    -- fuel conditions of the order's building, which DF's add button then
    -- copies onto the order (making-fuel-order-suggestions.lua).
    local ok_osug, osug = pcall(reqscript, 'making-fuel-order-suggestions')
    if ok_osug and osug and osug.start then
        local ok_s, err_s = pcall(osug.start)
        if ok_s then
            log('DETAIL', "Order Suggestions started.", 'ORDER_SUGGESTIONS')
        else
            log('ERROR', "Order Suggestions FAILED to start: " .. tostring(err_s),
                'ORDER_SUGGESTIONS')
        end
    elseif not ok_osug then
        log('ERROR', "COULD NOT LOAD making-fuel-order-suggestions: " .. tostring(osug),
            'ORDER_SUGGESTIONS')
    end

    local ok_hijack, hijack = pcall(reqscript, 'making-fuel-hijacker')
    if ok_hijack and hijack and hijack.start then
        local ok_s, err_s = pcall(hijack.start)
        if ok_s then
            log('DETAIL', "Job Hijack started.", 'HIJACKER')
        else
            log('ERROR', "Job Hijack FAILED to start: " .. tostring(err_s), 'HIJACKER')
        end
    end

    -- Start the Ash Bar Sprite. It writes bar_texpos and texflag on
    -- builtin ASH, which is a DF object, so it washes on stop and is
    -- torn down with the other DF mutators. Safe when the art is not
    -- installed: it says so and leaves vanilla's bar alone.
    local ok_ashart, ashart = pcall(reqscript, 'making-fuel-ash-sprite')
    if ok_ashart and ashart and ashart.start then
        local ok_s, err_s = pcall(ashart.start)
        if not ok_s then
            log('ERROR', "Ash Sprite FAILED to start: " .. tostring(err_s), 'ASH_SPRITE')
        end
    end

    -- Say what the tint system actually did. By here the injects have
    -- run, so this is the first honest moment to report. One line at
    -- NORMAL, because silence should mean a subsystem did not run and
    -- never that it succeeded.
    local ok_tart, tart = pcall(reqscript, 'refinish-sprite-art')
    if ok_tart and tart and tart.report then pcall(tart.report) end

    -- Start Universal Fuel Access. Last in, first out: it holds the
    -- menu key, a real item in the world, so it is torn down before
    -- anything else. The key itself outlives the stop, locked (THE KEY
    -- IS KEPT, in making-fuel-access.lua).
    local ok_access, access = pcall(reqscript, 'making-fuel-access')
    if ok_access and access and access.start then
        local ok_s, err_s = pcall(access.start)
        if ok_s then
            log('DETAIL', "Universal Fuel Access started.", 'FUEL_ACCESS')
        else
            log('ERROR', "Fuel Access FAILED to start: " .. tostring(err_s), 'FUEL_ACCESS')
        end
    end
end

local function stop_background_scripts()
    -- Stop Universal Fuel Access FIRST. It holds a minted item, and
    -- LIFO teardown means the thing that touched the world last is
    -- undone first. A save keeps the menu key, locked and one bar
    -- again (making-fuel-access.lua, THE KEY IS KEPT).
    local ok_access, access = pcall(reqscript, 'making-fuel-access')
    if ok_access and access and access.stop then
        pcall(access.stop)
    end

    -- Ash Bar Sprite next, for the same reason: it holds two written
    -- fields on builtin ASH, and DF's own object must be handed back
    -- unmarked before RAM is cleared.
    local ok_ashart, ashart = pcall(reqscript, 'making-fuel-ash-sprite')
    if ok_ashart and ashart and ashart.stop then
        pcall(ashart.stop)
    end

    -- Coal watcher second in teardown: the key is already locked,
    -- and everything still capable of paying out builtin coal is
    -- torn down after this, into a world with nothing listening,
    -- which is fine because nothing runs jobs during teardown.
    local ok_coal, coal = pcall(reqscript, 'making-fuel-coal-watcher')
    if ok_coal and coal and coal.stop then
        pcall(coal.stop)
    end

    local ok_shaper, shaper = pcall(reqscript, 'making-fuel-menu-shaper')
    if ok_shaper and shaper and shaper.stop then
        pcall(shaper.stop)
    end

    -- Stop the Order Suggestions. Entries already swapped stay in DF's
    -- list until DF builds it afresh at the screen's next opening.
    local ok_osug, osug = pcall(reqscript, 'making-fuel-order-suggestions')
    if ok_osug and osug and osug.stop then
        pcall(osug.stop)
    end
    local ok_tinder, tinder = pcall(reqscript, 'making-fuel-tinder-watcher')
    if ok_tinder and tinder and tinder.stop then
        pcall(tinder.stop)
    end

    -- The adaptive engine stops for this module.
    local adaptive = _G.refinish_adaptive_api
    if adaptive and adaptive.unregister then
        pcall(adaptive.unregister, 'MAKING_FUEL')
    end

    -- Stop the Kindling Spawner
    local ok_spawner, spawner = pcall(reqscript, 'making-fuel-branch-spawner')
    if ok_spawner and spawner and spawner.stop then
        pcall(spawner.stop)
    end

    -- Stop the Dung Spawner
    local ok_pooper, pooper = pcall(reqscript, 'making-fuel-pooper')
    if ok_pooper and pooper and pooper.stop then
        pcall(pooper.stop)
    end

    -- Stop the Rot Watcher
    local ok_rotw, rotw = pcall(reqscript, 'making-fuel-rot-watcher')
    if ok_rotw and rotw and rotw.stop then
        pcall(rotw.stop)
    end

    -- Stop the Cremation Watcher
    local ok_crem, crem = pcall(reqscript, 'making-fuel-cremate-watcher')
    if ok_crem and crem and crem.stop then
        pcall(crem.stop)
    end

    -- Stop the Drain Key Watcher
    local ok_dkey, dkey = pcall(reqscript, 'making-fuel-drain-key')
    if ok_dkey and dkey and dkey.stop then
        pcall(dkey.stop)
    end

    -- Stop the Liquid Fuel Tanks beside the drain key, mirror of the
    -- start. stop() darkens every fill clone on the way out, so a dead
    -- session cannot leave "fill fuel tank" standing in a building
    -- with no tank. The clones are left to the engine's prefix sweep.
    local ok_tank, tank = pcall(reqscript, 'making-fuel-tank-fuel')
    if ok_tank and tank and tank.stop then
        pcall(tank.stop)
    end

    -- Stop the Still, mirror of the start. Its carry is written through
    -- as each barrel is distilled, so nothing is settled on the way out.
    local ok_still, still = pcall(reqscript, 'making-fuel-still')
    if ok_still and still and still.stop then
        pcall(still.stop)
    end

    -- Stop the Hide Watcher.
    local ok_hwatch, hwatch = pcall(reqscript, 'making-fuel-hide-watcher')
    if ok_hwatch and hwatch and hwatch.stop then
        pcall(hwatch.stop)
    end

    -- Stop the Binder Watcher.
    local ok_bind, bind = pcall(reqscript, 'making-fuel-binder-watcher')
    if ok_bind and bind and bind.stop then
        pcall(bind.stop)
    end

    -- The key materials' and the named materials' hides, made at start.
    local wapi = _G.refinish_window_api
    if wapi and wapi.unhide then wapi.unhide('MAKING_FUEL_KEYS') end
    if wapi and wapi.unhide then wapi.unhide('MAKING_FUEL_NAMED') end
    if wapi and wapi.unlabel then wapi.unlabel('MAKING_FUEL_LABELS') end

    -- The fertilize request, made at start.
    local fapi = _G.refinish_fertilize_api
    if fapi and fapi.withdraw then fapi.withdraw('MAKING_FUEL') end

    -- The dung brick recipe, registered at start. RM's brick service drops
    -- every module recipe at its own stop too, which comes first.
    local bapi = _G.refinish_bricks_api
    if bapi and bapi.unregister then pcall(bapi.unregister, BRICKS_DUNG) end

    -- The organic category claims go; RM removes nothing from DF's
    -- lists, which are rebuilt from the raws on load.
    local ok_org, org = pcall(reqscript, 'making-fuel-stockpile-organic')
    if ok_org and org and org.stop then
        pcall(org.stop)
    end

    -- Stop Air Drying.
    local ok_airdry, airdry = pcall(reqscript, 'making-fuel-air-dry')
    if ok_airdry and airdry and airdry.stop then
        pcall(airdry.stop)
    end

    pcall(function() reqscript('making-fuel-tinder-mat').stop() end)

    -- The manufactured textures are KEPT, not freed. Deleting them here
    -- crashed DF twice on the way out of a world, 2026-09-22 at 16:55
    -- and 17:10, inside DFHack's own texture code where pcall cannot
    -- reach. They live in the reserved range, which is never wiped, so
    -- the next start reuses them rather than making a second set. See
    -- TEARDOWN: KEPT, NOT FREED in refinish-sprite-art.lua.
    --
    -- The call stays: it reports the count, and the decision keeps one
    -- owner rather than being half here and half there.
    local ok_tart, tart = pcall(reqscript, 'refinish-sprite-art')
    if ok_tart and tart and tart.release_all then pcall(tart.release_all) end

    -- Stop the Vanilla Job Hijack
    -- No coal watcher call belongs here. It is stopped above,
    -- second in the teardown order, right after fuel access.
    -- A start() block used to sit at this spot, pasted in from
    -- start_background_scripts, so every shutdown stopped the
    -- watcher and then immediately re-armed onItemCreated and
    -- the poll sweep into a world being torn down.
    local ok_hijack, hijack = pcall(reqscript, 'making-fuel-hijacker')
    if ok_hijack and hijack and hijack.stop then
        pcall(hijack.stop)
    end
end


-- ==========================================
-- REGISTRATION
-- ==========================================
-- Connects to RM's module engine and registers a listener
-- that fires when RM broadcasts its startup token call.
-- The listener loads JSONs, runs value calculation if needed,
-- and returns pre-built data tables to the engine.
-- ==========================================
local function register_with_rm()
    -- Locate RM's module engine. If RM isn't installed, this
    -- fails gracefully: the module just doesn't register.
    local ok, engine = pcall(dfhack.script_environment, 'refinish-module-engine')
    if not ok or not engine or not engine.register_listener then
        return
    end

    engine.register_listener(MODULE_NAME, function()
        -- Every bail below logs its reason as an ERROR. The engine only
        -- records "listener returned nil", so the reason has to come
        -- from here: a trailing comma in a reaction file once cost a
        -- full cycle with no reason given. These used to be prints,
        -- shadowed so they reached the log as well as the console.
        -- Resolve our mod's root folder at runtime.
        -- scriptmanager.getModSourcePath returns paths like:
        --   "mods/2945575779/" (Steam Workshop)
        --   "data/installed_mods/making_fuel (108)/" (installed)
        local mod_path = scriptmanager.getModSourcePath(MODULE_ID)
        if not mod_path then
            log('ERROR', "Cannot resolve mod path for ID '" .. MODULE_ID .. "'.",
                'REGISTER')
            return nil
        end

        local data_path = mod_path .. "data/"
        log('DETAIL', "Loading from " .. data_path, 'REGISTER')

        -- ---- LOAD JSON DATA ----
        -- Both files are optional (either can be nil in config),
        -- but at least one must succeed for the module to register.
        local mat_data = nil
        local rxn_data = nil

        if MATERIALS_FILE then
            mat_data = load_json(data_path .. MATERIALS_FILE)
            if not mat_data then
                log('ERROR', "Failed to load " .. MATERIALS_FILE, 'REGISTER')
                return nil
            end
        end

        -- ---- REACTIONS: SPLIT FILES, ONE MERGED PAYLOAD ----
        -- Each part carries the same schema as the old single file
        -- ({module, categories, reactions}); the merge rebuilds
        -- exactly what the engine has always received, so nothing
        -- downstream of this block changes. A missing part or a key
        -- collision is a hard stop naming the file, because a
        -- silently thinner reaction set is the worst outcome here.
        if REACTIONS_FILES then
            local seen_rxn, seen_cat = {}, {}
            for _, fname in ipairs(REACTIONS_FILES) do
                local part = load_json(data_path .. fname)
                if not part then
                    log('ERROR', "Failed to load " .. fname, 'REGISTER')
                    return nil
                end
                if not rxn_data then
                    -- The first part donates the module identity.
                    rxn_data = { module = part.module,
                                 categories = {}, reactions = {} }
                end
                for _, cat in ipairs(part.categories or {}) do
                    if seen_cat[cat.key] then
                        log('ERROR', "category [" .. cat.key
                            .. "] in " .. fname .. " and "
                            .. seen_cat[cat.key] .. ". Fix before load.",
                            'REGISTER')
                        return nil
                    end
                    seen_cat[cat.key] = fname
                    table.insert(rxn_data.categories, cat)
                end
                for _, rxn in ipairs(part.reactions or {}) do
                    if seen_rxn[rxn.key] then
                        log('ERROR', "reaction [" .. rxn.key
                            .. "] in " .. fname .. " and "
                            .. seen_rxn[rxn.key] .. ". Fix before load.",
                            'REGISTER')
                        return nil
                    end
                    seen_rxn[rxn.key] = fname
                    table.insert(rxn_data.reactions, rxn)
                end
            end
        end

        -- Tools are the third data file. Optional like the other two.
        -- A module with no tools sets TOOLS_FILE to nil and nothing
        -- downstream fires.
        local tool_data = nil

        if TOOLS_FILE then
            tool_data = load_json(data_path .. TOOLS_FILE)
            if not tool_data then
                log('ERROR', "Failed to load " .. TOOLS_FILE, 'REGISTER')
                return nil
            end
        end

        -- Buildings are the fourth data file, optional like the
        -- rest. Fully injected: no raws twin should exist once
        -- this is live, or the injector's duplicate guard skips.
        local bld_data = nil

        if BUILDINGS_FILE then
            bld_data = load_json(data_path .. BUILDINGS_FILE)
            if not bld_data then
                log('ERROR', "Failed to load " .. BUILDINGS_FILE, 'REGISTER')
                return nil
            end
        end

        -- ---- PLANTS ----
        -- The host carrying the coal materials. Optional twice over:
        -- PLANTS_FILE nil turns it off, and a missing file is not a
        -- fault either. Neither case is a bail, because a module
        -- without the host is the module as it shipped before, with
        -- inorganic coals and a "bars" suffix.
        --
        -- Deliberately NOT in the bail test below: plants alone are
        -- not a reason to inject, and their absence is not a reason
        -- to stop.
        local plt_data = nil
        if PLANTS_FILE then
            plt_data = load_json(data_path .. PLANTS_FILE)
            if not plt_data then
                -- INFO: an optional file, and running without it is the
                -- module as it shipped before the host existed.
                log('INFO', "no plants file, running without"
                      .. " the plant host.", 'REGISTER')
            end
        end

        -- Bail only if all three are missing. A tools-only module is a
        -- legitimate shape now: containers are infrastructure and a
        -- module could ship nothing else.
        if not mat_data and not rxn_data and not tool_data and not bld_data then
            log('ERROR', "No data files loaded, nothing to inject.", 'REGISTER')
            return nil
        end

        log('DETAIL', "Data loaded successfully.", 'REGISTER')

        -- ---- WEIGHTED VALUE CALCULATION ----
        -- For materials with value=null, compute from a linked
        -- reaction's BAR reagents. The link is explicit:
        -- each material can specify "value_from_reaction" with
        -- the key of the reaction to derive its value from.
        --
        -- Example material JSON:
        --   { "key": "ALLOY_SHAKUDO", "value": null,
        --     "value_from_reaction": "FORGE_SHAKUDO", ... }
        --
        -- If no materials have value=null, this block is inert.
        if mat_data and rxn_data then
            local has_null_values = false
            for _, mat in ipairs(mat_data.materials) do
                if mat.value == nil then
                    has_null_values = true
                    break
                end
            end

            if has_null_values then
                -- Build reaction lookup for value resolution
                local rxn_lookup = {}
                for _, rxn in ipairs(rxn_data.reactions) do
                    rxn_lookup[rxn.key] = rxn
                end

                for _, mat in ipairs(mat_data.materials) do
                    if mat.value == nil then
                        -- Look for explicit reaction linkage
                        if mat.value_from_reaction then
                            local rxn = rxn_lookup[mat.value_from_reaction]
                            if rxn and rxn.reagents then
                                mat.value = calculate_weighted_value(rxn.reagents)
                            end
                        end
                        -- Final fallback: every material needs a value
                        if mat.value == nil then
                            mat.value = 1
                        end
                    end
                end
            end
        end

        -- ---- BACKGROUND SCRIPTS: STARTED BY RM ----
        -- Not here. They used to start right here, inside this token
        -- call and so before RM validated anything: a rejected Making
        -- Fuel kept every watcher running and looked loaded, and they
        -- ran on through every save while the data was out of RAM. RM
        -- now runs the start hook in the return table below once this
        -- module is accepted and its assets are in RAM, and the stop
        -- hook before it takes them out (refinish-module-engine, MODULE
        -- LIFECYCLE).
        --
        -- RM's adaptive engine still receives this reactions table (the
        -- registration in start_background_scripts) and derives its
        -- adaptive configuration from it, so the JSON is the only place
        -- a reaction's adaptive status is ever declared.
        local bg_reactions = rxn_data and rxn_data.reactions

        -- ==========================================
        -- RUNTIME MATERIALS
        -- ==========================================
        -- The JSON file is the whole material list, copied into its own
        -- table so what goes to the engine is this module's list alone.
        -- A per creature hide roster used to be appended here; hides
        -- are DF's own skins now (making-fuel-hide-watcher.lua).
        local runtime_mats = {}
        if mat_data and mat_data.materials then
            for _, m in ipairs(mat_data.materials) do
                runtime_mats[#runtime_mats + 1] = m
            end
        end
        log('DETAIL', string.format('%d JSON material(s).', #runtime_mats), 'REGISTER')

        -- ---- BINDER TWINS, GENERATED ----
        -- One twin per material a binder is made from, carrying the role
        -- the presses gate on (BINDER or BINDER_CARBON), so nothing that
        -- can be mined carries one. A soil clay's twin is stone clay,
        -- listed under Stone/clay in its own right; a stone source's twin
        -- is hidden and files wherever its source does. Binders are moved
        -- onto their twins as they are made. RM validates, injects and
        -- sweeps the twins like any JSON entry. See
        -- making-fuel-binder-watcher.lua.
        local ok_bt, err_bt = pcall(function()
            reqscript('making-fuel-binder-watcher').generate_binder_twins(runtime_mats,
                mat_data and mat_data.module and mat_data.module.prefix)
        end)
        if not ok_bt then
            log('ERROR', "Binder twin generation FAILED: " .. tostring(err_bt), 'BINDER_TWINS')
        end

        -- ---- TREE BARK DYES, GENERATED ----
        -- One bark dye per tree in this world, built from the live
        -- plant raws and handed to RM with the JSON data: a
        -- TREE_DYE_HOST plant carrying the new dyes, and their log and bark routes. RM validates,
        -- injects and sweeps them like any JSON entry. See
        -- making-fuel-tree-dyes.lua.
        local ok_td, err_td = pcall(function()
            reqscript('making-fuel-tree-dyes').generate(plt_data, rxn_data,
                mat_data and mat_data.module and mat_data.module.prefix)
        end)
        if not ok_td then
            log('ERROR', "Tree bark dye generation FAILED: " .. tostring(err_td), 'TREE_DYES')
        end

        -- ---- RETURN TO ENGINE ----
        -- Pre-built payloads (Lua power user mode). The engine
        -- accepts either JSON file paths or direct Lua tables.
        -- By loading and processing here, we can inject computed
        -- values before the engine sees the data.
        -- ---- WHAT THIS MODULE ASKS RM'S CATALOG FOR ----
        -- The engine reads ONE module block from this response, the first
        -- of materials, reactions and tools below, but the forms this
        -- module asks for are declared in the tools file's block
        -- ("requires"). Gathered here from every file's block into the one
        -- the engine sees, so a request declared in any of them counts.
        -- Without this the requests never reached the engine.
        local module_block = mat_data and mat_data.module or
                             rxn_data and rxn_data.module or
                             tool_data and tool_data.module or nil
        if module_block then
            local req, seen = {}, {}
            for _, blk in ipairs({ mat_data and mat_data.module or false,
                                   rxn_data and rxn_data.module or false,
                                   tool_data and tool_data.module or false }) do
                if blk and type(blk.requires) == 'table' then
                    for _, name in ipairs(blk.requires) do
                        if not seen[name] then
                            seen[name] = true
                            req[#req + 1] = name
                        end
                    end
                end
            end
            if #req > 0 then module_block.requires = req end
        end

        return {
            materials  = (#runtime_mats > 0) and runtime_mats or nil,
            plants     = plt_data and plt_data.plants or nil,
            reactions  = rxn_data and rxn_data.reactions or nil,
            categories = rxn_data and rxn_data.categories or nil,
            tools      = tool_data and tool_data.tools or nil,
            buildings  = bld_data and bld_data.buildings or nil,
            buildings_dir = bld_data and data_path or nil,
            module     = module_block,

            -- ---- LIFECYCLE, RUN BY RM ----
            -- Guarded as a whole as well as line by line: a throw anywhere
            -- in either sequence costs the background scripts, never the
            -- module's data or RM.
            start      = function()
                local ok_bg, err_bg = pcall(start_background_scripts, bg_reactions)
                if not ok_bg then
                    log('ERROR', "Background scripts FAILED part way: "
                        .. tostring(err_bg), 'MODULE')
                end
            end,
            stop       = function()
                local ok_st, err_st = pcall(stop_background_scripts)
                if not ok_st then
                    log('ERROR', "Teardown FAILED part way: " .. tostring(err_st), 'MODULE')
                end
            end,
        }
    end, MODULE_ID)
end


-- ==========================================
-- SHUTDOWN HOOK
-- ==========================================
-- The background scripts are no longer stopped here: RM runs the stop
-- hook on every unload path, the map unload failsafe included (see
-- BACKGROUND SCRIPTS: STARTED BY RM). What stays is the fort's own.
dfhack.onStateChange.making_fuel_unload = function(code)
    if code == SC_MAP_UNLOADED then
        -- The handle goes with the fort. The balances stay in its save,
        -- written through by RM's bank service, and the next fort opens
        -- its own from its own save, so nothing leaks between forts.
        _G.refinish_fuel_bank = nil
    end
end


-- ==========================================
-- AUTO-REGISTER ON LOAD
-- ==========================================
register_with_rm()

-- The settings page, declared at load so it is there whenever the HUD
-- opens. The settings file logs its own refusals; this only catches a
-- file that will not load at all.
do
    local ok_set, set = pcall(reqscript, 'making-fuel-settings')
    if ok_set and set and set.register then
        pcall(set.register)
    elseif not ok_set then
        log('ERROR', "COULD NOT LOAD making-fuel-settings: " .. tostring(set)
            .. ". No settings page.", 'SETTINGS')
    end
end

return _ENV