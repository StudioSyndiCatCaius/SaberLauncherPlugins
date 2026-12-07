-- Eden (Nintendo Switch emulator), official Windows build from git.eden-emu.dev/eden-emu/eden
-- (stable.eden-emu.dev, amd64 clang-pgo: the build Eden recommends for Intel / AMD PCs).
-- Installed into APP/apps/Eden/app; Saber's Switch games find it there with no setup
-- (EXT_EMU_DEFAULT looks for eden.exe among the installed apps) and play with eden.exe -f -g "<rom>".
-- Not portable mode: keys, firmware, NAND, saves and settings stay in %APPDATA%\eden and survive
-- Remove. Eden needs the player's own prod.keys (and firmware for some games): put them in a USB
-- drive's "bios" folder and use Saber's Install BIOS card (see apply_keys / apply_firmware).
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
-- Updates and DLC: kept as .nsp files beside the game ("<Game> [<title id>].nsp", the usual dump
-- naming), e.g. games_roms\switch\Mario Kart 8 Deluxe\ with the game, its update (title ID ...800)
-- and DLC (...1xxx). Eden's External Content folders (Settings > General) load updates / DLC from a
-- folder without installing them to NAND, so the game's folder is added to that list
-- ([UI] Paths\external_content_dirs\<n>\path) when it holds any. Only ever adds; Eden skips folders
-- that are gone.

local EXT = "Paths\\external_content_dirs\\"

-- The 16-hex title ID in a file name, upper case.
local function title_id(name)
    local id = name:match("%[(%x+)%]")
    if id and #id == 16 then return id:upper() end
end

-- An update or DLC of the game `tid` in `dir`: same first 12 digits, another title ID.
local function has_extra_content(dir, tid)
    for _, name in ipairs(List_Dir(dir)) do
        local ext = name:lower():match("%.(%w+)$")
        local id = title_id(name)
        if (ext == "nsp" or ext == "xci") and id and id ~= tid and id:sub(1, 12) == tid:sub(1, 12) then
            return true
        end
    end
    return false
end

local function apply_content(ctx)
    local tid = (ctx.serial or ""):upper()
    local dir = (ctx.rom or ""):match("^(.*)[\\/][^\\/]+$")
    if #tid ~= 16 or not dir or not has_extra_content(dir, tid) then return end
    local n = tonumber(Ini_Get(cfg(), "UI", EXT .. "size")) or 0
    for i = 1, n do
        if same_path(unquote(Ini_Get(cfg(), "UI", EXT .. i .. "\\path")), dir) then return end
    end
    Ini_Set(cfg(), "UI", { [EXT .. (n + 1) .. "\\path"] = dir:gsub("\\", "/"), [EXT .. "size"] = n + 1 })
end

-- ---------------------------------------------------------------------------
-- Keys and firmware: the player's own, put in a USB drive's "bios" folder and installed with Saber's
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

return {
    name = "Eden",
    version = "0.2.1",
    author = "Eden team",
    description = "Nintendo Switch emulator. Saber plays your .nsp / .xci games with it, fullscreen, with their mods, updates and DLC. Needs your own prod.keys.",
    download = "https://stable.eden-emu.dev/v0.2.1/Eden-Windows-v0.2.1-amd64-clang-pgo.zip",
    exe = "eden.exe",
    args = "",

    preconfig = function(ctx)
        if mine("controls", true) then apply_controls(false) end
        -- Saber's "Quit Game" closes Eden's window: no confirmation dialogs (ConfirmStop 2 = never)
        -- Eden pauses itself when Saber's Home menu takes the focus (menu mode "pause")
        set("UI", { confirmClose = false, confirmStop = 2, pauseWhenInBackground = menu_mode() == "pause" })
        apply_keys()
        apply_firmware()
        apply_mods(ctx)
        apply_content(ctx)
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
