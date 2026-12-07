-- Cover Browser: search several sites for a game's box art (mods and romhacks too), save the ones you
-- like into the game's own cover collection, and switch between them.
--
-- Sources (all public, no login, nothing bundled: every picture is fetched from its site on demand):
--   libretro thumbnails  github.com/libretro-thumbnails/<system>  Named_Boxarts, searched by name
--                        (the system's file list is fetched once from GitHub's API and cached)
--   GameTDB              art.gametdb.com, by the game's 6-character Wii / GameCube ID (or one typed)
--   Wikipedia            en.wikipedia.org API: the lead picture of matching articles (usually the box art)
--   Steam                store.steampowered.com search: the store's portrait library art
--   GameBanana           gamebanana.com API v11 mod search: pictures of matching mods
--
-- Where covers go is Saber's (Set_Box, covers.odin): each game instance has its own collection folder
-- (`covers` field of Library_Games / Drive_Games: <game>\_Saber\covers, or <rom dir>\covers\<rom name>),
-- the one in use is the game's cover, and Install to Device lets you pick which one the copy takes.

local SETTINGS = SAVE_DIR .. "/settings.txt"
local LIBRETRO_CACHE = SAVE_DIR .. "/libretro"
local LIBRETRO_DAYS = 14 -- re-fetch a system's file list after this long
local IMAGE_EXTS = { png = true, jpg = true, jpeg = true, bmp = true }

-- ---------------------------------------------------------------------------
-- helpers

