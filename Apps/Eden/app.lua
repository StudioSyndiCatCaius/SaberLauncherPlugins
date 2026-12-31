-- Eden (Nintendo Switch emulator), official Windows build from git.eden-emu.dev/eden-emu/eden
-- (stable.eden-emu.dev, amd64 clang-pgo: the build Eden recommends for Intel / AMD PCs).
-- Installed into APP/apps/Eden/app; Saber's Switch games find it there with no setup
-- (EXT_EMU_DEFAULT looks for eden.exe among the installed apps) and play with eden.exe -f -g "<rom>".
-- Not portable mode: keys, firmware, NAND, saves and settings stay in %APPDATA%\eden and survive
-- Remove. Eden needs the player's own prod.keys (and firmware for some games): put them in a USB
-- drive's "_Saber_/bios" folder and use Saber's Install BIOS card (see apply_keys / apply_firmware).
-- Fields are plain strings on purpose: the store reads them from the text before running the file.
--
-- Besides that it is Saber's app script for Eden; it only edits Eden's own config:
--
--   preconfig       before every start: player 1 set up for Saber (see apply_controls), no "are you
--                   sure?" prompts when Saber's overlay quits the game, the game's mods from
--                   Saber's Mods menu handed to Eden (see apply_mods), the game's update / DLC
--                   files found (see apply_content), keys / firmware from Saber's Install BIOS
--                   card (see apply_keys / apply_firmware)
--   actions         APPS > X > Eden Settings: console mode, speed limit, ...
--   in_app_actions  Home button while a game runs > Eden Options: presses Eden's own hotkeys for you
--   boot_error      why a game didn't start, for Saber's alert: no prod.keys before it starts, else
--                   what Eden's log says (see boot_error below)
--
-- Eden's settings: <eden.exe folder>\user\config\qt-config.ini when it runs portable, else
-- %APPDATA%\eden\config\qt-config.ini. Eden rewrites that file when it exits, so everything here is
-- written before it starts (in-game changes go through its hotkeys instead).

local function exe_dir()
    return (APP_EXE ~= "" and APP_EXE:match("^(.*)[\\/]")) or PLUGIN_DIR
end

local function eden_dir()
    local portable = exe_dir() .. "\\user"
    if Exists(portable) then return portable end
    return (os.getenv("APPDATA") or "") .. "\\eden"
end

local function cfg() return eden_dir() .. "\\config\\qt-config.ini" end

local function unquote(v)
    if v then v = v:gsub('^"(.*)"$', "%1") end
    return v
end

local function get(section, key) return unquote(Ini_Get(cfg(), section, key)) end

-- Qt keeps "<key>\default=true" beside values still at their default; Eden then ignores the value,
-- so every key written here also gets "\default=false".
local function set(section, values)
    local t = {}
    for k, v in pairs(values) do
        t[k] = v
        t[k .. "\\default"] = false
    end
    return Ini_Set(cfg(), section, t)
end

-- Saber's own choices for this script (APP/savedata/apps/Eden/settings.ini)
local MINE = SAVE_DIR .. "\\settings.ini"
local function mine(key, default)
    local v = Ini_Get(MINE, "", key)
    if v == nil then return default end
    return v == "true"
end
local function set_mine(key, on) Ini_Set(MINE, "", key, on) end

-- What Eden does while Saber's Home menu is open: "pause" (Eden's own pause-in-background: Saber's
-- menu takes the focus), "freeze" (Saber suspends Eden: nothing runs, no input gets through), "run".
local MENU_MODES = { "pause", "freeze", "run" }
local MENU_NAMES = { pause = "Pause Game", freeze = "Freeze Eden", run = "Keep Running" }
local function menu_mode()
    local v = Ini_Get(MINE, "", "menu")
    return MENU_NAMES[v] and v or "pause"
end

-- ---------------------------------------------------------------------------
-- Controller

-- SDL's GUID for XInput pads (Xbox and most PC controllers): what Eden's own auto-mapping writes.
local XINPUT_GUID = "030000005e040000ff02000000007801"

