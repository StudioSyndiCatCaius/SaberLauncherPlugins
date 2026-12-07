-- EasyGameCovers: box art for PlayStation / PlayStation 2 / PSP discs, by serial, from
--   https://github.com/xlenore/psx-covers   https://github.com/xlenore/ps2-covers
--   PSP: libretro's serial list names the game, its box art comes from libretro-thumbnails (GitHub)
--   ROMs (GB, GBA, NES, SNES...): the ROM's CRC32 is looked up in libretro's No-Intro list,
--   falling back to the file name; box art from libretro-thumbnails (GitHub)
--   GameCube / Wii: by the disc's 6-character game ID from https://www.gametdb.com (flat or 3D,
--   region picked from the ID); images without an ID (.gcz) by file name from libretro-thumbnails (GitHub)
--   Switch: by the title ID in the file name ("[0100...]"): the game's eShop icon (square, as on the
--   Switch's own home menu) from https://api.nlib.cc, falling back to https://tinfoil.media
--   Xbox: the XBE's title ID ("MS-004") is looked up in libretro's redump list; box art from
--   libretro-thumbnails (GitHub)
-- Console icons for Saber's GAMES tab (Console Icons setting), linked, never bundled:
--   Logos: the consoles' official logos as white PNGs from github.com/HVR88/Monochrome-Gaming-Logos
--     (Saber draws them in each platform's colour; a one-line version goes on the card banner)
--   Consoles: console photos from the Carbon EmulationStation theme (github.com/fabricecaruso/es-theme-carbon)
--   Flat Consoles / Controllers: libretro's retroarch-assets icons (systematic / monochrome sets)
--   A link that stops working just leaves Saber's own drawing for that platform.
-- Covers are downloaded on demand (never bundled) into this plugin's covers/ folder.
-- Needs Online Mode (Settings) to download; covers already on disk are always shown.

-- libretro's box art, from the libretro-thumbnails GitHub repos (libretro-thumbnails (GitHub) went empty):
-- "Nintendo - Game Boy" -> github.com/libretro-thumbnails/Nintendo_-_Game_Boy, Named_Boxarts/<name>.png
local function libretro_boxarts(sys)
    return "https://raw.githubusercontent.com/libretro-thumbnails/" .. sys:gsub(" ", "_") .. "/master/Named_Boxarts/"
end
local GAMETDB = "https://art.gametdb.com/wii/"
local LIBRETRO_DB = "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/"

-- Saber platform -> libretro system name, for ROM games
local ROM_SYSTEMS = {
    gb = "Nintendo - Game Boy",
    gbc = "Nintendo - Game Boy Color",
    gba = "Nintendo - Game Boy Advance",
    nes = "Nintendo - Nintendo Entertainment System",
    snes = "Nintendo - Super Nintendo Entertainment System",
    n64 = "Nintendo - Nintendo 64",
    md = "Sega - Mega Drive - Genesis",
    sms = "Sega - Master System - Mark III",
    gg = "Sega - Game Gear",
    nds = "Nintendo - Nintendo DS",
    pce = "NEC - PC Engine - TurboGrafx 16",
    a2600 = "Atari - 2600",
}

local function url_encode(s)
    return (s:gsub("[^%w%-%._~]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

local SOURCES = {
    ps1 = "https://raw.githubusercontent.com/xlenore/psx-covers/main/covers/",
    ps2 = "https://raw.githubusercontent.com/xlenore/ps2-covers/main/covers/",
    psp = libretro_boxarts("Sony - PlayStation Portable"),
    dc = libretro_boxarts("Sega - Dreamcast"),
    gc = GAMETDB,
    wii = GAMETDB,
    switch = "https://api.nlib.cc/nx/",
    xbox = libretro_boxarts("Microsoft - Xbox"),
}
-- Switch: a second source for icons nlib doesn't have
local TINFOIL = "https://tinfoil.media/ti/"

-- A Switch update / DLC title ID -> its game's (base) title ID: updates are the base + 0x800, DLC
-- the base + 0x1000 + n. nil when it isn't a 16-digit title ID.
local function switch_base_id(tid)
    tid = tid:upper()
    if #tid ~= 16 or not tid:match("^%x+$") then return nil end
    local n = math.tointeger(tonumber(tid, 16))
    if not n then return nil end
    local low = n & 0xFFF
    if low == 0x800 then n = n - 0x800
    elseif low ~= 0 or (n & 0x1000) ~= 0 then n = (n - 0x1000) & ~0xFFF end
    return string.format("%016X", n)
end
-- GameCube / Wii images without a game ID fall back to libretro's thumbnails, by file name
local DOLPHIN_NAMED = {
    gc = libretro_boxarts("Nintendo - GameCube"),
    wii = libretro_boxarts("Nintendo - Wii"),
}

local function is_game_id(serial)
    return #serial == 6 and serial:match("^[%u%d]+$") ~= nil
end

-- 4th character of a game ID = region; GameTDB folder to try first, then the common ones
local GAMETDB_REGION = {
    E = "US", J = "JA", K = "KO", W = "ZH", D = "DE", F = "FR", S = "ES", I = "IT",
    H = "NL", U = "AU", R = "RU", P = "EN", X = "EN", Y = "EN", Z = "EN", L = "EN", M = "EN",
}

local function gametdb_regions(id)
    local list, seen = {}, {}
    for _, r in ipairs({ GAMETDB_REGION[id:sub(4, 4)] or "EN", "EN", "US", "JA" }) do
        if not seen[r] then seen[r] = true list[#list + 1] = r end
    end
    return list
end
-- serial (or ROM CRC) -> No-Intro / redump name, for sources that name covers by title
local NAME_LISTS = {
    psp = LIBRETRO_DB .. "serial/Sony%20-%20PlayStation%20Portable.dat",
    dc = LIBRETRO_DB .. "redump/Sega%20-%20Dreamcast.dat",
    gc = LIBRETRO_DB .. "redump/Nintendo%20-%20GameCube.dat",
    wii = LIBRETRO_DB .. "redump/Nintendo%20-%20Wii.dat",
    xbox = LIBRETRO_DB .. "redump/Microsoft%20-%20Xbox.dat",
}
for plat, sys in pairs(ROM_SYSTEMS) do
    SOURCES[plat] = libretro_boxarts(sys)
    NAME_LISTS[plat] = LIBRETRO_DB .. "no-intro/" .. url_encode(sys) .. ".dat"
end
local STYLES = { "default", "3d" } -- folder names in the repos, per Cover Style option

local function style()
    return Setting("style") == "3D" and "3d" or "default"
end

-- libretro only has flat covers (png); 3D falls back to flat
local function style_for(game, st)
    if game.platform == "switch" then return "default" end -- icons only
    if DOLPHIN_NAMED[game.platform] then return is_game_id(game.serial) and st or "default" end
    return NAME_LISTS[game.platform] and "default" or st
end

local function ext(game, st)
    if game.platform == "switch" then return ".jpg" end
    if NAME_LISTS[game.platform] or DOLPHIN_NAMED[game.platform] then return ".png" end
    return st == "3d" and ".png" or ".jpg"
end

-- relative to SAVE_DIR; ROM serials can be file names, so keep them file-name safe
local function cover_rel(game, st)
    st = style_for(game, st)
    local key = game.serial:gsub('[<>:"/\\|%?%*]', "_")
    return "covers/" .. game.platform .. "/" .. st .. "/" .. key .. ext(game, st)
end

local function abs(rel)
    return SAVE_DIR .. "\\" .. rel:gsub("/", "\\")
end

local function exists(rel)
    local f = io.open(abs(rel), "rb")
    if f then f:close() return true end
    return false
end

-- names[platform] = { [serial] = "Legend of Heroes, The - Trails in the Sky (USA)" }, loaded on demand
-- (ROM systems: keyed by CRC32)
local names = {}
local names_loading = {}

local function load_names(plat)
    local f = io.open(abs("covers/" .. plat .. "/names.dat"), "rb")
    if not f then return false end
    local text = f:read("a")
    f:close()
    local map, fallback, last = {}, {}, nil
    if ROM_SYSTEMS[plat] then
        -- No-Intro: game ( name "X" ... rom ( name "X.gba" size N crc 1A2B3C4D ... ) )
        for line in text:gmatch("[^\r\n]+") do
            local n = line:match('^%s*name%s+"(.*)"')
            if n then last = n end
            local c = line:match('^%s*rom%s*%(.-%scrc%s+(%x+)')
            if c and last then map[c:upper()] = last end
        end
    elseif DOLPHIN_NAMED[plat] then
        -- redump: game ( name "Super Mario Galaxy (USA, Canada) (En,Fr,Es)" serial "RVL-RMGE-USA" ...
        -- the serial's 4-character code is the start of the disc's game ID (RMGE01)
        -- Several releases can share a code (Korean discs reuse US IDs): prefer the one whose
        -- serial region matches the code's region letter
        local SUFFIX = { E = "USA", P = "EUR", J = "JPN", K = "KOR", D = "GER", F = "FRA", S = "SPA", I = "ITA", U = "AUS" }
        local exact = {}
        for line in text:gmatch("[^\r\n]+") do
            local n = line:match('^%s*name%s+"(.*)"')
            if n then last = n end
            local code, suffix = line:match('^%s*serial%s+"[^"]-%-(%w%w%w%w)%-(%u+)"')
            if code and last and not exact[code] then
                if SUFFIX[code:sub(4, 4)] == suffix then
                    map[code], exact[code] = last, true
                else
                    map[code] = map[code] or last
                end
            end
        end
    elseif plat == "dc" then
        -- redump: game ( name "Crazy Taxi (USA) (En,Ja)" serial "51035" ... ). Discs carry
        -- "MK-51035" in IP.BIN, and libretro's thumbnails drop the language tag.
        for line in text:gmatch("[^\r\n]+") do
            local n = line:match('^%s*name%s+"(.*)"')
            if n then
                -- "(En,Ja)" / "(Fr)": two-letter codes only, so "(Europe)" stays
                last = n:gsub("%s*(%b())", function(g)
                    if g:match("^%(%u%l[%u%l,]*%)$") and not g:find("%l%l") then return "" end
                end)
            end
            local s = line:match('^%s*serial%s+"([^"]+)"')
            if s and last then
                s = s:upper()
                map[s] = map[s] or last
                local base = s:gsub("%-%d%d$", "") -- region suffix: "MK-51136-50"
                if base ~= s then fallback[base] = fallback[base] or last end
            end
        end
        -- suffix-stripped serials only where no disc has that exact serial
        for k, v in pairs(fallback) do map[k] = map[k] or v end
    elseif plat == "xbox" then
        -- redump: game ( name "Halo - Combat Evolved (USA)" serial "MS-004" ... ). Saber's serial is
        -- the XBE's title ID in the same form. Releases share one: the US one is preferred (then
        -- World, Europe), libretro's thumbnails are mostly filed under it.
        local RANK = { USA = 1, World = 2, Europe = 3 }
        local rank = {}
        for line in text:gmatch("[^\r\n]+") do
            local n = line:match('^%s*name%s+"(.*)"')
            if n then last = n end
            local s = line:match('^%s*serial%s+"([^"]+)"')
            if s and last then
                s = s:upper()
                local r = RANK[last:match("%((%a+)")] or 9
                if not map[s] or r < rank[s] then map[s], rank[s] = last, r end
            end
        end
    else
        for line in text:gmatch("[^\r\n]+") do
            local c = line:match('^%s*comment%s+"(.*)"')
            if c then last = c end
            local s = line:match('serial%s+"([^"]+)"')
            if s and last then map[s:upper()] = last end
        end
    end
    names[plat] = map
    return true
end

-- libretro's thumbnail names don't always match redump's: "Super Mario Galaxy (USA, Canada)
-- (En,Fr,Es)" is filed as "Super Mario Galaxy (USA)". Full name first, then without the
-- language tag, then with only the first region.
local function name_variants(name)
    local out, seen = {}, {}
    local function add(n)
        if not seen[n] then seen[n] = true out[#out + 1] = n end
    end
    local function first_region(n) return (n:gsub("%((%a+), [^)]*%)", "(%1)", 1)) end
    -- "(En,Fr)" / "(Ja)": two-letter codes only, so "(Europe)" stays
    local nolang = name:gsub("%s*(%b())", function(g)
        if g:match("^%(%u%l[%u%l,]*%)$") and not g:find("%l%l") then return "" end
    end)
    add(name)
    add(nolang)
    add(first_region(nolang))
    add(first_region(name))
    return out
end

-- nil while the name list isn't loaded, false when the serial isn't known
local function cover_url(game, st)
    if game.platform == "switch" then
        local id = switch_base_id(game.serial)
        if not id then return false end
        return { SOURCES.switch .. id .. "/icon/512/512", TINFOIL .. id .. "/512/512/" }
    end
    if DOLPHIN_NAMED[game.platform] then
        -- best first: libretro's 512x729 scan by redump name, then GameTDB's (160x224 flat,
        -- 176x248 3D) by game ID, region by region
        local map = names[game.platform]
        if not map then return nil end
        local id = is_game_id(game.serial)
        local urls = {}
        local name = id and map[game.serial:sub(1, 4)] or game.file
        if name and name ~= "" and style_for(game, st) ~= "3d" then
            for _, n in ipairs(name_variants(name)) do
                n = n:gsub('[&%*/:`<>%?\\|"]', "_")
                urls[#urls + 1] = DOLPHIN_NAMED[game.platform] .. url_encode(n) .. ".png"
            end
        end
        if id then
            local kind = style_for(game, st) == "3d" and "cover3D/" or "cover/"
            for _, r in ipairs(gametdb_regions(game.serial)) do
                urls[#urls + 1] = GAMETDB .. kind .. r .. "/" .. game.serial .. ".png"
            end
        end
        if #urls == 0 then return false end
        return urls
    end
    if NAME_LISTS[game.platform] then
        local map = names[game.platform]
        if not map then return nil end
        local name = map[game.serial]
        if game.platform == "dc" then
            -- the dat mostly lists "MK-51035" as "51035"; prefer that over a region-suffix fallback
            local bare = game.serial:gsub("^MK%-", "")
            name = (map[bare] ~= nil and bare ~= game.serial and map[bare]) or name
        end
        -- ROMs: an unknown (or unhashed) dump may still be No-Intro named
        if not name and game.kind == "rom" then name = game.file end
        if not name then return false end
        if game.platform == "xbox" then
            -- "Halo - Combat Evolved (USA, Canada) (Rev 1)" may be filed under a shorter name
            local urls = {}
            for _, n in ipairs(name_variants(name)) do
                urls[#urls + 1] = SOURCES.xbox .. url_encode((n:gsub('[&%*/:`<>%?\\|"]', "_"))) .. ".png"
            end
            return urls
        end
        name = name:gsub('[&%*/:`<>%?\\|"]', "_") -- libretro thumbnail naming rule
        return SOURCES[game.platform] .. url_encode(name) .. ".png"
    end
    return SOURCES[game.platform] .. st .. "/" .. game.serial .. ext(game, st)
end

-- ---------------------------------------------------------------------------
-- Console icons (GAMES tab): downloaded into SAVE_DIR/icons/<set>/<platform>.png, handed to Saber
-- with Set_Platform_Icon.

local CARBON = "https://raw.githubusercontent.com/fabricecaruso/es-theme-carbon/master/art/consoles/"
local HVR = "https://raw.githubusercontent.com/HVR88/Monochrome-Gaming-Logos/main/png/"

-- Saber platform -> HVR88 logo file names: { tile (emblem-like, compact), banner (one line) }
local LOGO_NAMES = {
    pc = { "windows_alt", "windows" },
    ps1 = { "playstation_tall", "playstation_ps_compact" },
    ps2 = { "playstation2_tall", "playstation_ps2_alt" },
    psp = { "playstation_psp", "playstation_psp_alt" },
    ps3 = { "playstation3_tall", "playstation_ps3_compact" },
    dc = { "sega_dreamcast_tall_alt", "sega_dreamcast_alt" },
    gb = { "nintendo_gameboy", "nintendo_gameboy_alt" },
    gbc = { "nintendo_gameboy_color", "nintendo_gameboy_color_alt" },
    gba = { "nintendo_gameboy_advance", "nintendo_gameboy_advance_flat_alt" },
    nes = { "nintendo_nes", "nintendo_nes_alt2" },
    snes = { "nintendo_snes", "nintendo_snes" },
    n64 = { "nintendo_64_tall_alt", "nintendo_64" },
    md = { "sega_megadrive", "sega_megadrive" },
    sms = { "sega_master_system", "sega_master_system" },
    gg = { "sega_gamegear_tall", "sega_gamegear" },
    nds = { "nintendo_ds", "nintendo_ds" },
    pce = { "nec_pcengine_alt", "nec_pcengine_alt" },
    a2600 = { "atari_2600_alt", "atari_2600" },
    gc = { "nintendo_gamecube_tall", "nintendo_gamecube" },
    wii = { "nintendo_wii_tall", "nintendo_wii_alt" },
    ["3ds"] = { "nintendo_3ds", "nintendo_3ds" },
    switch = { "nintendo_switch_tall", "nintendo_switch" },
    xbox = { "xbox_original_tall", "xbox_original_alt" },
}
local RA_ICONS = "https://raw.githubusercontent.com/libretro/retroarch-assets/master/xmb/"

-- Saber platform -> Carbon's file name (every Saber platform, PC too)
local CARBON_NAMES = {
    pc = "pc", ps1 = "psx", ps2 = "ps2", psp = "psp", ps3 = "ps3", dc = "dreamcast",
    gb = "gb", gbc = "gbc", gba = "gba", nes = "nes", snes = "snes", n64 = "n64", nds = "nds",
    ["3ds"] = "3ds", gc = "gc", wii = "wii", switch = "switch",
    md = "megadrive", sms = "mastersystem", gg = "gamegear", pce = "pcengine", a2600 = "atari2600", xbox = "xbox",
}
-- Saber platform -> libretro system name (retroarch-assets file name); no PC icon there
local RA_NAMES = {
    ps1 = "Sony - PlayStation", ps2 = "Sony - PlayStation 2", psp = "Sony - PlayStation Portable",
    ps3 = "Sony - PlayStation 3", dc = "Sega - Dreamcast", ["3ds"] = "Nintendo - Nintendo 3DS",
    gc = "Nintendo - GameCube", wii = "Nintendo - Wii", switch = "Nintendo - Switch", xbox = "Microsoft - Xbox",
}
for plat, sys in pairs(ROM_SYSTEMS) do RA_NAMES[plat] = sys end

-- url(platform) -> link or nil; wide(platform) -> optional one-line logo for the card banner;
-- tint = white glyphs Saber draws in the platform's colour; fallback = sets to look in after it
-- (libretro's flat set has no PS3)
local ICON_SETS = {
    logos = { tint = true, fallback = {},
        url = function(plat) return LOGO_NAMES[plat] and HVR .. LOGO_NAMES[plat][1] .. ".png" end,
        wide = function(plat) return LOGO_NAMES[plat] and HVR .. LOGO_NAMES[plat][2] .. ".png" end },
    consoles = { tint = false, fallback = {},
        url = function(plat) return CARBON_NAMES[plat] and CARBON .. CARBON_NAMES[plat] .. ".png" end },
    flat = { tint = false, fallback = { "controllers" },
        url = function(plat) return RA_NAMES[plat] and RA_ICONS .. "systematic/png/" .. url_encode(RA_NAMES[plat]) .. ".png" end },
    controllers = { tint = true, fallback = {},
        url = function(plat) return RA_NAMES[plat] and RA_ICONS .. "monochrome/png/" .. url_encode(RA_NAMES[plat]) .. ".png" end },
}
local ICON_OPTIONS = { Logos = "logos", Consoles = "consoles", ["Flat Consoles"] = "flat", Controllers = "controllers" } -- Off = nil

local icon_busy, icon_failed = false, {}

local function icon_rel(set, plat)
    return "icons/" .. set .. "/" .. plat .. ".png"
end

local function wide_rel(set, plat)
    return "icons/" .. set .. "/" .. plat .. "_wide.png"
end

local function show_icon(set, plat)
    local wide = exists(wide_rel(set, plat)) and abs(wide_rel(set, plat)) or nil
    Set_Platform_Icon(plat, abs(icon_rel(set, plat)), ICON_SETS[set].tint, wide)
end

-- the chosen set, then its fallbacks
local function icon_chain(set)
    local chain = { set }
    for _, f in ipairs(ICON_SETS[set].fallback) do chain[#chain + 1] = f end
    return chain
end

-- Shows the icons on disk, then (Online Mode on) fetches the missing ones, one at a time.
-- retry = forget this session's failed links (the action).
local function sync_icons(retry)
    if not Set_Platform_Icon then return end -- a Saber without plugin icons
    local set = ICON_OPTIONS[Setting("icons")]
    for plat in pairs(CARBON_NAMES) do
        local shown = false
        for _, s in ipairs(set and icon_chain(set) or {}) do
            if exists(icon_rel(s, plat)) then
                show_icon(s, plat)
                shown = true
                break
            end
        end
        if not shown then Set_Platform_Icon(plat, nil) end
    end
    if not set or icon_busy or not Online() then return end
    if retry then icon_failed = {} end

    local jobs = {} -- { plat, set }, each platform's sets in fallback order
    for plat in pairs(CARBON_NAMES) do
        local have = false
        for _, s in ipairs(icon_chain(set)) do have = have or exists(icon_rel(s, plat)) end
        if not have then
            for _, s in ipairs(icon_chain(set)) do
                if ICON_SETS[s].url(plat) and not icon_failed[s .. "/" .. plat] then
                    jobs[#jobs + 1] = { plat = plat, set = s }
                end
            end
        elseif ICON_SETS[set].wide and exists(icon_rel(set, plat)) and not exists(wide_rel(set, plat))
            and not icon_failed[set .. "/" .. plat .. "_wide"] then
            jobs[#jobs + 1] = { plat = plat, set = set, only_wide = true }
        end
    end
    if #jobs == 0 then return end
    icon_busy = true
    local got = {}
    local function next_icon()
        local job = table.remove(jobs, 1)
        while job and got[job.plat] do job = table.remove(jobs, 1) end -- an earlier set had it
        if not job then
            icon_busy = false
            return
        end
        local set = ICON_SETS[job.set]
        -- the banner logo (optional) after the tile picture
        local function fetch_wide(done)
            local wide = set.wide and set.wide(job.plat)
            if not wide then return done() end
            local rel = wide_rel(job.set, job.plat)
            Http_Download(wide, abs(rel) .. ".part", function(ok, result)
                if ok then
                    os.remove(abs(rel))
                    os.rename(abs(rel) .. ".part", abs(rel))
                else
                    os.remove(abs(rel) .. ".part")
                    icon_failed[job.set .. "/" .. job.plat .. "_wide"] = true
                    saber.log("no " .. job.set .. " banner logo for " .. job.plat .. ": " .. tostring(result))
                end
                done()
            end)
        end
        Make_Dir(abs("icons/" .. job.set))
        if job.only_wide then
            fetch_wide(function()
                show_icon(job.set, job.plat)
                next_icon()
            end)
            return
        end
        local rel = icon_rel(job.set, job.plat)
        Http_Download(set.url(job.plat), abs(rel) .. ".part", function(ok, result)
            if ok then
                os.remove(abs(rel))
                os.rename(abs(rel) .. ".part", abs(rel))
                got[job.plat] = true
                fetch_wide(function()
                    show_icon(job.set, job.plat)
                    next_icon()
                end)
            else
                os.remove(abs(rel) .. ".part")
                icon_failed[job.set .. "/" .. job.plat] = true
                saber.log("no " .. job.set .. " icon for " .. job.plat .. ": " .. tostring(result))
                next_icon()
            end
        end)
    end
    next_icon()
end

-- ---------------------------------------------------------------------------
-- Covers

-- Per-session state, so automatic checks never fetch twice or retry forever:
local pending = {} -- serial -> true while queued / downloading
local failed = {}  -- serial -> reason, after a failed attempt (cleared by the action / Online Mode on)
local queue = {}   -- games waiting for the downloader
local busy = false -- a progress dialog is running the queue

-- ---------------------------------------------------------------------------
-- IGDB (igdb.com): covers found by the game's NAME, so mods / romhacks / fan games with their own
-- IGDB page (e.g. "CTGP Revolution") get their own box art instead of the base game's. No per-game
-- links: the file name (then the title) is searched, and a result is only taken when its name (or an
-- alternative name) matches exactly, ignoring case, punctuation and "(USA)" / "[...]" tags, on the
-- game's platform. IGDB's API needs a (free) Twitch developer login of the user's own (action
-- "IGDB Login"); it is kept in SAVE_DIR/igdb.ini, never in the plugin.
local IGDB_API = "https://api.igdb.com/v4/games"
local IGDB_TOKEN_URL = "https://id.twitch.tv/oauth2/token"
local IGDB_IMG = "https://images.igdb.com/igdb/image/upload/t_cover_big_2x/"
local IGDB_INI = "igdb.ini"

-- Saber platform -> IGDB platform id
local IGDB_PLATFORMS = {
    pc = 6, ps1 = 7, ps2 = 8, ps3 = 9, psp = 38, dc = 23, gb = 33, gbc = 22, gba = 24, nes = 18,
    snes = 19, n64 = 4, md = 29, sms = 64, gg = 35, nds = 20, pce = 86, a2600 = 59, gc = 21,
    wii = 5, ["3ds"] = 37, switch = 130, xbox = 11,
}

local igdb_token_cache, igdb_token_exp = nil, 0
local igdb_broken = nil -- login error this session (bad keys...): no more tries until it's fixed

local function igdb_login()
    local p = abs(IGDB_INI)
    return Ini_Get(p, "login", "client_id") or "", Ini_Get(p, "login", "client_secret") or ""
end

local function igdb_mode()
    if not Http_Post then return nil end -- older Saber
    local m = Setting("igdb")
    if m == "Fallback" then return "fallback" end
    if m == "Off" then return nil end
    return "first"
end

local function igdb_ready()
    local id, secret = igdb_login()
    return igdb_mode() ~= nil and id ~= "" and secret ~= "" and not igdb_broken
end

local function igdb_wanted(g)
    return IGDB_PLATFORMS[g.platform] ~= nil and igdb_ready()
end

local function igdb_rel(g)
    return "covers/" .. g.platform .. "/igdb/" .. g.serial:gsub('[<>:"/\\|%?%*]', "_") .. ".jpg"
end

-- cb(token | nil, err)
local function igdb_token(cb, fresh)
    local id, secret = igdb_login()
    if id == "" or secret == "" then return cb(nil, "no IGDB login (action \"IGDB Login\")") end
    local now = os.time()
    if not fresh then
        if igdb_token_cache and now < igdb_token_exp then return cb(igdb_token_cache) end
        local t = Ini_Get(abs(IGDB_INI), "token", "access_token")
        local e = tonumber(Ini_Get(abs(IGDB_INI), "token", "expires") or "")
        if t and t ~= "" and e and now < e then
            igdb_token_cache, igdb_token_exp = t, e
            return cb(t)
        end
    end
    local body = "client_id=" .. url_encode(id) .. "&client_secret=" .. url_encode(secret) .. "&grant_type=client_credentials"
    Http_Post(IGDB_TOKEN_URL, body, function(ok, reply, status)
        local j = ok and Json_Decode(reply)
        if not (j and j.access_token) then
            local err = "IGDB login failed (" .. (ok and "unexpected reply" or tostring(reply)) .. ")"
            if status == 400 or status == 403 then
                err = "IGDB login refused: check the Client ID / Secret (action \"IGDB Login\")"
                igdb_broken = err
            end
            saber.log(err)
            return cb(nil, err)
        end
        igdb_token_cache = j.access_token
        igdb_token_exp = os.time() + (tonumber(j.expires_in) or 3600) - 300
        Ini_Set(abs(IGDB_INI), "token", { access_token = igdb_token_cache, expires = tostring(igdb_token_exp) })
        cb(igdb_token_cache)
    end)
end

-- "Mario Kart Wii (USA) [CTGP]" / "The Legend of Zelda: Ocarina of Time" -> "mariokartwii" /
-- "legendofzeldaocarinaoftime": what two names must share to count as the same game
local function igdb_norm(s)
    s = s:lower():gsub("%b()", ""):gsub("%b[]", ""):gsub("&", " and ")
    s = s:gsub("^%s*the%s+", ""):gsub(",%s*the%s*$", "")
    return (s:gsub("[^%w]", ""))
end

-- names to search for: the file name first (mods are usually named after themselves), then the title
local function igdb_queries(g)
    local out, seen = {}, {}
    for _, n in ipairs({ g.file or "", g.title or "" }) do
        local clean = n:gsub("%b()", ""):gsub("%b[]", ""):gsub("_", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
        local key = igdb_norm(clean)
        if key ~= "" and not seen[key] then
            seen[key] = true
            out[#out + 1] = clean
        end
    end
    return out
end

-- The cover image id of the result whose name matches `want` on the game's platform (or with no
-- platforms listed, as unfinished mod pages sometimes are). nil = no exact match.
local function igdb_pick(list, plat_id, want)
    for pass = 1, 2 do
        for _, e in ipairs(list or {}) do
            local plats = e.platforms or {}
            local plat_ok = pass == 2 and #plats == 0
            for _, p in ipairs(plats) do
                if p == plat_id then plat_ok = true end
            end
            if plat_ok and e.cover and e.cover.image_id then
                local names = { e.name }
                for _, a in ipairs(e.alternative_names or {}) do names[#names + 1] = a.name end
                for _, n in ipairs(names) do
                    if type(n) == "string" and igdb_norm(n) == want then return e.cover.image_id end
                end
            end
        end
    end
end

-- Finds and downloads g's IGDB cover: done(path | nil, why)
local function igdb_cover(g, done)
    local queries = igdb_queries(g)
    local plat_id = IGDB_PLATFORMS[g.platform]
    local qi, retried = 1, false
    local function search()
        local q = queries[qi]
        if not q then return done(nil, "not on IGDB") end
        igdb_token(function(token, err)
            if not token then return done(nil, err) end
            local id = igdb_login()
            local body = 'search "' .. q:gsub('["\\]', "") .. '"; fields name,cover.image_id,platforms,alternative_names.name; where cover != null; limit 25;'
            Http_Post(IGDB_API, body, function(ok, reply, status)
                if not ok and status == 401 and not retried then -- token revoked / expired early
                    retried = true
                    igdb_token_cache, igdb_token_exp = nil, 0
                    Ini_Set(abs(IGDB_INI), "token", { access_token = "", expires = "0" })
                    return search()
                end
                if not ok then return done(nil, "IGDB: " .. tostring(reply)) end
                local image = igdb_pick(Json_Decode(reply), plat_id, igdb_norm(q))
                if not image then
                    qi = qi + 1
                    return search()
                end
                Http_Download(IGDB_IMG .. image .. ".jpg", abs(igdb_rel(g)), function(got, result)
                    if got then return done(result) end
                    done(nil, "IGDB image: " .. tostring(result))
                end)
            end, { ["Client-ID"] = id, Authorization = "Bearer " .. token, ["Content-Type"] = "text/plain", Accept = "application/json" })
        end)
    end
    search()
end

-- Login page: Client ID + Secret typed (pad: on-screen keyboard) or pasted, saved to SAVE_DIR/igdb.ini.
local function igdb_login_page()
    local id, secret = igdb_login()
    local msg, msg_color = nil, "accent"
    UI_Open(function()
        UI_Title("IGDB Login", "Lets EasyGameCovers search igdb.com by name (covers for mods and romhacks)")
        UI_Text("IGDB is free, but its API needs a Twitch developer app of your own:")
        UI_Text("1. Sign in at dev.twitch.tv/console/apps (your Twitch account needs two-factor authentication on).")
        UI_Text("2. Register Your Application: any name, OAuth Redirect URL http://localhost, category Application Integration, client type Confidential.")
        UI_Text("3. Manage it: copy the Client ID, press New Secret, copy the Client Secret, and enter both below.")
        if UI_Button("igdb_open", "Open the Twitch Developer Console") then Open_Url("https://dev.twitch.tv/console/apps") end
        id = UI_SearchBar("igdb_id", id, "Client ID")
        secret = UI_SearchBar("igdb_secret", secret, "Client Secret")
        if UI_Button("igdb_paste", "Paste Both from the Clipboard (ID, then secret, on separate lines or with a space)") then
            local a, b = Clipboard():match("(%w+)[%s,;:]+(%w+)")
            if a then
                id, secret, msg, msg_color = a, b, "Pasted. Press Save.", "accent"
            else
                msg, msg_color = "The clipboard doesn't hold an ID and a secret.", "warn"
            end
        end
        if UI_Button("igdb_save", "Save and Test") then
            id, secret = id:match("^%s*(.-)%s*$"), secret:match("^%s*(.-)%s*$")
            Ini_Set(abs(IGDB_INI), "login", { client_id = id, client_secret = secret })
            Ini_Set(abs(IGDB_INI), "token", { access_token = "", expires = "0" })
            igdb_token_cache, igdb_token_exp, igdb_broken = nil, 0, nil
            if id == "" or secret == "" then
                msg, msg_color = "Login cleared: IGDB is skipped.", "muted"
            elseif not Online() then
                msg, msg_color = "Saved. Turn on Online Mode (Settings) to test it.", "accent"
            else
                msg, msg_color = "Testing...", "muted"
                igdb_token(function(token, err)
                    if token then
                        msg, msg_color = "Logged in. IGDB covers are on (setting IGDB Covers).", "accent"
                        for k, why in pairs(failed) do
                            if why ~= "busy" then failed[k] = nil end -- let missing covers try IGDB
                        end
                    else
                        msg, msg_color = err, "warn"
                    end
                end, true)
            end
        end
        if msg then UI_Text(msg, msg_color) end
        UI_Text("Kept in " .. abs(IGDB_INI) .. " (never inside the plugin).")
    end)
end


-- the cover to show for g, by the IGDB Covers order (nil = none on disk)
local function cover_on_disk(g, st)
    local own = SOURCES[g.platform] and cover_rel(g, st)
    local ig = IGDB_PLATFORMS[g.platform] and igdb_mode() and igdb_rel(g)
    local order = igdb_mode() == "first" and { ig, own } or { own, ig }
    for _, rel in ipairs(order) do
        if rel and exists(rel) then return rel end
    end
end

local function has_source(g)
    return SOURCES[g.platform] ~= nil or igdb_wanted(g)
end

local function needs_cover(g, st)
    return has_source(g) and g.serial ~= "" and not cover_on_disk(g, st)
end

-- The usual sources had nothing: IGDB Covers = Fallback (and not tried yet) puts g back in the
-- queue for an IGDB search. true = requeued.
local function igdb_fallback(g)
    if g._igdb or not igdb_wanted(g) then return false end
    g._igdb_next, g._tried_own, g._try = true, true, nil
    table.insert(queue, 1, g)
    return true
end

-- Works through `queue` one download at a time behind a progress dialog.
-- quiet = only speak up when something went wrong (automatic checks).
local function run_queue(quiet)
    if busy or #queue == 0 then return end
    busy = true
    local st = style()
    local finished, got, missing, current = 0, 0, {}, nil
    local waiting = nil -- platform whose name list is downloading (its game stays queued)
    Dialog_Process("Downloading covers", function()
        if current == nil and waiting == nil and #queue > 0 then
            local g = table.remove(queue, 1)
            current = g
            local plat = g.platform
            local igdb_now = not g._igdb and igdb_wanted(g)
                and (igdb_mode() == "first" or g._igdb_next or not SOURCES[plat])
            if igdb_now and needs_cover(g, st) then
                g._igdb, g._igdb_next = true, nil
                igdb_cover(g, function(path, why)
                    if path then
                        pending[g.serial] = nil
                        got = got + 1
                        Set_Art(g.serial, path)
                        finished, current = finished + 1, nil
                        return
                    end
                    saber.log("IGDB: no cover for " .. g.serial .. ": " .. tostring(why))
                    if SOURCES[plat] and not g._tried_own then
                        table.insert(queue, 1, g) -- on to the usual sources
                        current = nil
                        return
                    end
                    g._igdb, g._tried_own = nil, nil
                    pending[g.serial] = nil
                    failed[g.serial] = tostring(why)
                    missing[#missing + 1] = g.serial .. " (" .. tostring(why) .. ")"
                    finished, current = finished + 1, nil
                end)
            elseif not SOURCES[plat] then -- IGDB-only platform, IGDB already tried / unavailable
                pending[g.serial] = nil
                finished, current = finished + 1, nil
            elseif NAME_LISTS[plat] and not names[plat] and not load_names(plat) then
                -- fetch the serial -> name list first; g goes back to the front and is retried after
                -- (not `current`, so it isn't counted twice)
                table.insert(queue, 1, g)
                current, waiting = nil, plat
                if not names_loading[plat] then
                    names_loading[plat] = true
                    Http_Download(NAME_LISTS[plat], abs("covers/" .. plat .. "/names.dat"), function(ok, result)
                        names_loading[plat] = nil
                        if not ok then
                            names[plat] = {} -- unknown serials -> reported as missing below
                            saber.log("name list for " .. plat .. " failed: " .. tostring(result))
                        end
                        waiting = nil
                    end)
                end
            elseif not needs_cover(g, st) then -- appeared meanwhile (another style, manual copy...)
                pending[g.serial] = nil
                finished, current = finished + 1, nil
            elseif not cover_url(g, st) and igdb_fallback(g) then
                current = nil
            elseif not cover_url(g, st) then
                g._igdb = nil
                pending[g.serial] = nil
                failed[g.serial] = "not in the name list"
                missing[#missing + 1] = g.serial .. " (not in the name list)"
                finished, current = finished + 1, nil
            else
                local urls = cover_url(g, st)
                if type(urls) == "string" then urls = { urls } end
                local try = (g._try or 0) + 1
                Http_Download(urls[try], abs(cover_rel(g, st)), function(ok, result)
                    if not ok and urls[try + 1] then
                        -- another region / source to try: back to the front of the queue
                        g._try = try
                        table.insert(queue, 1, g)
                        current = nil
                        return
                    end
                    g._try = nil
                    if not ok and igdb_fallback(g) then
                        current = nil
                        return
                    end
                    g._igdb, g._tried_own = nil, nil
                    pending[g.serial] = nil
                    if ok then
                        got = got + 1
                        Set_Art(g.serial, result)
                    else
                        failed[g.serial] = tostring(result)
                        missing[#missing + 1] = g.serial .. " (" .. tostring(result) .. ")"
                        saber.log("no cover for " .. g.serial .. ": " .. tostring(result))
                    end
                    finished, current = finished + 1, nil
                end)
            end
        end
        local total = finished + #queue + (current and 1 or 0)
        if total == 0 then return 1, "Done" end
        local label = current and ((current._igdb and "IGDB: " or "") .. (current.title or current.serial))
            or waiting and ("Fetching " .. waiting .. " name list...") or "Finishing..."
        return finished / total, label .. "  (" .. finished .. " of " .. total .. ")"
    end, function(cancelled)
        busy = false
        for _, g in ipairs(queue) do pending[g.serial] = nil end
        queue = {}
        if cancelled then
            Dialog_Info(string.format("Stopped. %d cover(s) downloaded.", got))
        elseif #missing > 0 then
            Dialog_Info("No cover found for:\n" .. table.concat(missing, "\n"))
        elseif not quiet then
            Dialog_Info(string.format("Downloaded %d cover(s).", got))
        end
    end)
end

-- Queues every game in `games` that's missing a cover.
-- force = also retry serials that failed before (manual action).
local function ensure_covers(games, quiet, force)
    if not Online() then return 0 end
    local st = style()
    local added = 0
    for _, g in ipairs(games) do
        if force then failed[g.serial] = nil end
        if needs_cover(g, st) and not pending[g.serial] and not failed[g.serial] then
            pending[g.serial] = true
            queue[#queue + 1] = g
            added = added + 1
        end
    end
    run_queue(quiet)
    return added
end

local function auto_enabled()
    return Plugins_GetSetting('EasyGameCovers', 'autodownload') and Online()
end

-- Point every current game at the cover of the selected style (or clear it).
local function refresh_art()
    local st = style()
    for _, g in ipairs(Disc_Games()) do
        if SOURCES[g.platform] or IGDB_PLATFORMS[g.platform] then
            local rel = cover_on_disk(g, st)
            Set_Art(g.serial, rel and abs(rel) or nil)
        end
    end
end

return {
    name = "EasyGameCovers",
    version = "1.6",
    description = "Downloads box art for inserted PlayStation, PS2, PSP and Dreamcast discs, GameCube / Wii images, Switch and Xbox games and ROMs on inserted drives, " ..
        "and console icons for the GAMES tab. With an IGDB login it also finds covers by name on igdb.com (mods, romhacks).",

    settings = {
        style = { name = "Cover Style", description = "Flat box scans or 3D case renders", type = 'enum', options = { 'Flat', '3D' }, default = 1, order = 1 },
        autodownload = {
            name = "AutoDownload Covers",
            description = "Autodownload relevant cover when a detected game is inserted",
            type = 'boolean',
            default = true,
            order = 2,
        },
        icons = {
            name = "Console Icons",
            description = "GAMES tab platform icons: official logos (in each platform's colour, also on the card banner), console photos (Carbon theme), libretro's flat consoles or controller glyphs, or Off for Saber's own drawings",
            type = 'enum',
            options = { 'Logos', 'Consoles', 'Flat Consoles', 'Controllers', 'Off' },
            default = 1,
            order = 3,
        },
        igdb = {
            name = "IGDB Covers",
            description = "Search igdb.com by the game's name (finds covers for mods and romhacks with their own IGDB page): First = before the usual sources, Fallback = only when they have none. Needs the action \"IGDB Login\"",
            type = 'enum',
            options = { 'First', 'Fallback', 'Off' },
            default = 1,
            order = 4,
        },
    },

    --actions appear in the plugin menu
    actions = {
        igdb_login = {
            name = "IGDB Login",
            description = "Enter your own free Twitch developer Client ID + Secret so covers can be searched on igdb.com by name",
            Do = function()
                if not Http_Post then return "This Saber is too old for IGDB (no Http_Post)" end
                igdb_login_page()
            end,
        },
        current = {
            name = "Download Covers for Current Discs & Drives",
            description = "Every inserted disc and ROM, plus drive games with serial= in saber.ini; retries earlier failures",
            online = true,
            Do = function()
                local games = Disc_Games()
                if #games == 0 then
                    Dialog_Info("No disc or identified drive game is inserted.")
                    return
                end
                if ensure_covers(games, false, true) == 0 and not busy then
                    Dialog_Info("Everything inserted already has a cover.")
                end
            end,
        },
        delete = {
            name = "Delete Downloaded Covers",
            description = "Remove every cover this plugin has downloaded",
            Do = function()
                Dialog_Info("Delete all downloaded covers?", { "Cancel", "Delete" }, function(index)
                    if index ~= 2 then return end
                    failed = {}
                    local n = 0
                    local plats = {}
                    for plat in pairs(SOURCES) do plats[plat] = true end
                    for plat in pairs(IGDB_PLATFORMS) do plats[plat] = true end
                    for plat in pairs(plats) do
                        for _, st in ipairs({ STYLES[1], STYLES[2], "igdb" }) do
                            local dir = "covers/" .. plat .. "/" .. st
                            for _, f in ipairs(List_Dir(abs(dir))) do
                                if os.remove(abs(dir .. "/" .. f)) then n = n + 1 end
                            end
                        end
                    end
                    for _, g in ipairs(Disc_Games()) do Set_Art(g.serial, nil) end
                    Dialog_Info(string.format("Deleted %d cover(s).", n))
                end)
            end,
        },
        icons = {
            name = "Download Console Icons",
            description = "Fetch missing GAMES tab console icons again (the Console Icons setting picks the set)",
            online = true,
            Do = function()
                if not Set_Platform_Icon then return "This Saber is too old for console icons" end
                if not ICON_OPTIONS[Setting("icons")] then return "Console Icons is Off" end
                if icon_busy then return "Icons are already downloading" end
                sync_icons(true)
                return "Checking console icons"
            end,
        },
    },

    -- Game actions menu (X / right-click on a card): fetch or replace this game's cover.
    game_actions = function(game)
        if not has_source(game) or game.serial == "" then return {} end
        local rel = cover_on_disk(game, style())
        local have = rel ~= nil
        return { {
            name = have and "Re-download Box Art" or "Download Box Art",
            description = "Fetch this game's cover from the web",
            Do = function()
                if not Online() then return "Turn on Online Mode (Settings) to download box art" end
                if busy then return "Covers are already downloading" end
                if have then
                    os.remove(abs(rel))
                    Set_Art(game.serial, nil)
                end
                failed[game.serial], pending[game.serial] = nil, nil
                game._igdb, game._igdb_next, game._tried_own, game._try = nil, nil, nil, nil
                if ensure_covers({ game }, false, true) == 0 then return "No cover source for this game" end
            end,
        } }
    end,

    -- Every scan: point Saber at a cover that's already on disk.
    on_game = function(game)
        if not (SOURCES[game.platform] or IGDB_PLATFORMS[game.platform]) then return end
        local rel = cover_on_disk(game, style())
        if rel then return { box = abs(rel) } end
    end,

    -- On game inserted & detected: if the setting is on, download the relevant cover.
    on_disc = function(game)
        if auto_enabled() then ensure_covers({ game }, true, false) end
    end,

    -- After every scan: catches discs whose insert was missed (Online Mode off at the time,
    -- disc still spinning up, a failed attempt on a previous run...).
    on_scan = function(games)
        sync_icons(false) -- the first scan also shows the icons already on disk
        if auto_enabled() then ensure_covers(games, true, false) end
    end,

    -- Online Mode just came on: fetch what was missed while offline.
    on_online = function(enabled)
        if enabled then
            failed = {}
            sync_icons(false)
            if Plugins_GetSetting('EasyGameCovers', 'autodownload') then ensure_covers(Disc_Games(), true, false) end
        end
    end,

    on_setting = function(key)
        if key == "style" then refresh_art() end
        if key == "icons" then sync_icons(false) end
        if auto_enabled() then ensure_covers(Disc_Games(), true, false) end
    end,
}
