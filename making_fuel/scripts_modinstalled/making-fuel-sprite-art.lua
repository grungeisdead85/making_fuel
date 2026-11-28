-- making-fuel-sprite-art.lua
-- =====================================================================
-- MAKING FUEL CHAR MAPS
-- =====================================================================
-- The art for every material slot that has to take its material's
-- colour, and for the binder tool, which RM's tool tint dresses in each
-- binder's material colour. One character per pixel, space transparent,
-- ramp characters documented in refinish-sprite-art.lua.
--
-- These are NOT on making_fuel_byproducts.png in any load bearing way.
-- The sheet carries reference copies so both routes show the same
-- picture, but nothing reads pixels back out of a PNG, so when the two
-- disagree THIS FILE WINS. Edit here, mirror to the sheet if you care
-- about the sheet staying honest.
--
-- All four sit on the neutral ramp at 56 to 199. The coke pair used to
-- live on the dark charcoal ramp, which was right when the art had to
-- look like coal unaided and wrong the moment a tint arrived.
--
--   coal        the vanilla charcoal pile, ramp stretched into the
--               adaptive band. Worn by the coal host coals (charcoal,
--               coke, coal). Peat and dried peat wear the same picture
--               registered again as peat, below, so each can take its
--               own palette shift (2026-09-26), and so does the CINDER
--               coal, as cinder.
--   green_coke  a mound of coarse porous chunks, drawn for it
--               (2026-09-26): the coal pile's language (lit crowns, dark
--               seams, glints) in fewer, bigger lumps, so it reads as a
--               coke without reading as the coal pile. It replaced
--               coarse unbroken lumps drawn as squares.
--   binder      a heap of fine granules filling the tile, which reads
--               as a melted pile. Drawn for coke breeze (redrawn
--               2026-09-26; the map it replaced, fine dust flat and
--               wide, sat in 21 by 9 pixels of the cell), and worn by
--               the binder tool since 2026-09-28, when breeze moved to
--               RM's vanilla powder pile, TINT:construction_2_3.
--   powder      the vanilla powder pile, ITEM_CONSTRUCTION 2:3, copied
--               pixel for pixel. Worn by coal ash, which declares
--               TAUPE_GRAY at 139:133:137 and so lands a medium grey,
--               visibly apart from plain ash on the same shape.
--   gems_11_0   the vanilla point cut gem, GEMS 11:0 (the 32 by 32 cut
--               gem page), copied pixel for pixel. The page is drawn on
--               DF's own ramp B keys, so the map is an exact lookup: the
--               shadow key at half alpha is '.', and one near white pixel
--               (255:254:255) is taken as 8. Worn by crystals through
--               RM's tool tint (2026-09-29).
-- =====================================================================

--@ module = true

-- ---- HARDCOPY ----
-- making_fuel_sprite_art.png, beside making_fuel_byproducts.png, is these char maps drawn
-- onto a real sheet: 32 by 32 cells on the palette's own key greys,
-- so DF would recolour it exactly as it does its own sheets. Every
-- sprite we create keeps one, even unused, in case it is ever needed
-- as a file (2026-09-26). hardcopy.py writes it from this file;
-- run it again whenever a map here changes.
-- Cells: briquette 0:0, coal 1:0, green_coke 2:0, binder 3:0,
-- powder 0:1, gems_11_0 1:1. peat and cinder are coal under other
-- names, so they have no cells of their own.
-- A changed map can be kept as its own cell, beside the sheet and
-- without reprinting it: hardcopy.py FILE --cell NAME.

local art = reqscript('refinish-sprite-art')

