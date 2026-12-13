-- KotOR: Combat Evolved (github.com/Big-Brows/KotOR-Combat-Evolved), a launcher mod for KotOR
-- (mods.md, PC launcher mods). Saber starts KotOR-CE.exe in place of swkotor.exe and hands it both
-- game folders, so its own folder pickers never show: --game-dir = the KotOR the player started
-- (mod.ini args), --jka-dir = Jedi Academy's GameData, found here.
-- Its saves, settings and prepared data live in its own user-data folder, beside KotOR-CE.exe.

local APP = {name = "KotOR: Combat Evolved"}

local function strip(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- Every Steam library worth a look: the game's own, the usual Steam folders and the libraries their
-- libraryfolders.vdf lists.
local function steam_libraries(game_dir)
	local libs, seen = {}, {}
	local function add(p)
		if not p or p == "" then return end
		p = strip(p)
		if not seen[p:lower()] then seen[p:lower()] = true; libs[#libs + 1] = p end
	end
	add(game_dir and game_dir:match("^(.-)\\[Ss]team[Aa]pps\\common\\[^\\]+$"))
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

-- Jedi Academy's GameData (the folder with base\assets0.pk3).
local function find_jka(game_dir)
	local places = {}
	for _, lib in ipairs(steam_libraries(game_dir)) do places[#places + 1] = lib .. "\\steamapps\\common\\Jedi Academy" end
	for _, d in ipairs({"C", "D", "E"}) do
		places[#places + 1] = d .. ":\\GOG Games\\Star Wars Jedi Knight - Jedi Academy"
		places[#places + 1] = d .. ":\\Program Files (x86)\\GOG Galaxy\\Games\\Star Wars Jedi Knight - Jedi Academy"
	end
	for _, p in ipairs(places) do
		if Exists(p .. "\\GameData\\base\\assets0.pk3") then return p .. "\\GameData" end
	end
end

function APP.preconfig(ctx)
	local args = '--game-dir "' .. ctx.game_dir .. '"'
	local jka = find_jka(ctx.game_dir)
	if jka then args = args .. ' --jka-dir "' .. jka .. '"' end
	return args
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
	if ctx.state == "start" and not find_jka(ctx.game_dir) then
		return "KotOR: Combat Evolved needs Jedi Academy (Steam or GOG) installed too."
	end
	if ctx.state == "ended" and ctx.exit_code ~= 0 then
		local why = log_tail()
		return "KotOR: Combat Evolved closed before the game started." .. (why and ("\n\n" .. why) or "")
			.. "\n\nLog: " .. PLUGIN_DIR .. "\\user-data\\game.log"
	end
end

return APP
