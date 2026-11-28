--@ module = true
-- making-fuel-stockpile-organic.lua
-- ==========================================
-- MAKING FUEL: ORGANIC CATEGORY CLAIMS
-- ==========================================
-- Which of this module's materials belong in which of DF's organic
-- storage categories. RM does the registering (refinish-stockpile-organic.lua);
-- this file only says which materials:
--
--   dyes        -> PlantPowder  every IS_DYE material on this module's
--                               plant hosts, where vanilla keeps dyes
--                               (Food / Milled Plants)
--
-- This was two scripts, making-fuel-hide-stock.lua and
-- making-fuel-dye-stock.lua, each carrying RM's recipe. The claim is
-- made from start() in the token call, before RM starts, and RM keeps
-- polling until the selector finds its materials. What they measured
-- about the mechanism now heads refinish-stockpile-organic.lua; what was
-- this module's own is below.
--
-- The hide glob claim went with the hide globs (2026-09-26): hides are
-- DF's own skins now, and refuse piles take them natively.
--
-- ---- WHY THE DYES ARE PLANT MATERIALS (measured 2026-09-23) ----
-- The dyes were first injected as INORGANICS, and that failed both ways
-- a player could see:
--   With the plant powder claim (POWDER_MISC, POWDER_MISC_PLANT) and a
--   Milled Plants registration, they were listed by name but never
--   hauled: flags, back-reference and switched-on slots all matched a
--   vanilla dye that hauled at once (making-fuel-stock-probe diff).
--   Without the claim, DF hauled their bags straight to Furniture as
--   Bags, exactly as it stores vanilla plaster, and they were listed
--   nowhere. Unlisted reads as missing and broken.
-- No stockpile category lists an inorganic powder by name and also hauls
-- by that listing. So the dyes live on the module's DYE_HOST plant
-- (making_fuel_plants.json) as plant materials, where DF files them under
-- Milled Plants natively. Plant materials made at run time are missing
-- from the list DF builds at load too, so they are still claimed. An
-- inorganic module dye is reported, never claimed: registering one is
-- what stranded them in the dyer.
-- ==========================================

-- Ours: the module prefix AND IS_DYE. Varnish and every other module
-- material carry the prefix without the flag.
local PLANT_PREFIX = 'MAKING_FUEL_'

local LOG_SYS, LOG_SUB = 'MAKING_FUEL', 'ORGANIC'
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

local function try(fn, dflt)
    local ok, v = pcall(fn)
    if ok and v ~= nil then return v end
    return dflt
end

-- ---- DYES ----
-- Every IS_DYE material on this module's plant hosts (any plant whose id
-- carries the module prefix), addressed by its PLANT_MAT token so the
-- (mat_type, mat_index) come from dfhack.matinfo.find: the plant material
-- numbering is DF's own, not worked out here. Each entry is the same shape
-- as every vanilla entry in the enumeration.
local function dyes()
    local out = {}
    local plants = try(function() return df.global.world.raws.plants.all end)
    if not plants then return out end
    for _, p in ipairs(plants) do
        local pid = try(function() return tostring(p.id) end, '')
        if pid:find(PLANT_PREFIX, 1, true) == 1 then
            for _, m in ipairs(try(function() return p.material end, {})) do
                if try(function() return m.flags.IS_DYE end) then
                    local token = 'PLANT_MAT:' .. pid .. ':' .. tostring(m.id)
                    local info = try(function() return dfhack.matinfo.find(token) end)
                    if info then
                        out[#out + 1] = { mt = info.type, mi = info.index,
                                          mat = m, label = token }
                    end
                end
            end
        end
    end
    return out
end

-- ---- AN AUTHORING CHECK, KEPT FROM DYE STOCK ----
-- A dye declared as an inorganic is not claimed: DF stores an inorganic
-- powder as its bag under Furniture, unlisted. Named once per start.
local function inorganic_dyes()
    local out = {}
    local list = try(function() return df.global.world.raws.inorganics.all end, {})
    for _, inorg in ipairs(list) do
        local hit = try(function()
            return tostring(inorg.id):find(PLANT_PREFIX, 1, true) == 1
                   and inorg.material.flags.IS_DYE
        end, false)
        if hit then out[#out + 1] = tostring(inorg.id) end
    end
    return out
end

function start()
    local api = _G.refinish_organic_api
    if not api or not api.claim then
        -- ERROR: module dyes have no stockpile slot.
        log('ERROR', 'refinish-stockpile-organic is not loaded; dyes are'
            .. ' not registered this session.', 'START')
        return
    end
    local ok_d, why_d = api.claim('MAKING_FUEL_DYES', 'PlantPowder', dyes)
    if not ok_d then log('ERROR', 'dye claim refused: ' .. tostring(why_d), 'START') end
    local stray = inorganic_dyes()
    if #stray > 0 then
        log('WARNING', ('%d dye(s) declared as inorganics, not registered: %s. DF stores'
            .. ' an inorganic powder as its bag under Furniture, unlisted; declare'
            .. ' dyes on a plant host.'):format(#stray, table.concat(stray, ', ')), 'START')
    end
end

function stop()
    local api = _G.refinish_organic_api
    if api and api.unclaim then
        api.unclaim('MAKING_FUEL_DYES')
    end
end