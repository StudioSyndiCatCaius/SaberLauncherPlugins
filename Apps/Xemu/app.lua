-- xemu (original Xbox emulator), official release from github.com/xemu-project/xemu.
-- Installed into APP/apps/Xemu/app; Saber's Xbox games (.iso / .xiso XISO images) find it there
-- with no setup (EXT_EMU_DEFAULT looks for xemu.exe among the installed apps) and play with
-- xemu.exe -full-screen -dvd_path "<iso>".
-- Fields are plain strings on purpose: the store reads them from the text before running the file.
--
-- Besides that it is Saber's app script for xemu; it only edits xemu's own config (xemu.toml):
--
--   preconfig       before every start: the BIOS, MCPX boot ROM and HDD image from Saber's Install
--                   BIOS card handed to xemu (see apply_files), no welcome / update prompts, the
--                   game's quicksave bound to F5 (see apply_snapshot), the Guide button left to
--                   Saber's Home (see apply_guide)
--   actions         APPS > X > xemu Settings: menu behaviour, boot animation, resolution
--   in_app_actions  Home button while a game runs > xemu Options: quick save / load, pause, ...
--
-- Where the config lives: an xemu.toml beside xemu.exe makes xemu portable. The copy Saber installs
-- (under APP\apps) always runs portable, so it never touches another xemu's settings (its first
-- config starts as a copy of %APPDATA%\xemu\xemu\xemu.toml when there is one); an xemu elsewhere
-- (APP\emulators.ini xbox.exe=) keeps whichever config it already uses. xemu rewrites the file when
-- it exits, so everything is written before it starts.
--
-- BIOS files: the player's own, put in a USB drive's "_Saber_/bios" folder and installed with Saber's Install
-- BIOS card into APP\libretro\system\xbox (mcpx_1.0.bin, Complex_4627.bin, xbox_hdd.qcow2). xemu uses
-- that HDD image in place (saves live in it; the BIOS card never replaces an existing one). With no
-- HDD at all, xemu's own copyright-free blank image is downloaded there (Online Mode). A file the
-- player pointed xemu at elsewhere is kept as long as it exists.

local function exe_dir()
    return (APP_EXE ~= "" and APP_EXE:match("^(.*)[\\/]")) or PLUGIN_DIR
end

local function norm(p) return (p or ""):gsub("/", "\\"):gsub("\\$", ""):lower() end
local function same_path(a, b) return a ~= nil and b ~= nil and norm(a) == norm(b) end
local function under(path, dir)
    local p, d = norm(path), norm(dir)
    return #p > #d and p:sub(1, #d) == d and p:sub(#d + 1, #d + 1) == "\\"
end

local APPDATA_CFG = (os.getenv("APPDATA") or "") .. "\\xemu\\xemu\\xemu.toml"

local function cfg()
    local portable = exe_dir() .. "\\xemu.toml"
    if Exists(portable) or under(exe_dir(), SABER_DIR .. "\\apps") then return portable end
    return APPDATA_CFG
end

local function read_all(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

-- TOML strings: written as basic strings (any path, even with a quote in it); read back from either
-- kind xemu writes ('literal' or "basic").
local function tstr(s) return '"' .. s:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"' end
local function untoml(v)
    if v == nil then return nil end
    local lit = v:match("^'(.*)'$")
    if lit then return lit end
    local basic = v:match('^"(.*)"$')
    if basic then return (basic:gsub("\\(.)", "%1")) end
    return v
end

local function get(section, key) return untoml(Ini_Get(cfg(), section, key)) end
local function set(section, values) return Ini_Set(cfg(), section, values) end

-- Saber's own choices for this script (APP/savedata/apps/Xemu/settings.ini)
local MINE = SAVE_DIR .. "\\settings.ini"

-- What xemu does while Saber's Home menu is open: "freeze" (Saber suspends xemu: the game stops
-- like a paused console) or "run" (keeps running; xemu ignores the pad while Saber has the focus).
local MENU_NAMES = { freeze = "Freeze Game", run = "Keep Running" }
local function menu_mode()
    local v = Ini_Get(MINE, "", "menu")
    return MENU_NAMES[v] and v or "freeze"
end

-- ---------------------------------------------------------------------------
-- BIOS, MCPX boot ROM, HDD, EEPROM

local SYS = SABER_DIR .. "\\libretro\\system\\xbox"
local FLASH_NAMES = { "Complex_4627.bin", "Complex_4627v1.03.bin" }
local HDD_URL = "https://github.com/xemu-project/xemu-hdd-image/releases/download/1.0/xbox_hdd.qcow2.zip"

