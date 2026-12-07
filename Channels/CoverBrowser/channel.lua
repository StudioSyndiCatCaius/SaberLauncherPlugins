-- Cover Browser: search several sites for a game's box art (mods and romhacks too), save the ones you
-- like into the game's own cover collection, and switch between them.
--
-- Sources (all public, no login, nothing bundled: every picture is fetched from its site on demand):
--   LaunchBox            the LaunchBox Games Database's free Metadata.zip (gamesdb.launchbox-app.com, ~111 MB,
--                        downloaded once from Sources, indexed per platform by launchbox.lua): box fronts,
--                        reconstructed / 3D / fan-made boxes, by name and alternate names, incl. many mods
--   libretro thumbnails  github.com/libretro-thumbnails/<system>  Named_Boxarts, searched by name
--                        (the system's file list is fetched once from GitHub's API and cached)
--   GameTDB              art.gametdb.com, by the game's 6-character Wii / GameCube ID (or one typed)
--   Wikipedia            en.wikipedia.org API: the lead picture of matching articles (usually the box art)
--   Steam                store.steampowered.com search: the store's portrait library art
--   GameBanana           gamebanana.com API v11 mod search: pictures of matching mods
--
-- Only results whose name holds every word of the search (ignoring "the", "of", tags like "(USA)") are
-- shown, best matches first, so other games don't flood the list.
--
-- Where covers go is Saber's (Set_Box, covers.odin): each game instance has its own collection folder
-- (`covers` field of Library_Games / Drive_Games: <game>\_Saber\covers, or <rom dir>\covers\<rom name>),
-- the one in use is the game's cover, and Install to Device lets you pick which one the copy takes.

local SETTINGS = SAVE_DIR .. "/sources.txt"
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