-- XInput button / axis numbers, Switch buttons in Nintendo positions (Switch A = the east button).
-- FACES_XBOX: "Xbox labels" (Switch A = the pad's A, the south button), see the Face Buttons setting.
local FACES_NINTENDO = { button_a = "button:1", button_b = "button:0", button_x = "button:3", button_y = "button:2" }
local FACES_XBOX = { button_a = "button:0", button_b = "button:1", button_x = "button:2", button_y = "button:3" }
local LAYOUT = {
    button_lstick = "button:8", button_rstick = "button:9",
    button_l = "button:4", button_r = "button:5",
    button_zl = "axis:2,threshold:0.500000,invert:+", button_zr = "axis:5,threshold:0.500000,invert:+",
    button_plus = "button:7", button_minus = "button:6",
    button_dleft = "hat:0,direction:left", button_dup = "hat:0,direction:up",
    button_dright = "hat:0,direction:right", button_ddown = "hat:0,direction:down",
    button_slleft = "button:4", button_srleft = "button:5",
    button_slright = "button:4", button_srright = "button:5",
    lstick = "axis_x:0,axis_y:1,offset_x:-0.000000,offset_y:0.000000,invert_x:+,invert_y:+,deadzone:0.150000",
    rstick = "axis_x:3,axis_y:4,offset_x:-0.000000,offset_y:0.000000,invert_x:+,invert_y:+,deadzone:0.150000",
}

-- Player 1 on the first pad. A pad Eden was never set up for (keyboard defaults) gets LAYOUT;
-- an existing mapping is kept unless `force`. Always: the Switch HOME button comes off the guide
-- button, which is Saber's Home (one press would do both, and Eden's Home+X... hotkeys with it).
local function apply_controls(force)
    local a = get("Controls", "player_0_button_a") or ""
    local guid = a:match("engine:sdl.-guid:(%x+)")
    local v = { player_0_connected = true, player_0_type = 0 }
    if guid == nil or force then
        -- LAYOUT's numbers are XInput's: keep the pad's GUID only if it is an XInput one ('x' driver)
        if guid == nil or guid:sub(29, 30) ~= "78" then guid = XINPUT_GUID end
        local faces = mine("xbox_faces", false) and FACES_XBOX or FACES_NINTENDO
        for _, t in ipairs({ LAYOUT, faces }) do
            for key, bind in pairs(t) do
                v["player_0_" .. key] = string.format('"engine:sdl,port:0,guid:%s,%s"', guid, bind)
            end
        end
        v.player_0_button_home = "[empty]"
    else
        local home = get("Controls", "player_0_button_home") or ""
        if home:find("button:10", 1, true) then v.player_0_button_home = "[empty]" end
    end
    return set("Controls", v)
end

-- Face Buttons setting: swaps A <-> B and X <-> Y in player 1's current mapping (whatever the pad,
-- and keeping any other remaps); a player 1 Eden never mapped to a pad gets Saber's layout instead.
local function flip_faces()
    local xbox = not mine("xbox_faces", false)
    set_mine("xbox_faces", xbox)
    local a = get("Controls", "player_0_button_a") or ""
    if not a:find("engine:sdl", 1, true) then return apply_controls(true) end
    local b, x, y = get("Controls", "player_0_button_b"), get("Controls", "player_0_button_x"), get("Controls", "player_0_button_y")
    local function q(s) return (s == nil or s == "" or s == "[empty]") and "[empty]" or ('"' .. s .. '"') end
    return set("Controls", { player_0_button_a = q(b), player_0_button_b = q(a), player_0_button_x = q(y), player_0_button_y = q(x) })
end

-- ---------------------------------------------------------------------------
-- Mods: Saber's Mods menu (APP/mods/switch/<Game>/<Mod>/romfs|exefs|cheats, gameids.txt = title ID)

-- Eden's mod folder: [Data Storage] load_directory, else <eden data>\load
local function load_dir()
    local d = get("Data%20Storage", "load_directory")
    if d and d ~= "" then return (d:gsub("/", "\\"):gsub("\\$", "")) end
    return eden_dir() .. "\\load"
end

local function same_path(a, b)
    local function norm(p) return p:gsub("/", "\\"):gsub("\\$", ""):lower() end
    return a ~= nil and b ~= nil and norm(a) == norm(b)
end