-- xemu's blank HDD image (68 KB zip) into SYS. Waits up to 3 s: preconfig runs before xemu starts.
local function download_hdd()
    if not Online() then
        print("xemu: no HDD image, and Online Mode is off (put xbox_hdd.qcow2 in a drive's _Saber_/bios folder)")
        return nil
    end
    Make_Dir(SYS)
    Make_Dir(SAVE_DIR)
    local zip = SAVE_DIR .. "\\xbox_hdd.qcow2.zip"
    local curl = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\curl.exe"
    local id, err = Run(curl, '-sfL --max-time 10 -o "' .. zip .. '" "' .. HDD_URL .. '"', SAVE_DIR)
    if not id then
        print("xemu: HDD download: " .. tostring(err))
        return nil
    end
    local status, t0 = "running", os.clock()
    while status == "running" and os.clock() - t0 < 3 do status = Run_Status(id) end
    if status ~= 0 then
        print("xemu: HDD download didn't finish (" .. tostring(status) .. "), trying again next start")
        return nil
    end
    local ok, uerr = Unzip(zip, SYS)
    os.remove(zip)
    if not ok then
        print("xemu: HDD unzip: " .. tostring(uerr))
        return nil
    end
    return Exists(SYS .. "\\xbox_hdd.qcow2") and SYS .. "\\xbox_hdd.qcow2" or nil
end

local function apply_files()
    local v = {}
    -- Saber's file, unless xemu is set to another file that exists (the player's own choice)
    local function want(key, path)
        local cur = get("sys.files", key)
        if cur and cur ~= "" and Exists(cur) and not under(cur, SYS) then return end
        if not same_path(cur, path) then v[key] = tstr(path) end
    end
    if Exists(SYS .. "\\mcpx_1.0.bin") then want("bootrom_path", SYS .. "\\mcpx_1.0.bin") end
    for _, name in ipairs(FLASH_NAMES) do
        if Exists(SYS .. "\\" .. name) then
            want("flashrom_path", SYS .. "\\" .. name)
            break
        end
    end
    local hdd = get("sys.files", "hdd_path")
    if not (hdd and hdd ~= "" and Exists(hdd)) then
        hdd = Exists(SYS .. "\\xbox_hdd.qcow2") and SYS .. "\\xbox_hdd.qcow2" or download_hdd()
        if hdd then v.hdd_path = tstr(hdd) end
    end
    -- the EEPROM (console settings) beside Saber's saves, so it survives xemu updates; xemu makes it
    local eeprom = get("sys.files", "eeprom_path")
    if not (eeprom and eeprom ~= "" and Exists(eeprom)) then
        Make_Dir(SAVE_DIR)
        v.eeprom_path = tstr(SAVE_DIR .. "\\eeprom.bin")
    end
    if next(v) then set("sys.files", v) end
end

