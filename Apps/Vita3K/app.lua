-- Vita3K (PS Vita emulator), the continuous Windows build from github.com/Vita3K/Vita3K.
-- Installed into APP/apps/Vita3K/app; Saber's PS Vita games (NoNpDrm dumps: .vpk / .zip, or the same
-- files unzipped in a folder) find it there with no setup (EXT_EMU_DEFAULT looks for Vita3K.exe among
-- the installed apps).
-- Fields are plain strings on purpose: the store reads them from the text before running the file.
--
-- Besides that it is Saber's app script for Vita3K:
--
--   preconfig       before every start: Vita3K's storage (its emulated memory card, "pref-path") kept in
--                   Saber's savedata, games start fullscreen; for a game it picks the command line
--                   (see play_args): a game Vita3K hasn't installed yet is installed from the dump
--                   first (once), an installed one boots by title ID. Either way in Vita3K's bare SDL
--                   window (--frontend sdl), which closes with the game.
--   actions         APPS > X > Vita3K Settings: install the firmware, renderer, menu behaviour
--   in_app_actions  Home button while a game runs > Vita3K Options: pause, fullscreen, touch screen
--
-- Storage: installed games and saves live in Vita3K's "pref-path" (ux0, ...). Saber points it at
-- APP\savedata\apps\Vita3K\fs, so removing or updating Vita3K never takes the saves with it. A
-- pref-path the player set themselves (another folder that exists) is kept.
--
-- Renderer: OpenGL unless the player picks Vulkan in Vita3K Settings (Saber writes it before every game).
-- Vulkan, Vita3K's own default, hung before the first frame on an RTX 3050 Ti laptop (build 4545, in the
-- SDL window, fullscreen or not, validation layer on or off) while OpenGL ran the same game.
--
-- Firmware: the player's own PSVUPDAT.PUP (system firmware) and PSP2UPDAT.PUP (font package), put in a
-- USB drive's "_Saber_/bios" folder and installed with Saber's Install BIOS card into APP\libretro\system\vita.
-- Vita3K installs them into its storage with Vita3K Settings > Install Firmware. Many games boot
-- without it; some need it (system fonts, LLE modules).

local function exe_dir()
    return (APP_EXE ~= "" and APP_EXE:match("^(.*)[\\/]")) or PLUGIN_DIR
end

