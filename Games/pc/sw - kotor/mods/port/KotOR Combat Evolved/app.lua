-- KotOR: Combat Evolved (github.com/Big-Brows/KotOR-Combat-Evolved), a ModHack port: its own game in
-- Saber's library, and this is its _Saber/app.lua, run around every start (PLUGIN_DIR = its folder).
-- It hands KotOR-CE.exe both game folders so its own folder pickers never show: --game-dir = KotOR,
-- --jka-dir = Jedi Academy's GameData, from _Saber/sources.ini (where ModHack found them in Saber's
-- library when it installed this), else the Steam libraries and GOG folders. Without KotOR it asks
-- itself. Its saves, settings and prepared data live in user-data\, beside KotOR-CE.exe.

local APP = {name = "KotOR: Combat Evolved"}

local K1_GOG = {"GOG Games\\Star Wars - KotOR", "Program Files (x86)\\GOG Galaxy\\Games\\Star Wars - KotOR"}
local JA_GOG = {"GOG Games\\Star Wars Jedi Knight - Jedi Academy",
	"Program Files (x86)\\GOG Galaxy\\Games\\Star Wars Jedi Knight - Jedi Academy"}

local k1, ja -- found by preconfig

local function strip(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- _Saber/sources.ini: [<catalog key>] sections with the dir= of each game ModHack found.
local function sources()
	local t, cur = {}, nil
	local f = io.open(PLUGIN_DIR .. "\\_Saber\\sources.ini", "r")
	if not f then return t end
	for line in f:lines() do
		local sec = line:match("^%s*%[(.-)%]")
		if sec then
			cur = {}
			t[sec:lower()] = cur
		elseif cur then
			local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
			if k then cur[k:lower()] = v end
		end
	end
	f:close()
	return t
end

-- Every Steam library worth a look: hint's (a game folder in one), the usual Steam folders and the
-- libraries their libraryfolders.vdf lists.
local function steam_libraries(hint)
	local libs, seen = {}, {}
	local function add(p)
		if not p or p == "" then return end
		p = strip(p)
		if not seen[p:lower()] then seen[p:lower()] = true; libs[#libs + 1] = p end
	end
	add(hint and hint:match("^(.-)\\[Ss]team[Aa]pps\\common\\"))
	add((os.getenv("ProgramFiles(x86)") or "C:\\Program Files (x86)") .. "\\Steam")
	add((os.getenv("ProgramFiles") or "C:\\Program Files") .. "\\Steam")
	for i = 1, #libs do
		local f = io.open(libs[i] .. "\\steamapps\\libraryfolders.vdf", "r")
		if f then
			for path in f:read("a"):gmatch('"path"%s+"([^"]+)"') do add((path:gsub("\\\\", "\\"))) end
			f:close()
		end
	end
	return libs
end

-- A game's folder (the one holding marker): sources.ini's dir (or the folder above it: Jedi Academy's
-- exe is in GameData\), a Steam library's, then the usual GOG folders.
local function find(src, steam_folder, gog, marker)
	local places = {}
	if src and src ~= "" then
		src = strip(src)
		places[#places + 1] = src
		places[#places + 1] = src:match("^(.*)\\[^\\]+$")
	end
	for _, lib in ipairs(steam_libraries(src)) do places[#places + 1] = lib .. "\\steamapps\\common\\" .. steam_folder end
	for _, d in ipairs({"C", "D", "E"}) do
		for _, g in ipairs(gog) do places[#places + 1] = d .. ":\\" .. g end
	end
	for _, p in ipairs(places) do
		if Exists(p .. "\\" .. marker) then return p end
	end
end

function APP.preconfig(ctx)
	local src = sources()
	k1 = find(src["pc/sw - kotor"] and src["pc/sw - kotor"].dir, "swkotor", K1_GOG, "swkotor.exe")
	ja = find(src["pc/sw - jedi academy"] and src["pc/sw - jedi academy"].dir, "Jedi Academy", JA_GOG,
		"GameData\\base\\assets0.pk3")
	local args = {}
	if k1 then args[#args + 1] = '--game-dir "' .. k1 .. '"' end
	if ja then args[#args + 1] = '--jka-dir "' .. ja .. '\\GameData"' end
	return table.concat(args, " ")
end

-- The last meaningful line of its log (it closes with an error box pointing there).
local function log_tail()
	local f = io.open(PLUGIN_DIR .. "\\user-data\\game.log", "r")
	if not f then return nil end
	local last
	for line in f:lines() do
		line = line:gsub("%s+$", "")
		if line ~= "" then last = line end
	end
	f:close()
	return last
end

function APP.boot_error(ctx)
	if ctx.state == "start" and not ja then
		return "KotOR: Combat Evolved needs Star Wars Jedi Knight: Jedi Academy (Steam or GOG) installed as well."
	end
	if ctx.state == "ended" and ctx.exit_code ~= 0 then
		local why = log_tail()
		return "KotOR: Combat Evolved closed before the game started." .. (why and ("\n\n" .. why) or "")
			.. "\n\nLog: " .. PLUGIN_DIR .. "\\user-data\\game.log"
	end
end

return APP