-- words that decide whether a title is the game searched for
local STOP = { the = true, a = true, an = true, of = true, ["and"] = true }
local ROMAN = { ii = "2", iii = "3", iv = "4", v = "5", vi = "6", vii = "7", viii = "8", ix = "9" }
local function key_words(s)
	s = clean_title(s):lower():gsub("&", " and "):gsub("'", "")
	local out = {}
	for w in s:gmatch("%w+") do
		w = ROMAN[w] or w
		if not STOP[w] then out[#out + 1] = w end
	end
	return out
end

-- How well `title` fits the search words `qw`: nil = a search word is missing from it; 2 = the same
-- words; else just under 1, less for every extra word ("Mario Kart Wii Deluxe" < "Mario Kart Wii").
local function relevance(qw, title)
	if #qw == 0 or not title then return nil end
	local tw = key_words(title)
	local set = {}
	for _, w in ipairs(tw) do set[w] = true end
	for _, w in ipairs(qw) do
		if not set[w] then return nil end
	end
	local extra = #tw - #qw
	if extra <= 0 then return 2 end
	return 1 - math.min(extra, 10) * 0.05
end

local flash = nil
local function say(text, color, secs)
	flash = { text = text, color = color or "#b8c4e0", t = secs or 4 }
end

-- ---------------------------------------------------------------------------
-- sources: each has search(game, query, add, done); add({title, url, sub}) per result.

-- LaunchBox: its database is downloaded once (Sources), unpacked by Windows' tar and indexed a slice
-- per frame (launchbox.lua). lb.state: "missing" | "downloading" | "extracting" | "indexing" | "ready".
local LB = dofile(CHANNEL_DIR .. "/launchbox.lua")
local LB_DIR = SAVE_DIR .. "\\launchbox"
local LB_ZIP = LB_DIR .. "\\Metadata.zip"
local LB_XML = LB_DIR .. "\\Metadata.xml"
local LB_PLATS = {}
for _, p in pairs(LB.PLATFORMS) do LB_PLATS[p] = true end
local lb = { state = "missing", frac = 0 }
local lb_on_ready = nil -- set below: search again once the index is there

local function lb_check()
	local t = read_file(LB_DIR .. "\\built.txt")
	local when, n = (t or ""):match("^(%d+)\n(%d+)")
	if when then
		lb.state, lb.built, lb.count = "ready", tonumber(when), tonumber(n)
	else
		lb.state = "missing"
	end
end

local function lb_fail(err)
	lb.err = tostring(err)
	lb.builder, lb.run = nil, nil
	os.remove(LB_XML)
	lb_check()
	say("LaunchBox database: " .. lb.err, "#ff8080", 8)
end

local function lb_start()
	if lb.state == "downloading" or lb.state == "extracting" or lb.state == "indexing" then return end
	if not Online() then return say("Turn on Online Mode (Settings) to download the LaunchBox database.", "#ffcc66") end
	Make_Dir(LB_DIR)
	os.remove(LB_ZIP)
	os.remove(LB_XML)
	local ok, err = Download(LB.ZIP_URL, LB_ZIP)
	if not ok then return lb_fail(err) end
	lb.state, lb.err, lb.frac = "downloading", nil, 0
end

local function lb_cancel()
	if lb.state == "downloading" then Download_Cancel(LB_ZIP) end
	if lb.builder then lb.builder:cancel() end
	lb.builder = nil
	os.remove(LB_XML)
	lb_check()
end

-- one step of the download -> unpack -> index chain; called every frame
local function lb_pump()
	if lb.state == "downloading" then
		local st = Download_Status(LB_ZIP)
		if not st then return lb_fail("the download stopped") end
		if st.state == "failed" then return lb_fail(st.error or "download failed") end
		if st.state == "done" then
			local tar = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\tar.exe"
			local id, err = Run(tar, '-xf "' .. LB_ZIP .. '" -C "' .. LB_DIR .. '" Metadata.xml', LB_DIR)
			if not id then return lb_fail("couldn't unpack: " .. tostring(err)) end
			lb.run, lb.state, lb.frac = id, "extracting", -1
			return
		end
		lb.frac = (st.total or 0) > 0 and st.got / st.total or -1
	elseif lb.state == "extracting" then
		local r = Run_Status(lb.run)
		if r == "running" then return end
		lb.run = nil
		if r ~= 0 or not Exists(LB_XML) then return lb_fail("couldn't unpack the database (tar " .. tostring(r) .. ")") end
		os.remove(LB_ZIP)
		local b, err = LB.builder(LB_XML, LB_DIR)
		if not b then return lb_fail(err) end
		lb.builder, lb.state, lb.frac = b, "indexing", 0
	elseif lb.state == "indexing" then
		local done, frac, err = lb.builder:step(0.02)
		lb.frac = frac
		if done then
			lb.builder = nil
			os.remove(LB_XML)
			if err then return lb_fail(err) end
			LB.forget()
			lb_check()
			say("LaunchBox database ready: " .. (lb.count or 0) .. " games with box art", "#8fe3a0", 6)
			if lb_on_ready then lb_on_ready() end
		end
	end
end

local function lb_status_text()
	if lb.state == "downloading" then
		return lb.frac >= 0 and string.format("Downloading the LaunchBox database... %d%%", math.floor(lb.frac * 100)) or "Downloading the LaunchBox database..."
	elseif lb.state == "extracting" then return "Unpacking the LaunchBox database..."
	elseif lb.state == "indexing" then return string.format("Indexing the LaunchBox database... %d%%", math.floor(lb.frac * 100))
	elseif lb.state == "ready" then return "Database from " .. os.date("%Y-%m-%d", lb.built or 0) .. "  ·  " .. (lb.count or 0) .. " games with box art"
	end
	return "Not downloaded yet: 111 MB, once (no account)"
end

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
		id = "launchbox", name = "LaunchBox",
		about = "Box fronts from the LaunchBox Games Database: retail games, many mods, fan-made and 3D boxes",
		works = function(g) return LB_PLATS[g.platform] == true end,
		search = function(g, q, add, done)
			if lb.state ~= "ready" then
				return done(lb.state == "missing" and "get its database in Sources" or "its database is still being prepared")
			end
			local list = LB.load(LB_DIR, g.platform)
			if not list then return done() end
			local qw = key_words(q)
			local hits = {}
			for _, e in ipairs(list) do
				local best = relevance(qw, e.name)
				if e.alts ~= "" then
					-- an alternate name counts a bit less: romhacks often list the game they're built on
					for alt in e.alts:gmatch("[^|]+") do
						local s = relevance(qw, alt)
						if s then s = s * 0.9 end
						if s and (not best or s > best) then best = s end
					end
				end
				if best then hits[#hits + 1] = { e = e, s = best } end
			end
			table.sort(hits, function(a, b)
				if a.s ~= b.s then return a.s > b.s end
				return a.e.name < b.e.name
			end)
			for i = 1, math.min(#hits, 24) do
				local e = hits[i].e
				for k, im in ipairs(LB.images(e.imgs, "North America")) do
					if k > 8 then break end
					add({
						title = e.name, url = im.url, score = hits[i].s,
						sub = "LaunchBox  ·  " .. (LB.TYPE_NAMES[im.type] or "box") .. (im.region ~= "" and ("  ·  " .. im.region) or ""),
					})
				end
			end
			done()
		end,
	},
	{
		id = "libretro", name = "libretro thumbnails",
		about = "Box scans by game name, from libretro's thumbnail collection (retail games, some hacks)",
		works = function(g) return LIBRETRO[g.platform] ~= nil end,
		search = function(g, q, add, done)
			local repo = LIBRETRO[g.platform]
			libretro_list(repo, function(list, err)
				if not list then return done(err) end
				local qw = key_words(q)
				local hits = {}
				for _, name in ipairs(list) do
					local s = relevance(qw, name)
					if s then hits[#hits + 1] = { name = name, s = s } end
				end
				table.sort(hits, function(a, b)
					if a.s ~= b.s then return a.s > b.s end
					return a.name < b.name
				end)
				for i = 1, math.min(#hits, 40) do
					add({
						title = hits[i].name, score = hits[i].s,
						url = "https://raw.githubusercontent.com/libretro-thumbnails/" .. repo .. "/master/Named_Boxarts/" .. url_encode(hits[i].name) .. ".png",
					})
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
			Http_Get(api .. "&generator=search&gsrlimit=12&prop=pageprops%7Cdescription&ppprop=page_image&gsrsearch=" .. url_encode(q .. " video game"), function(ok, body)
				local data = ok and Json_Decode(body)
				local pages = data and data.query and data.query.pages
				if not pages then return done(ok and nil or tostring(body)) end
				-- only video game articles named like the search (their lead picture is the box art)
				local qw = key_words(q)
				local list = {}
				for _, p in pairs(pages) do
					local desc = type(p.description) == "string" and p.description:lower() or ""
					if p.pageprops and p.pageprops.page_image and desc:find("game", 1, true) and relevance(qw, p.title) then
						p.score = relevance(qw, p.title)
						list[#list + 1] = p
					end
				end
				table.sort(list, function(a, b) return (a.index or 99) < (b.index or 99) end)
				if #list == 0 then return done() end
				local files, title_of, score_of = {}, {}, {}
				for _, p in ipairs(list) do
					local f = "File:" .. p.pageprops.page_image
					files[#files + 1] = f
					title_of[f:gsub("_", " ")] = p.title
					score_of[f:gsub("_", " ")] = p.score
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
						if url then add({ title = title_of[key] or key, url = url, score = score_of[key] }) end
					end
					done(ok2 and nil or tostring(body2))
				end, ua)
			end, ua)
		end,
	},
	{
		id = "steam", name = "Steam",
		about = "Steam store library art, for PC games (fan games, remasters...)",
		works = function(g) return g.platform == "pc" or (g.platform or "") == "" end,
		search = function(g, q, add, done)
			Http_Get("https://store.steampowered.com/api/storesearch/?l=english&cc=US&term=" .. url_encode(q), function(ok, body)
				local data = ok and Json_Decode(body)
				if not data then return done(ok and nil or tostring(body)) end
				local qw = key_words(q)
				for _, it in ipairs(data.items or {}) do
					local s = it.type == "app" and it.id and relevance(qw, it.name)
					if s then
						add({
							title = it.name, score = s,
							url = "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/" .. string.format("%d", math.floor(tonumber(it.id))) .. "/library_600x900_2x.jpg",
						})
					end
				end
				done()
			end)
		end,
	},
	{
		id = "gamebanana", name = "GameBanana", default = false,
		about = "Pictures of mods named like the search (mostly screenshots, not box art)",
		works = function() return true end,
		search = function(g, q, add, done)
			local url = "https://gamebanana.com/apiv11/Util/Search/Results?_sModelName=Mod&_nPage=1&_nPerpage=30&_sSearchString=" .. url_encode(q)
			Http_Get(url, function(ok, body)
				local data = ok and Json_Decode(body)
				if not data then return done(ok and nil or tostring(body)) end
				local qw = key_words(q)
				for _, r in ipairs(data._aRecords or {}) do
					local game = type(r._aGame) == "table" and r._aGame._sName or nil
					local s = type(r._sName) == "string" and relevance(qw, r._sName)
					if not s then goto next_mod end
					for i, im in ipairs(type(r._aPreviewMedia) == "table" and r._aPreviewMedia._aImages or {}) do
						if i > 3 then break end
						if type(im) == "table" and im._sBaseUrl and im._sFile and IMAGE_EXTS[ext_of(im._sFile)] then
							add({
								title = r._sName or "Mod",
								url = im._sBaseUrl .. "/" .. (im._sFile530 and IMAGE_EXTS[ext_of(im._sFile530)] and im._sFile530 or im._sFile),
								full = im._sBaseUrl .. "/" .. im._sFile,
								sub = "GameBanana" .. (game and ("  ·  " .. game) or ""), score = s,
							})
						end
					end
					::next_mod::
				end
				done()
			end)
		end,
	},
}

local enabled = {} -- source id -> bool

local function load_settings()
	for _, s in ipairs(SOURCES) do enabled[s.id] = s.default ~= false end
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

local PLATFORM_SHORT = {
	pc = "PC", ps1 = "PS1", ps2 = "PS2", ps3 = "PS3", psp = "PSP", dc = "DC", gb = "GB", gbc = "GBC", gba = "GBA",
	nes = "NES", snes = "SNES", n64 = "N64", md = "MD", sms = "SMS", gg = "GG", nds = "DS", pce = "PCE",
	a2600 = "2600", gc = "GC", wii = "Wii", ["3ds"] = "3DS", switch = "NSW", xbox = "XBOX",
}

local plat_filter = nil -- nil = every platform
local show_filter = 1
local SHOW = { "All games", "Missing a cover", "Using a saved cover", "With saved covers", "In the library", "On drives" }
local SHOW_TEST = {
	function() return true end,
	function(e) return not e.has_cover end,
	function(e) return e.uses_saved end,
	function(e) return e.saved_n > 0 end,
	function(e) return e.where == "Library" end,
	function(e) return e.where ~= "Library" end,
}

local function platform_of(e) return (e.g.platform ~= nil and e.g.platform ~= "") and e.g.platform or "pc" end

local function apply_filter()
	shown = {}
	local words = words_of(filter)
	for _, e in ipairs(games) do
		local low = (e.g.title or ""):lower()
		local hit = (not plat_filter or platform_of(e) == plat_filter) and SHOW_TEST[show_filter](e)
		for _, w in ipairs(words) do
			if not hit then break end
			if not low:find(w, 1, true) then hit = false end
		end
		if hit then shown[#shown + 1] = e end
	end
end

-- { {plat, count}, ... } of the games' platforms, by name
local function platform_counts()
	local n, list = {}, {}
	for _, e in ipairs(games) do
		local p = platform_of(e)
		if not n[p] then n[p] = 0 list[#list + 1] = p end
		n[p] = n[p] + 1
	end
	table.sort(list, function(a, b) return (PLATFORM_NAMES[a] or a) < (PLATFORM_NAMES[b] or b) end)
	local out = {}
	for _, p in ipairs(list) do out[#out + 1] = { plat = p, count = n[p] } end
	return out
end

-- saved covers, whether one is in use, and the picture to show for the game in the list
local function game_stats(e)
	local g = e.g
	local n = 0
	for _, name in ipairs(Exists(g.covers) and List_Dir(g.covers) or {}) do
		if IMAGE_EXTS[ext_of(name)] then n = n + 1 end
	end
	e.saved_n = n
	e.has_cover = (g.box or "") ~= ""
	e.thumb = g.box or ""
	if g.saber and g.saber ~= "" then
		e.uses_saved = e.has_cover and norm_path(g.box):sub(1, #g.covers) == norm_path(g.covers)
	else
		local active = read_file(join(g.covers, ".active"))
		e.uses_saved = active ~= nil and active ~= ""
		if e.uses_saved then e.thumb = join(g.covers, active) end -- the side cover keeps its name
	end
end

local function load_games()
	games = {}
	local function take(list, where_of)
		for _, g in ipairs(list or {}) do
			if g.covers and g.covers ~= "" and (g.disc or 0) <= 1 then
				local e = { g = g, where = where_of(g) }
				game_stats(e)
				games[#games + 1] = e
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
				r.score = r.score or 1
				local list = results[s.id]
				r.n = #list + 1
				list[#list + 1] = r
				table.sort(list, function(a, b)
					if a.score ~= b.score then return a.score > b.score end
					return a.n < b.n
				end)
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

-- ---------------------------------------------------------------------------
-- full-size previews: the focused result's picture is downloaded into PREVIEW_DIR (URL pictures
-- are only shown at 512 px), shown sharp in the preview pane / viewer, and reused when it's saved.

local PREVIEW_DIR = SAVE_DIR .. "/preview"
local previews = {} -- url -> { state = "loading" | "have" | "failed", path = }

local function hash(s)
	local h = 5381
	for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
	return string.format("%08x%04x", h, #s % 65536)
end

local function clear_previews()
	for _, name in ipairs(Exists(PREVIEW_DIR) and List_Dir(PREVIEW_DIR) or {}) do os.remove(PREVIEW_DIR .. "/" .. name) end
	previews = {}
end

-- starts fetching r's full picture once; returns the local path when it's there
local function preview_of(r)
	local url = r.full or r.url
	local p = previews[url]
	if p then return p.state == "have" and p.path or nil end
	if not Online() then return nil end
	local ext = ext_of(url)
	if not IMAGE_EXTS[ext] then ext = "jpg" end
	p = { state = "loading", path = PREVIEW_DIR .. "/" .. hash(url) .. "." .. ext }
	previews[url] = p
	Http_Download(url, p.path, function(ok) p.state = ok and "have" or "failed" end,
		{ ["User-Agent"] = "SaberLauncher-CoverBrowser/1.0" })
	return nil
end

-- the best picture to draw for a result: its full-size copy, else the URL (Saber fetches it, 512 px)
local function art_of(r)
	if r.path then return r.path end -- a saved cover
	return preview_of(r) or r.url
end

local function size_text(r)
	local path = r.path or (previews[r.full or r.url] or {}).path
	if not path or (not r.path and previews[r.full or r.url].state ~= "have") then return nil end
	local w, h = Image_Size(path)
	if not w then return nil end
	if w >= 2048 or h >= 2048 then return "2048+ px" end
	return string.format("%d × %d", w, h)
end

local function save_result(r, use_after)
	if not cur then return end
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
	local function finish()
		local game = cur and cur.g.root == root
		if use_after then
			local done, why = Set_Box(root, path)
			say(done and ("Saved and now using: " .. r.title) or (why or "Saved, but couldn't use it"), done and "#8fe3a0" or "#ff8080")
		else
			say("Saved: " .. r.title, "#8fe3a0")
		end
		if game then refresh_after_change() else load_games() end
	end
	-- already previewed full size: copy it, no second download
	local p = previews[url]
	if p and p.state == "have" then
		local data = read_file(p.path)
		Make_Dir(cur.g.covers)
		if data and write_file(path, data) then return finish() end
	end
	if not Online() then return say("Turn on Online Mode (Settings) to download covers.", "#ffcc66") end
	downloading[url] = true
	say("Downloading " .. r.title .. "...")
	Http_Download(url, path, function(ok, err)
		downloading[url] = nil
		if not ok then return say("Download failed: " .. tostring(err), "#ff8080") end
		finish()
	end, { ["User-Agent"] = "SaberLauncher-CoverBrowser/1.0" })
end

-- ---------------------------------------------------------------------------
-- drawing

local tab = 1 -- 1 = Search, 2 = Saved
local picked_result = nil
local picked_saved = nil
local focus_req = nil
local sources_open = false
local sel_result, sel_saved = 1, 1 -- focused tile of each grid
local dwell, dwell_url = 0, nil    -- how long the focused result has been focused (fetch after a moment)
local viewer = nil                 -- { list = "results" | "saved", i = }

local COL_MUTED = "#9aa8c8"
local COL_DIM = "#7f8aa8"

local function current_cover()
	return saved_current or (cur and cur.g.box) or ""
end

local function header_card(r)
	Gui_Panel(r)
	local c = Gui_Inset(r, 12)
	local art, info = Gui_Cut(c, "left", math.floor(c.h * 0.72), 16)
	-- a ROM's side cover keeps its file name when switched, so show the collection file it copies
	local shown_box = current_cover()
	if not (shown_box ~= "" and Gui_Image(art, shown_box, { fit = "contain", radius = 6 })) then
		Draw_Rect(art.x, art.y, art.w, art.h, { 255, 255, 255, 14 }, 6)
		Draw_Text_Fit("No cover", art.x + 6, art.y + art.h / 2 - 8, art.w - 12, 13, COL_MUTED)
	end
	local col = Gui_Column(info, 4)
	Gui_Label(col:next(30), cur.g.title or "", { size = 24, color = "#ffffff" })
	local plat = PLATFORM_NAMES[cur.g.platform] or (cur.g.platform ~= "" and cur.g.platform) or "PC"
	Gui_Label(col:next(20), plat .. "  ·  " .. cur.where .. "  ·  " .. #saved .. " saved", { size = 15, color = COL_MUTED })
	Gui_Label(col:next(36), "Covers saved here belong to this copy of the game. Install to Device lets you pick which one the copy takes.",
		{ size = 13, color = COL_DIM, wrap = true })
end

-- a dark frame with the picture fitted inside it (or a note while it loads)
local function art_frame(r, path, note)
	Draw_Rect(r.x, r.y, r.w, r.h, { 0, 0, 0, 90 }, 10)
	local inner = Gui_Inset(r, 10)
	if not (path and path ~= "" and Gui_Image(inner, path, { fit = "contain", radius = 6 })) then
		Draw_Text_Fit(note or "Loading...", inner.x + 10, inner.y + inner.h / 2 - 9, inner.w - 20, 16, COL_MUTED)
	end
end

local function open_viewer(list, i)
	viewer = { list = list, i = i, fresh = true } -- fresh: ignore the press that opened it
	Gui_Open("viewer")
end

-- The preview pane beside a grid: the focused picture large, what it is, and what to do with it.
local function preview_pane(r, item, kind)
	Gui_Panel(r)
	local c = Gui_Inset(r, 14)
	if not item then
		Gui_Label(Gui_Center(c, c.w - 20, 40), "Nothing to preview", { size = 16, color = COL_MUTED, align = "center" })
		return
	end
	local buttons, rest = Gui_Cut(c, "bottom", 48, 12)
	local info
	info, rest = Gui_Cut(rest, "bottom", 66, 10)
	-- the cover in use now, small, to compare against
	local now_r, art_r = Gui_Cut(rest, "right", math.floor(rest.w * 0.24), 12)
	local note = nil
	if kind == "results" and previews[item.full or item.url] and previews[item.full or item.url].state == "failed" then
		note = "This picture couldn't be loaded"
	end
	art_frame(art_r, art_of(item), note)
	local lab, thumb = Gui_Cut(now_r, "top", 20, 6)
	Gui_Label(lab, "IN USE NOW", { size = 12, color = COL_DIM })
	local th = { x = thumb.x, y = thumb.y, w = thumb.w, h = math.min(thumb.h, math.floor(thumb.w * 1.4)) }
	art_frame(th, current_cover(), "None")

	Draw_Text_Fit(item.title or "", info.x, info.y, info.w, 19, "#ffffff")
	local bits = { item.sub or (item.own and "Own cover" or "Saved") }
	local sz = size_text(item)
	if sz then bits[#bits + 1] = sz end
	if kind == "saved" and is_current(item) then bits[#bits + 1] = "in use" end
	if kind == "results" and previews[item.full or item.url] and previews[item.full or item.url].state == "loading" then bits[#bits + 1] = "loading full size..." end
	Draw_Text_Fit(table.concat(bits, "  ·  "), info.x, info.y + 30, info.w, 14, COL_MUTED)

	local b = Gui_Split(buttons, "h", 3, 10)
	if kind == "results" then
		local saving = downloading[item.full or item.url]
		if Gui_Button("pv_use", b[1], saving and "Saving..." or "Save and Use", { disabled = saving }) then save_result(item, true) end
		if Gui_Button("pv_save", b[2], "Save", { disabled = saving }) then save_result(item, false) end
		if Gui_Button("pv_view", b[3], "Full Screen") then open_viewer("results", sel_result) end
	else
		local in_use = is_current(item)
		if Gui_Button("pv_use", b[1], in_use and "In Use" or "Use This Cover", { disabled = in_use }) then use_cover(item) end
		if Gui_Button("pv_delete", b[2], "Delete", { disabled = item.own }) then picked_saved = item; Gui_Open("saved_menu") end
		if Gui_Button("pv_view", b[3], "Full Screen") then open_viewer("saved", sel_saved) end
	end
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
	Draw_Text_Fit(status, line.x, line.y, line.w, 15, #errs > 0 and "#ffcc66" or COL_MUTED)

	if #flat == 0 then
		Gui_Panel(rest)
		local msg = #busy > 0 and "Searching..." or "No covers found. Try another name, or turn on more Sources."
		Gui_Label(Gui_Center(rest, math.min(rest.w - 40, 560), 60), msg, { size = 18, color = COL_MUTED, align = "center", wrap = true })
		return
	end
	local pane, grid = Gui_Cut(rest, "right", math.floor(rest.w * 0.42), 16)
	local cols = math.max(2, math.floor(grid.w / 160))
	local picked, sel = Gui_Grid("results", grid, #flat, { cols = cols, aspect = 1.4, gap = 12 }, function(i)
		local res = flat[i]
		return {
			title = res.title,
			sub = res.sub,
			image = res.url,
			fit = "contain",
			badge = downloading[res.full or res.url] and "Saving..." or nil,
		}
	end)
	if sel then sel_result = sel end
	sel_result = math.max(1, math.min(sel_result, #flat))
	local item = flat[sel_result]
	-- fetch the full-size picture once the selection rests on it a moment
	local url = item.full or item.url
	if url ~= dwell_url then dwell_url, dwell = url, 0 end
	if dwell >= 0.3 then preview_of(item) end
	if picked and flat[picked] then
		picked_result = flat[picked]
		Gui_Open("result_menu")
	end
	if Gui_Input().y and not viewer and Gui_Focused() == "results" then open_viewer("results", sel_result) end
	preview_pane(pane, item, "results")
end

local function draw_saved(r)
	if #saved == 0 then
		Gui_Panel(r)
		Gui_Label(Gui_Center(r, math.min(r.w - 40, 560), 60), "No covers saved for this game yet. Find some on the Search tab.",
			{ size = 18, color = COL_MUTED, align = "center", wrap = true })
		return
	end
	local pane, grid = Gui_Cut(r, "right", math.floor(r.w * 0.42), 16)
	local cols = math.max(2, math.floor(grid.w / 160))
	local picked, sel = Gui_Grid("saved", grid, #saved, { cols = cols, aspect = 1.4, gap = 12 }, function(i)
		local it = saved[i]
		return { title = it.title, sub = it.own and "Own" or "Saved", image = it.path, fit = "contain", badge = is_current(it) and "In use" or nil }
	end)
	if sel then sel_saved = sel end
	sel_saved = math.max(1, math.min(sel_saved, #saved))
	if picked and saved[picked] then
		picked_saved = saved[picked]
		Gui_Open("saved_menu")
	end
	if Gui_Input().y and not viewer and Gui_Focused() == "saved" then open_viewer("saved", sel_saved) end
	preview_pane(pane, saved[sel_saved], "saved")
end

-- Full-screen viewer: Left / Right (or the wheel, or a click on either side) flip through the list.
local function draw_viewer(w, h)
	if not viewer then return end
	local list = viewer.list == "results" and flat or saved
	if #list == 0 then viewer = nil; Gui_Close("viewer") return end
	viewer.i = math.max(1, math.min(viewer.i, #list))
	local open, c = Gui_Popup("viewer", Gui_Inset(Gui_Screen(), 30, 24), { title = viewer.list == "results" and "Preview" or "Saved covers", close_outside = false })
	if not open then viewer = nil return end
	local item = list[viewer.i]
	local inp = Gui_Input()
	local mx, my, click = Mouse()
	if viewer.fresh then -- the press that opened it isn't for the viewer
		viewer.fresh = false
		inp, click = {}, false
	end
	local step = 0
	if inp.left then step = -1 elseif inp.right then step = 1 end
	local wheel = Mouse_Wheel()
	if wheel > 0 then step = -1 elseif wheel < 0 then step = 1 end
	local foot, art = Gui_Cut(c, "bottom", 54, 12)
	if click and my >= art.y and my <= art.y + art.h then
		if mx < art.x + art.w * 0.3 then step = -1 elseif mx > art.x + art.w * 0.7 then step = 1 end
	end
	if step ~= 0 then
		viewer.i = (viewer.i - 1 + step) % #list + 1
		Play_Sfx("over")
		item = list[viewer.i]
	end
	if viewer.list == "results" then preview_of(item) end
	art_frame(art, art_of(item), viewer.list == "results" and previews[item.full or item.url] and previews[item.full or item.url].state == "failed" and "This picture couldn't be loaded" or nil)
	-- arrows on the sides
	Draw_Text("<", art.x + 18, art.y + art.h / 2 - 22, 40, { 255, 255, 255, 120 })
	Draw_Text(">", art.x + art.w - 40, art.y + art.h / 2 - 22, 40, { 255, 255, 255, 120 })

	local bits = { viewer.i .. " / " .. #list, item.title or "", item.sub or (item.own and "Own cover" or "Saved") }
	local sz = size_text(item)
	if sz then bits[#bits + 1] = sz end
	if viewer.list == "saved" and is_current(item) then bits[#bits + 1] = "in use" end
	Draw_Text_Fit(table.concat(bits, "  ·  "), foot.x, foot.y + 6, foot.w, 18, "#ffffff")
	local tip = viewer.list == "results" and "A  Save and Use     X  Save     Left / Right  Browse     B  Close"
		or "A  Use This Cover     Left / Right  Browse     B  Close"
	Draw_Text_Fit(tip, foot.x, foot.y + 32, foot.w, 14, COL_MUTED)

	if viewer.list == "results" then
		if inp.a then save_result(item, true) elseif inp.x then save_result(item, false) end
		sel_result = viewer.i
	else
		if inp.a and not is_current(item) then use_cover(item) end
		sel_saved = viewer.i
	end
	Gui_Popup_End()
end

local function draw_popups(w, h)
	if picked_result then
		local m = Gui_Menu("result_menu", { "Save and Use", "Save", "Full Screen", "Cancel" }, { title = picked_result.title, width = 520 })
		if m == 1 then save_result(picked_result, true) elseif m == 2 then save_result(picked_result, false)
		elseif m == 3 then open_viewer("results", sel_result) end
		if m or not Gui_Is_Open("result_menu") then picked_result = nil end
	end
	if picked_saved then
		local items = { is_current(picked_saved) and "In use" or "Use This Cover" }
		if not picked_saved.own then items[#items + 1] = "Delete" end
		items[#items + 1] = "Full Screen"
		items[#items + 1] = "Cancel"
		local m = Gui_Menu("saved_menu", items, { title = picked_saved.title, width = 520 })
		if m == 1 and not is_current(picked_saved) then use_cover(picked_saved)
		elseif m and items[m] == "Delete" then delete_cover(picked_saved)
		elseif m and items[m] == "Full Screen" then open_viewer("saved", sel_saved) end
		if m or not Gui_Is_Open("saved_menu") then picked_saved = nil end
	end

	local open, c = Gui_Popup("sources", Gui_Center(Gui_Screen(), 820, 200 + #SOURCES * 74), { title = "Sources" })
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
			Draw_Text_Fit(s.about, ar.x + 8, ar.y, ar.w - 16, 13, COL_DIM)
			if s.id == "launchbox" then
				-- its database: download / update, with progress
				local box = col:next(70)
				Draw_Rect(box.x, box.y, box.w, box.h, { 0, 0, 0, 60 }, 8)
				local inner = Gui_Inset(box, 12, 10)
				local btn_r, info_r = Gui_Cut(inner, "right", 230, 12)
				local busy = lb.state == "downloading" or lb.state == "extracting" or lb.state == "indexing"
				if busy then
					local bar, lab = Gui_Cut(info_r, "bottom", 14, 6)
					Draw_Text_Fit(lb_status_text(), lab.x, lab.y + 4, lab.w, 14, "#ffffff")
					Gui_Progress(bar, lb.state == "extracting" and -1 or lb.frac)
					if Gui_Button("lb_cancel", btn_r, "Stop") then lb_cancel() end
				else
					Draw_Text_Fit(lb_status_text(), info_r.x, info_r.y + 6, info_r.w, 14, lb.state == "ready" and COL_MUTED or "#ffcc66")
					if lb.err then Draw_Text_Fit("Last try: " .. lb.err, info_r.x, info_r.y + 28, info_r.w, 12, "#ff8080")
					else Draw_Text_Fit("Saved as a small index in this channel's data; the download is deleted after.", info_r.x, info_r.y + 28, info_r.w, 12, COL_DIM) end
					if Gui_Button("lb_get", btn_r, lb.state == "ready" and "Update Database" or "Download Database", { sub = "111 MB" }) then lb_start() end
				end
			end
		end
		Gui_Popup_End()
		sources_open = true
	elseif sources_open then -- just closed: search again with the new choice
		sources_open = false
		run_search()
	end

	local plats = platform_counts()
	local pitems = { { text = "All platforms", count = #games } }
	for _, p in ipairs(plats) do pitems[#pitems + 1] = { text = PLATFORM_NAMES[p.plat] or p.plat, count = p.count } end
	local pm = Gui_Menu("plat_menu", pitems, { title = "Platform", width = 420 })
	if pm then
		plat_filter = pm > 1 and plats[pm - 1].plat or nil
		apply_filter()
	end
	local sitems = {}
	for i, label in ipairs(SHOW) do
		local n = 0
		for _, e in ipairs(games) do if SHOW_TEST[i](e) then n = n + 1 end end
		sitems[i] = { text = label, count = n }
	end
	local sm = Gui_Menu("show_menu", sitems, { title = "Show", width = 420 })
	if sm then
		show_filter = sm
		apply_filter()
	end

	draw_viewer(w, h)
end

return {
	on_start = function()
		lb_check()
		lb_on_ready = function() if cur then run_search() end end
		load_settings()
		clear_previews()
		load_games()
		if #games > 0 then select_game(games[1], false) end
		focus_req = "games"
	end,

	frame = function(dt, w, h)
		dwell = dwell + dt
		lb_pump()
		Draw_Gradient(0, 0, w, h, "#141b30", "#26173a")
		local screen = Gui_Inset(Gui_Screen(), math.floor(w * 0.03), 22, math.floor(w * 0.03), 64)
		local head, body = Gui_Cut(screen, "top", 46, 12)
		local title_r, msg_r = Gui_Cut(head, "left", 320, 20)
		Gui_Label(title_r, "COVER BROWSER", { size = 32, color = "#ffffff", valign = "center" })
		if flash then
			flash.t = flash.t - dt
			Draw_Text_Fit(flash.text, msg_r.x, msg_r.y + 14, msg_r.w, 17, flash.color)
			if flash.t <= 0 then flash = nil end
		elseif lb.state == "downloading" or lb.state == "extracting" or lb.state == "indexing" then
			Draw_Text_Fit(lb_status_text(), msg_r.x, msg_r.y + 14, msg_r.w, 15, COL_MUTED)
		end

		if not Set_Box or not Drive_Games then
			Gui_Label(Gui_Center(body, 700, 80), "This channel needs a newer Saber (Set_Box / Drive_Games).", { size = 20, color = "#ffcc66", align = "center", wrap = true })
			if Gui_Back() then Channel_Close() end
			return
		end

		local left, right = Gui_Cut(body, "left", math.floor(body.w * 0.27), 18)
		Gui_Panel(left)
		local lc = Gui_Inset(left, 12)
		local fr
		fr, lc = Gui_Cut(lc, "top", 48, 8)
		local nf, fchanged = Gui_TextInput("filter", fr, filter, "Search your games")
		if fchanged then filter = nf; apply_filter() end
		local fb
		fb, lc = Gui_Cut(lc, "top", 54, 8)
		local fbs = Gui_Split(fb, "h", 2, 8)
		if Gui_Button("plat_btn", fbs[1], "Platform", { sub = plat_filter and (PLATFORM_NAMES[plat_filter] or plat_filter) or "All" }) then Gui_Open("plat_menu") end
		if Gui_Button("show_btn", fbs[2], "Show", { sub = SHOW[show_filter] }) then Gui_Open("show_menu") end
		local cl
		cl, lc = Gui_Cut(lc, "top", 18, 6)
		local missing = 0
		for _, e in ipairs(games) do if not e.has_cover then missing = missing + 1 end end
		Draw_Text_Fit(#shown .. " of " .. #games .. " games" .. (missing > 0 and ("  ·  " .. missing .. " without a cover") or ""), cl.x + 2, cl.y, cl.w, 13, COL_DIM)
		if #shown == 0 then
			Gui_Label(Gui_Inset(lc, 8), #games == 0 and "No games whose cover can be changed (library games, and drive games that aren't discs)." or "No games match.",
				{ size = 15, color = COL_MUTED, wrap = true })
		else
			local picked = Gui_List("games", lc, #shown, 74, function(i, rr, st)
				local e = shown[i]
				local lit = st.selected and (st.focused or st.hovered)
				if lit then
					Draw_Rect(rr.x, rr.y, rr.w, rr.h, { 255, 255, 255, 34 }, 8)
					Draw_Outline(rr.x, rr.y, rr.w, rr.h, Theme_Color("accent"), 2, 8)
				elseif e == cur then
					Draw_Rect(rr.x, rr.y, rr.w, rr.h, { 255, 255, 255, 20 }, 8)
				elseif st.hovered then
					Draw_Rect(rr.x, rr.y, rr.w, rr.h, { 255, 255, 255, 10 }, 8)
				end
				if e == cur then Draw_Rect(rr.x, rr.y + 10, 4, rr.h - 20, Theme_Color("accent"), 2) end
				local th = { x = rr.x + 10, y = rr.y + 6, h = rr.h - 12 }
				th.w = math.floor(th.h / 1.4)
				if not (e.thumb ~= "" and Gui_Image(th, e.thumb, { fit = "contain", radius = 4 })) then
					Draw_Rect(th.x, th.y, th.w, th.h, { 255, 255, 255, 16 }, 4)
					local tag = PLATFORM_SHORT[platform_of(e)] or "?"
					Draw_Text(tag, th.x + th.w / 2 - Text_Width(tag, 12) / 2, th.y + th.h / 2 - 8, 12, COL_DIM)
				end
				local tx = th.x + th.w + 12
				local tw = rr.x + rr.w - tx - 10
				Draw_Text_Fit(e.g.title or "", tx, rr.y + 12, tw, 17, "#ffffff")
				Draw_Text_Fit((PLATFORM_NAMES[platform_of(e)] or "PC") .. "  ·  " .. e.where, tx, rr.y + 34, tw, 13, COL_MUTED)
				local status, color
				if not e.has_cover then status, color = "No cover", "#ffb066"
				elseif e.uses_saved then status, color = "Saved cover in use", "#8fe3a0"
				else status, color = "Own cover", COL_DIM end
				if e.saved_n > 0 then status = status .. "  ·  " .. e.saved_n .. " saved" end
				Draw_Text_Fit(status, tx, rr.y + 52, tw, 12, color)
			end)
			if picked and shown[picked] then
				select_game(shown[picked], true)
				tab, sel_result, sel_saved = 1, 1, 1
				Gui_Focus("query")
			end
		end
		if focus_req then Gui_Focus(focus_req); focus_req = nil end

		if not cur then
			Gui_Panel(right)
			Gui_Label(Gui_Center(right, 520, 60), "Pick a game on the left.", { size = 20, color = COL_MUTED, align = "center" })
		else
			local card, rest = Gui_Cut(right, "top", 112, 12)
			header_card(card)
			local tabs_r
			tabs_r, rest = Gui_Cut(rest, "top", 44, 12)
			local nt, tchanged = Gui_Tabs("tabs", tabs_r, { "Search", "Saved (" .. #saved .. ")" }, tab)
			if tchanged then tab = nt end
			if tab == 1 then draw_search(rest) else draw_saved(rest) end
		end

		draw_popups(w, h)

		if Gui_Back() then Channel_Close() end
		if viewer then
			Gui_Hints({ { "A", viewer.list == "results" and "Save and Use" or "Use" }, { "Left/Right", "Browse" }, { "B", "Close" } })
		else
			Gui_Hints({ { "A", "Select" }, { "Y", "Full Screen" }, { "LB/RB", "Search / Saved" }, { "B", "Close" } })
		end
	end,

	on_close = function() clear_previews() end,
}