local function read_all(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

local function write_all(path, text)
    local f = io.open(path, "wb")
    if not f then return false end
    f:write(text)
    f:close()
    return true
end

-- Vita3K's config.yml: in "portable\" beside the exe when that folder exists, else beside the exe.
local function cfg_path()
    local portable = exe_dir() .. "\\portable"
    if Exists(portable) then return portable .. "\\config.yml" end
    return exe_dir() .. "\\config.yml"
end

-- config.yml is flat ("key: value" per line, Vita3K rewrites the whole file on every start), so its
-- top-level keys are read and written as lines.
local function yaml_key(key) return "^" .. key:gsub("%-", "%%-") .. ":[ \t]*(.-)[ \t\r]*$" end

local function yaml_get(key)
    local text = read_all(cfg_path())
    if not text then return nil end
    for line in text:gmatch("[^\n]+") do
        local v = line:match(yaml_key(key))
        if v then
            local s = v:match("^'(.*)'$")
            if s then return (s:gsub("''", "'")) end
            s = v:match('^"(.*)"$')
            if s then return (s:gsub("\\(.)", "%1")) end
            return v
        end
    end
    return nil
end

-- value: a YAML scalar as written (true, 2, 'C:\path')
local function yaml_set(key, value)
    local path = cfg_path()
    local text = read_all(path) or "---\n...\n"
    local lines, done = {}, false
    for line in text:gmatch("([^\n]*)\n?") do lines[#lines + 1] = line end
    if lines[#lines] == "" then lines[#lines] = nil end
    for i, line in ipairs(lines) do
        if line:match(yaml_key(key)) then
            lines[i] = key .. ": " .. value
            done = true
            break
        end
    end
    if not done then
        local at = #lines + 1
        for i, line in ipairs(lines) do if line:match("^%.%.%.") then at = i break end end
        table.insert(lines, at, key .. ": " .. value)
    end
    write_all(path, table.concat(lines, "\n") .. "\n")
end

local function yaml_str(s) return "'" .. s:gsub("'", "''") .. "'" end

-- ---------------------------------------------------------------------------
-- Storage (pref-path): ux0 (installed games, saves), vs0 / sa0 (firmware)

local FS = SAVE_DIR .. "\\fs"

local function fs_dir()
    local p = yaml_get("pref-path")
    if p and p ~= "" then return (p:gsub("[\\/]+$", "")) end
    if Exists(exe_dir() .. "\\portable") then return exe_dir() .. "\\portable\\fs" end
    return (os.getenv("APPDATA") or "") .. "\\Vita3K\\Vita3K"
end

local function apply_storage()
    local cur = yaml_get("pref-path")
    if cur and cur ~= "" and Exists(cur) then return end -- set up already (by Saber or the player)
    Make_Dir(FS)
    yaml_set("pref-path", yaml_str(FS .. "\\"))
end

local function has_files(dir)
    local files, dirs = List_Dir(dir), List_Dirs(dir)
    return (files and #files > 0) or (dirs and #dirs > 0)
end

local function installed(title_id)
    return title_id ~= nil and title_id:match("^[%w_]+$") ~= nil
        and Exists(fs_dir() .. "\\ux0\\app\\" .. title_id .. "\\sce_sys\\param.sfo")
end

-- This start's command line: boot the installed game, or install the dump and boot it (Vita3K boots
-- what it just installed when the dump holds one game). nil when not playing a game (opened from
-- APPS: Vita3K's own window).
local function play_args(ctx)
    if not ctx.rom then return nil end
    if installed(ctx.serial) then return "--frontend sdl -r " .. ctx.serial end
    print("Vita3K: installing " .. (ctx.title or ctx.serial or "the game") .. " first (once)")
    return '--frontend sdl "{rom}"'
end

-- ---------------------------------------------------------------------------
-- Firmware (Install BIOS card -> APP\libretro\system\vita -> Vita3K's storage)

local SYS = SABER_DIR .. "\\libretro\\system\\vita"
local PUPS = {
    { file = "PSVUPDAT.PUP", name = "Firmware", dir = "vs0" },
    { file = "PSP2UPDAT.PUP", name = "Font Package", dir = "sa0" },
}

local function fw_missing()
    local t = {}
    for _, p in ipairs(PUPS) do
        if not has_files(fs_dir() .. "\\" .. p.dir) then t[#t + 1] = p end
    end
    return t
end

-- Installs the PUPs Saber has (and Vita3K lacks) one after the other, with a progress dialog.
local function install_firmware(list)
    local todo = {}
    for _, p in ipairs(list) do
        if Exists(SYS .. "\\" .. p.file) then todo[#todo + 1] = p end
    end
    if #todo == 0 then
        return "Put PSVUPDAT.PUP / PSP2UPDAT.PUP in a USB drive's _Saber_/bios folder, then play its Install BIOS card"
    end
    local i, id, failed = 0, nil, {}
    local function start_next()
        i = i + 1
        local p = todo[i]
        if not p then return false end
        local err
        id, err = Run(APP_EXE, '--firmware "' .. SYS .. "\\" .. p.file .. '"')
        if not id then
            failed[#failed + 1] = p.name .. " (" .. tostring(err) .. ")"
            return start_next()
        end
        return true
    end
    if not start_next() then return "Couldn't start Vita3K: " .. table.concat(failed, ", ") end
    Dialog_Process("Installing the PS Vita " .. todo[1].name .. " into Vita3K...", function()
        local st = Run_Status(id)
        if st == "running" then return (i - 0.5) / (#todo + 1) end
        if st ~= 0 or not has_files(fs_dir() .. "\\" .. todo[i].dir) then failed[#failed + 1] = todo[i].name end
        if start_next() then return (i - 1) / (#todo + 1), "Installing the PS Vita " .. todo[i].name .. " into Vita3K..." end
        return 1
    end, function(cancelled)
        if #failed > 0 then
            print("Vita3K: firmware install failed: " .. table.concat(failed, ", ") .. " (see Vita3K's vita3k.log)")
        end
    end)
    return nil
end

-- ---------------------------------------------------------------------------

local MINE = SAVE_DIR .. "\\settings.ini"

-- While Saber's Home menu is open: "freeze" (Saber suspends Vita3K) or "run".
local MENU_NAMES = { freeze = "Freeze Game", run = "Keep Running" }
local function menu_mode()
    local v = Ini_Get(MINE, "", "menu")
    return MENU_NAMES[v] and v or "freeze"
end

-- Renderer for games: "opengl" (default) or "vulkan"
local RENDERERS = { opengl = "OpenGL", vulkan = "Vulkan" }
local function renderer()
    local v = Ini_Get(MINE, "", "renderer")
    return RENDERERS[v] and v or "opengl"
end

local function press(keys, done)
    return function()
        Send_Keys(keys)
        return done
    end
end

return {
    name = "Vita3K",
    version = "continuous",
    author = "Vita3K team",
    description = "PS Vita emulator. Saber plays your PS Vita dumps with it, fullscreen (NoNpDrm .vpk / .zip, or the same files in a folder; installed into Vita3K on first play). Firmware is optional for many games: your own PSVUPDAT.PUP / PSP2UPDAT.PUP through the Install BIOS card.",
    download = "https://github.com/Vita3K/Vita3K/releases/download/continuous/windows-latest.zip",
    exe = "Vita3K.exe",
    icon = "https://avatars.githubusercontent.com/u/34121543?s=256",
    thumb = "https://raw.githubusercontent.com/Vita3K/Vita3K/master/_readme/screenshots/P4G.png",

    preconfig = function(ctx)
        apply_storage()
        if ctx.rom then
            -- games open fullscreen (Vita3K's own window, opened from APPS, keeps its size)
            if yaml_get("boot-apps-full-screen") ~= "true" then yaml_set("boot-apps-full-screen", "true") end
            local r = RENDERERS[renderer()]
            if yaml_get("backend-renderer") ~= r then yaml_set("backend-renderer", r) end
            local m = fw_missing()
            if #m == #PUPS then print("Vita3K: no PS Vita firmware installed (Vita3K Settings > Install Firmware); some games need it") end
        end
        return play_args(ctx)
    end,

    actions = function()
        local mode = menu_mode()
        local rows = {
            { name = "While Saber's Menu Is Open: " .. MENU_NAMES[mode],
              Do = function()
                  local nxt = mode == "freeze" and "run" or "freeze"
                  Ini_Set(MINE, "", "menu", nxt)
                  if nxt == "freeze" then return "Saber freezes the game while its menu is open" end
                  return "Games keep running under Saber's menu"
              end },
        }
        local r = renderer()
        rows[#rows + 1] = { name = "Renderer: " .. RENDERERS[r],
                            Do = function()
                                local nxt = r == "opengl" and "vulkan" or "opengl"
                                Ini_Set(MINE, "", "renderer", nxt)
                                if nxt == "vulkan" then return "Games use Vulkan (if a game hangs on a black window, switch back to OpenGL)" end
                                return "Games use OpenGL"
                            end }
        local m = fw_missing()
        if #m > 0 then
            local names = {}
            for _, p in ipairs(m) do names[#names + 1] = p.name end
            rows[#rows + 1] = { name = "Install Firmware (missing: " .. table.concat(names, ", ") .. ")",
                                Do = function()
                                    apply_storage() -- the firmware goes where the games will look
                                    return install_firmware(m)
                                end }
        else
            rows[#rows + 1] = { name = "Firmware: Installed", Do = function() return "Vita3K has the PS Vita firmware and font package" end }
        end
        return rows
    end,

    freeze_in_overlay = function() return menu_mode() == "freeze" end,

    -- Vita3K's keyboard hotkeys (its defaults: P = PS button, F11, T)
    in_app_actions = {
        { name = "Pause / Continue", Do = press("P") },
        { name = "Fullscreen / Window", Do = press("F11") },
        { name = "Touch Screen: Front / Back", Do = press("T", "Switched between the front and the back touch screen") },
    },
}