local function read_file(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local s = f:read("a")
	f:close()
	return s
end

local function write_file(path, data)
	local f = io.open(path, "wb")
	if not f then return false end
	f:write(data)
	f:close()
	return true
end

local function url_encode(s)
	return (s:gsub("[^%w%-%._~]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

local function ext_of(path)
	return ((path:gsub("[?#].*$", "")):match("%.(%w+)$") or ""):lower()
end

local function stem_of(name) return name:match("^(.*)%.[%w]+$") or name end

local function norm_path(p) return (p or ""):gsub("/", "\\"):lower() end

local function join(dir, name)
	if dir:sub(-1) == "\\" or dir:sub(-1) == "/" then return dir .. name end
	return dir .. "\\" .. name
end

-- "Super Mario World (USA) [Hack]" -> "Super Mario World"
local function clean_title(s)
	s = (s or ""):gsub("%b()", ""):gsub("%b[]", ""):gsub("_", " "):gsub("%s+", " ")
	return s:match("^%s*(.-)%s*$")
end

-- a file name for a saved cover, kept short and Windows-safe
local function safe_name(s)
	s = s:gsub('[<>:"/\\|%?%*%c]', " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
	if #s > 70 then s = s:sub(1, 70):gsub("%s+%S*$", "") end
	return s ~= "" and s or "Cover"
end

local function words_of(q)
	local out = {}
	for w in q:lower():gmatch("[%w']+") do
		w = w:gsub("'", "")
		if w ~= "" then out[#out + 1] = w end
	end
	return out
end

local flash = nil
local function say(text, color, secs)
	flash = { text = text, color = color or "#b8c4e0", t = secs or 4 }
end

-- ---------------------------------------------------------------------------
-- sources: each has search(game, query, add, done); add({title, url, sub}) per result.

-- Saber platform -> libretro-thumbnails repo
local LIBRETRO = {
	ps1 = "Sony_-_PlayStation", ps2 = "Sony_-_PlayStation_2", psp = "Sony_-_PlayStation_Portable",
	ps3 = "Sony_-_PlayStation_3", dc = "Sega_-_Dreamcast", gb = "Nintendo_-_Game_Boy",
	gbc = "Nintendo_-_Game_Boy_Color", gba = "Nintendo_-_Game_Boy_Advance",
	nes = "Nintendo_-_Nintendo_Entertainment_System", snes = "Nintendo_-_Super_Nintendo_Entertainment_System",
	n64 = "Nintendo_-_Nintendo_64", md = "Sega_-_Mega_Drive_-_Genesis", sms = "Sega_-_Master_System_-_Mark_III",
	gg = "Sega_-_Game_Gear", nds = "Nintendo_-_Nintendo_DS", pce = "NEC_-_PC_Engine_-_TurboGrafx_16",
	a2600 = "Atari_-_2600", gc = "Nintendo_-_GameCube", wii = "Nintendo_-_Wii", ["3ds"] = "Nintendo_-_Nintendo_3DS",
	xbox = "Microsoft_-_Xbox",
}

local libretro_names = {}   -- repo -> { "Name (USA)", ... }
local libretro_waiting = {} -- repo -> { callbacks waiting for the list }

-- calls back with the repo's box art names (nil, err when it couldn't be fetched)
local function libretro_list(repo, cb)
	if libretro_names[repo] then return cb(libretro_names[repo]) end
	local path = LIBRETRO_CACHE .. "/" .. repo .. ".txt"
	local cached = read_file(path)
	local stamp = cached and tonumber(cached:match("^#(%d+)\n"))
	local function parse(text)
		local list = {}
		for line in text:gmatch("[^\n]+") do
			if line:sub(1, 1) ~= "#" then list[#list + 1] = line end
		end
		libretro_names[repo] = list
		return list
	end
	if cached and stamp and os.time() - stamp < LIBRETRO_DAYS * 86400 then return cb(parse(cached)) end
	if libretro_waiting[repo] then table.insert(libretro_waiting[repo], cb) return end
	libretro_waiting[repo] = { cb }
	local url = "https://api.github.com/repos/libretro-thumbnails/" .. repo .. "/git/trees/master?recursive=1"
	Http_Get(url, function(ok, body)
		local list, err = nil, nil
		if ok then
			local names = { "#" .. os.time() }
			for name in body:gmatch('"path"%s*:%s*"Named_Boxarts/([^"]+)%.png"') do names[#names + 1] = name end
			if #names > 1 then
				Make_Dir(LIBRETRO_CACHE)
				local text = table.concat(names, "\n")
				write_file(path, text)
				list = parse(text)
			else
				err = "no box art list"
			end
		else
			err = tostring(body)
		end
		if not list and cached then list = parse(cached) end -- an old list beats none
		local waiting = libretro_waiting[repo]
		libretro_waiting[repo] = nil
		for _, f in ipairs(waiting) do f(list, err) end
	end, { ["User-Agent"] = "SaberLauncher-CoverBrowser", Accept = "application/vnd.github+json" })
end

local GAMETDB_REGION = {
	E = "US", J = "JA", K = "KO", W = "ZH", D = "DE", F = "FR", S = "ES", I = "IT",
	H = "NL", U = "AU", R = "RU", P = "EN", X = "EN", Y = "EN", Z = "EN", L = "EN", M = "EN",
}

local SOURCES = {
	{
		id = "libretro", name = "libretro thumbnails",
		about = "Box scans by game name, from libretro's thumbnail collection (retail games, some hacks)",
		works = function(g) return LIBRETRO[g.platform] ~= nil end,
		search = function(g, q, add, done)
			local repo = LIBRETRO[g.platform]
			libretro_list(repo, function(list, err)
				if not list then return done(err) end
				local words = words_of(q)
				if #words == 0 then return done() end
				local n = 0
				for _, name in ipairs(list) do
					local low = name:lower()
					local hit = true
					for _, w in ipairs(words) do
						if not low:find(w, 1, true) then hit = false break end
					end
					if hit then
						add({
							title = name,
							url = "https://raw.githubusercontent.com/libretro-thumbnails/" .. repo .. "/master/Named_Boxarts/" .. url_encode(name) .. ".png",
						})
						n = n + 1
						if n >= 60 then break end
					end
				end
				done()
			end)
		end,
	},
	{
		id = "gametdb", name = "GameTDB",
		about = "Wii / GameCube covers by game ID (the game's own, or type a 6-character ID)",
		works = function(g) return g.platform == "wii" or g.platform == "gc" end,
		search = function(g, q, add, done)
			local ids = {}
			local typed = q:match("^%s*(%w%w%w%w%w%w)%s*$")
			if typed then ids[#ids + 1] = typed:upper() end
			local own = (g.serial or ""):upper()
			if #own == 6 and own:match("^[%u%d]+$") and own ~= ids[1] then ids[#ids + 1] = own end
			for _, id in ipairs(ids) do
				local seen = {}
				for _, r in ipairs({ GAMETDB_REGION[id:sub(4, 4)] or "EN", "EN", "US", "JA" }) do
					if not seen[r] then
						seen[r] = true
						add({ title = id .. "  ·  " .. r, url = "https://art.gametdb.com/wii/cover/" .. r .. "/" .. id .. ".png", sub = "GameTDB  ·  flat" })
						add({ title = id .. "  ·  " .. r, url = "https://art.gametdb.com/wii/cover3D/" .. r .. "/" .. id .. ".png", sub = "GameTDB  ·  3D" })
					end
				end
			end
			done()
		end,
	},
	{
		id = "wikipedia", name = "Wikipedia",
		about = "The lead picture of matching Wikipedia articles (usually the game's box art)",
		works = function() return true end,
		search = function(g, q, add, done)
			local api = "https://en.wikipedia.org/w/api.php?format=json&action=query"
			local ua = { ["User-Agent"] = "SaberLauncher-CoverBrowser/1.0 (game launcher cover search)" }
			Http_Get(api .. "&generator=search&gsrlimit=12&prop=pageprops&ppprop=page_image&gsrsearch=" .. url_encode(q .. " video game"), function(ok, body)
				local data = ok and Json_Decode(body)
				local pages = data and data.query and data.query.pages
				if not pages then return done(ok and nil or tostring(body)) end
				local list = {}
				for _, p in pairs(pages) do
					if p.pageprops and p.pageprops.page_image then list[#list + 1] = p end
				end
				table.sort(list, function(a, b) return (a.index or 99) < (b.index or 99) end)
				if #list == 0 then return done() end
				local files, title_of = {}, {}
				for _, p in ipairs(list) do
					local f = "File:" .. p.pageprops.page_image
					files[#files + 1] = f
					title_of[f:gsub("_", " ")] = p.title
				end
				Http_Get(api .. "&prop=imageinfo&iiprop=url&iiurlwidth=600&titles=" .. url_encode(table.concat(files, "|")), function(ok2, body2)
					local d2 = ok2 and Json_Decode(body2)
					local by_file = {}
					for _, p in pairs(d2 and d2.query and d2.query.pages or {}) do
						local ii = p.imageinfo and p.imageinfo[1]
						if ii and (ii.thumburl or ii.url) then by_file[p.title] = ii.thumburl or ii.url end
					end
					for _, f in ipairs(files) do
						local key = f:gsub("_", " ")
						local url = by_file[key]
						if url then add({ title = title_of[key] or key, url = url }) end
					end
					done(ok2 and nil or tostring(body2))
				end, ua)
			end, ua)
		end,
	},
	{
		id = "steam", name = "Steam",
		about = "Steam store library art (PC games, fan games, remasters)",
		works = function() return true end,
		search = function(g, q, add, done)
			Http_Get("https://store.steampowered.com/api/storesearch/?l=english&cc=US&term=" .. url_encode(q), function(ok, body)
				local data = ok and Json_Decode(body)
				if not data then return done(ok and nil or tostring(body)) end
				for _, it in ipairs(data.items or {}) do
					if it.type == "app" and it.id then
						add({
							title = it.name or tostring(it.id),
							url = "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/" .. string.format("%d", math.floor(tonumber(it.id))) .. "/library_600x900_2x.jpg",
						})
					end
				end
				done()
			end)
		end,
	},
	{
		id = "gamebanana", name = "GameBanana",
		about = "Pictures of matching mods on GameBanana (mods, romhacks, custom tracks...)",
		works = function() return true end,
		search = function(g, q, add, done)
			local url = "https://gamebanana.com/apiv11/Util/Search/Results?_sModelName=Mod&_nPage=1&_nPerpage=30&_sSearchString=" .. url_encode(q)
			Http_Get(url, function(ok, body)
				local data = ok and Json_Decode(body)
				if not data then return done(ok and nil or tostring(body)) end
				for _, r in ipairs(data._aRecords or {}) do
					local game = type(r._aGame) == "table" and r._aGame._sName or nil
					for i, im in ipairs(type(r._aPreviewMedia) == "table" and r._aPreviewMedia._aImages or {}) do
						if i > 3 then break end
						if type(im) == "table" and im._sBaseUrl and im._sFile and IMAGE_EXTS[ext_of(im._sFile)] then
							add({
								title = r._sName or "Mod",
								url = im._sBaseUrl .. "/" .. (im._sFile530 and IMAGE_EXTS[ext_of(im._sFile530)] and im._sFile530 or im._sFile),
								full = im._sBaseUrl .. "/" .. im._sFile,
								sub = "GameBanana" .. (game and ("  ·  " .. game) or ""),
							})
						end
					end
				end
				done()
			end)
		end,
	},
}

local enabled = {} -- source id -> bool

local function load_settings()
	for _, s in ipairs(SOURCES) do enabled[s.id] = true end
	local text = read_file(SETTINGS)
	if not text then return end
	for id, v in text:gmatch("([%w_]+)=(%w+)") do
		if enabled[id] ~= nil then enabled[id] = v == "1" end
	end
end

local function save_settings()
	local lines = {}
	for _, s in ipairs(SOURCES) do lines[#lines + 1] = s.id .. "=" .. (enabled[s.id] and "1" or "0") end
	write_file(SETTINGS, table.concat(lines, "\n") .. "\n")
end

-- ---------------------------------------------------------------------------
-- games

local games = {}      -- { g = <Library_Games / Drive_Games table>, where = "Library" | "Drive F:" }
local shown = {}      -- games matching the filter
local filter = ""
local cur = nil       -- selected entry
local cur_root = nil

local PLATFORM_NAMES = {
	pc = "PC", ps1 = "PlayStation", ps2 = "PlayStation 2", ps3 = "PlayStation 3", psp = "PSP", dc = "Dreamcast",
	gb = "Game Boy", gbc = "Game Boy Color", gba = "Game Boy Advance", nes = "NES", snes = "SNES", n64 = "Nintendo 64",
	md = "Mega Drive", sms = "Master System", gg = "Game Gear", nds = "Nintendo DS", pce = "PC Engine",
	a2600 = "Atari 2600", gc = "GameCube", wii = "Wii", ["3ds"] = "Nintendo 3DS", switch = "Switch", xbox = "Xbox",
}

local function apply_filter()
	shown = {}
	local words = words_of(filter)
	for _, e in ipairs(games) do
		local low = (e.g.title or ""):lower()
		local hit = true
		for _, w in ipairs(words) do
			if not low:find(w, 1, true) then hit = false break end
		end
		if hit then shown[#shown + 1] = e end
	end
end

local function load_games()
	games = {}
	local function take(list, where_of)
		for _, g in ipairs(list or {}) do
			if g.covers and g.covers ~= "" and (g.disc or 0) <= 1 then
				games[#games + 1] = { g = g, where = where_of(g) }
			end
		end
	end
	take(Library_Games and Library_Games(), function() return "Library" end)
	take(Drive_Games and Drive_Games(), function(g)
		return "Drive " .. ((g.letter ~= "" and g.letter .. ":") or g.label or "")
	end)
	table.sort(games, function(a, b) return (a.g.title or ""):lower() < (b.g.title or ""):lower() end)
	cur = nil
	for _, e in ipairs(games) do
		if cur_root and e.g.root == cur_root then cur = e end
	end
	apply_filter()
end

-- ---------------------------------------------------------------------------
-- saved covers of the selected game

local saved = {} -- { path, title, own = bool }
local saved_current = nil -- path of the one in use

local function active_marker(g) return join(g.covers, ".active") end

local function load_saved()
	saved, saved_current = {}, nil
	if not cur then return end
	local g = cur.g
	local box = g.box or ""
	if g.saber and g.saber ~= "" then
		local own = join(g.saber, "box.png")
		if Exists(own) then saved[#saved + 1] = { path = own, title = "The game's own cover", own = true } end
		saved_current = box
	else
		local active = read_file(active_marker(g))
		if active and active ~= "" then
			saved_current = join(g.covers, active)
		elseif box ~= "" then
			saved[#saved + 1] = { path = box, title = "Picture beside the ROM", own = true }
			saved_current = box
		end
	end
	local names = Exists(g.covers) and List_Dir(g.covers) or {}
	table.sort(names, function(a, b) return a:lower() < b:lower() end)
	for _, name in ipairs(names) do
		if IMAGE_EXTS[ext_of(name)] then
			saved[#saved + 1] = { path = join(g.covers, name), title = stem_of(name) }
		end
	end
end

local function is_current(item)
	return saved_current ~= nil and norm_path(item.path) == norm_path(saved_current)
end

local function refresh_after_change()
	load_games()
	load_saved()
end

local function use_cover(item)
	local ok, err = Set_Box(cur.g.root, (not item.own) and item.path or nil)
	if ok then
		say("Now using: " .. item.title, "#8fe3a0")
	else
		say(err or "Couldn't change the cover", "#ff8080")
	end
	refresh_after_change()
end

local function delete_cover(item)
	if item.own then return end
	if is_current(item) then Set_Box(cur.g.root, nil) end
	if os.remove(item.path) then
		say("Deleted " .. item.title)
	else
		say("Couldn't delete " .. item.title, "#ff8080")
	end
	refresh_after_change()
end

-- ---------------------------------------------------------------------------
-- search

local query = ""
local results = {}   -- source id -> { result, ... }
local running = {}   -- source id -> true while searching
local errors = {}    -- source id -> text
local search_gen = 0
local flat = {}      -- results of every enabled source, in source order (rebuilt when they change)
local downloading = {} -- url -> true

local function rebuild_flat()
	flat = {}
	for _, s in ipairs(SOURCES) do
		for _, r in ipairs(results[s.id] or {}) do flat[#flat + 1] = r end
	end
end

local function run_search()
	search_gen = search_gen + 1
	local gen = search_gen
	results, running, errors, flat = {}, {}, {}, {}
	if not cur then return end
	if not Online() then
		say("Turn on Online Mode (Settings) to search for covers.", "#ffcc66", 6)
		return
	end
	local q = query:match("^%s*(.-)%s*$")
	for _, s in ipairs(SOURCES) do
		if enabled[s.id] and s.works(cur.g) and (q ~= "" or s.id == "gametdb") then
			running[s.id] = true
			results[s.id] = {}
			local seen = {}
			s.search(cur.g, q, function(r)
				if gen ~= search_gen or seen[r.url] then return end
				seen[r.url] = true
				r.source = s
				r.sub = r.sub or s.name
				table.insert(results[s.id], r)
				rebuild_flat()
			end, function(err)
				if gen ~= search_gen then return end
				running[s.id] = nil
				if err then errors[s.id] = err end
			end)
		end
	end
end

local function select_game(e, search)
	cur = e
	cur_root = e and e.g.root or nil
	query = e and clean_title(e.g.title) or ""
	results, running, errors, flat = {}, {}, {}, {}
	load_saved()
	if search then run_search() end
end

local function save_result(r, use_after)
	if not cur then return end
	if not Online() then return say("Turn on Online Mode (Settings) to download covers.", "#ffcc66") end
	local url = r.full or r.url
	if downloading[url] then return end
	local ext = ext_of(url)
	if not IMAGE_EXTS[ext] then ext = "jpg" end
	local base = safe_name(r.title .. " (" .. r.source.name .. ")")
	local path = join(cur.g.covers, base .. "." .. ext)
	local n = 2
	while Exists(path) do
		path = join(cur.g.covers, base .. " " .. n .. "." .. ext)
		n = n + 1
	end
	local root = cur.g.root
	downloading[url] = true
	say("Downloading " .. r.title .. "...")
	Http_Download(url, path, function(ok, err)
		downloading[url] = nil
		if not ok then return say("Download failed: " .. tostring(err), "#ff8080") end
		local game = cur and cur.g.root == root
		if use_after then
			local done, why = Set_Box(root, path)
			say(done and ("Saved and now using: " .. r.title) or (why or "Saved, but couldn't use it"), done and "#8fe3a0" or "#ff8080")
		else
			say("Saved: " .. r.title, "#8fe3a0")
		end
		if game then refresh_after_change() else load_games() end
	end, { ["User-Agent"] = "SaberLauncher-CoverBrowser/1.0" })
end

-- ---------------------------------------------------------------------------
-- drawing

local tab = 1 -- 1 = Search, 2 = Saved
local picked_result = nil
local picked_saved = nil
local focus_req = nil
local sources_open = false

local function header_card(r)
	Gui_Panel(r)
	local c = Gui_Inset(r, 14)
	local art, info = Gui_Cut(c, "left", math.floor(c.h * 0.72), 16)
	-- a ROM's side cover keeps its file name when switched, so show the collection file it copies
	local shown_box = saved_current or cur.g.box or ""
	if not (shown_box ~= "" and Gui_Image(art, shown_box, { fit = "contain", radius = 6 })) then
		Draw_Rect(art.x, art.y, art.w, art.h, { 255, 255, 255, 14 }, 6)
		Draw_Text_Fit("No cover", art.x + 8, art.y + art.h / 2 - 8, art.w - 16, 14, "#9aa8c8")
	end
	local col = Gui_Column(info, 4)
	Gui_Label(col:next(30), cur.g.title or "", { size = 24, color = "#ffffff" })
	local plat = PLATFORM_NAMES[cur.g.platform] or (cur.g.platform ~= "" and cur.g.platform) or "PC"
	Gui_Label(col:next(20), plat .. "  ·  " .. cur.where .. "  ·  " .. #saved .. " saved", { size = 15, color = "#9aa8c8" })
	Gui_Label(col:next(36), "Covers saved here belong to this copy of the game. Install to Device lets you pick which one the copy takes.",
		{ size = 13, color = "#7f8aa8", wrap = true })
end

local function draw_search(r)
	local bar, rest = Gui_Cut(r, "top", 52, 10)
	local btn_r, input_r = Gui_Cut(bar, "right", 210, 10)
	local go_r
	go_r, input_r = Gui_Cut(input_r, "right", 120, 10)
	local nq, _, submitted = Gui_TextInput("query", input_r, query, "Game, mod or romhack name")
	query = nq
	if submitted or Gui_Button("go", go_r, "Search") then run_search() end
	local on = 0
	for _, s in ipairs(SOURCES) do if enabled[s.id] then on = on + 1 end end
	if Gui_Button("sources_btn", btn_r, "Sources", { sub = on .. " of " .. #SOURCES .. " on" }) then Gui_Open("sources") end

	local line
	line, rest = Gui_Cut(rest, "top", 22, 8)
	local busy, errs = {}, {}
	for _, s in ipairs(SOURCES) do
		if running[s.id] then busy[#busy + 1] = s.name end
		if errors[s.id] then errs[#errs + 1] = s.name .. ": " .. errors[s.id] end
	end
	local status
	if #busy > 0 then
		status = "Searching " .. table.concat(busy, ", ") .. "...  ·  " .. #flat .. " found"
	else
		status = #flat .. " found" .. (#errs > 0 and ("  ·  " .. table.concat(errs, "  ·  ")) or "")
	end
	Draw_Text_Fit(status, line.x, line.y, line.w, 15, #errs > 0 and "#ffcc66" or "#9aa8c8")

	if #flat == 0 then
		Gui_Panel(rest)
		local msg = #busy > 0 and "Searching..." or "No covers found. Try another name, or turn on more Sources."
		Gui_Label(Gui_Center(rest, math.min(rest.w - 40, 560), 60), msg, { size = 18, color = "#9aa8c8", align = "center", wrap = true })
		return
	end
	local cols = math.max(3, math.floor(rest.w / 170))
	local picked = Gui_Grid("results", rest, #flat, { cols = cols, aspect = 1.4, gap = 14 }, function(i)
		local res = flat[i]
		return {
			title = res.title,
			sub = res.sub,
			image = res.url,
			fit = "contain",
			badge = downloading[res.full or res.url] and "Saving..." or nil,
		}
	end)
	if picked and flat[picked] then
		picked_result = flat[picked]
		Gui_Open("result_menu")
	end
end

local function draw_saved(r)
	if #saved == 0 then
		Gui_Panel(r)
		Gui_Label(Gui_Center(r, math.min(r.w - 40, 560), 60), "No covers saved for this game yet. Find some on the Search tab.",
			{ size = 18, color = "#9aa8c8", align = "center", wrap = true })
		return
	end
	local cols = math.max(3, math.floor(r.w / 170))
	local picked = Gui_Grid("saved", r, #saved, { cols = cols, aspect = 1.4, gap = 14 }, function(i)
		local it = saved[i]
		return { title = it.title, sub = it.own and "Own" or "Saved", image = it.path, fit = "contain", badge = is_current(it) and "In use" or nil }
	end)
	if picked and saved[picked] then
		picked_saved = saved[picked]
		Gui_Open("saved_menu")
	end
end

local function draw_popups()
	if picked_result then
		local m = Gui_Menu("result_menu", { "Save and Use", "Save", "Cancel" }, { title = picked_result.title, width = 520 })
		if m == 1 then save_result(picked_result, true) elseif m == 2 then save_result(picked_result, false) end
		if m or not Gui_Is_Open("result_menu") then picked_result = nil end
	end
	if picked_saved then
		local items = { is_current(picked_saved) and "In use" or "Use This Cover" }
		if not picked_saved.own then items[#items + 1] = "Delete" end
		items[#items + 1] = "Cancel"
		local m = Gui_Menu("saved_menu", items, { title = picked_saved.title, width = 520 })
		if m == 1 and not is_current(picked_saved) then use_cover(picked_saved)
		elseif m and items[m] == "Delete" then delete_cover(picked_saved) end
		if m or not Gui_Is_Open("saved_menu") then picked_saved = nil end
	end

	local open, c = Gui_Popup("sources", Gui_Center(Gui_Screen(), 760, 120 + #SOURCES * 74), { title = "Sources" })
	if open then
		local col = Gui_Column(c, 10)
		for _, s in ipairs(SOURCES) do
			local row = col:next(64)
			local tr, ar = Gui_Cut(row, "top", 40, 2)
			local v, changed = Gui_Toggle("src_" .. s.id, tr, s.name, enabled[s.id])
			if changed then
				enabled[s.id] = v
				save_settings()
			end
			Draw_Text_Fit(s.about, ar.x + 8, ar.y, ar.w - 16, 13, "#7f8aa8")
		end
		Gui_Popup_End()
		sources_open = true
	elseif sources_open then -- just closed: search again with the new choice
		sources_open = false
		run_search()
	end
end

return {
	on_start = function()
		load_settings()
		load_games()
		if #games > 0 then select_game(games[1], false) end
		focus_req = "games"
	end,

	frame = function(dt, w, h)
		Draw_Gradient(0, 0, w, h, "#141b30", "#26173a")
		local screen = Gui_Inset(Gui_Screen(), math.floor(w * 0.035), 24, math.floor(w * 0.035), 64)
		local head, body = Gui_Cut(screen, "top", 50, 14)
		local title_r, msg_r = Gui_Cut(head, "left", 320, 20)
		Gui_Label(title_r, "COVER BROWSER", { size = 32, color = "#ffffff", valign = "center" })
		if flash then
			flash.t = flash.t - dt
			Draw_Text_Fit(flash.text, msg_r.x, msg_r.y + 16, msg_r.w, 17, flash.color)
			if flash.t <= 0 then flash = nil end
		end

		if not Set_Box or not Drive_Games then
			Gui_Label(Gui_Center(body, 700, 80), "This channel needs a newer Saber (Set_Box / Drive_Games).", { size = 20, color = "#ffcc66", align = "center", wrap = true })
			if Gui_Back() then Channel_Close() end
			return
		end

		local left, right = Gui_Cut(body, "left", math.floor(body.w * 0.28), 20)
		Gui_Panel(left)
		local lc = Gui_Inset(left, 12)
		local fr
		fr, lc = Gui_Cut(lc, "top", 48, 10)
		local nf, fchanged = Gui_TextInput("filter", fr, filter, "Filter games")
		if fchanged then filter = nf; apply_filter() end
		if #shown == 0 then
			Gui_Label(Gui_Inset(lc, 8), #games == 0 and "No games whose cover can be changed (library games, and drive games that aren't discs)." or "No games match.",
				{ size = 15, color = "#9aa8c8", wrap = true })
		else
			local picked = Gui_List("games", lc, #shown, 56, function(i)
				local e = shown[i]
				return { text = e.g.title, sub = (PLATFORM_NAMES[e.g.platform] or "PC") .. "  ·  " .. e.where, checked = e == cur }
			end)
			if picked and shown[picked] then
				select_game(shown[picked], true)
				tab = 1
				Gui_Focus("query")
			end
		end
		if focus_req then Gui_Focus(focus_req); focus_req = nil end

		if not cur then
			Gui_Panel(right)
			Gui_Label(Gui_Center(right, 520, 60), "Pick a game on the left.", { size = 20, color = "#9aa8c8", align = "center" })
		else
			local card, rest = Gui_Cut(right, "top", 150, 14)
			header_card(card)
			local tabs_r
			tabs_r, rest = Gui_Cut(rest, "top", 44, 12)
			local nt, tchanged = Gui_Tabs("tabs", tabs_r, { "Search", "Saved (" .. #saved .. ")" }, tab)
			if tchanged then tab = nt end
			if tab == 1 then draw_search(rest) else draw_saved(rest) end
		end

		draw_popups()

		if Gui_Back() then Channel_Close() end
		Gui_Hints({ { "A", "Select" }, { "LB/RB", "Search / Saved" }, { "B", "Close" } })
	end,

	on_close = function() end,
}
