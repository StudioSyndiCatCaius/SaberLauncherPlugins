-- KOTOR Academy (github.com/Al1614/SW-Kotor-Academy), a ModHack port: its own game in Saber's
-- library, and this is its _Saber/app.lua, run around every start (PLUGIN_DIR = its folder). It does
-- what the mod's own play.ps1 does without its Windows dialogs (desktop shortcut offer, KOTOR / KOTOR II
-- picker, folder pickers): it finds KOTOR II, KOTOR, Jedi Academy and Movie Duels, gives kjk a folder
-- with only Jedi Academy's four archives (hard links, made once: play.ps1 copies 1 GB there instead) and
-- starts the KOTOR II campaign. The games come from _Saber/sources.ini (where ModHack found them in
-- Saber's library when it installed this), the mod's paths.txt (KOTOR2= / KOTOR1= / JEDIACADEMY= /
-- MOVIEDUELS=, see paths.example.txt), then the Steam libraries and GOG folders. GRAPHICS=auto in
-- paths.txt lets the graphics card choose instead of DirectX 12 (written here after a start that
-- failed on DirectX 12).

local APP = {name = "KOTOR Academy"}

local JA_ARCHIVES = {"assets0.pk3", "assets1.pk3", "assets2.pk3", "assets3.pk3"}
local problem -- why the game can't start, found by preconfig, reported by boot_error("start")
local forced_dx12 = false

local function strip(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- paths.txt: KEY=folder lines (play.ps1 writes it as UTF-8 with a BOM).
local function read_paths()
	local t = {}
	local f = io.open(PLUGIN_DIR .. "\\paths.txt", "r")
	if not f then return t end
	for line in f:lines() do
		line = line:gsub("^\239\187\191", "")
		local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
		if k and v ~= "" then t[k:upper()] = strip((v:gsub('^"(.*)"$', "%1"))) end
	end
	f:close()
	return t
end

local function set_path(key, value)
	local lines, f = {}, io.open(PLUGIN_DIR .. "\\paths.txt", "r")
	if f then
		for line in f:lines() do
			if not line:gsub("^\239\187\191", ""):match("^%s*" .. key .. "%s*=") then lines[#lines + 1] = line end
		end
		f:close()
	end
	lines[#lines + 1] = key .. "=" .. value
	f = io.open(PLUGIN_DIR .. "\\paths.txt", "w")
	if f then f:write(table.concat(lines, "\n"), "\n"); f:close() end
end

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

-- Every Steam library worth a look: game_dir's (a game folder in one), the usual Steam folders and the
-- libraries their libraryfolders.vdf lists.
local function steam_libraries(game_dir)
	local libs, seen = {}, {}
	local function add(p)
		if not p or p == "" then return end
		p = strip(p)
		if not seen[p:lower()] then seen[p:lower()] = true; libs[#libs + 1] = p end
	end
	add(game_dir and game_dir:match("^(.-)\\[Ss]team[Aa]pps\\common\\"))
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

-- A game's folder: sources.ini's dir (or the folder above it: Jedi Academy's exe is in GameData\),
-- paths.txt's, a Steam library's, then GOG / disc defaults. marker = a file only it has.
local function find_game(paths, key, steam_folder, usual, marker, src, game_dir)
	local places = {}
	if src and src ~= "" then
		src = strip(src)
		places[#places + 1] = src
		places[#places + 1] = src:match("^(.*)\\[^\\]+$")
		game_dir = game_dir or src
	end
	if paths[key] then places[#places + 1] = paths[key] end
	for _, lib in ipairs(steam_libraries(game_dir)) do places[#places + 1] = lib .. "\\steamapps\\common\\" .. steam_folder end
	for _, d in ipairs({"C", "D", "E"}) do
		for _, u in ipairs(usual) do places[#places + 1] = d .. ":\\" .. u end
	end
	for _, p in ipairs(places) do
		if Exists(p .. "\\" .. marker) then return p end
	end
end

-- Movie Duels: the folder holding MD_Assets2.pk3 (installed into Jedi Academy, or anywhere paths.txt says,
-- or a movieduels folder in this mod).
local function find_duels(paths, ja)
	local places = {}
	local function add(p) if p then places[#places + 1] = p end end
	if paths.MOVIEDUELS then
		add(paths.MOVIEDUELS); add(paths.MOVIEDUELS .. "\\base"); add(paths.MOVIEDUELS .. "\\GameData\\base")
	end
	add(PLUGIN_DIR .. "\\movieduels"); add(PLUGIN_DIR .. "\\movieduels\\base")
	if ja then
		add(ja .. "\\GameData\\base")
		for _, d in ipairs(List_Dirs(ja .. "\\GameData")) do add(ja .. "\\GameData\\" .. d) end
	end
	for _, p in ipairs(places) do
		if Exists(p .. "\\MD_Assets2.pk3") then return p end
	end
end

local function file_size(p)
	local f = io.open(p, "rb")
	if not f then return nil end
	local n = f:seek("end")
	f:close()
	return n
end

-- jedi-academy\base\ with Jedi Academy's own four archives only (Movie Duels installs beside them, and
-- kjk must not see its files there). Hard links: instant, no extra space. Returns the folder or nil, err.
local function clean_academy(ja)
	local base = PLUGIN_DIR .. "\\jedi-academy\\base"
	Make_Dir(base)
	for _, name in ipairs(JA_ARCHIVES) do
		local from, to = ja .. "\\GameData\\base\\" .. name, base .. "\\" .. name
		local want = file_size(from)
		if not want then return nil, "Jedi Academy's " .. name .. " is missing: verify Jedi Academy's files in Steam." end
		if file_size(to) ~= want then
			os.remove(to)
			local ok, err = Link_File(to, from)
			if not ok then
				return nil, "Couldn't prepare Jedi Academy's files (" .. tostring(err) .. "). Run \"Play KOTOR Academy.cmd\" in "
					.. PLUGIN_DIR .. " once: it copies them instead."
			end
		end
	end
	return PLUGIN_DIR .. "\\jedi-academy"
end

local function folder_has_files(dir)
	if #List_Dir(dir) > 0 then return true end
	for _, d in ipairs(List_Dirs(dir)) do
		if folder_has_files(dir .. "\\" .. d) then return true end
	end
	return false
end

function APP.preconfig(ctx)
	problem, forced_dx12 = nil, false
	local paths = read_paths()
	local src = sources()
	local function dir(key) return src[key] and src[key].dir end
	local k2 = find_game(paths, "KOTOR2", "Knights of the Old Republic II", {"GOG Games\\Star Wars - KotOR2",
		"Program Files (x86)\\GOG Galaxy\\Games\\Star Wars - KotOR2", "Program Files (x86)\\LucasArts\\SWKotOR2"},
		"swkotor2.exe", dir("pc/sw - kotor 2"))
	if not k2 then
		problem = "KOTOR Academy needs Star Wars: Knights of the Old Republic II (Steam or GOG). Install it, or put its folder in "
			.. PLUGIN_DIR .. "\\paths.txt as KOTOR2=<folder>."
		return
	end
	local ja = find_game(paths, "JEDIACADEMY", "Jedi Academy", {"GOG Games\\Star Wars Jedi Knight - Jedi Academy",
		"Program Files (x86)\\GOG Galaxy\\Games\\Star Wars Jedi Knight - Jedi Academy",
		"Program Files (x86)\\LucasArts\\Star Wars Jedi Knight Jedi Academy"}, "GameData\\base\\assets0.pk3",
		dir("pc/sw - jedi academy"), k2)
	if not ja then
		problem = "KOTOR Academy needs Star Wars Jedi Knight: Jedi Academy. Install it (Steam or GOG), or put its folder in "
			.. PLUGIN_DIR .. "\\paths.txt as JEDIACADEMY=<folder>."
		return
	end
	local duels = find_duels(paths, ja)
	if not duels then
		problem = "KOTOR Academy needs the Movie Duels mod for Jedi Academy (moddb.com/mods/movie-duels/downloads). "
			.. "Download its parts into your Downloads folder and Reinstall KOTOR Academy in ModHack (it unpacks them), "
			.. "install it into " .. ja .. ", or point MOVIEDUELS= in " .. PLUGIN_DIR
			.. "\\paths.txt at the folder holding MD_Assets2.pk3."
		return
	end
	local clean, err = clean_academy(ja)
	if not clean then problem = err; return end
	local k1 = find_game(paths, "KOTOR1", "swkotor", {"GOG Games\\Star Wars - KotOR",
		"Program Files (x86)\\GOG Galaxy\\Games\\Star Wars - KotOR"}, "swkotor.exe", dir("pc/sw - kotor"), k2)

	Set_Env("KJK_KOTOR2", k2)
	if k1 then Set_Env("KJK_KOTOR1", k1) end
	Set_Env("KJK_JA", clean)
	Set_Env("KJK_MOVIEDUELS", duels)
	Set_Env("KJK_CAMPAIGN", "tsl") -- the KOTOR II campaign: no KOTOR / KOTOR II picker
	local mods = PLUGIN_DIR .. "\\mods"
	if folder_has_files(mods) then Set_Env("KJK_MOD_ROOT", mods) end
	-- DirectX 12 is what the mod is tested with (left to choose it picks Vulkan); GRAPHICS=auto in
	-- paths.txt = a card that can't do it
	if not os.getenv("WGPU_BACKEND") and not paths.GRAPHICS then
		Set_Env("WGPU_BACKEND", "dx12")
		forced_dx12 = true
	end
end

function APP.boot_error(ctx)
	if ctx.state == "start" then return problem end
	if ctx.state == "ended" and ctx.exit_code ~= 0 and ctx.seconds < 15 then
		local logs = (os.getenv("APPDATA") or "") .. "\\kjk\\logs"
		if forced_dx12 then
			set_path("GRAPHICS", "auto")
			return "KOTOR Academy closed right after starting on DirectX 12. Next time the graphics card chooses: press Play again."
				.. "\n\nIts report is in the newest folder of " .. logs
		end
		return "KOTOR Academy closed right after starting. Its report (kjk.log) is in the newest folder of " .. logs
	end
end

return APP