-- What's still missing for a game to boot (nil = nothing).
local function missing()
    local t = {}
    for key, what in pairs({ bootrom_path = "MCPX boot ROM (mcpx_1.0.bin)", flashrom_path = "BIOS (Complex_4627.bin)", hdd_path = "HDD image" }) do
        local p = get("sys.files", key)
        if not (p and p ~= "" and Exists(p)) then t[#t + 1] = what end
    end
    if #t == 0 then return nil end
    table.sort(t)
    return table.concat(t, ", ")
end

-- ---------------------------------------------------------------------------
-- Quicksave: F5 / Shift+F5 load / save the snapshot bound to F5 (stored in the HDD image), named
-- after the game, so each game has its own.

local function snapshot_name(ctx)
    local name = (ctx.title ~= nil and ctx.title ~= "") and ctx.title or (ctx.serial or "")
    name = name:gsub("[^%w%s%-%.,:!&]", ""):gsub("%s+", " ")
    if name == "" then return nil end
    return "Saber - " .. name
end

local function apply_snapshot(ctx)
    local name = ctx.rom and snapshot_name(ctx)
    if name and get("general.snapshots.shortcuts", "f5") ~= name then
        set("general.snapshots.shortcuts", { f5 = tstr(name) })
    end
end

-- ---------------------------------------------------------------------------
-- Guide button: it is Saber's Home, and xemu opens its own menu on it too, so one press would open
-- both. Each pad xemu knows (input.gamepad_mappings: an inline array xemu adds a pad to the first
-- time it's used) gets guide = -1, no button (the Xbox pad had none). xemu's menu stays on Back+Start
-- and F1 (Saber's overlay: xemu Options > xemu Menu).

local function unguide(entry)
    local _, e = entry:find("controller_mapping%s*=%s*{")
    if not e then return (entry:gsub("%s*}$", ", controller_mapping = { guide = -1 } }")) end
    local close = entry:find("}", e + 1, true)
    if not close then return entry end
    local inner, n = entry:sub(e + 1, close - 1):gsub("%f[%w_]guide%s*=%s*%-?%d+", "guide = -1")
    if n == 0 then inner = inner:match("^%s*$") and " guide = -1 " or (" guide = -1," .. inner) end
    return entry:sub(1, e) .. inner .. entry:sub(close)
end

local function apply_guide()
    local path = cfg()
    local text = read_all(path)
    if not text then return end
    local _, e = text:find("\ngamepad_mappings%s*=%s*%[")
    if not e then return end
    local pieces, last, depth, start, i = { text:sub(1, e) }, e + 1, 0, nil, e + 1
    while true do
        local c = text:sub(i, i)
        if c == "" then return end -- unterminated: leave the file alone
        if c == "'" or c == '"' then
            i = text:find(c, i + 1, true) -- GUIDs and names: no escaped quotes
            if not i then return end
        elseif c == "{" then
            depth = depth + 1
            if depth == 1 then start = i end
        elseif c == "}" then
            depth = depth - 1
            if depth < 0 then return end
            if depth == 0 then
                pieces[#pieces + 1] = text:sub(last, start - 1)
                pieces[#pieces + 1] = unguide(text:sub(start, i))
                last = i + 1
            end
        elseif c == "]" and depth == 0 then
            break
        end
        i = i + 1
    end
    pieces[#pieces + 1] = text:sub(last)
    local new = table.concat(pieces)
    if new == text then return end
    local f = io.open(path, "wb")
    if f then
        f:write(new)
        f:close()
    end
end

local function press(keys, done)
    return function()
        Send_Keys(keys)
        return done
    end
end

local SCALES = { 1, 2, 3, 4 }

return {
    name = "xemu",
    version = "0.8.140",
    author = "xemu project",
    description = "Original Xbox emulator. Saber plays your Xbox XISO images with it, fullscreen. Needs your own BIOS and MCPX ROM (Install BIOS card).",
    download = "https://github.com/xemu-project/xemu/releases/download/v0.8.140/xemu-0.8.140-windows-x86_64.zip",
    exe = "xemu.exe",
    args = "-full-screen",
    icon = "https://raw.githubusercontent.com/xemu-project/xemu/v0.8.140/ui/icons/xemu_256x256.png",
    thumb = "https://raw.githubusercontent.com/xemu-project/xemu-website/HEAD/resources/screenshots/0.jpg",

    preconfig = function(ctx)
        local path = cfg()
        local first = not Exists(path)
        if first and path ~= APPDATA_CFG then
            -- the first portable config: start from the xemu settings this PC already has
            local old = read_all(APPDATA_CFG)
            local f = old and io.open(path, "wb")
            if f then
                f:write(old)
                f:close()
            end
        end
        apply_files()
        -- no first-run wizard, no update check (the store updates xemu) over a game Saber started
        set("general", { show_welcome = false })
        set("general.updates", { check = false })
        -- once, on a config Saber made: no menu bar over the game (xemu's menu: Guide / Back+Start)
        if first then set("display.ui", { show_menubar = false }) end
        apply_snapshot(ctx)
        apply_guide()
        if ctx.rom then
            local m = missing()
            if m then print("xemu: missing " .. m .. ": put it in a drive's _Saber_/bios folder and use Install BIOS") end
        end
    end,

    actions = function()
        local mode = menu_mode()
        local skip = get("general", "skip_boot_anim") == "true"
        local scale = tonumber(get("display.quality", "surface_scale") or "1") or 1
        local m = missing()
        local rows = {
            { name = "While Saber's Menu Is Open: " .. MENU_NAMES[mode],
              Do = function()
                  local nxt = mode == "freeze" and "run" or "freeze"
                  Ini_Set(MINE, "", "menu", nxt)
                  if nxt == "freeze" then return "Saber freezes the game while its menu is open" end
                  return "Games keep running under Saber's menu"
              end },
            { name = "Xbox Boot Animation: " .. (skip and "Skip" or "Show"),
              Do = function()
                  set("general", { skip_boot_anim = not skip })
                  return skip and "Games start after the Xbox boot animation" or "Games start without the boot animation"
              end },
            { name = "Resolution: " .. scale .. "x",
              Do = function()
                  local nxt = 1
                  for i, s in ipairs(SCALES) do if s == scale then nxt = SCALES[i % #SCALES + 1] end end
                  set("display.quality", { surface_scale = nxt })
                  return "Games render at " .. nxt .. "x the Xbox's resolution" .. (nxt > 2 and " (needs a strong GPU)" or "")
              end },
        }
        if m then
            rows[#rows + 1] = { name = "Missing: " .. m, Do = function()
                return "Put your Xbox BIOS files in a USB drive's _Saber_/bios folder, then play its Install BIOS card"
            end }
        end
        return rows
    end,

    -- "Freeze Game" menu mode: Saber suspends xemu while the Home menu is open
    freeze_in_overlay = function() return menu_mode() == "freeze" end,

    in_app_actions = {
        { name = "Quick Save", Do = press("Shift+F5", "Saved to the game's quicksave") },
        { name = "Quick Load", Do = press("F5") },
        { name = "Pause / Continue", Do = press("Ctrl+P") },
        { name = "Take Screenshot", Do = press("F12", "Screenshot saved by xemu") },
        { name = "Reset Console", Do = press("Ctrl+R") },
        { name = "xemu Menu", Do = press("F1") },
    },
}
