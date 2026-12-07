-- RetroarchExtras: downloads the libretro cores Saber plays discs and ROMs with, from the libretro buildbot
--   https://buildbot.libretro.com/nightly/windows/x86_64/latest/
-- Cores go to APP/libretro/cores (PSP also gets PPSSPP's assets in APP/libretro/system/PPSSPP,
-- GameCube / Wii gets Dolphin's Sys folder in APP/libretro/system/dolphin-emu).
-- Cores are GPL software by their authors (sources: https://github.com/libretro); never BIOS files.
-- Needs Online Mode (Settings).
--
-- Console icons for Saber's GAMES tab: links to libretro's retroarch-assets on GitHub, nothing
-- bundled. They download into SAVE_DIR/icons/<set>/ and are handed to Saber with Set_Platform_Icon;
-- a platform whose link stops working simply keeps Saber's own drawing.

local BUILDBOT = "https://buildbot.libretro.com/nightly/windows/x86_64/latest/"
local CORES_DIR = SABER_DIR .. "/libretro/cores"
local SYSTEM_DIR = SABER_DIR .. "/libretro/system"

-- `alts` are other cores Saber also accepts for the platform (see RETRO_CORES in src/retro.odin)
local CORES = {
    { platform = "ps1", system = "PlayStation", file = "swanstation_libretro.dll",
      alts = { "mednafen_psx_hw_libretro.dll", "mednafen_psx_libretro.dll", "pcsx_rearmed_libretro.dll" } },
    { platform = "ps2", system = "PlayStation 2", file = "pcsx2_libretro.dll" },
    { platform = "psp", system = "PlayStation Portable", file = "ppsspp_libretro.dll",
      extra = { url = "https://buildbot.libretro.com/assets/system/PPSSPP.zip", dest = SYSTEM_DIR, check = "PPSSPP", label = "PPSSPP assets" } },
    { platform = "dc", system = "Dreamcast", file = "flycast_libretro.dll" },
    -- cartridge systems (ROM files on a drive)
    { platform = "nes", system = "NES", file = "mesen_libretro.dll",
      alts = { "nestopia_libretro.dll", "fceumm_libretro.dll", "quicknes_libretro.dll" } },
    { platform = "snes", system = "Super Nintendo", file = "snes9x_libretro.dll",
      alts = { "bsnes_libretro.dll", "snes9x2010_libretro.dll" } },
    { platform = "gb", system = "Game Boy", file = "gambatte_libretro.dll",
      alts = { "sameboy_libretro.dll", "mgba_libretro.dll" } },
    { platform = "gbc", system = "Game Boy Color", file = "gambatte_libretro.dll",
      alts = { "sameboy_libretro.dll", "mgba_libretro.dll" } },
    { platform = "gba", system = "Game Boy Advance", file = "mgba_libretro.dll",
      alts = { "vbam_libretro.dll", "vba_next_libretro.dll" } },
    { platform = "n64", system = "Nintendo 64", file = "mupen64plus_next_libretro.dll",
      alts = { "parallel_n64_libretro.dll" } },
    { platform = "nds", system = "Nintendo DS", file = "melondsds_libretro.dll",
      alts = { "melonds_libretro.dll", "desmume_libretro.dll" } },
    -- decrypted .3ds/.cci/.cxi/.cia ROMs; OpenGL hardware-rendered
    { platform = "3ds", system = "Nintendo 3DS", file = "azahar_libretro.dll",
      alts = { "citra_libretro.dll" } },
    { platform = "md", system = "Mega Drive / Genesis", file = "genesis_plus_gx_libretro.dll",
      alts = { "picodrive_libretro.dll" } },
    { platform = "sms", system = "Master System", file = "genesis_plus_gx_libretro.dll",
      alts = { "picodrive_libretro.dll" } },
    { platform = "gg", system = "Game Gear", file = "genesis_plus_gx_libretro.dll" },
    { platform = "pce", system = "PC Engine / TurboGrafx-16", file = "mednafen_pce_fast_libretro.dll",
      alts = { "mednafen_pce_libretro.dll" } },
    { platform = "a2600", system = "Atari 2600", file = "stella_libretro.dll",
      alts = { "stella2014_libretro.dll" } },
    -- Dolphin needs its Sys folder (fonts, game settings, shaders) in APP/libretro/system/dolphin-emu
    { platform = "gc", system = "GameCube / Wii", file = "dolphin_libretro.dll",
      extra = { url = "https://buildbot.libretro.com/assets/system/Dolphin.zip", dest = SYSTEM_DIR, check = "dolphin-emu", label = "Dolphin assets" } },
    -- experimental cores outside the buildbot (GitHub releases); skipped by Missing / Update All.
    -- RPCS3 needs the PS3 firmware: PS3UPDAT.PUP in APP/libretro/system/rpcs3/firmware (not downloaded)
    { platform = "ps3", system = "PlayStation 3 (experimental)", file = "rpcs3_libretro.dll", experimental = true,
      url = "https://github.com/danprice142/RPCS3-UWP/releases/latest/download/rpcs3_libretro.zip" },
}

-- ---------------------------------------------------------------------------
-- Console icons

local ICON_URL = "https://raw.githubusercontent.com/libretro/retroarch-assets/master/xmb/%s/png/%s.png"
-- Saber platform -> retroarch-assets file name (libretro's system names)
local ICON_NAMES = {
    ps1 = "Sony - PlayStation", ps2 = "Sony - PlayStation 2", psp = "Sony - PlayStation Portable",
    ps3 = "Sony - PlayStation 3", dc = "Sega - Dreamcast",
    gb = "Nintendo - Game Boy", gbc = "Nintendo - Game Boy Color", gba = "Nintendo - Game Boy Advance",
    nes = "Nintendo - Nintendo Entertainment System", snes = "Nintendo - Super Nintendo Entertainment System",
    n64 = "Nintendo - Nintendo 64", nds = "Nintendo - Nintendo DS", ["3ds"] = "Nintendo - Nintendo 3DS",
    gc = "Nintendo - GameCube", wii = "Nintendo - Wii", switch = "Nintendo - Switch",
    md = "Sega - Mega Drive - Genesis", sms = "Sega - Master System - Mark III", gg = "Sega - Game Gear",
    pce = "NEC - PC Engine - TurboGrafx 16", a2600 = "Atari - 2600", xbox = "Microsoft - Xbox",
}
-- setting option -> retroarch-assets xmb icon set; monochrome icons are white glyphs Saber tints
local ICON_SETS = { Monochrome = "monochrome", Colour = "systematic" }

local icon_busy, icon_failed = false, {}

local function url_name(s)
    return (s:gsub("[^%w%-%._~]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

local function icon_path(set, plat)
    return SAVE_DIR .. "/icons/" .. set .. "/" .. plat .. ".png"
end

-- the sets to look in for a platform: the chosen one, then monochrome (the colour set has no PS3)
local function icon_sets(set)
    if set == "monochrome" then return { set } end
    return { set, "monochrome" }
end

-- Shows the icons on disk, then (Online Mode on) fetches missing ones one at a time.
-- `retry` forgets this session's failed links.
local function sync_icons(retry)
    if not Set_Platform_Icon then return end -- older Saber
    local set = ICON_SETS[Setting("icons")] -- nil = Off
    for plat in pairs(ICON_NAMES) do
        local shown = false
        for _, s in ipairs(set and icon_sets(set) or {}) do
            if Exists(icon_path(s, plat)) then
                Set_Platform_Icon(plat, icon_path(s, plat), s == "monochrome")
                shown = true
                break
            end
        end
        if not shown then Set_Platform_Icon(plat, nil) end
    end
    if not set or icon_busy or not Online() then return end
    if retry then icon_failed = {} end

    local queue = {} -- { plat, set } pairs, in fallback order per platform
    for plat in pairs(ICON_NAMES) do
        local have = false
        for _, s in ipairs(icon_sets(set)) do have = have or Exists(icon_path(s, plat)) end
        if not have then
            for _, s in ipairs(icon_sets(set)) do
                if not icon_failed[s .. "/" .. plat] then table.insert(queue, { plat = plat, set = s }) end
            end
        end
    end
    if #queue == 0 then return end
    icon_busy = true
    local got = {}
    local function next_icon()
        local job = table.remove(queue, 1)
        while job and got[job.plat] do job = table.remove(queue, 1) end -- an earlier set worked
        if not job then
            icon_busy = false
            return
        end
        local path = icon_path(job.set, job.plat)
        Make_Dir(SAVE_DIR .. "/icons/" .. job.set)
        Http_Download(string.format(ICON_URL, job.set, url_name(ICON_NAMES[job.plat])), path .. ".part", function(ok)
            if ok then
                os.remove(path)
                os.rename(path .. ".part", path)
                got[job.plat] = true
                Set_Platform_Icon(job.plat, path, job.set == "monochrome")
            else
                os.remove(path .. ".part")
                icon_failed[job.set .. "/" .. job.plat] = true
            end
            next_icon()
        end)
    end
    next_icon()
end

-- ---------------------------------------------------------------------------
-- Cores

local busy = false
local offered = {} -- platforms already offered this session

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local function installed(core)
    if exists(CORES_DIR .. "/" .. core.file) then return true end
    for _, alt in ipairs(core.alts or {}) do
        if exists(CORES_DIR .. "/" .. alt) then return true end
    end
    return false
end

local function core_for(platform)
    if platform == "wii" then platform = "gc" end -- one Dolphin core plays both
    for _, c in ipairs(CORES) do
        if c.platform == platform then return c end
    end
end

-- Downloads + unpacks each core (and its extra assets) behind a progress dialog.
local function download(cores)
    if busy or #cores == 0 then return end
    busy = true
    local jobs, queued = {}, {}
    for _, c in ipairs(cores) do
        -- systems can share a core (Game Boy / Color, Mega Drive / Master System)
        if queued[c.file] then goto continue end
        queued[c.file] = true
        table.insert(jobs, { name = c.file, url = c.url or (BUILDBOT .. c.file .. ".zip"), dest = CORES_DIR })
        if c.extra then
            table.insert(jobs, { name = c.system .. " assets", url = c.extra.url, dest = c.extra.dest })
        end
        ::continue::
    end
    local total, done, current, stop = #jobs, 0, nil, false
    local errors, got = {}, {}

    Dialog_Process("Downloading cores", function()
        if current == nil and not stop and #jobs > 0 then
            local job = table.remove(jobs, 1)
            current = job
            local tmp = SAVE_DIR .. "/tmp/" .. job.name:gsub("[^%w%.%-_]", "_") .. ".zip"
            Http_Download(job.url, tmp, function(ok, err)
                if ok then
                    local unzipped, uerr = Unzip(tmp, job.dest)
                    if unzipped then
                        table.insert(got, job.name)
                    else
                        table.insert(errors, job.name .. ": " .. tostring(uerr))
                    end
                else
                    table.insert(errors, job.name .. ": " .. tostring(err))
                end
                os.remove(tmp)
                done = done + 1
                current = nil
            end)
        end
        if current == nil and (stop or #jobs == 0) then return 1 end
        local label = current and ("Downloading " .. current.name) or "Finishing"
        return done / total, string.format("%s (%d/%d)", label, done + 1, total)
    end, function(cancelled)
        if cancelled then stop = true end
        busy = false
        local lines = {}
        if #got > 0 then table.insert(lines, "Installed: " .. table.concat(got, ", ")) end
        if #errors > 0 then table.insert(lines, "Failed:\n" .. table.concat(errors, "\n")) end
        if cancelled then table.insert(lines, "Stopped.") end
        if #lines > 0 then Dialog_Info(table.concat(lines, "\n\n")) end
        saber.log(table.concat(lines, " | "))
    end)
end

local function missing()
    local list = {}
    for _, c in ipairs(CORES) do
        if not installed(c) and not c.experimental then table.insert(list, c) end
    end
    return list
end

-- One menu row per system; picking it downloads (or updates) that system's core.
local function choose_core()
    local items = {}
    for _, c in ipairs(CORES) do
        table.insert(items, {
            name = c.system .. (installed(c) and "  (installed)" or ""),
            description = c.file .. (c.extra and (" + " .. c.extra.label) or "") ..
                (installed(c) and (c.experimental and " - re-downloads the latest release" or " - re-downloads the latest nightly") or ""),
            Do = function()
                if busy then return "A download is already running" end
                if not Online() then return "Turn on Online Mode to download cores" end
                download({ c })
            end,
        })
    end
    Dialog_Menu("Pick a system to download its emulator core.", items)
end

return {
    name = "RetroarchExtras",
    version = "1.6",
    description = "Downloads the libretro cores Saber plays PlayStation, PS2, PSP and Dreamcast discs, GameCube / Wii images, NES to Nintendo DS and 3DS ROMs with. " ..
        "Cores are open source (GPL) from buildbot.libretro.com. BIOS files are not included: put your own in APP/libretro/system. " ..
        "Also fetches console icons for the GAMES tab from libretro's retroarch-assets.",

    settings = {
        offer = {
            name = "Offer Missing Cores",
            description = "Ask to download the core when a disc or ROM is inserted that no installed core can play",
            type = "boolean",
            default = true,
            order = 1,
        },
        icons = {
            name = "Console Icons",
            description = "Console icons for the GAMES tab, downloaded from libretro's retroarch-assets (Off = Saber's own drawings)",
            type = "enum",
            options = { "Monochrome", "Colour", "Off" },
            default = 1,
            order = 2,
        },
    },

    actions = {
        missing = {
            name = "Download Missing Cores",
            description = "Every platform without a core, from PlayStation discs to Game Boy Advance and DS ROMs",
            online = true,
            Do = function()
                if busy then return "A download is already running" end
                local list = missing()
                if #list == 0 then return "All cores are installed" end
                download(list)
            end,
        },
        update = {
            name = "Update All Cores",
            description = "Re-download the latest nightly of every core",
            online = true,
            Do = function()
                if busy then return "A download is already running" end
                local list = {}
                for _, c in ipairs(CORES) do
                    if not c.experimental then table.insert(list, c) end
                end
                download(list)
            end,
        },
        choose = {
            name = "Download a Core...",
            description = "Pick one system from the list",
            online = true,
            Do = function()
                if busy then return "A download is already running" end
                choose_core()
            end,
        },
        icons = {
            name = "Download Console Icons",
            description = "Fetch any missing GAMES tab console icons again (Console Icons setting picks the set)",
            online = true,
            Do = function()
                if not Set_Platform_Icon then return "This Saber is too old for console icons" end
                if not ICON_SETS[Setting("icons")] then return "Console Icons is Off" end
                if icon_busy then return "Icons are already downloading" end
                sync_icons(true)
                return "Checking console icons"
            end,
        },
    },

    -- icons: on disk at startup (the first scan), fetched once Online Mode is on, swapped with the setting
    on_scan = function() sync_icons(false) end,
    on_online = function(enabled) if enabled then sync_icons(false) end end,
    on_setting = function(key) if key == "icons" then sync_icons(false) end end,

    -- Game actions menu (X / right-click on a card): get or update the core that plays it.
    game_actions = function(game)
        local c = core_for(game.platform)
        if not c then return {} end
        local have = installed(c)
        return { {
            name = (have and "Update " or "Download ") .. c.system .. " Core",
            description = c.file .. (c.extra and (" + " .. c.extra.label) or ""),
            Do = function()
                if busy then return "A download is already running" end
                if not Online() then return "Turn on Online Mode (Settings) to download cores" end
                download({ c })
            end,
        } }
    end,

    on_disc = function(game)
        if (game.kind ~= "disc" and game.kind ~= "rom") or busy or offered[game.platform] then return end
        if not Setting("offer") or not Online() then return end
        local c = core_for(game.platform)
        if not c or installed(c) then return end
        offered[game.platform] = true
        Dialog_Info(string.format("No %s core is installed, so %s can't be played yet.\nDownload %s now?",
            c.system, game.title ~= "" and game.title or "this game", c.file), { "Download", "Not now" }, function(index)
            if index == 1 then download({ c }) end
        end)
    end,
}