-- The switched-on mods are linked into load\<title id>\<mod> (folder links: nothing is copied), the
-- switched-off ones unlinked. The links Saber made are listed in SAVE_DIR\links.ini, so mods put in
-- Eden's folder by hand are never touched. Eden's own Add-ons list can still turn a mod off.
local LINKS = SAVE_DIR .. "\\links.ini"
local function apply_mods(ctx)
    local tid = (ctx.serial or ""):upper()
    if not tid:match("^%x+$") or #tid ~= 16 then return end
    local dir = load_dir() .. "\\" .. tid
    local ours, want = {}, {}
    for name in (Ini_Get(LINKS, "", tid) or ""):gmatch("[^|]+") do ours[name:lower()] = name end
    for _, m in ipairs(ctx.mods or {}) do if m.on then want[m.name:lower()] = m end end

    for key, name in pairs(ours) do
        if not want[key] then Unlink_Dir(dir .. "\\" .. name) end
    end
    local kept = {}
    for key, m in pairs(want) do
        local link = dir .. "\\" .. m.name
        local target = Link_Target(link)
        if same_path(target, m.dir) then
            kept[#kept + 1] = m.name
        elseif (target == nil and not Exists(link)) or (target ~= nil and ours[key]) then
            Make_Dir(dir)
            local ok, err = Link_Dir(link, m.dir)
            if ok then kept[#kept + 1] = m.name else print("Eden mod " .. m.name .. ": " .. tostring(err)) end
        end -- else: a folder of that name the player put there: theirs, left alone
    end
    table.sort(kept)
    Ini_Set(LINKS, "", tid, #kept > 0 and table.concat(kept, "|") or nil)
end

-- ---------------------------------------------------------------------------
-- Updates and DLC: dumps kept beside the game, in its folder or a folder right below it (e.g.
-- games_roms\switch\Mario Kart 8 Deluxe\ with the game, its update and its DLC). Saber finds them (by
-- the [title id] in their names, else the .nsp's own header) and hands them over as
-- ctx.content = { {path, file, kind = "update" | "dlc", title_id, version, on}, ... }; the game's
-- Mods menu > UPDATES & DLC turns each one on or off. (An older Saber sends no ctx.content: then the
-- folder is used when it holds "<Game> [<title id>].nsp" files of the game.)
--   * Eden's External Content folders (Settings > General) load updates / DLC from a folder and the
--     folders below it without installing them to NAND: the game's folder is added to that list
--     ([UI] Paths\external_content_dirs\<n>\path). Only ever adds; Eden skips folders that are gone.
--     A game at the root of a drive is reached through a folder link instead
--     (<eden data>\saber_drives\G, see content_dir).
--   * What is switched off goes into Eden's own Add-ons list for the game ([DisabledAddOns]): an
--     update by its version ("Update@<version>"; "Update" when no update is on), DLC all together
--     ("DLC", when none is on: Eden has no switch per DLC). Saber only touches those entries, so
--     mods turned off in Eden stay off.

local EXT = "Paths\\external_content_dirs\\"
local ADDONS = "DisabledAddOns"


-- The entries of a game's disabled list that are Saber's to set (the rest are the player's, from Eden).
local function content_entry(d) return d == "Update" or d == "DLC" or d:match("^Update@%d+$") ~= nil end

-- What Eden should leave out for this game's content.
local function disabled_for(content)
    local out, update_on, update_any, dlc_on, dlc_off = {}, false, false, false, false
    for _, c in ipairs(content) do
        if c.kind == "update" then
            update_any = true
            if c.on then update_on = true
            elseif c.version then out[#out + 1] = "Update@" .. math.tointeger(c.version)
            else print("Eden: can't turn off " .. c.file .. " alone (no [v...] version in its name)") end
        elseif c.kind == "dlc" then
            if c.on then dlc_on = true else dlc_off = true end
        end
    end
    if update_any and not update_on then out = { "Update" } end
    if dlc_off and not dlc_on then out[#out + 1] = "DLC" end
    if dlc_off and dlc_on then print("Eden: loads all of the game's DLC (it can't turn single DLC off)") end
    return out
end

-- [DisabledAddOns]: 1\title_id=<decimal>, 1\disabled\1\d="Update@196608", ..., sizes, and Qt's
-- "\default=false" beside each value (Eden ignores values still marked default).
local function apply_disabled(tid, want)
    local id = tostring(math.tointeger(tonumber(tid, 16)))
    local n = tonumber(Ini_Get(cfg(), ADDONS, "size")) or 0
    local slot
    for i = 1, n do
        if unquote(Ini_Get(cfg(), ADDONS, i .. "\\title_id")) == id then slot = i break end
    end
    local list = {}
    if slot then
        for j = 1, tonumber(Ini_Get(cfg(), ADDONS, slot .. "\\disabled\\size")) or 0 do
            local d = unquote(Ini_Get(cfg(), ADDONS, slot .. "\\disabled\\" .. j .. "\\d"))
            if d and d ~= "" and not content_entry(d) then list[#list + 1] = d end
        end
    elseif #want == 0 then
        return
    end
    for _, d in ipairs(want) do list[#list + 1] = d end
    slot = slot or n + 1
    local t = { [slot .. "\\title_id"] = id, [slot .. "\\title_id\\default"] = false, [slot .. "\\disabled\\size"] = #list }
    for j, d in ipairs(list) do
        t[slot .. "\\disabled\\" .. j .. "\\d"] = '"' .. d .. '"'
        t[slot .. "\\disabled\\" .. j .. "\\d\\default"] = false
    end
    if slot > n then t.size = slot end
    return Ini_Set(cfg(), ADDONS, t)
end

-- The folder to give Eden for `dir`: itself, or for a drive's root ("G:") a link to it, since Eden
-- can't read a drive's root as an External Content folder (for "G:/" it logs that G: doesn't exist).
local function content_dir(dir)
    local letter = dir:match("^(%a):$")
    if not letter then return dir end
    local link = eden_dir() .. "\\saber_drives\\" .. letter:upper()
    if not same_path(Link_Target(link), dir) then
        Make_Dir(eden_dir() .. "\\saber_drives")
        local ok, err = Link_Dir(link, dir .. "\\")
        if not ok then
            print("Eden content: " .. tostring(err))
            return dir
        end
    end
    return link
end

-- Adds the game's folder (or its drive link) to Eden's External Content folders, once; an old bare
-- drive root entry, which Eden can't read, is rewritten to the link.
local function add_content_dir(dir)
    local want = content_dir(dir)
    local n = tonumber(Ini_Get(cfg(), "UI", EXT .. "size")) or 0
    for i = 1, n do
        local have = unquote(Ini_Get(cfg(), "UI", EXT .. i .. "\\path"))
        if same_path(have, want) then return end
        if want ~= dir and same_path(have, dir) then
            Ini_Set(cfg(), "UI", EXT .. i .. "\\path", (want:gsub("\\", "/")))
            return
        end
    end
    Ini_Set(cfg(), "UI", { [EXT .. (n + 1) .. "\\path"] = (want:gsub("\\", "/")), [EXT .. "size"] = n + 1 })
end

local function apply_content(ctx)
    local content = ctx.content or {}
    local tid = (ctx.serial or ""):upper()
    local dir = (ctx.rom or ""):match("^(.*)[\\/][^\\/]+$")
    if not dir then return end
    local valid = #tid == 16 and tid:match("^%x+$") ~= nil
    -- a drive's root: "G:" alone would be a path relative to this script's folder
    local listed = dir:match("^%a:$") and dir .. "\\" or dir
    if ctx.content == nil then -- an older Saber: look for the game's [title id] files
        if valid and has_extra_content(listed, tid) then add_content_dir(dir) end
        return
    end
    if #content > 0 then add_content_dir(dir) end
    if valid then apply_disabled(tid, disabled_for(content)) end
end

-- ---------------------------------------------------------------------------
-- Keys and firmware: the player's own, put in a USB drive's "_Saber_/bios" folder and installed with Saber's
-- Install BIOS card into APP\libretro\system\switch\keys (prod.keys, title.keys) and \firmware (the
-- .nca files of one firmware dump). Handed to Eden before each start: the keys are copied into
-- <eden data>\keys, the firmware folder is linked in as Eden's system NAND contents
-- (nand\system\Contents\registered, a folder link: nothing copied). Each is handed over once per
-- version installed in Saber, so keys / firmware changed in Eden afterwards stay until a new one comes
-- from a drive. A firmware Eden already had is kept beside it as "registered (before Saber)".

local SYS = SABER_DIR .. "\\libretro\\system\\switch"

local function read_all(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

-- A short fingerprint (length + FNV-1a), to notice that Saber's copy changed.
local function fingerprint(s)
    local h = 2166136261
    for i = 1, #s do h = ((h ~ s:byte(i)) * 16777619) & 0xFFFFFFFF end
    return string.format("%d:%08x", #s, h)
end

local function apply_keys()
    for _, name in ipairs({ "prod.keys", "title.keys" }) do
        local data = read_all(SYS .. "\\keys\\" .. name)
        local dest = eden_dir() .. "\\keys\\" .. name
        if data and #data > 0 then
            local fp = fingerprint(data)
            if Ini_Get(MINE, "", "given_" .. name) ~= fp or not Exists(dest) then
                Make_Dir(eden_dir() .. "\\keys")
                local f = io.open(dest, "wb")
                if f then
                    f:write(data)
                    f:close()
                    Ini_Set(MINE, "", "given_" .. name, fp)
                else
                    print("Eden keys: couldn't write " .. dest)
                end
            end
        end
    end
end

local function nand_dir()
    local d = get("Data%20Storage", "nand_directory")
    if d and d ~= "" then return (d:gsub("/", "\\"):gsub("\\$", "")) end
    return eden_dir() .. "\\nand"
end

-- The .nca names in a folder, lower case, sorted, joined: what a firmware is made of.
local function nca_set(dir)
    local t = {}
    for _, n in ipairs(List_Dir(dir)) do
        if n:lower():match("%.nca$") then t[#t + 1] = n:lower() end
    end
    table.sort(t)
    return table.concat(t, "|")
end

local function apply_firmware()
    local src = SYS .. "\\firmware"
    local set_ = nca_set(src)
    if set_ == "" then return end
    local fp = fingerprint(set_)
    local contents = nand_dir() .. "\\system\\Contents"
    local reg = contents .. "\\registered"
    local target = Link_Target(reg)
    if same_path(target, src) or (Ini_Get(MINE, "", "given_firmware") == fp and Exists(reg)) then return end
    if target == nil and Exists(reg) then
        if nca_set(reg) == set_ then -- Eden already has this very firmware
            Ini_Set(MINE, "", "given_firmware", fp)
            return
        end
        local old, n = contents .. "\\registered (before Saber)", 1
        while Exists(old) do
            n = n + 1
            old = contents .. "\\registered (before Saber " .. n .. ")"
        end
        local ok, err = os.rename(reg, old)
        if not ok then
            print("Eden firmware: couldn't move Eden's own aside: " .. tostring(err))
            return
        end
    end
    Make_Dir(contents)
    local ok, err = Link_Dir(reg, src)
    if ok then Ini_Set(MINE, "", "given_firmware", fp) else print("Eden firmware: " .. tostring(err)) end
end

-- ---------------------------------------------------------------------------
-- In-game: Eden's keyboard hotkeys (as remapped in Eden, else its defaults)

local function hotkey(name, fallback)
    local v = get("UI", "Shortcuts\\Main%20Window\\" .. name .. "\\KeySeq")
    if v == nil or v == "" then v = fallback end
    return v
end

local function press(name, fallback, done)
    return function()
        Send_Keys(hotkey(name, fallback))
        return done
    end
end

local function on_off(b) return b and "On" or "Off" end

-- ---------------------------------------------------------------------------
-- Boot errors: why a game didn't start, shown in Saber's alert. Eden starts a new log each run
-- (<eden data>\log\eden_log.txt, the last one moved to eden_log.txt.old.txt); while the game boots
-- Saber asks every second, and closes Eden when a failure shows up (Eden would sit on its own
-- error box, which a pad can't dismiss).

local function log_path() return eden_dir() .. "\\log\\eden_log.txt" end

-- Up to `n` bytes of a file from its start (or its end when `tail`), nil when it can't be read.
local function read_part(path, n, tail)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    if tail and size > n then f:seek("set", size - n) else f:seek("set", 0) end
    local s = f:read(n) or ""
    f:close()
    return s, size
end

-- The previous run's log, as it was before this start: until Eden replaces it, it is not this run's.
local stale_size, stale_head

local function remember_old_log()
    stale_head, stale_size = read_part(log_path(), 512)
end

-- This run's log (its first 256 KiB and, when longer, its last 64 KiB), nil until Eden wrote it.
local function this_run_log()
    local head, size = read_part(log_path(), 256 * 1024)
    if not head or head == "" then return nil end
    if size == stale_size and head:sub(1, 512) == stale_head then return nil end
    if size > 256 * 1024 then head = head .. "\n" .. (read_part(log_path(), 64 * 1024, true) or "") end
    return head
end

local KEYS_HINT = "Put prod.keys and title.keys dumped from your own Switch in a USB drive's _Saber_/bios folder and "
    .. "use Install BIOS. They must come from a Switch at least as up to date as the game."

-- Eden's loader message (a Loader::ResultStatus text) in plainer words, with what to do about it.
local function explain_loader(msg)
    msg = msg:gsub("[%.,%s]+$", "")
    local m = msg:lower()
    if m:find("general keyfile") then
        return "Eden has no prod.keys. " .. KEYS_HINT
    elseif m:find("titlekey") or m:find("titlekek") or m:find("rights id") then
        return "Eden has no title key for this game (" .. msg .. "). " .. KEYS_HINT
    elseif m:find("key") then
        return "Your keys can't decrypt this game (" .. msg .. "). " .. KEYS_HINT
    elseif m:find("updates cannot be loaded directly") or m:find("not an application") then
        return "This file is an update or DLC, not the game itself. Play the base game; keep its "
            .. "update and DLC files in the same folder."
    elseif m:find("missing a program%-type nca") or m:find("contained no executable") then
        return "This dump doesn't hold the game's program (" .. msg .. "). It may be incomplete, or "
            .. "only an update / DLC."
    elseif m:find("32%-bit") then
        return "Eden can't play 32-bit Switch games."
    elseif m:find("could not be found") or m:find("does not exist") then
        return "Eden couldn't open the game's file. Check the drive it is on is still connected."
    elseif m:find("bad header") or m:find("incorrect size") or m:find("bad bktr") then
        return "The game's file looks damaged or incomplete (" .. msg .. "). Dump or copy it again."
    end
    return "Eden couldn't load the game: " .. msg
end

-- Eden's own message boxes that mean the game won't start (their captions, as ctx.windows lists
-- them while it runs). Some never reach the log, and each one waits for a click.
local function dialog_failure(windows)
    for _, t in ipairs(windows or {}) do
        if t == "Game Requires Firmware" then
            return "This game needs Switch firmware, and Eden has none. Dump the firmware from your own "
                .. "Switch, put its .nca files in a USB drive's _Saber_/bios folder and use Install BIOS."
        elseif t == "Derivation Components Missing" then
            return "Eden's keys are incomplete: it can't decrypt games with them. " .. KEYS_HINT
        elseif t == "Firmware Corrupted" then
            return "Eden's Switch firmware is damaged or incomplete. Dump it from your Switch again and "
                .. "install it with Install BIOS."
        elseif t == "Broken Vulkan Installation Detected" then
            return "Eden couldn't start Vulkan on your graphics card. Update your graphics driver, or "
                .. "switch Eden's renderer to OpenGL (open Eden from APPS: Settings > Graphics)."
        elseif t:find("Error while initializing OpenGL", 1, true) then
            return "Your graphics card or driver can't run Eden's OpenGL renderer. Update your graphics "
                .. "driver, or switch Eden's renderer to Vulkan."
        elseif t:find("Error while loading ROM", 1, true) then
            -- the log has the details once Eden flushed it
            return nil, true
        end
    end
end

local function no_firmware()
    local reg = nand_dir() .. "\\system\\Contents\\registered"
    return #List_Dir(reg) == 0
end

-- The last "<Critical>" line that isn't one of the stubbed-service asserts every game logs.
local function last_critical(log)
    local found
    for line in log:gmatch("[^\r\n]+") do
        if line:find("<Critical>", 1, true) and not line:find("unimplemented", 1, true) then found = line end
    end
    if found then found = found:gsub("^%[[^%]]*%]%s*", ""):gsub("^(%S+) <Critical> [^:]+:%d+:[^:]*: ", "%1: ") end
    return found
end

-- What in this run's log says the game failed (nil = nothing). `ended`: Eden closed while the game
-- was starting, so a fatal startup problem (memory) or its last critical error explains why.
local function log_failure(log, ended, ctx)
    local loader = log:match("Failed to load ROM %(Error ([^\r\n]-)%)!")
    if loader then return explain_loader(loader) end
    if log:find("Failed to obtain loader for", 1, true) then
        return "Eden doesn't recognize this file as a Switch game (.nsp, .xci, .nca or .nro)."
    end
    if log:find("Invalid device index", 1, true) then
        return "Eden had no graphics card selected. Saber picks the first one before the next start: try the game again."
    end
    local vk = log:match("Vulkan initiali[sz]ation failed[^\r\n]*")
    if vk then
        return "Eden couldn't start Vulkan on your graphics card (" .. vk .. "). Update your graphics "
            .. "driver, or switch Eden's renderer to OpenGL (open Eden from APPS: Settings > Graphics)."
    end
    if log:find("Cannot execute instruction at unmapped address", 1, true) then
        return "The game crashed while starting."
    end
    if not ended then return nil end
    if log:find("Failed to allocate %d+ MiB of backing memory") then
        return "Eden couldn't reserve the memory a Switch game needs (" .. (log:match("Failed to allocate (%d+ MiB)") or "4096 MiB")
            .. ") all at once. Close other programs, or give Windows a bigger page file (Settings > System > About > "
            .. "Advanced system settings > Performance > Virtual memory: a custom size of 16384 MB or more)."
    end
    local crit = last_critical(log)
    if crit and (ctx.exit_code or 0) ~= 0 then
        crit = crit:gsub("[%.!%s]+$", "")
        return "Eden closed with an error before the game started. Its log says: " .. crit .. "."
    end
    return nil
end

return {
    name = "Eden",
    version = "0.2.1",
    author = "Eden team",
    description = "Nintendo Switch emulator. Saber plays your .nsp / .xci games with it, fullscreen, with their mods, updates and DLC. Needs your own prod.keys.",
    download = "https://stable.eden-emu.dev/v0.2.1/Eden-Windows-v0.2.1-amd64-clang-pgo.zip",
    exe = "eden.exe",
    args = "",

    -- ctx.state: "start" (before Eden runs), "running" (while the game boots, ctx.windows = Eden's
    -- window captions), "ended" (Eden closed while it booted, ctx.exit_code)
    boot_error = function(ctx)
        if ctx.state == "start" then
            remember_old_log()
            local homebrew = (ctx.rom or ""):lower():match("%.nro$")
            if not homebrew and not Exists(eden_dir() .. "\\keys\\prod.keys") then
                return "Eden needs your Switch's prod.keys to play this game. " .. KEYS_HINT
            end
            return nil
        end
        local log = this_run_log()
        if not log and ctx.state == "ended" and ctx.exit_code == 3 then
            -- it aborted before its log started: in practice the Switch's 4 GiB of RAM it couldn't get
            return "Eden stopped while starting, before it wrote its log. Usually Windows couldn't give it the "
                .. "4 GB of memory a Switch game needs all at once: close other programs, or give Windows a bigger "
                .. "page file (Settings > System > About > Advanced system settings > Performance > Virtual memory)."
        end
        local why, load_box = dialog_failure(ctx.windows)
        if not why and log then why = log_failure(log, ctx.state == "ended", ctx) end
        if not why and load_box then
            why = "Eden couldn't load the game. The file may be damaged, or need keys or firmware Eden doesn't have."
        end
        -- missing firmware can be behind a key, load or crash failure too
        local vague = why and (why:find("keys", 1, true) or why:find("couldn't load", 1, true)
            or why:find("closed with an error", 1, true) or why:find("crashed", 1, true))
        if vague and not why:lower():find("firmware") and no_firmware() then
            why = why .. " Eden has no Switch firmware installed, which games like Mario Kart 8 Deluxe need to get "
                .. "past their opening: put your firmware's .nca files in a USB drive's _Saber_/bios folder and use Install BIOS."
        end
        return why
    end,

    preconfig = function(ctx)
        if mine("controls", true) then apply_controls(false) end
        -- Saber's "Quit Game" closes Eden's window: no confirmation dialogs (ConfirmStop 2 = never)
        -- Eden pauses itself when Saber's Home menu takes the focus (menu mode "pause")
        set("UI", { confirmClose = false, confirmStop = 2, pauseWhenInBackground = menu_mode() == "pause" })
        apply_keys()
        apply_firmware()
        apply_mods(ctx)
        apply_content(ctx)
        -- AMD's switchable-graphics Vulkan layer (older AMD drivers, on AMD + NVIDIA laptops) makes
        -- vkEnumeratePhysicalDevices fail with VK_INCOMPLETE, so Eden finds no GPU at all. Bypassed for
        -- Eden only (Saber undoes Set_Env when the session ends); no effect where that layer isn't installed.
        Set_Env("DISABLE_LAYER_AMD_SWITCHABLE_GRAPHICS_1", "1")
        -- after a start that saw no GPU, Eden keeps vulkan_device=-1 and never picks one again
        local dev = tonumber(get("Renderer", "vulkan_device"))
        if dev and dev < 0 then set("Renderer", { vulkan_device = 0 }) end
        -- Last, right before Eden starts: it maps the Switch's 4 GiB of RAM as one pagefile-backed block,
        -- which Windows refuses (rather than growing a small system-managed page file), and Eden aborts.
        -- An ordinary commit of that size grows the page file first.
        Ensure_Memory(6144)
    end,

    actions = function()
        local docked = get("System", "use_docked_mode") ~= "0"
        local limit = get("Core", "use_speed_limit") ~= "false"
        local mode = menu_mode()
        local controls = mine("controls", true)
        local xbox = mine("xbox_faces", false)
        return {
            { name = "Console Mode: " .. (docked and "Docked" or "Handheld"),
              Do = function()
                  set("System", { use_docked_mode = docked and 0 or 1 })
                  return "Eden starts in " .. (docked and "handheld" or "docked") .. " mode"
              end },
            { name = "Speed Limit: " .. on_off(limit),
              Do = function()
                  set("Core", { use_speed_limit = not limit })
                  return "Speed limit " .. (limit and "off: games may run too fast" or "on")
              end },
            { name = "While Saber's Menu Is Open: " .. MENU_NAMES[mode],
              Do = function()
                  local i = 1
                  for k, m in ipairs(MENU_MODES) do if m == mode then i = k end end
                  local nxt = MENU_MODES[i % #MENU_MODES + 1]
                  Ini_Set(MINE, "", "menu", nxt)
                  set("UI", { pauseWhenInBackground = nxt == "pause" })
                  if nxt == "pause" then return "Eden pauses the game while Saber's menu is open" end
                  if nxt == "freeze" then return "Saber freezes Eden while its menu is open: no input reaches the game" end
                  return "Games keep running under Saber's menu"
              end },
            { name = "Face Buttons: " .. (xbox and "Xbox Labels" or "Nintendo Positions"),
              Do = function()
                  local ok, err = flip_faces()
                  if not ok then return "Couldn't write Eden's config: " .. tostring(err) end
                  return xbox and "Switch A is the right face button (Nintendo positions)"
                      or "Switch A is your pad's A button (Xbox labels)"
              end },
            { name = "Saber Controller Setup: " .. on_off(controls),
              Do = function()
                  set_mine("controls", not controls)
                  return controls and "Saber leaves Eden's controller settings alone" or "Saber sets up player 1 before each start"
              end },
            { name = "Reset Controller to Saber Layout",
              Do = function()
                  local ok, err = apply_controls(true)
                  if not ok then return "Couldn't write Eden's config: " .. tostring(err) end
                  return "Player 1 uses Saber's layout (first pad, Nintendo button positions)"
              end },
        }
    end,

    -- "Freeze Eden" menu mode: Saber suspends Eden while the Home menu is open
    freeze_in_overlay = function() return menu_mode() == "freeze" end,

    in_app_actions = {
        { name = "Switch Docked / Handheld", Do = press("Change%20Docked%20Mode", "F10", "Console mode switched") },
        { name = "Pause / Continue", Do = press("Continue\\Pause%20Emulation", "F4") },
        { name = "Take Screenshot", Do = press("Capture%20Screenshot", "Ctrl+P", "Screenshot saved by Eden") },
        { name = "Volume Up", Do = press("Audio%20Volume%20Up", "=") },
        { name = "Volume Down", Do = press("Audio%20Volume%20Down", "-") },
        { name = "Mute / Unmute", Do = press("Audio%20Mute\\Unmute", "Ctrl+M") },
        { name = "Restart Game", Do = press("Restart%20Emulation", "F6") },
    },
}
