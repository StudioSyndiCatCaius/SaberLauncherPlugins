-- Game Vault's covers: finds a game's box art on the web when it is needed, and only then.
--
-- Pictures are never saved: a cover is a web address given to Draw_Image, which keeps the picture in memory
-- while it's on screen (Saber's url_image). The names looked up here also live only until the channel closes.
-- What is kept is the player's own choice from "Change cover": SAVE_DIR/covers.txt, "game<TAB>address" lines.
--
--   art(g, want)                 -> what to draw (a path or an address, nil = nothing) and its state:
--                                "ready" | "loading" | "none" | "offline" | "off". want = false: don't look for it
--   own(g)                       the picture that came with the game or its folder (a path), "" = none
--   search(g, query, add, done)  every source, for the picker: add({url, title, source})
--   pick(g, url | "none" | nil)  the player's choice; nil = automatic again
--
-- Sources (public, no account), tried in this order until a picture loads:
--   the game's own picture   (Saber's: _Saber box, a picture beside the ROM, plugin art already on disk)
--   the box a frontend like RetroBat keeps for it (gamelist.xml beside the ROMs)
--   PS1 / PS2                 by serial: github.com/xlenore/psx-covers, ps2-covers
--   GameCube / Wii / PS3 / 3DS  by game ID: gametdb.com
--   Switch                    by title ID: api.nlib.cc, tinfoil.media
--   Xbox 360                  by title ID, or by name in its list: github.com/xenia-manager/x360db
--   every other console       by name: github.com/libretro-thumbnails
--   GOG games                 by GOG's product ID: api.gog.com
--   Steam / PC games          by app ID, or by name in Steam's and GOG's store search
--   everything                Wikipedia, by name; then the frontend's screenshot
--
-- A game goes by several names (names_of): its title, its file's without release tags, the ones Saber read out of
-- the disc or a frontend's list, and its folder's.

local C = { picks = {} }

local PICKS = SAVE_DIR .. "\\covers.txt"
local UA = { ["User-Agent"] = "GameVault/1.0 (box art lookup)" }
local DWELL = 0.18     -- a game has to stay on screen this long before it's looked up (fast scrolling)
local MAX_LOOKUPS = 3  -- searches running at once

local RAW = "https://raw.githubusercontent.com/"
local LIBRETRO = {
	ps1 = "Sony_-_PlayStation", ps2 = "Sony_-_PlayStation_2", psp = "Sony_-_PlayStation_Portable",
	ps3 = "Sony_-_PlayStation_3", psvita = "Sony_-_PlayStation_Vita", dc = "Sega_-_Dreamcast", gb = "Nintendo_-_Game_Boy",
	gbc = "Nintendo_-_Game_Boy_Color", gba = "Nintendo_-_Game_Boy_Advance",
	nes = "Nintendo_-_Nintendo_Entertainment_System", snes = "Nintendo_-_Super_Nintendo_Entertainment_System",
	n64 = "Nintendo_-_Nintendo_64", md = "Sega_-_Mega_Drive_-_Genesis", sms = "Sega_-_Master_System_-_Mark_III",
	gg = "Sega_-_Game_Gear", nds = "Nintendo_-_Nintendo_DS", pce = "NEC_-_PC_Engine_-_TurboGrafx_16",
	a2600 = "Atari_-_2600", gc = "Nintendo_-_GameCube", wii = "Nintendo_-_Wii", ["3ds"] = "Nintendo_-_Nintendo_3DS",
	xbox = "Microsoft_-_Xbox",
}
local X360 = RAW .. "xenia-manager/x360db/main/"

-- ---------------------------------------------------------------------------
-- names