local ART = {
    -- The gritty bar. Copied from the vanilla metal bar at
    -- ITEM_CONSTRUCTION 0:1, silhouette and shading structure left
    -- alone so it still reads as a bar, interior broken up, specular
    -- whites removed because a pressed brick has no polish.
    --
    -- This is the module's own coal bar. It is also on
    -- making_fuel_byproducts.png at 1:3, but that copy is reference
    -- only: nothing can read a PNG's pixels back out of DF, so THIS is
    -- the source and the sheet is the mirror.
    briquette = {
        '',
        '',
        '',
        '',
        '',
        '',
        '                  00',
        '                007600',
        '              0066455500',
        '            00754555436600',
        '          00763356565555560',
        '        0075566535744576340',
        '      007546456465567623322.',
        '    007755645456537764211210',
        '   0674566445545654113121231.',
        '   0337766354447433221322321.',
        '   3444374444543434123423220..',
        '  0523533475612323322224200...',
        '  03555343574342233221200.....',
        '  054545445343222434400.....',
        '  .002343345322332300.....',
        '    .00422445212400.....',
        '      .0034445300.....',
        '        .002500.....',
        '          .00.....',
        '            ....',
        '',
        '',
        '',
        '',
        '',
        '',
    },
    coal = {
        '',
        '',
        '',
        '',
        '',
        '                       .0',
        '            0100      0620',
        '           026410000  0320',
        '           0352027530  01.',
        '         0010001012400',
        '        047146741001320',
        '       026412322472024600    ..',
        '       0321022102662123520  043.',
        '       0110010102352012230  1220',
        '      02652102010332101220 ..0..',
        '     034421046321032010101020.',
        '     01111012235010010...02420',
        '     .011010122210..0.. 010120.',
        '      .0010.0100010...  .0....',
        '      02441..0...0.',
        '     .232220...0.',
        '      01000.  0420.',
        '              03522.',
        '              00120.',
        '              ...0.',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
    },
    green_coke = {
        -- Drawn 2026-09-26 as a sibling of the coal pile: the same
        -- language (a heap of chunks, each with a lit crown toward the top
        -- left, a dark seam where it meets the chunk in front, a dark
        -- underside, a single glint) in ten bigger, irregular lumps on a
        -- rounder mound, with a pit or two per lump for the porous look of
        -- raw petroleum coke. Built lump by lump: an irregular outline, the
        -- light banded into ramp steps rather than smoothly graded, which
        -- is what reads as pixel art rather than a blurred ball. Two looks
        -- that failed first: smooth shading read as rounded boxes, and
        -- per pixel noise dissolved the lumps. Mean level 2.41 on the
        -- nine step ramp, counting the shadow, against the coal pile's
        -- 1.28 and DF's item art at 3.12.
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '                   71',
        '             631 56651',
        '           67640 053551',
        '           665060102320',
        '           53066600001',
        '           00076650210',
        '           6606654320',
        '       1  756504453066661',
        '      66056550304204754641',
        '   054647046532201053533301',
        '    05434303300001000402040',
        '    32300000066600 4503005410',
        '    0106070446761 7632117521',
        '     005554033554205311004100',
        '       0332011332210100 000 ..',
        '        0000000011020 .. ...',
        '         ...30 .0000 .',
        '             ..  ....',
        '',
        '',
        '',
        '',
    },
    binder = {
        -- A height field lit from the top left, the way the vanilla
        -- powder pile uses the tile: 367 pixels over 29 by 22, against the
        -- pile's 323 over 27 by 22. Granules lit on their crowns with a
        -- shadow below and right of each, glints on the lit crest, a dark
        -- underside, loose granules at the foot, the cast shadow down and
        -- right. The whole ramp, light as well as shadow; mean level
        -- 2.83. Distinct from the coal pile's chunks and green coke's
        -- lumps: it is the fine end of the coke.
        '',
        '',
        '',
        '',
        '',
        '',
        '       2',
        '      4552',
        '      045552    542',
        '       358212  85452',
        '       3683454856730',
        '      584288423452322',
        '   155888578347554333662',
        '    3487355357535454272122',
        '    1232675855685443764322',
        '     2353277557527774431232',
        '     7745743534557242313220',
        '     73655376246242325533322',
        '     113133532463333421242222',
        '      10113122451351402111111',
        '       .014266520221211331000',
        '        .052430132422113100.',
        '          3432130111113000..',
        '          430131010101112..',
        '          021110000031030..',
        '           00001....0000..',
        '            .....   .....',
        '',
        '',
        '',
        '',
        '',
    },
    powder = {
        '',
        '',
        '',
        '',
        '',
        '          .00.',
        '          068200',
        '          0568480',
        '        .02445552.',
        '        0425754440   .00',
        '        .268444574. 02870',
        '       .155674588620755540',
        '      037445454655424644550',
        '    0 .0654545545454224520.',
        '   050..0552545642226821..',
        '    .272.022434524758642.',
        '    03452..1225485655445.',
        '     .00..1885645644232200',
        '         0565525444520.286.',
        '         .02332154322218640.',
        '           .00..01222.244360',
        '             .. ..1682.2100.',
        '                .1245281...',
        '                040122460.00.',
        '                .0....00.0530.',
        '                    .......0..',
        '                          ...',
        '',
        '',
        '',
        '',
        '',
    },
    gems_11_0 = {
        '',
        '',
        '',
        '',
        '',
        '',
        '               1',
        '              180',
        '             18870',
        '            1878570',
        '           086786570',
        '          17668856570',
        '         0766868456560',
        '        076686785455560',
        '       07667678745454560',
        '      1766766878445554560',
        '      0467667777354555540',
        '       04357767764555440.',
        '        043357786644340.',
        '         0433357533340.',
        '          04343633340.',
        '           043453340.',
        '            0446340.',
        '             05540.',
        '              050.',
        '               0.',
        '',
        '',
        '',
        '',
        '',
        '',
    },
}

for name, charmap in pairs(ART) do
    art.register(name, charmap)
end

-- ---- PEAT WEARS THE COAL PILE UNDER ITS OWN NAME ----
-- A palette shift (refinish-sprite-art.lua, LIGHTER OR DARKER ALONG THE
-- PALETTE) belongs to an art NAME, not a material, so everything wearing
-- one art shifts together. Registering the coal pile's char map again as
-- peat, the same table and no second copy of the pixels, lets peat and
-- dried peat sit lighter or darker than the charcoal, coke and coal
-- beside them (refinish-tint peat shift=1). Their slots name TINT:peat:
-- making-fuel-ash-sprite.lua for peat, making_fuel_materials.json for
-- dried peat.
art.register('peat', ART.coal)

-- ---- AND CINDERS, UNDER THEIRS ----
-- The CINDER coal (the coal host's cinders, white since 2026-09-26)
-- moved onto the coal pile too, under its own name so it can take its
-- own shift apart from peat and the coal host coals (THE SHIFTS, below).
-- Named cinder for the CINDER coal
-- it dresses; RM's heap art, which sawdust and cement wear, is a
-- different picture, named sawdust (refinish-sprite-art-forms.lua).
art.register('cinder', ART.coal)

-- ---- THE SHIFTS SETTLED IN PLAY, 2026-09-26 ----
-- As tuned in play: coal +2, charcoal, coke and coal two steps lighter
-- along their palettes; cinder -1, a step darker; green_coke +1. Peat
-- stays at 0, where the pile is drawn. A live change with refinish-tint
-- lasts until DF closes; this is where one is kept.
if art.shift then art.shift('coal', 1) end
if art.shift then art.shift('cinder', -1) end
if art.shift then art.shift('green_coke', -1) end

-- Exposed so a probe or the panel can list what this module contributed
-- without reaching into the shared registry.
function names()
    local out = {}
    for k in pairs(ART) do table.insert(out, k) end
    table.sort(out)
    return out
end