local function url_encode(s)
	return (s:gsub("[^%w%-%._~]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

local PLAIN = { ["é"] = "e", ["è"] = "e", ["ê"] = "e", ["É"] = "e", ["á"] = "a", ["à"] = "a", ["ä"] = "a", ["ö"] = "o", ["ó"] = "o",
	["ō"] = "o", ["ü"] = "u", ["ú"] = "u", ["ū"] = "u", ["í"] = "i", ["ñ"] = "n", ["ç"] = "c", ["™"] = "", ["®"] = "", ["’"] = "",
	["Ⅱ"] = " 2", ["Ⅲ"] = " 3", ["Ⅳ"] = " 4", ["Ⅴ"] = " 5", ["Ⅵ"] = " 6", ["Ⅶ"] = " 7", ["Ⅷ"] = " 8", ["Ⅸ"] = " 9" }
local ROMAN = { ii = "2", iii = "3", iv = "4", v = "5", vi = "6", vii = "7", viii = "8", ix = "9" }
local DROP = { the = true, a = true, an = true, ["and"] = true }

-- "Dissidia_012_Duodecim_Final_Fantasy_USA_PSP-PSPKiNG", "Racer v1.001 (2000)(Lucas Arts)[!]" -> the title in it
local TAGS = { usa = true, eur = true, europe = true, jpn = true, jap = true, pal = true, ntsc = true, psp = true, psn = true, psx = true,
	ps2 = true, umd = true, undub = true, undubbed = true, multi = true, proper = true, readnfo = true, gdi = true, cdi = true,
	xbox360 = true, x360 = true, xbla = true, dvd = true }
local function plain_name(s)
	s = s:gsub("%b()", " "):gsub("%b[]", " "):gsub("_", " ")
	if not s:find(" ") then s = s:gsub("%.", " ") end
	local out = {}
	for w in s:gmatch("%S+") do
		local low = w:lower()
		if #out > 0 and (low:match("^v%d+[%d%.]*%a?$") or low:match("^dis[ck]%d+$") or low:match("^cd%d$") or TAGS[low:match("^%w+")]) then break end
		out[#out + 1] = w
	end
	return (table.concat(out, " "):gsub("[%s%-]+$", ""))
end

-- what a title's short form stands for, where the covers are under the long one
local LONG = { { "%f[%w]trails in the sky sc%f[%W]", "trails in the sky second chapter" }, { "%f[%w]trails in the sky fc%f[%W]", "trails in the sky" } }

-- the words that make a title: "Legend of Zelda, The - A Link to the Past (USA)" -> legend of zelda link to past
local function words(s)
	s = s:gsub("%b()", " "):gsub("%b[]", " "):gsub("[\xC2-\xF4][\x80-\xBF]+", PLAIN):gsub("['`]", ""):lower()
	for _, l in ipairs(LONG) do s = s:gsub(l[1], l[2]) end
	local out = {}
	for w in s:gmatch("%w+") do
		w = ROMAN[w] or w
		if not DROP[w] then out[#out + 1] = w end
	end
	return out
end

local function key(s) return table.concat(words(s)) end

-- "HollowKnight_v1.2.3 (GOG)" -> "Hollow Knight"
local PC_JUNK = { gog = true, steam = true, portable = true, repack = true, setup = true, win = true, windows = true, win32 = true,
	win64 = true, x64 = true, x86 = true, build = true, pc = true, rip = true }
local function pc_name(s)
	s = s:gsub("%b()", " "):gsub("%b[]", " "):gsub("[_%.]", " "):gsub("(%l)(%u)", "%1 %2"):gsub("(%a%l)(%d)", "%1 %2")
	local out = {}
	for w in s:gmatch("%S+") do
		local low = w:lower()
		if #out > 0 and (low:match("^v%d") or PC_JUNK[low]) then break end
		out[#out + 1] = w
	end
	return table.concat(out, " ")
end

-- How well a found title fits the one looked for: nil = another game, 1 = the same, less = an edition of it.
local function same_game(want, found)
	local a, b = key(want), key(found)
	if a == "" or b == "" then return nil end
	if a == b then return 1 end
	local short, long = a, b
	if #a > #b then short, long = b, a end
	if #short >= 5 and long:sub(1, #short) == short and #short / #long >= 0.6 then
		if long:sub(#short + 1, #short + 1):match("%d") then return nil end -- "Portal" isn't "Portal 2"
		return #short / #long
	end
	return nil
end

-- How alike two lists of words are, 0..1 by their letters. Other numbers are another game.
local function likeness(a, b)
	local has, both, na, nb = {}, 0, 0, 0
	for _, w in ipairs(a) do
		has[w] = (has[w] or 0) + 1
		na = na + #w
	end
	for _, w in ipairs(b) do
		nb = nb + #w
		if (has[w] or 0) > 0 then
			has[w] = has[w] - 1
			both = both + #w
		elseif w:match("^%d+$") then
			return 0
		end
	end
	for w, n in pairs(has) do if n > 0 and w:match("^%d+$") then return 0 end end
	if both < 6 then return 0 end
	return 2 * both / (na + nb)
end

-- The names a game may be found under, the likeliest first.
local function names_of(g)
	if g.cover_names then return g.cover_names end
	local out, seen = {}, {}
	local function add(s)
		local k = s:find("[\xE3-\xEF]") and "" or key(s) -- Japanese: what's left of it could be another game's name
		if #k >= 3 and not seen[k] then
			seen[k] = true
			out[#out + 1] = s
		end
	end
	if g.platform == "pc" or g.platform == "steam" then
		for _, n in ipairs(g.names or {}) do add(n) end
		add(pc_name(g.title))
	else
		add(plain_name(g.title))
		if (g.file or "") ~= "" then add(plain_name(g.file)) end
		for _, n in ipairs(g.names or {}) do add(plain_name(n)) end
		-- its own folder ("Skies of Arcadia Legends\\DL_GC_...ciso"), when that is about the game at all
		local dir = g.path:match("([^\\]+)\\[^\\]+$")
		if dir and #out > 0 then
			local shares = {}
			for _, n in ipairs(out) do for _, w in ipairs(words(n)) do if #w > 3 then shares[w] = true end end end
			for _, w in ipairs(words(dir)) do if shares[w] then add(plain_name(dir)) break end end
		end
	end
	g.cover_names = out
	return out
end

-- every word of the search is in the title (the picker): higher = fewer other words
local function loose_match(qw, title)
	local set, tw = {}, words(title)
	for _, w in ipairs(tw) do set[w] = true end
	local joined = table.concat(tw)
	for _, w in ipairs(qw) do if not set[w] and not (#w > 3 and joined:find(w, 1, true)) then return nil end end
	return 1 - math.min(#tw - #qw, 15) * 0.05
end

-- ---------------------------------------------------------------------------
-- libretro's box art lists: the file names of one console, in memory, asked for once

local lists = {} -- platform -> { names, keys = { key -> {names} } } | { waiting = {callbacks} } | { err }

local function with_list(platform, cb)
	local l = lists[platform]
	if l and l.waiting then l.waiting[#l.waiting + 1] = cb return end
	if l then return cb(l.names and l or nil, l.err) end
	l = { waiting = { cb } }
	lists[platform] = l
	Http_Get("https://api.github.com/repos/libretro-thumbnails/" .. LIBRETRO[platform] .. "/git/trees/master:Named_Boxarts", function(ok, body, status)
		local res = {}
		if ok then
			res.names, res.keys, res.words, res.with = {}, {}, {}, {}
			for name in body:gmatch('"path"%s*:%s*"([^"]+)%.png"') do
				res.names[#res.names + 1] = name
				local w = words(name)
				res.words[#res.names] = w
				for _, x in ipairs(w) do
					if #x > 3 then
						local list = res.with[x]
						if not list then list = {} res.with[x] = list end
						list[#list + 1] = #res.names
					end
				end
				local k = table.concat(w)
				res.keys[k] = res.keys[k] or {}
				table.insert(res.keys[k], name)
			end
		else
			res.err = status == 403 and "libretro's list is busy (GitHub's hourly limit)" or tostring(body)
		end
		lists[platform] = res
		for _, f in ipairs(l.waiting) do f(res.names and res or nil, res.err) end
	end, UA)
end

local function libretro_url(platform, name)
	return RAW .. "libretro-thumbnails/" .. LIBRETRO[platform] .. "/master/Named_Boxarts/" .. url_encode((name:gsub('[&%*/:`<>%?\\|"]', "_"))) .. ".png"
end

-- the same release first (its tags are in the file name), else USA, World, Europe, Japan
local REGIONS = { USA = 4, World = 4, Europe = 3, Japan = 2 }
local function release_score(name, file)
	local s = 0
	for tags in name:gmatch("%((.-)%)") do
		if file:find("(" .. tags .. ")", 1, true) then s = s + 10 end
		for region, n in pairs(REGIONS) do if tags:find(region, 1, true) then s = s + n end end
		if tags:find("Beta") or tags:find("Proto") or tags:find("Demo") or tags:find("Sample") or tags:find("Virtual Console") then s = s - 8 end
	end
	if name:find("[", 1, true) then s = s - 6 end -- hacks
	return s - #name * 0.001
end

local function best_first(names, file)
	local list = {}
	for _, n in ipairs(names) do list[#list + 1] = { n = n, s = release_score(n, file) } end
	table.sort(list, function(a, b) return a.s > b.s end)
	return list
end

-- the list's names for a game: the same title, else the one most like it
local function list_matches(l, g)
	local names = names_of(g)
	for _, n in ipairs(names) do
		local hit = l.keys[key(n)]
		if hit then return hit end
	end
	local best, at = 0.74, nil
	for _, n in ipairs(names) do
		local w, rare = words(n), nil
		for _, x in ipairs(w) do -- only those that share its rarest word
			local list = l.with[x]
			if list and (not rare or #list < #rare) then rare = list end
		end
		for _, i in ipairs(rare or {}) do
			local s = likeness(w, l.words[i])
			if s > best then best, at = s, i end
		end
	end
	return at and l.keys[table.concat(l.words[at])]
end

-- ---------------------------------------------------------------------------
-- Xbox 360: the names and title IDs of every game, in memory, asked for once

local x360 = nil -- { games = { {id, title, words} } | nil, waiting = {callbacks} | nil, err }

local function with_x360(cb)
	if x360 and x360.waiting then x360.waiting[#x360.waiting + 1] = cb return end
	if x360 then return cb(x360.games, x360.err) end
	x360 = { waiting = { cb } }
	Http_Get(X360 .. "games.json", function(ok, body)
		local waiting = x360.waiting
		x360 = { err = not ok and tostring(body) or nil }
		if ok then
			x360.games = {}
			for id, title in body:gmatch('"id"%s*:%s*"(%x+)".-"title"%s*:%s*"(.-)"%s*,') do
				x360.games[#x360.games + 1] = { id = id:upper(), title = (title:gsub("\\u%x%x%x%x", ""):gsub("\\(.)", "%1"):gsub("^%s+", "")) }
			end
		end
		for _, f in ipairs(waiting) do f(x360.games, x360.err) end
	end, UA)
end

local function x360_url(id) return X360 .. "titles/" .. id .. "/artwork/boxart.jpg" end

-- ---------------------------------------------------------------------------
-- addresses that need no search

local GAMETDB_REGION = { E = "US", J = "JA", K = "KO", W = "ZH", D = "DE", F = "FR", S = "ES", I = "IT", H = "NL", U = "AU", R = "RU" }

-- an update's or a DLC's title ID -> the game's
local function switch_id(serial)
	local id = serial:upper():match("%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x")
	local n = id and #id == 16 and math.tointeger(tonumber(id, 16))
	if not n then return nil end
	local low = n & 0xFFF
	if low == 0x800 then n = n - 0x800
	elseif low ~= 0 or (n & 0x1000) ~= 0 then n = (n - 0x1000) & ~0xFFF end
	return string.format("%016X", n)
end

local function steam_urls(appid)
	local base = "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/" .. appid .. "/"
	return { base .. "library_600x900_2x.jpg", base .. "library_600x900.jpg", base .. "header.jpg" }
end

local function direct_urls(g)
	local out, serial = {}, (g.serial or ""):upper()
	if g.platform == "steam" and g.appid ~= "" then
		for _, u in ipairs(steam_urls(g.appid)) do out[#out + 1] = { url = u, source = "Steam" } end
	elseif (g.platform == "ps1" or g.platform == "ps2") and serial:match("^%u%u%u%u%-%d+$") then
		out[1] = { url = RAW .. "xlenore/" .. (g.platform == "ps1" and "psx" or "ps2") .. "-covers/main/covers/default/" .. serial .. ".jpg", source = "xlenore's covers" }
	elseif (g.platform == "gc" or g.platform == "wii") and serial:match("^%w%w%w%w%w%w$") then
		local seen = {}
		for _, r in ipairs({ GAMETDB_REGION[serial:sub(4, 4)] or "EN", "EN", "US", "JA" }) do
			if not seen[r] then
				seen[r] = true
				out[#out + 1] = { url = "https://art.gametdb.com/wii/cover/" .. r .. "/" .. serial .. ".png", source = "GameTDB" }
			end
		end
	elseif g.platform == "ps3" and serial:match("^%u%u%u%u%-?%d%d%d%d%d$") then
		local id, mine = serial:gsub("%-", ""), ({ E = "EN", J = "JA", A = "JA", K = "KO" })[serial:sub(3, 3)] or "US"
		for _, r in ipairs({ mine, mine == "US" and "EN" or "US" }) do
			out[#out + 1] = { url = "https://art.gametdb.com/ps3/cover/" .. r .. "/" .. id .. ".jpg", source = "GameTDB" }
		end
	elseif g.platform == "3ds" and serial:match("%-(%w%w%w%w)$") then
		local id = serial:match("%-(%w%w%w%w)$")
		local mine = GAMETDB_REGION[id:sub(4)] or "EN"
		for _, r in ipairs({ mine == "US" and "US" or mine, "EN", "US" }) do
			out[#out + 1] = { url = "https://art.gametdb.com/3ds/coverM/" .. r .. "/" .. id .. ".jpg", source = "GameTDB" }
		end
	elseif g.platform == "xbox360" and serial:match("^%x%x%x%x%x%x%x%x$") then
		out[1] = { url = x360_url(serial), source = "x360db" }
	elseif g.platform == "switch" then
		local id = switch_id(g.serial or "") or switch_id(g.file or "")
		if id then
			out[1] = { url = "https://api.nlib.cc/nx/" .. id .. "/icon/512/512", source = "nlib" }
			out[2] = { url = "https://tinfoil.media/ti/" .. id .. "/512/512/", source = "Tinfoil" }
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- searches: search(..., cb) calls cb(list of { url, title, source, score }, err)

-- the store's search doesn't say which results are for adults: those stay out unless they were asked for
local ADULT = { "hentai", "nsfw", "porn", "erotic", "sex" }
local function adult(title, name)
	for _, w in ipairs(ADULT) do if title:find(w, 1, true) and not name:lower():find(w, 1, true) then return true end end
	return false
end

local function steam_search(name, cb)
	Http_Get("https://store.steampowered.com/api/storesearch/?l=english&cc=US&term=" .. url_encode(name), function(ok, body)
		local data, out = ok and Json_Decode(body), {}
		for _, it in ipairs(type(data) == "table" and data.items or {}) do
			local low = type(it.name) == "string" and it.name:lower() or ""
			if it.type == "app" and it.id and not (low:find("soundtrack", 1, true) or low:find(" demo", 1, true) or adult(low, name)) then
				out[#out + 1] = { title = it.name, source = "Steam", urls = steam_urls(string.format("%d", it.id)) }
			end
		end
		cb(out, not ok and tostring(body) or nil)
	end, UA)
end

-- GOG's pictures by the kind asked for; boxes are 342 x 482
local function gog_box(url) return (url:gsub("%.%a+$", "_glx_vertical_cover.jpg")) end

local function gog_product(id, cb)
	Http_Get("https://api.gog.com/v2/games/" .. id .. "?locale=en-US", function(ok, body)
		local data = ok and Json_Decode(body)
		local link = type(data) == "table" and data._links and data._links.boxArtImage
		cb(type(link) == "table" and type(link.href) == "string" and link.href or nil)
	end, UA)
end

local function gog_search(name, cb)
	Http_Get("https://catalog.gog.com/v1/catalog?limit=8&order=desc:score&productType=in:game,pack&query=like:" .. url_encode(name), function(ok, body)
		local data, out = ok and Json_Decode(body), {}
		for _, it in ipairs(type(data) == "table" and data.products or {}) do
			if type(it.title) == "string" and type(it.coverVertical) == "string" and not adult(it.title:lower(), name) then
				out[#out + 1] = { title = it.title, source = "GOG", urls = { it.coverVertical } }
			end
		end
		cb(out, not ok and tostring(body) or nil)
	end, UA)
end

local function wikipedia_search(name, cb)
	local api = "https://en.wikipedia.org/w/api.php?format=json&action=query"
	Http_Get(api .. "&generator=search&gsrlimit=8&prop=pageprops%7Cdescription&ppprop=page_image&gsrsearch=" .. url_encode(name .. " video game"), function(ok, body)
		local data = ok and Json_Decode(body)
		local files, titles = {}, {}
		for _, p in pairs(type(data) == "table" and data.query and data.query.pages or {}) do
			local desc = type(p.description) == "string" and p.description:lower() or ""
			if p.pageprops and p.pageprops.page_image and desc:find("game", 1, true) and not desc:find("series", 1, true) then
				local f = "File:" .. p.pageprops.page_image
				files[#files + 1] = f
				titles[f:gsub("_", " ")] = p.title:gsub("%s*%b()", "")
			end
		end
		if #files == 0 then return cb({}, not ok and tostring(body) or nil) end
		Http_Get(api .. "&prop=imageinfo&iiprop=url&iiurlwidth=500&titles=" .. url_encode(table.concat(files, "|")), function(ok2, body2)
			local d2, out = ok2 and Json_Decode(body2), {}
			for _, p in pairs(type(d2) == "table" and d2.query and d2.query.pages or {}) do
				local ii = p.imageinfo and p.imageinfo[1]
				if ii and titles[p.title] then out[#out + 1] = { title = titles[p.title], source = "Wikipedia", urls = { ii.thumburl or ii.url } } end
			end
			cb(out, not ok2 and tostring(body2) or nil)
		end, UA)
	end, UA)
end

-- the found games that are g, best first, as candidate pictures
local function only_same(names, found)
	local hits, out = {}, {}
	for i, f in ipairs(found) do
		local s = nil
		for _, n in ipairs(names) do s = math.max(s or 0, same_game(n, f.title) or 0) end
		s = (s or 0) > 0 and s or nil
		if s then hits[#hits + 1] = { f = f, s = s, i = i } end
	end
	table.sort(hits, function(a, b) if a.s ~= b.s then return a.s > b.s end return a.i < b.i end)
	for _, h in ipairs(hits) do
		for _, u in ipairs(h.f.urls) do out[#out + 1] = { url = u, source = h.f.source } end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- automatic covers: every game has its candidate pictures, and steps that find more when those don't load

local auto = {}    -- game id -> { list, i, steps, busy, first, seen }
local lookups = 0

local function steps_for(g)
	local steps, names = {}, names_of(g)
	local function by_name(find) -- asks for the first name, and the last one when that finds nothing
		steps[#steps + 1] = function(done)
			if not names[1] then return done({}) end
			find(names[1], function(found)
				local hits = only_same(names, found)
				if #hits > 0 or #names < 2 then return done(hits) end
				find(names[#names], function(more) done(only_same(names, more)) end)
			end)
		end
	end
	if g.platform == "xbox360" then
		steps[1] = function(done)
			with_x360(function(list)
				local best, id = 0.74, nil
				for _, it in ipairs(list or {}) do
					it.words = it.words or words(it.title)
					for _, n in ipairs(names) do
						local s = likeness(words(n), it.words)
						if s > best then best, id = s, it.id end
					end
				end
				done(id and { { url = x360_url(id), source = "x360db" } } or {})
			end)
		end
	elseif LIBRETRO[g.platform] then
		-- a No-Intro / redump file name is the picture's name: no list needed
		if (g.file or ""):find("%(") then
			steps[#steps + 1] = function(done) done({ { url = libretro_url(g.platform, g.file), source = "libretro" } }) end
		end
		steps[#steps + 1] = function(done)
			with_list(g.platform, function(l)
				local out = {}
				local hits = l and list_matches(l, g)
				for i, n in ipairs(hits and best_first(hits, g.file or "") or {}) do
					if i > 3 then break end
					out[i] = { url = libretro_url(g.platform, n.n), source = "libretro" }
				end
				done(out)
			end)
		end
	elseif g.platform == "pc" or g.platform == "steam" then
		if (g.gog or "") ~= "" then
			steps[1] = function(done)
				gog_product(g.gog, function(url) done(url and { { url = gog_box(url), source = "GOG" }, { url = url, source = "GOG" } } or {}) end)
			end
		end
		by_name(steam_search)
		by_name(gog_search)
	end
	by_name(wikipedia_search)
	return steps
end

local function advance(a)
	while not a.busy do
		local c = a.list[a.i]
		if c then
			local st = Image_State(c.url)
			if st ~= "failed" then return c, st == "ready" and "ready" or "loading" end
			a.i = a.i + 1
		elseif #a.steps == 0 then
			return nil, "none"
		elseif lookups >= MAX_LOOKUPS then
			return nil, "loading"
		else
			lookups, a.busy = lookups + 1, true
			table.remove(a.steps, 1)(function(more)
				lookups, a.busy = lookups - 1, false
				for _, m in ipairs(more) do a.list[#a.list + 1] = m end
			end)
		end
	end
	return nil, "loading"
end

function C.own(g)
	if g.box ~= "" then return g.box end
	return g.art or ""
end

local function find_art(g, want)
	local p = C.picks[g.id]
	if p == "none" then return nil, "none" end
	if p then
		local st = Image_State(p)
		if st == "failed" then return nil, "none" end
		if st ~= "ready" and not Online() then return nil, "offline" end
		return p, st == "ready" and "ready" or "loading"
	end
	if C.own(g) ~= "" then return C.own(g), "ready" end
	local a, now = auto[g.id], Time()
	if not a then
		if not want then return nil, "off" end
		a = { list = direct_urls(g), i = 1, steps = steps_for(g), first = now, seen = now }
		auto[g.id] = a
	end
	if now - a.seen > 0.3 then a.first = now end
	a.seen = now
	local c = a.list[a.i]
	if c and Image_State(c.url) == "ready" then return c.url, "ready" end
	if not want then return nil, "off" end
	if not Online() then return nil, "offline" end
	if now - a.first < DWELL then return nil, "loading" end
	local found, st = advance(a)
	return found and found.url or nil, st
end

function C.art(g, want)
	local path, st = find_art(g, want)
	-- nothing better: the frontend's main picture, often a screenshot
	if not path and st ~= "loading" and C.picks[g.id] ~= "none" and (g.shot or "") ~= "" then return g.shot, "ready" end
	return path, st
end

-- where the shown cover is from ("" = none yet)
function C.source(g)
	local p = C.picks[g.id]
	if p then return p == "none" and "" or "Your choice" end
	if g.box ~= "" then return "The game's own picture" end
	if C.own(g) ~= "" then return "Your ROM folder's picture" end
	local a = auto[g.id]
	local c = a and a.list[a.i]
	if c and Image_State(c.url) == "ready" then return c.source end
	return (g.shot or "") ~= "" and "Your ROM folder's picture" or ""
end

-- ---------------------------------------------------------------------------
-- the picker

function C.query(g)
	return names_of(g)[1] or g.title
end

-- add({ url, title, source }) for every picture found, done(err) once at the end
function C.search(g, query, add, done)
	local qw = words(query)
	if (g.art or "") ~= "" then add({ url = g.art, title = g.title, source = "Your ROM folder" }) end
	if (g.shot or "") ~= "" then add({ url = g.shot, title = g.title, source = "Your ROM folder" }) end
	for _, d in ipairs(direct_urls(g)) do add({ url = d.url, title = g.title, source = d.source }) end
	if (g.gog or "") ~= "" then
		gog_product(g.gog, function(url) if url then add({ url = gog_box(url), title = g.title, source = "GOG" }) end end)
	end
	if #qw == 0 then return done() end
	-- one after the other, so the likelier pictures come first
	local function wikipedia(err)
		wikipedia_search(query, function(found, e)
			for _, f in ipairs(found) do if loose_match(qw, f.title) then add({ url = f.urls[1], title = f.title, source = f.source }) end end
			done(err or e)
		end)
	end
	if g.platform == "xbox360" then
		with_x360(function(list, e)
			local hits = {}
			for _, it in ipairs(list or {}) do
				local s = loose_match(qw, it.title)
				if s then hits[#hits + 1] = { it = it, s = s } end
			end
			table.sort(hits, function(a, b) return a.s > b.s end)
			for i = 1, math.min(#hits, 24) do add({ url = x360_url(hits[i].it.id), title = hits[i].it.title, source = "x360db" }) end
			wikipedia(e)
		end)
	elseif LIBRETRO[g.platform] then
		with_list(g.platform, function(l, e)
			local hits = {}
			for _, n in ipairs(l and l.names or {}) do
				local s = loose_match(qw, n)
				if s then hits[#hits + 1] = { n = n, s = s * 100 + release_score(n, g.file or "") } end
			end
			table.sort(hits, function(a, b) return a.s > b.s end)
			for i = 1, math.min(#hits, 24) do add({ url = libretro_url(g.platform, hits[i].n), title = hits[i].n, source = "libretro" }) end
			wikipedia(e)
		end)
	else
		steam_search(query, function(found, e)
			for i, f in ipairs(found) do
				if i > 8 then break end
				add({ url = f.urls[1], title = f.title, source = f.source })
				add({ url = f.urls[3], title = f.title, source = f.source .. " banner" })
			end
			gog_search(query, function(more, e2)
				for _, f in ipairs(more) do if loose_match(qw, f.title) then add({ url = f.urls[1], title = f.title, source = f.source }) end end
				wikipedia(e or e2)
			end)
		end)
	end
end

function C.pick(g, url)
	C.picks[g.id] = url
	local f = io.open(PICKS, "w")
	if not f then return false end
	for id, u in pairs(C.picks) do f:write(id, "\t", u, "\n") end
	f:close()
	return true
end

function C.load()
	local f = io.open(PICKS, "r")
	if not f then return end
	for line in f:lines() do
		local id, u = line:match("^(.-)\t(.+)$")
		if id then C.picks[id] = u end
	end
	f:close()
end

return C
