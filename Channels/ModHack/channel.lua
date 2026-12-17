-- ModHack: download game mods and ROM hacks.
--
-- Catalog: each source repo's Games/ folder (sources.txt, same format as the Channel Shop; one GitHub
-- tree call per source, cached in SAVE_DIR/cache so the catalog also shows offline; a folder path there
-- = a checkout read from disk, to try a catalog before pushing it). Games/ holds
-- everything Saber knows about a game in one folder (its ids, its info, Saber's preconfig.lua, its
-- mods); ModHack reads the ids / info / art and the mods/ folder, see MODS.md:
--
--   Games/<platform>/<Game>/gameids.txt      serials / ROM names / CRC32s / titles the game matches
--   Games/<platform>/<Game>/game.ini         optional: name, description, image (web URL, fetched on demand, never saved)
--   Games/<platform>/<Game>/thumbnail.*      optional art (also cover.*)
--   Games/<platform>/<Game>/mods/<soft|hard>/<Mod>/mod.ini    name, author, version, description,
--                                           url (external download), file, homepage, crc
--   .../<Mod>/install.lua                    optional install script (MODS.md); the table it returns
--                                           may also hold the mod.ini fields, so it can replace mod.ini
--   .../<Mod>/...                            any other files (a soft mod's mod.lua, a patch...)
--   Games/<platform>/<Game>/mods/port/<Name>/    a PORT: a new app that runs on <Game>'s files (a recompilation,
--                                           a source port, an engine mix...); mod.ini adds requires, github, asset, exe
--
-- Older source repos with the catalog in Channels/ModHack/mods/<platform>/<Game>/<soft|hard>/<Mod>/
-- are still read (LEGACY_ROOT).
--
-- SOFT mods live apart from the game, in APP/mods/<platform>/<Game>/<Mod>/, and Saber loads them when
-- the game starts (the game's Mods menu turns them on / off). HARD mods change the game's own files
-- (ROM patches, files dropped into a PC game folder); ModHack recommends a full copy of the game,
-- under another name, before one is installed, and keeps backups of what it changes in place.
-- PORTS are new apps that use a game's files without changing them: each is listed on the page of every
-- game it uses (its catalog game + mod.ini requires=) and installs as its own game in Saber's library,
-- GAMES_DIR/<Name>/ (_Saber/saber.ini from mod.ini exe= / args= / workdir=, its app.lua as _Saber/app.lua,
-- _Saber/sources.ini = where the games it uses are). An update only replaces the files the new package
-- ships, so saves and data kept in the folder stay; github= / asset= fetch the latest release.
-- A game is listed only when mods were found for it: catalog mods / ports, or a site's count (sites that
-- find games by name are asked in the background: the game's page, then its first page of mods).
--
-- Installs run as a coroutine resumed once per frame (modkit.lua's K.step() yields), so downloads,
-- copies and patches never freeze Saber. What ModHack installed is in SAVE_DIR/installed.txt.
--
-- SITES (sites/*.lua, MODS.md): mod sites browsed live (GameBanana...). A site script lists the games
-- it covers (merged into the catalog by platform + ids, or added as new games), and pages / details /
-- archive contents of their mods; it runs in a coroutine (s.get / s.json wait without freezing). How a
-- downloaded mod is installed is ModHack's, by platform (installers.lua): Switch mods are found in any
-- of the usual layouts and installed as soft mods, Wii mods become Riivolution patches (soft mods Dolphin
-- applies at boot), cartridge hacks patch the ROM as hard mods.
-- DEG Mods (sites/degmods.lua, Nostr over WebSocket) adds the PC games it has mods for (discover());
-- PC mods are copied into the game's folder as hard mods (installers.lua pcfiles).
-- Sites that search their own games (find_game: ModDB, mod.io, AyakaMods) get a Browse button on every
-- game of their platforms in the library; the site's page for it is looked up in the background (cnt.probe). Site settings
-- (an API key, a login cookie) are kept in SAVE_DIR/sites.ini and asked for when a site needs them.
-- Adult-only mods (site items / details marked nsfw) are filtered by the NSFW dropdown (Hide NSFW / Show All /
-- Show Only NSFW; 18+ prompt, SAVE_DIR/settings.ini); Hide mod drops a mod from the lists (SAVE_DIR/hidden.txt,
-- HIDDEN tab to unhide).
-- .7z / .rar downloads are unpacked by 7-Zip (if installed; else 7zr.exe on request) or Windows' tar.

local K = dofile(CHANNEL_DIR .. "/modkit.lua")
local I = dofile(CHANNEL_DIR .. "/installers.lua")

local DEFAULT_SOURCES = { "StudioSyndiCatCaius/SaberLauncherPlugins@main" }
local ROOT = "Games/"                          -- Games/<platform>/<Game>/mods/<soft|hard>/<Mod>/
local LEGACY_ROOT = "Channels/ModHack/mods/"   -- <platform>/<Game>/<soft|hard>/<Mod>/ (older repos)
local MODS_DIR = SABER_DIR .. "/mods"
local STAGE = SAVE_DIR .. "/stage"
local CACHE = SAVE_DIR .. "/cache"
local SCRIPTS = SAVE_DIR .. "/scripts"   -- install.lua of installed mods, for Remove
local BACKUPS = SAVE_DIR .. "/backups"   -- files a hard mod replaced in place
local REGISTRY = SAVE_DIR .. "/installed.txt"
local COPYING = SAVE_DIR .. "/copying.txt" -- a game copy in progress (removed on the next start if left)
local TOOLS = SAVE_DIR .. "/tools"       -- 7zr.exe, when the player let ModHack fetch it
local SEVEN_ZR_URL = "https://www.7-zip.org/a/7zr.exe"
local WORKERS = 4

local PLATFORMS = {
	pc = "PC", ps1 = "PlayStation", ps2 = "PlayStation 2", ps3 = "PlayStation 3", psp = "PSP",
	nes = "NES", snes = "Super Nintendo", n64 = "Nintendo 64", gc = "GameCube", wii = "Wii", switch = "Switch",
	gb = "Game Boy", gbc = "Game Boy Color", gba = "Game Boy Advance", nds = "Nintendo DS",
	["3ds"] = "Nintendo 3DS", md = "Mega Drive", sms = "Master System", gg = "Game Gear",
	dc = "Dreamcast", pce = "PC Engine", a2600 = "Atari 2600",
}

local IMAGE_EXTS = { png = true, jpg = true, jpeg = true, webp = true, bmp = true, gif = true }
local HIDDEN_FILES = { ["install.lua"] = true } -- repo files that don't get copied into a soft mod

local games = {}     -- catalog games, sorted by name
local mods_by = {}   -- mod key -> mod
local registry = {}  -- mod key -> record (installed.txt)
local library = {}   -- Library_Games() + Drive_Games() (e.drive = true: on Home, a drive or an inserted disc)
local state = "idle" -- idle | loading | ready
local message = nil
local pending = 0
local notice = nil

local tab = 1
local platform = nil -- sidebar filter (nil = all)
local query = ""
local game_page = nil
local mod_page = nil
local pick = nil      -- the "Install to Game..." popup: { mod, targets, step = game | how | name, target, name, size }
local art_cache = {}  -- library game root -> its card art path (false = none)
local want_focus = nil -- widget id to focus after this frame (page changes)
local job = nil       -- the running install / remove: { mod, co, phase, frac, title }
local sites = {}      -- sites/*.lua: { id, name, def }
local site_mods = {}  -- mod key -> a site mod opened this session
local browse = nil    -- the site browser page: { src, g, items, page, more, loading, gen, search, typed, sort, cat, cats, subs, open }
local tasks = {}      -- background coroutines (site calls): { co, done }
-- site mod counts for the tiles: map = "<site>/<site game id>" -> { n, t } (cache/counts.txt, a day);
-- busy = a count being asked; failed = keys a site couldn't count this session
local cnt = { map = nil, busy = false, failed = {}, file = CACHE .. "/counts.txt", ttl = 24 * 3600 }
local ask_text = nil  -- the one-line input popup: { title, help, text, placeholder, url, url_label, note, save }
local open_site_setting -- (site settings, below)
local file_pick = nil -- site mod whose "Which file?" menu is open
local nsfw_mode = "hide" -- adult-only mods: "hide" (default) | "all" | "only" (settings.ini nsfw=)
local drop = nil         -- the open dropdown: { id, r (its button), items, cur, pick }
local hidden = {}       -- mod key (or "game:" .. game key) -> { name, game (catalog key), art }: hidden.txt
local favorites = {}    -- game key -> true: the player's favorite games (favorites.txt), listed first
local game_sort = 1     -- the game grid's order: GAME_SORTS index (settings.ini sort=)
-- the player's choices (prefs section): its files and functions, one table (Lua allows 200 locals here)
local P = { SETTINGS = SAVE_DIR .. "/settings.ini", HIDDEN = SAVE_DIR .. "/hidden.txt", FAVORITES = SAVE_DIR .. "/favorites.txt" }
-- site settings / lookups (kept in P: the main chunk is at Lua's 200-locals limit)
P.SITE_INI = SAVE_DIR .. "/sites.ini"            -- [site id] key = value (API keys, cookies)
P.SITE_GAMES = CACHE .. "/site_games.ini"        -- [site id] <platform>/<name> = what find_game found
P.SITE_MISS_DAYS = 3                             -- a game a site didn't have is looked up again after this
local GAME_SORTS = { { id = "az", name = "A to Z" }, { id = "mods", name = "Most mods" }, { id = "za", name = "Z to A" } }
P.TAB_FOCUS = { "games", "games", "saber_mods", "sites", "installed", "hidden" } -- the widget each tab focuses
P.SITES_TAB = 4
-- ports (mods/port/): new apps built on games' files, installed as their own game in GAMES_DIR
P.ports = {}           -- catalog ports (also in mods_by, and in the mods of every game they use)
P.all_games = {}       -- catalog key (lower case) -> game, also those loading_done leaves out (no mods)
P.tags = {}            -- port key -> the latest release tag of its github= repo (false = asking / unknown)
P.GAMES = GAMES_DIR or (SABER_DIR .. "/games") -- Saber's library folder (ports go there)
P.BIG_ZIP = 200 * 1024 * 1024 -- bigger .zip downloads unpack with Windows' tar.exe, in the background
P.checking = 0         -- games of the tab whose mod count isn't known yet (tab_games)

local has_library = Library_Games ~= nil

-- ---------------------------------------------------------------------------
-- helpers

local function say(text) notice = { text = text, ["until"] = Time() + 5 } end

local function safe(s) return (s:gsub("[^%w%-_%.]", "_")) end

local function url_encode(s)
	return (s:gsub("[^%w%-%._~/]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function raw_url(src, path)
	if src.dir then return src.dir .. "/" .. path end -- a local source: the file itself
	return string.format("https://raw.githubusercontent.com/%s/%s/%s/%s", src.owner, src.repo, src.branch, url_encode(path))
end

local function human_size(n)
	if not n or n <= 0 then return nil end
	if n >= 1024 ^ 3 then return string.format("%.1f GB", n / 1024 ^ 3) end
	if n >= 1024 ^ 2 then return string.format("%.1f MB", n / 1024 ^ 2) end
	return string.format("%d KB", math.max(1, math.floor(n / 1024 + 0.5)))
end

local function platform_name(p) return PLATFORMS[p] or p:upper() end

local function parse_source(line)
	line = line:gsub("#.*$", ""):match("^%s*(.-)%s*$")
	if line == "" then return nil end
	-- a folder on this PC (a repo's checkout: D:\Github\SaberLauncherPlugins), read from disk, to try a
	-- catalog before pushing it
	if line:match("^%a:[/\\]") or line:match("^[/\\][/\\]") then
		local dir = line:gsub("\\", "/"):gsub("/+$", "")
		return { dir = dir, id = dir, branch = "local" }
	end
	local branch = line:match("@([%w%-%._/]+)$")
	line = line:gsub("@[%w%-%._/]+$", "")
	line = line:gsub("^https?://github%.com/", ""):gsub("%.git$", ""):gsub("/+$", "")
	local owner, repo, rest = line:match("^([^/]+)/([^/]+)(.*)$")
	if not owner then return nil end
	branch = branch or rest:match("^/tree/(.+)$") or "main"
	return { owner = owner, repo = repo, branch = branch, id = owner .. "/" .. repo }
end

local function load_sources()
	local list = {}
	for line in (K.read(CHANNEL_DIR .. "/sources.txt") or ""):gmatch("[^\r\n]+") do
		local s = parse_source(line)
		if s then list[#list + 1] = s end
	end
	if #list == 0 then
		for _, l in ipairs(DEFAULT_SOURCES) do list[#list + 1] = parse_source(l) end
	end
	return list
end

-- Waits (yielding frames) until fn() returns something.
local function wait_for(fn)
	while true do
		local v = fn()
		if v ~= nil then return v end
		coroutine.yield()
		K.slice_begin()
	end
end

-- An error's message without the "file:line: " in front.
local function clean_err(err) return (tostring(err):gsub("^[^\n]-%.lua:%d+: ", "")) end

-- Loads a web page / API answer into memory (in a coroutine, waits): the body; raises on failure.
local function web_get(url, headers)
	local res = nil
	Http_Get(url, function(ok, body, code) res = { ok = ok, body = body, code = code } end, headers)
	res = wait_for(function() return res end)
	if not res.ok then error("Couldn't load " .. url .. " (" .. tostring(res.code or res.body or "no answer") .. ")", 0) end
	return res.body
end

local function web_json(url, headers)
	local v = Json_Decode(web_get(url, headers))
	if v == nil then error(url .. " didn't answer with JSON", 0) end
	return v
end

-- Downloads a file (in a coroutine, waits; on_progress(frac) while it runs): path; raises on failure.
local function fetch_file(url, path, on_progress)
	Make_Dir(K.dir_of(path))
	local ok, err = Download(url, path)
	if not ok then error("Couldn't download " .. url .. ": " .. tostring(err), 0) end
	local st = wait_for(function()
		local s = Download_Status(path)
		if on_progress and s and s.total and s.total > 0 then on_progress(s.got / s.total) end
		if not s or s.state == "done" or s.state == "failed" then return s or false end
	end)
	if not st or st.state ~= "done" then error("Couldn't download " .. url .. ": " .. tostring(st and st.error or "cancelled"), 0) end
	return path
end

-- One URL query value.
local function encode(s)
	return (tostring(s):gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = "\"", apos = "'", nbsp = " ", ndash = "-", mdash = "-",
	hellip = "...", rsquo = "'", lsquo = "'", rdquo = "\"", ldquo = "\"" }

local function utf8_char(n)
	local ok, c = pcall(utf8.char, tonumber(n) or 63)
	return ok and c or "?"
end

-- A site's HTML text as plain paragraphs ("\n" separated).
local function html_text(s)
	s = tostring(s or ""):gsub("\r", "")
	s = s:gsub("<%s*[bB][rR]%s*/?>", "\n")
	s = s:gsub("<%s*/%s*[pP]%s*>", "\n\n"):gsub("<%s*/?%s*[hH]%d[^>]*>", "\n\n"):gsub("<%s*/%s*[dD][iI][vV]%s*>", "\n")
	s = s:gsub("<%s*[lL][iI][^>]*>", "\n- ")
	s = s:gsub("<[^>]*>", "")
	s = s:gsub("&#[xX](%x+);", function(h) return utf8_char(tonumber(h, 16)) end)
	s = s:gsub("&#(%d+);", utf8_char)
	s = s:gsub("&(%a+);", function(e) return ENTITIES[e:lower()] end)
	s = s:gsub("\194\160", " "):gsub("[ \t]+", " "):gsub(" *\n *", "\n"):gsub("\n\n\n+", "\n\n")
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A WebSocket request / answer (in a coroutine, waits; Saber's Ws_Exchange, opts as there): the messages
-- the server sent. On failure raises, or with opts.partial returns what did arrive and the error.
local function web_ws(url, send, opts)
	if not Ws_Exchange then error("This needs a newer Saber (Ws_Exchange). Update Saber and try again.", 0) end
	local res = nil
	Ws_Exchange(url, send, function(ok, a, b) res = { ok = ok, a = a, b = b } end, opts)
	res = wait_for(function() return res end)
	if res.ok then return res.a end
	if opts and opts.partial then return res.b or {}, tostring(res.a) end
	error("Couldn't reach " .. url .. " (" .. tostring(res.a) .. ")", 0)
end

-- A game name for comparing: lower case, no (tm) / (r) / (c) or "(2016)"-style years, "&" = "and",
-- letters and digits only, single spaces, no leading "the".
function P.title_words(s)
	s = tostring(s or ""):lower()
	s = s:gsub("\226\132\162", ""):gsub("\194\174", ""):gsub("\194\169", ""):gsub("%(%d%d%d%d%)", ""):gsub("&", " and ")
	s = s:gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^the ", "")
	return s
end

-- The candidate ({name = ...}) that is the game called `title`: the same name, else the shortest name
-- that starts with it ("the witcher 3" -> "The Witcher 3: Wild Hunt"), else the longest one it starts
-- with ("Half-Life 2 GOTY" -> "Half-Life 2"). nil when none is close.
function P.best_match(title, cands)
	local want = P.title_words(title)
	if want == "" then return nil end
	local longer, shorter
	for _, c in ipairs(cands or {}) do
		local n = P.title_words(c.name)
		if n == want then return c end
		if n ~= "" and n:sub(1, #want + 1) == want .. " " and (not longer or #n < #P.title_words(longer.name)) then longer = c end
		if n ~= "" and want:sub(1, #n + 1) == n .. " " and (not shorter or #n > #P.title_words(shorter.name)) then shorter = c end
	end
	return longer or shorter
end


-- A site's setting (sites.ini), nil when not set.
function P.site_setting(site, key)
	local v = Ini_Get(P.SITE_INI, site.id, key)
	if v and v ~= "" then return v end
end

-- The site's description of a setting ({ key, name, help, url }).
function P.setting_def(site, key)
	for _, st in ipairs(type(site.def.settings) == "table" and site.def.settings or {}) do
		if st.key == key then return st end
	end
	return { key = key, name = key }
end

-- What a site script's functions get as `s` (MODS.md, sites); one per site (its cache folder, its
-- settings: s.setting(key), and s.need(key, text), which stops with an error the browser turns into an
-- "Enter <setting>" card).
local function site_ctx(site)
	if site.ctx then return site.ctx end
	local dir = CACHE .. "/sites/" .. site.id
	site.ctx = {
		get = web_get, json = web_json, ws = web_ws, decode = Json_Decode, encode = encode, html_text = html_text,
		norm = P.title_words, best_match = P.best_match,
		step = K.step,
		-- small files of the site's own, kept between sessions (SAVE_DIR/cache/sites/<site>/<name>)
		cache_read = function(name) return K.read(dir .. "/" .. safe(name)) end,
		cache_write = function(name, text) return K.write(dir .. "/" .. safe(name), text) end,
		cache_age = function(name) -- seconds since it was written, nil = none
			local t = K.read(dir .. "/" .. safe(name) .. ".time")
			return t and (os.time() - (tonumber(t) or 0)) or nil
		end,
		cache_stamp = function(name) return K.write(dir .. "/" .. safe(name) .. ".time", tostring(os.time())) end,
		log = function(text) saber.log("ModHack " .. site.id .. ": " .. tostring(text)) end,
		site = site.id,
		setting = function(key) return P.site_setting(site, key) end,
		need = function(key, text) error({ need = key, text = text }, 0) end,
	}
	return site.ctx
end

-- An error's text, s.need's tables too.
function P.err_text(e)
	if type(e) == "table" then return tostring(e.text or ("needs " .. tostring(e.need))) end
	return clean_err(e)
end

-- Runs fn in a coroutine resumed every frame (pump_tasks); done(ok, result_or_error) when it ends.
local function spawn(fn, done)
	tasks[#tasks + 1] = { co = coroutine.create(fn), done = done }
end

local function pump_tasks()
	for i = #tasks, 1, -1 do
		local t = tasks[i]
		K.slice_begin()
		local ok, res = coroutine.resume(t.co)
		if not ok or coroutine.status(t.co) == "dead" then
			table.remove(tasks, i)
			if not ok then saber.log("ModHack: " .. P.err_text(res)) end
			if t.done then t.done(ok, ok and res or (type(res) == "table" and res or clean_err(res))) end
		end
	end
end

-- ---------------------------------------------------------------------------
-- registry: key \t sig \t type \t target \t copy \t game title \t mod name \t made_game_dir \t release tag

local REG_FIELDS = { "sig", "type", "target", "copy", "title", "name", "made_dir", "tag" }

local function load_registry()
	registry = {}
	for line in (K.read(REGISTRY) or ""):gmatch("[^\r\n]+") do
		local parts = {}
		for f in (line .. "\t"):gmatch("([^\t]*)\t") do parts[#parts + 1] = f end
		if parts[1] and parts[1] ~= "" then
			local r = {}
			for i, k in ipairs(REG_FIELDS) do r[k] = parts[i + 1] or "" end
			registry[parts[1]] = r
		end
	end
end

local function save_registry()
	local keys = {}
	for k in pairs(registry) do keys[#keys + 1] = k end
	table.sort(keys)
	local out = {}
	for _, k in ipairs(keys) do
		local row = { k }
		for _, f in ipairs(REG_FIELDS) do row[#row + 1] = (registry[k][f] or ""):gsub("[\t\r\n]", " ") end
		out[#out + 1] = table.concat(row, "\t")
	end
	K.write(REGISTRY, table.concat(out, "\n") .. "\n")
end

-- ---------------------------------------------------------------------------
-- the player's choices: the NSFW filter and game order (settings.ini), hidden mods / games (hidden.txt:
-- key \t name \t game \t art; a game's key is "game:<game key>"), favorite games (favorites.txt)

function P.load_prefs()
	local t = K.ini_parse(K.read(P.SETTINGS) or "")
	nsfw_mode = (t.nsfw == "all" or t.nsfw == "1") and "all" or t.nsfw == "only" and "only" or "hide"
	game_sort = 1
	for i, s in ipairs(GAME_SORTS) do if s.id == t.sort then game_sort = i end end
	favorites = {}
	for line in (K.read(P.FAVORITES) or ""):gmatch("[^\r\n]+") do favorites[line] = true end
	hidden = {}
	for line in (K.read(P.HIDDEN) or ""):gmatch("[^\r\n]+") do
		local key, name, game, art = line:match("^([^\t]+)\t([^\t]*)\t?([^\t]*)\t?([^\t]*)")
		if key then hidden[key] = { name = name, game = game, art = art ~= "" and art or nil } end
	end
end

function P.save_hidden()
	local keys = {}
	for k in pairs(hidden) do keys[#keys + 1] = k end
	table.sort(keys)
	local out = {}
	for _, k in ipairs(keys) do
		local h = hidden[k]
		out[#out + 1] = table.concat({ k, h.name or "", h.game or "", h.art or "" }, "\t"):gsub("[\r\n]", " ")
	end
	K.write(P.HIDDEN, table.concat(out, "\n") .. "\n")
end

function P.save_settings()
	K.write(P.SETTINGS, "; ModHack's settings\r\n; nsfw = hide | all | only\r\nnsfw=" .. nsfw_mode ..
		"\r\n; sort = az | mods | za (the game grid)\r\nsort=" .. GAME_SORTS[game_sort].id .. "\r\n")
end

function P.set_nsfw(mode)
	nsfw_mode = mode
	P.save_settings()
end

function P.set_game_sort(i)
	game_sort = i
	P.save_settings()
end

local function is_favorite(g) return favorites[g.key] == true end

function P.toggle_favorite(g)
	favorites[g.key] = not favorites[g.key] or nil
	local keys = {}
	for k in pairs(favorites) do keys[#keys + 1] = k end
	table.sort(keys)
	K.write(P.FAVORITES, table.concat(keys, "\n") .. "\n")
	return favorites[g.key] == true
end

-- Something marked adult only (or not) passes the NSFW filter.
local function nsfw_ok(adult)
	if nsfw_mode == "all" then return true end
	if nsfw_mode == "only" then return adult and true or false end
	return not adult
end

local function is_hidden(key) return hidden[key] ~= nil end

local function hide_mod(m)
	hidden[m.key] = { name = m.name, game = m.game and m.game.key or "", art = type(m.art) == "string" and m.art or nil }
	P.save_hidden()
end

local function unhide_mod(key)
	hidden[key] = nil
	P.save_hidden()
end

local function game_hidden(g) return hidden["game:" .. g.key] ~= nil end

function P.hide_game(g)
	hidden["game:" .. g.key] = { name = g.name, game = g.key, art = type(g.art) == "string" and g.art or nil }
	P.save_hidden()
end

-- A site list item is shown: not hidden, and passes the NSFW filter.
local function item_shown(it, key)
	if not nsfw_ok(it.nsfw) then return false end
	return not hidden[key]
end

-- ---------------------------------------------------------------------------
-- library

-- "My games" = the GAMES tab's games and the games on Home right now (inserted discs, ROMs and
-- _Saber games on USB / SD drives: Drive_Games, newer Sabers).
local function refresh_library()
	library = has_library and (Library_Games() or {}) or {}
	if Drive_Games then
		for _, e in ipairs(Drive_Games() or {}) do
			e.drive = true
			library[#library + 1] = e
		end
	end
	art_cache = {}
end

-- What the drives hold, to notice a disc / drive coming or going while the channel is open.
function P.drives_sig()
	if not Drive_Games then return "" end
	local roots = {}
	for _, e in ipairs(Drive_Games() or {}) do roots[#roots + 1] = tostring(e.root) .. "|" .. tostring(e.serial) end
	table.sort(roots)
	return table.concat(roots, "\n")
end

local function matches(g, e)
	if g.platform == "pc" then
		if e.platform ~= "" or e.kind == "rom" then return false end
	elseif e.platform ~= g.platform then
		return false
	end
	-- e.exe: a PC game's exe file name ("swkotor2.exe"), matched with and without ".exe"
	local keys = { e.serial, e.file, e.crc, e.title, K.base_of(e.root or ""), e.exe, e.exe and K.stem_of(e.exe) }
	for i = 1, 7 do -- (may hold nils: no ipairs)
		local v = keys[i]
		if v and v ~= "" and g.ids[v:lower()] then return true end
	end
	-- a site game's name, punctuation aside (g.norm: attach_site_game)
	if g.norm and e.title and e.title ~= "" and g.norm[(e.title:lower():gsub("[^%w]", ""))] then return true end
	-- a site game's own test (match = function(e)), for games ids can't pin down
	for _, fn in ipairs(g.matchers or {}) do
		local ok, yes = pcall(fn, e)
		if ok and yes then return true end
	end
	return false
end

-- The library games a catalog game matches.
local function owned(g)
	local out = {}
	for _, e in ipairs(library) do
		if matches(g, e) then out[#out + 1] = e end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- status

-- The APP/mods/<platform>/<Game> folder soft mods of g go to: an existing one whose gameids.txt lists
-- the game (so mods merge with a hand-made folder and Saber doesn't load two copies), else a new one.
local soft_dirs = {}

local function soft_game_dir(g)
	if soft_dirs[g.key] then return soft_dirs[g.key] end
	local base = MODS_DIR .. "/" .. g.platform
	for _, d in ipairs(List_Dirs(base) or {}) do
		for line in (K.read(base .. "/" .. d .. "/gameids.txt") or ""):gmatch("[^\r\n]+") do
			local id = line:match("^%s*(.-)%s*$")
			if id ~= "" and not id:match("^#") and g.ids[id:lower()] then
				soft_dirs[g.key] = base .. "/" .. d
				return soft_dirs[g.key]
			end
		end
	end
	return base .. "/" .. K.clean_name(g.name) -- not cached: the ids may still be loading
end

local function soft_dir(m)
	local r = registry[m.key]
	if r and r.target ~= "" then return r.target end
	return soft_game_dir(m.game) .. "/" .. m.folder
end

-- The folder a soft mod (APP/mods/...) or a port (GAMES_DIR/<its name>/) lives in; nil for hard mods.
function P.home(m)
	if m.type == "soft" then return soft_dir(m) end
	if m.type ~= "port" then return nil end
	local r = registry[m.key]
	if r and r.target ~= "" then return r.target end
	return P.GAMES .. "/" .. K.clean_name(m.name)
end

-- The games a port uses: its catalog game first, then mod.ini requires= (catalog keys, as
-- "pc/sw - jedi academy", or game names; anything else, "Movie Duels", is kept as written).
-- -> { {name, game (nil for a plain name)} ... }; cached once the catalog is in.
function P.port_uses(m)
	if m.uses then return m.uses end
	local out = { { name = m.game.name, game = m.game } }
	for item in (m.requires or ""):gmatch("[^,]+") do
		item = item:match("^%s*(.-)%s*$")
		if item ~= "" then
			local g = P.all_games[item:lower()]
			if not g then
				local want = P.title_words(item)
				for _, have in pairs(P.all_games) do
					if P.title_words(have.name) == want then g = have break end
				end
			end
			out[#out + 1] = { name = g and g.name or item, game = g }
		end
	end
	if state == "ready" then m.uses = out end
	return out
end

function P.uses_text(m)
	local names = {}
	for _, u in ipairs(P.port_uses(m)) do names[#names + 1] = u.name end
	return table.concat(names, " + ")
end

-- The catalog games a port uses that aren't in the library or on a drive (plain names can't be told).
function P.port_missing(m)
	local out = {}
	for _, u in ipairs(P.port_uses(m)) do
		if u.game and #owned(u.game) == 0 then out[#out + 1] = u.name end
	end
	return out
end

-- Where a library game's files are: a ROM's file, a PC game's exe (saber.ini exe=, absolute or in
-- its folder), else its folder. -> path, folder (backslashes)
function P.source_path(e)
	local function wp(p) return (p:gsub("/", "\\")) end
	if e.rom and e.rom ~= "" then return wp(e.rom), wp(K.dir_of(e.rom)) end
	local exe = e.saber and e.saber ~= "" and K.ini_parse(K.read(e.saber .. "/saber.ini") or "").exe or nil
	if exe and exe ~= "" then
		local p = wp(exe:match("^%a:[/\\]") and exe or (e.root .. "/" .. exe))
		return p, K.dir_of(p)
	end
	return wp(e.root), wp(e.root)
end

-- The games a port uses that the player has (a library copy before one on a drive): what ctx.sources
-- and _Saber/sources.ini hold. -> { {key, name, title, path, dir, entry} ... }
function P.port_sources(m)
	local out = {}
	for _, u in ipairs(P.port_uses(m)) do
		local mine = u.game and owned(u.game) or {}
		local e = mine[1]
		for _, x in ipairs(mine) do if not x.drive then e = x break end end
		if e then
			local p, dir = P.source_path(e)
			out[#out + 1] = { key = u.game.key, name = u.game.name, title = e.title, path = p, dir = dir, entry = e }
		end
	end
	return out
end

-- Asks a port's github= repo for its latest release, once a session (status: "update" when it's newer
-- than the installed one; mod page: Release; its download size when mod.ini has none).
function P.check_tag(m)
	if not m.github or not m.asset or P.tags[m.key] ~= nil or not Online() then return end
	P.tags[m.key] = false
	spawn(function() return P.github_release(m.github, m.asset) end, function(ok, a)
		P.tags[m.key] = ok and type(a) == "table" and a.tag or false
		if P.tags[m.key] and not m.dl_size then m.dl_size = tonumber(a.size) end
	end)
end

-- available | installed | update | local (in APP/mods but not from ModHack) | busy
local function status(m)
	if job and job.mod == m then return "busy" end
	local r = registry[m.key]
	if m.src then -- a site mod: installed = installed by ModHack (it picks a free folder name)
		if not r then return "available" end
		if m.type == "soft" and not Exists(soft_dir(m)) then return "available" end
	elseif P.home(m) then
		local here = Exists(P.home(m))
		if here and not r then return "local" end
		if not here then return "available" end
	elseif not r then
		return "available"
	end
	if m.sig ~= "" and r.sig ~= m.sig then return "update" end
	-- a port's repo has a newer release than the one installed (P.check_tag)
	if m.github and (r.tag or "") ~= "" and P.tags[m.key] and P.tags[m.key] ~= r.tag then return "update" end
	return "installed"
end

local function badge(m)
	local st = status(m)
	if st == "update" then return "Update" end
	if st == "installed" then return "Installed" end
	if st == "local" then return "On this PC" end
	return m.type == "hard" and "HARD" or m.type == "port" and "PORT" or "SOFT"
end

-- ---------------------------------------------------------------------------
-- mod counts for the game tiles' bubbles


function cnt.load()
	cnt.map = {}
	for line in (K.read(cnt.file) or ""):gmatch("[^\r\n]+") do
		local key, n, t = line:match("^([^\t]+)\t(%d+)\t(%d+)$")
		if key then cnt.map[key] = { n = tonumber(n), t = tonumber(t) } end -- older than ttl: used while asked again
	end
end

function cnt.save()
	local out = {}
	for key, c in pairs(cnt.map) do out[#out + 1] = key .. "\t" .. c.n .. "\t" .. c.t end
	table.sort(out)
	K.write(cnt.file, table.concat(out, "\n") .. "\n")
end

-- A site that finds games by name (find_game: every library game of its platforms): looks the game up
-- (P.site_lookup, cached), then asks for its first page of mods: how many it has (the site's total, else
-- that page's). No page for the game = 0; an error (a missing API key...) = not known this session.
function cnt.probe(x, key)
	if cnt.busy or cnt.failed[key] or not Online() then return end
	cnt.busy = true
	P.site_lookup(x, function(found, _, raw)
		if not found then
			cnt.busy = false
			if raw then cnt.failed[key] = true return end
			cnt.map[key] = { n = 0, t = os.time() }
			cnt.save()
			return
		end
		spawn(function() return x.site.def.list(site_ctx(x.site), x.game, { page = 1, search = "" }) end, function(ok, res)
			cnt.busy = false
			if not ok or type(res) ~= "table" then cnt.failed[key] = true return end
			cnt.map[key] = { n = math.floor(tonumber(res.total) or #(type(res.items) == "table" and res.items or {})), t = os.time() }
			cnt.save()
		end)
	end)
end

-- Asks the site (its optional count(s, game)) for the game's number of mods, one game at a time.
function cnt.want(src, key)
	if cnt.busy or cnt.failed[key] then return end
	cnt.busy = true
	spawn(function() return src.site.def.count(site_ctx(src.site), src.game) end, function(ok, n)
		cnt.busy = false
		n = ok and tonumber(n) or nil
		if not n then cnt.failed[key] = true return end
		cnt.map[key] = { n = math.floor(n), t = os.time() }
		cnt.save()
	end)
end

-- How many mods (and ports) the game has that the NSFW filter lets through, as far as known yet: the
-- catalog's, a site's count given with its game (DEG Mods: count + adult), else the site's count()
-- (GameBanana: one small request per game) or, for sites that find games by name, cnt.probe; those
-- are kept in counts.txt and asked again after a day (the old count meanwhile). They can't tell adult
-- ones, so "only" skips them. -> count, known (false: a count is still being asked for)
-- One site's count for its game (x = an entry of g.sites), through the NSFW filter. -> n | nil (the site
-- can't tell, or not known yet), pending (true while it's being asked for)
local function site_count(x)
	if not cnt.map then cnt.load() end
	local sg = x.game
	if tonumber(sg.count) then
		local all, adult = tonumber(sg.count), tonumber(sg.adult) or 0
		return nsfw_mode == "all" and all or nsfw_mode == "only" and adult or all - adult, false
	end
	if type(x.site.def.count) ~= "function" and not sg.lookup then return nil, false end
	if nsfw_mode == "only" then return 0, false end -- it can't tell adult ones
	local key = sg.lookup and (x.site.id .. "/find/" .. sg.platform .. "/" .. P.title_words(sg.search))
		or (x.site.id .. "/" .. tostring(sg.site_id or sg.name))
	local c = cnt.map[key]
	if not c or os.time() - c.t > cnt.ttl then
		if sg.lookup then cnt.probe(x, key) else cnt.want(x, key) end
	end
	return c and c.n or nil, not c and not cnt.failed[key]
end

local function mod_count(g)
	local n = nsfw_mode == "only" and 0 or #g.mods
	local known = true
	for _, x in ipairs(g.sites or {}) do
		local c, pending = site_count(x)
		n = n + (c or 0)
		if pending then known = false end
	end
	return n, known
end

-- Whether a game's site has mods for it: not when its count is known to be 0 (unknown counts count).
function P.has_mods(x)
	local c = site_count(x)
	return c == nil or c > 0
end

local function installed_count(g)
	local n = 0
	for _, m in ipairs(g.mods) do
		local st = status(m)
		if st == "installed" or st == "update" then n = n + 1 end
	end
	for k in pairs(registry) do -- site mods (site_key)
		local plat, gid = k:match("^@[^/]+/([^/]+)/([^/]+)/")
		if plat == g.platform and g.ids[gid] then n = n + 1 end
	end
	return n
end

-- ---------------------------------------------------------------------------
-- catalog

local loading_done

-- Mod metadata comes from mod.ini and / or fields of the table install.lua returns (so a mod can be
-- just an install.lua); mod.ini wins. Kept as two layers since they arrive in any order.
-- (ports: requires = the other games it uses, github = owner/repo, asset = a pattern for its release file)
local MOD_FIELDS = { "name", "author", "version", "description", "url", "file", "homepage", "crc", "size", "image",
	"requires", "github", "asset" }

local function apply_mod_meta(m)
	local ini, script = m.meta.ini, m.meta.script
	local function get(k) return ini[k] or script[k] end
	m.name = get("name") or m.folder
	m.author = get("author") or ""
	m.version = get("version") or ""
	m.description = get("description") or ""
	m.url, m.file, m.homepage = get("url"), get("file"), get("homepage")
	m.crc = get("crc") and get("crc"):lower():gsub("^0x", "") or nil
	m.dl_size = tonumber(get("size"))
	m.requires, m.github, m.asset = get("requires"), get("github"), get("asset")
	local image = get("image")
	if image and image:match("^https?://") then m.art = image else m.art = m.repo_art end
end

-- The metadata fields of an install.lua, read without running its install: the chunk runs with no
-- io / os / Saber API (only string / table / math...), so browsing the catalog can't touch any files.
-- This only keeps catalog browsing side-effect free; the script gets the full API when it installs.
local SANDBOX = { "string", "table", "math", "utf8", "pairs", "ipairs", "next", "select", "type", "tostring",
	"tonumber", "assert", "error", "pcall", "rawget", "rawset", "rawequal", "rawlen", "setmetatable", "getmetatable" }

local function script_meta(text)
	local env = {}
	for _, k in ipairs(SANDBOX) do env[k] = _G[k] end
	local fn = load(text or "", "=install.lua", "t", env)
	if not fn then return {} end
	local ok, t = pcall(fn)
	if not ok or type(t) ~= "table" then return {} end
	local out = {}
	for _, k in ipairs(MOD_FIELDS) do
		local v = t[k]
		if k == "description" and type(v) == "table" then -- a list of paragraphs
			local parts = {}
			for _, p in ipairs(v) do if type(p) == "string" then parts[#parts + 1] = p end end
			v = table.concat(parts, "\n")
		end
		if type(v) == "number" then v = tostring(v) end
		if type(v) == "string" and v ~= "" then out[k] = v end
	end
	return out
end

-- <site>.ini keys that are comma-separated lists (layout hints, installers.lua)
local SITE_LIST_KEYS = { romfs_dirs = true, disc_dirs = true, twins = true }

local function use_meta(target, text, kind)
	if kind == "ids" then
		target.id_list = {}
		for line in (text or ""):gmatch("[^\r\n]+") do
			local id = line:match("^%s*(.-)%s*$")
			if id ~= "" and not id:match("^#") then
				target.ids[id:lower()] = true
				target.id_list[#target.id_list + 1] = id
			end
		end
		return
	end
	-- <site>.ini in a game folder (MODS.md, sites): the game's entry on that site
	local site_id = kind:match("^site:(.+)$")
	if site_id then
		local t = K.ini_parse(text)
		for k, v in pairs(t) do
			if SITE_LIST_KEYS[k] then
				local list = {}
				for item in v:gmatch("[^,]+") do
					item = item:match("^%s*(.-)%s*$")
					if item ~= "" then list[#list + 1] = item end
				end
				t[k] = list
			end
		end
		target.site_data = target.site_data or {}
		target.site_data[site_id] = t
		return
	end
	if kind == "script" or kind == "mod" then
		if kind == "script" then
			target.meta.script = script_meta(text)
		else
			local t = K.ini_parse(text)
			target.meta.ini = {}
			for _, k in ipairs(MOD_FIELDS) do if t[k] and t[k] ~= "" then target.meta.ini[k] = t[k] end end
		end
		return apply_mod_meta(target)
	end
	local t = K.ini_parse(text)
	target.name = t.name or target.name
	target.description = t.description or target.description
	-- game.ini image = a web picture: Saber fetches URL images on demand, in memory only (never saved)
	if t.image and t.image:match("^https?://") then target.art = t.image end
end

-- A small catalog file, cached by its blob sha (a changed file has a new sha).
local function fetch_meta(src, f, target, kind)
	if src.dir then return use_meta(target, K.read(src.dir .. "/" .. f.path) or "", kind) end
	local cache = CACHE .. "/meta/" .. safe(f.sha) .. ".txt"
	local text = K.read(cache)
	if text then return use_meta(target, text, kind) end
	if not Online() then return end
	pending = pending + 1
	Http_Get(raw_url(src, f.path), function(ok, body)
		if ok then
			use_meta(target, body, kind)
			K.write(cache, body)
		end
		loading_done()
	end)
end

-- sites/*.lua (MODS.md, sites): each returns { name, games, list, details [, categories, contents, sorts] }.
local function load_sites()
	sites = {}
	local dir = CHANNEL_DIR .. "/sites"
	local names = List_Dir(dir) or {}
	table.sort(names)
	for _, name in ipairs(names) do
		if K.ext_of(name) == "lua" and not name:match("^[_%.]") then
			local fn, err = loadfile(dir .. "/" .. name)
			local ok, def = false, err
			if fn then ok, def = pcall(fn) end
			if ok and type(def) == "table" and type(def.list) == "function" and type(def.details) == "function" then
				sites[#sites + 1] = { id = K.stem_of(name):lower(), name = def.name or K.stem_of(name), def = def }
			else
				saber.log("ModHack: sites/" .. name .. ": " .. (ok and "must return a table with list() and details()" or clean_err(def)))
			end
		end
	end
end

-- Puts each site's games into the catalog. A catalog game with a <site>.ini gets that site, with its
-- own ids / name / art plus the ini's fields (`id` = the game's number on the site, site_id in the
-- site script). A site's own `games` list (optional) is merged by platform + an id in common (or the
-- same name), else added as a new game. g.sites = { {site, game = the site's entry} }.

-- A game name for matching: lower case, letters and digits only ("Fallout: New Vegas" = "falloutnewvegas").
local function norm_name(s) return (tostring(s or ""):lower():gsub("[^%w]", "")) end

-- One game of a site (its `games` list or discover()) into the catalog: merged with the catalog game of the
-- same platform and an id in common or the same name, else added. sg.nsfw marks a game whose mods are all
-- adult only (hidden while the NSFW filter is on). A site entry for the same game replaces the old one.
local function attach_site_game(site, sg)
	local plat = tostring(sg.platform or ""):lower()
	local ids = {}
	for _, id in ipairs(sg.ids or {}) do ids[tostring(id):lower()] = true end
	local name = sg.name and norm_name(sg.name) or nil
	local g = nil
	for _, have in ipairs(games) do
		if have.platform == plat then
			for id in pairs(ids) do if have.ids[id] then g = have end end
			if not g and name and name ~= "" and norm_name(have.name) == name then g = have end
		end
		if g then break end
	end
	-- a site that couldn't tell the platform (sg.guess: a DEG Mods post with no console named) merges
	-- with the game of that name on whichever platform the catalog has it, so it isn't listed twice
	if not g and sg.guess and name and name ~= "" then
		for _, have in ipairs(games) do
			if norm_name(have.name) == name or (have.norm and have.norm[name]) then g = have break end
		end
	end
	if not g and plat ~= "" and sg.name then
		local folder = K.clean_name(sg.name)
		g = { key = plat .. "/" .. folder, platform = plat, folder = folder, name = sg.name, description = "",
			ids = {}, mods = {}, files = {}, nsfw = sg.nsfw and true or nil }
		games[#games + 1] = g
	end
	if not g then return end
	for id in pairs(ids) do g.ids[id] = true end
	-- a site game's own test (match = function(e)), for games ids can't pin down (matches())
	if type(sg.match) == "function" then
		g.matchers = g.matchers or {}
		local have = false
		for _, fn in ipairs(g.matchers) do if fn == sg.match then have = true end end
		if not have then g.matchers[#g.matchers + 1] = sg.match end
	end
	if name and name ~= "" then
		g.norm = g.norm or {}
		g.norm[name] = true
	end
	if not sg.nsfw then g.nsfw = nil end
	if g.description == "" and sg.description then g.description = sg.description end
	g.art = g.art or sg.image
	g.sites = g.sites or {}
	for _, x in ipairs(g.sites) do
		if x.site == site and (x.game == sg or (x.game.name and x.game.name == sg.name)) then
			x.game = sg
			return
		end
	end
	g.sites[#g.sites + 1] = { site = site, game = sg }
end

local function attach_sites()
	for _, site in ipairs(sites) do
		for _, g in ipairs(games) do
			local data = g.site_data and g.site_data[site.id]
			if data then
				local sg = { platform = g.platform, ids = g.id_list or {}, name = g.name, description = g.description,
					image = g.art }
				for k, v in pairs(data) do sg[k] = v end
				sg.site_id = tonumber(data.id) or data.id
				g.sites = g.sites or {}
				g.sites[#g.sites + 1] = { site = site, game = sg }
			end
		end
		for _, sg in ipairs(type(site.def.games) == "table" and site.def.games or {}) do attach_site_game(site, sg) end
		for _, sg in ipairs(site.found or {}) do attach_site_game(site, sg) end
	end
end

-- Games a site found itself (its discover(), run in the background at every refresh): merged like its
-- `games` list. Runs again when the answer comes after the catalog was ready.
local function discover_sites()
	for _, site in ipairs(sites) do
		if type(site.def.discover) == "function" and not site.discovering and Online() then
			site.discovering = true
			spawn(function() return site.def.discover(site_ctx(site)) end, function(ok, list)
				site.discovering = false
				if not ok or type(list) ~= "table" then
					saber.log("ModHack: " .. site.name .. " games: " .. tostring(list))
					return
				end
				site.found = list
				if state ~= "ready" then return end -- loading_done merges them
				for _, sg in ipairs(list) do attach_site_game(site, sg) end
				table.sort(games, function(a, b) return a.name:lower() < b.name:lower() end)
			end)
		end
	end
end

-- Sites that search their own games (find_game + platforms): every library game of those platforms gets
-- their Browse button, on its catalog game or on a new one. The site's page for it is looked up when the
-- player opens it (P.site_lookup).
local function attach_library_sites()
	for _, site in ipairs(sites) do
		local def = site.def
		if type(def.find_game) == "function" and type(def.platforms) == "table" then
			local plats = {}
			for _, p in ipairs(def.platforms) do plats[p] = true end
			for _, e in ipairs(library) do
				local plat = (e.platform == nil or e.platform == "") and "pc" or e.platform
				if plats[plat] and e.title and e.title ~= "" and not (plat == "pc" and e.kind == "rom") then
					local g
					for _, have in ipairs(games) do
						if have.platform == plat and matches(have, e) then g = have break end
					end
					if not g then
						local folder = K.clean_name(e.title)
						g = { key = plat .. "/" .. folder, platform = plat, folder = folder, name = e.title, description = "",
							ids = { [e.title:lower()] = true }, mods = {}, files = {} }
						games[#games + 1] = g
					end
					g.lib_entry = g.lib_entry or e
					local have = false
					for _, x in ipairs(g.sites or {}) do if x.site == site then have = true end end
					if not have then
						g.sites = g.sites or {}
						g.sites[#g.sites + 1] = { site = site,
							game = { platform = plat, ids = { e.title:lower() }, name = e.title, search = e.title, lookup = true } }
					end
				end
			end
		end
	end
end

function loading_done()
	pending = pending - 1
	if pending > 0 then return end
	attach_sites()
	attach_library_sites()
	-- every game, for the games ports use; a port is listed with the mods of each of them
	P.all_games = {}
	for _, g in ipairs(games) do P.all_games[g.key:lower()] = g end
	for _, m in ipairs(P.ports) do
		for _, u in ipairs(P.port_uses(m)) do
			local have = not u.game
			for _, x in ipairs(u.game and u.game.mods or {}) do if x == m then have = true end end
			if not have then u.game.mods[#u.game.mods + 1] = m end
		end
	end
	-- Games/ also holds games that only have Saber data (a preconfig.lua...): nothing to show here
	local kept = {}
	for _, g in ipairs(games) do
		if #g.mods > 0 or (g.sites and #g.sites > 0) then kept[#kept + 1] = g end
	end
	games = kept
	table.sort(games, function(a, b) return a.name:lower() < b.name:lower() end)
	for _, g in ipairs(games) do
		table.sort(g.mods, function(a, b) return a.name:lower() < b.name:lower() end)
	end
	state = "ready"
end

local function art_of(src, files)
	for _, want in ipairs({ "thumbnail", "preview", "cover" }) do
		for _, f in ipairs(files) do
			if not f.rel:find("/") and K.stem_of(f.rel):lower() == want and IMAGE_EXTS[K.ext_of(f.rel)] then
				return raw_url(src, f.path)
			end
		end
	end
	return nil
end

local function read_tree(src, tree)
	local by_game = {} -- "plat/Game" -> { plat, folder, files, mods = { folder -> files } }
	for _, e in ipairs(tree) do
		local plat, gfolder, rest, mods_rest = nil, nil, nil, nil
		if e.type == "blob" and type(e.path) == "string" then
			if e.path:sub(1, #ROOT) == ROOT then
				plat, gfolder, rest = e.path:sub(#ROOT + 1):match("^([^/]+)/([^/]+)/(.+)$")
				-- the game's mods are in its mods/ folder; anything else below it isn't ModHack's
				mods_rest = rest and rest:match("^[Mm][Oo][Dd][Ss]/(.+)$")
			elseif e.path:sub(1, #LEGACY_ROOT) == LEGACY_ROOT then
				plat, gfolder, rest = e.path:sub(#LEGACY_ROOT + 1):match("^([^/]+)/([^/]+)/(.+)$")
				mods_rest = rest
			end
		end
		do
			if plat and not plat:match("^[_%.]") and not gfolder:match("^[_%.]") then
				plat = plat:lower()
				local gk = plat .. "/" .. gfolder
				local g = by_game[gk]
				if not g then
					g = { plat = plat, folder = gfolder, files = {}, mods = {} }
					by_game[gk] = g
				end
				local f = { path = e.path, sha = e.sha or "", size = tonumber(e.size) or 0 }
				local kind, mfolder, rel = (mods_rest or ""):match("^([^/]+)/([^/]+)/(.+)$")
				kind = kind and kind:lower()
				if not rest:find("/") then
					f.rel = rest
					g.files[#g.files + 1] = f
				elseif (kind == "soft" or kind == "hard" or kind == "port") and not mfolder:match("^[_%.]") then
					f.rel = rel
					local mk = kind .. "/" .. mfolder
					g.mods[mk] = g.mods[mk] or { type = kind, folder = mfolder, files = {} }
					table.insert(g.mods[mk].files, f)
				end
			end
		end
	end

	for gk, gt in pairs(by_game) do
		local g = nil
		for _, have in ipairs(games) do if have.key == gk then g = have end end
		if not g then
			g = { key = gk, platform = gt.plat, folder = gt.folder, name = gt.folder, description = "",
				ids = {}, mods = {}, files = gt.files, source = src, art = art_of(src, gt.files) }
			games[#games + 1] = g
			for _, f in ipairs(gt.files) do
				local lower = f.rel:lower()
				if lower == "gameids.txt" then fetch_meta(src, f, g, "ids") end
				if lower == "game.ini" then fetch_meta(src, f, g, "game") end
				local stem = lower:match("^(.+)%.ini$")
				for _, site in ipairs(sites) do
					if stem == site.id then fetch_meta(src, f, g, "site:" .. site.id) end
				end
			end
		end
		for mk, mt in pairs(gt.mods) do
			local key = gk .. "/" .. mk
			local files = mt.files
			if not mods_by[key] then -- an earlier source has it
				local m = { key = key, game = g, folder = mt.folder, name = mt.folder, author = "", version = "",
					description = "", type = mt.type, files = files, source = src, size = 0,
					meta = { ini = {}, script = {} } }
				m.repo_art = art_of(src, files)
				m.art = m.repo_art
				local shas = {}
				for _, f in ipairs(files) do
					shas[#shas + 1] = f.rel .. "=" .. f.sha
					m.size = m.size + f.size
					local lower = f.rel:lower()
					if lower == "mod.ini" then fetch_meta(src, f, m, "mod") end
					if lower == "install.lua" then
						m.script = f
						fetch_meta(src, f, m, "script")
					end
				end
				table.sort(shas)
				m.sig = table.concat(shas, ";")
				mods_by[key] = m
				if m.type == "port" then P.ports[#P.ports + 1] = m else g.mods[#g.mods + 1] = m end
			end
		end
	end
end

local function fetch_source(src)
	pending = pending + 1
	if src.dir then -- a local source: its tree from disk (a file's "sha": its size, + CRC32 for small ones)
		local tree = {}
		for _, root in ipairs({ ROOT, LEGACY_ROOT }) do
			local base = src.dir .. "/" .. root
			for _, rel in ipairs(K.is_dir(base) and K.walk(base) or {}) do
				local size = K.size(base .. rel) or 0
				local sha = "local" .. size
				if size < 262144 then sha = sha .. "_" .. K.crc_hex(K.crc32(K.read(base .. rel) or "")) end
				tree[#tree + 1] = { type = "blob", path = root .. rel, size = size, sha = sha }
			end
		end
		if #tree == 0 then message = "Nothing to read in " .. src.dir .. " (no Games folder)." end
		read_tree(src, tree)
		return loading_done()
	end
	local cache = CACHE .. "/" .. safe(src.id .. "@" .. src.branch) .. ".json"
	local url = string.format("https://api.github.com/repos/%s/%s/git/trees/%s?recursive=1", src.owner, src.repo, src.branch)
	local function use(body, from_cache)
		local data = body and Json_Decode(body) or nil
		if type(data) ~= "table" or type(data.tree) ~= "table" then return false end
		if not from_cache then K.write(cache, body) end
		read_tree(src, data.tree)
		return true
	end
	if not Online() then
		if not use(K.read(cache), true) then message = "Turn on Online Mode (Settings) to browse mods." end
		return loading_done()
	end
	Http_Get(url, function(ok, body, code)
		if not (ok and use(body, false)) then
			if use(K.read(cache), true) then
				message = "Couldn't refresh " .. src.id .. " (" .. tostring(code or "no answer") .. "), showing the last catalog."
			else
				message = "Couldn't read " .. src.id .. " (" .. tostring(code or "no answer") .. ")."
			end
		end
		loading_done()
	end)
end

local function refresh()
	if state == "loading" then return end
	games, mods_by, message, game_page, mod_page = {}, {}, nil, nil, nil
	browse, site_mods = nil, {}
	P.ports, P.all_games, P.tags = {}, {}, {}
	state = "loading"
	pending = pending + 1 -- held until every source has been started
	for _, src in ipairs(load_sources()) do fetch_source(src) end
	discover_sites()
	loading_done()
end

-- ---------------------------------------------------------------------------
-- copying a game (hard mods)

-- Files a disc image refers to (.cue / .gdi tracks, .m3u discs), names relative to its folder.
local function image_files(path, out, seen)
	out, seen = out or {}, seen or {}
	local name = K.base_of(path)
	if seen[name:lower()] then return out end
	seen[name:lower()] = true
	out[#out + 1] = name
	local ext = K.ext_of(name)
	local dir = K.dir_of(path)
	local text = (ext == "cue" or ext == "gdi" or ext == "m3u") and K.read(path) or nil
	for line in (text or ""):gmatch("[^\r\n]+") do
		local ref
		if ext == "cue" then
			ref = line:match('^%s*FILE%s+"(.-)"') or line:match("^%s*FILE%s+(%S+)")
		elseif ext == "gdi" then
			ref = line:match('^%s*%d+%s+%d+%s+%d+%s+%d+%s+"(.-)"') or line:match("^%s*%d+%s+%d+%s+%d+%s+%d+%s+(%S+)")
		elseif not line:match("^%s*#") then
			ref = line:match("^%s*(.-)%s*$")
		end
		if ref and ref ~= "" and not ref:find("[/\\]") then image_files(dir .. "/" .. ref, out, seen) end
	end
	return out
end

-- Where a copy of game e named `name` goes (and how it's made).
local function copy_plan(e, name)
	local clean = K.clean_name(name)
	if clean == "" then return nil, "Type a name for the copy." end
	if e.saber ~= "" then
		local dest = K.dir_of(e.root) .. "/" .. clean
		return { kind = "folder", from = e.root, dest = dest, name = clean }
	end
	local ext = K.ext_of(e.rom)
	local dir = K.dir_of(e.rom)
	if ext == "cue" or ext == "gdi" or ext == "m3u" then
		return { kind = "image", files = image_files(e.rom), from = dir, dest = dir .. "/" .. clean, name = clean }
	end
	return { kind = "rom", from = e.rom, dest = dir .. "/" .. clean .. "." .. ext, name = clean }
end

local function plan_size(plan)
	if plan.kind == "image" then
		local n = 0
		for _, f in ipairs(plan.files) do n = n + (K.size(plan.from .. "/" .. f) or 0) end
		return n
	end
	return K.tree_size(plan.from)
end

-- Makes the copy (in the install coroutine) and returns the copy as a library game table.
local function copy_game(e, plan, progress)
	if Exists(plan.dest) then error("\"" .. plan.name .. "\" already exists. Pick another name.") end
	local total = math.max(1, plan_size(plan))
	local done = 0
	local function on_bytes(n)
		done = done + n
		progress(done / total)
	end
	local part = plan.dest .. ".part"
	K.remove(part)
	K.write(COPYING, part)
	local ok, err
	local copy = { title = plan.name, platform = e.platform, kind = e.kind, serial = "", disc = 0 }
	if plan.kind == "folder" then
		ok, err = K.copy(plan.from, part, {
			progress = on_bytes,
			skip = function(rel) return rel:lower() == "_saber/records.ini" end,
		})
		if ok then
			K.ini_set(part .. "/_Saber/saber.ini", "title", plan.name)
			K.ini_set(part .. "/_Saber/saber.ini", "mod", "")
		end
		copy.root, copy.saber = plan.dest, plan.dest .. "/_Saber"
		if e.rom and e.rom:sub(1, #e.root + 1) == e.root .. "/" then copy.rom = plan.dest .. e.rom:sub(#e.root + 1) end
		if e.rom and not copy.rom then copy.rom = e.rom end
	elseif plan.kind == "image" then
		for _, f in ipairs(plan.files) do
			ok, err = K.copy_file(plan.from .. "/" .. f, part .. "/" .. f, on_bytes)
			if not ok then break end
		end
		if ok then
			K.write(part .. "/_Saber/saber.ini", "title=" .. plan.name .. "\r\nplatform=" .. e.platform ..
				"\r\nrom=" .. plan.files[1] .. "\r\n")
			local base = e.rom:gsub("%.[%w]+$", "")
			for _, ce in ipairs({ "png", "jpg", "jpeg", "webp" }) do
				if Exists(base .. "." .. ce) then K.copy_file(base .. "." .. ce, part .. "/_Saber/box." .. ce) break end
			end
		end
		copy.root, copy.saber, copy.rom = plan.dest, plan.dest .. "/_Saber", plan.dest .. "/" .. plan.files[1]
	else
		ok, err = K.copy_file(plan.from, part, on_bytes)
		local base = e.rom:gsub("%.[%w]+$", "")
		for _, ce in ipairs({ "png", "jpg", "jpeg", "webp" }) do
			if ok and Exists(base .. "." .. ce) then K.copy_file(base .. "." .. ce, K.dir_of(plan.dest) .. "/" .. plan.name .. "." .. ce) break end
		end
		copy.root, copy.saber, copy.rom = plan.dest, "", plan.dest
		copy.file, copy.crc = plan.name, e.crc -- same bytes until the mod changes them
	end
	if not ok then
		K.remove(part)
		os.remove(COPYING)
		error("Couldn't copy the game: " .. tostring(err))
	end
	if not os.rename(part, plan.dest) then
		K.remove(part)
		os.remove(COPYING)
		error("Couldn't rename the copy to " .. plan.name)
	end
	os.remove(COPYING)
	return copy
end

-- ---------------------------------------------------------------------------
-- install / remove

-- Asks the player (in a coroutine, waits): the picked option's index, nil if dismissed.
local function ask_player(text, options)
	local answer = false
	Dialog_Info(text, options or { "OK" }, function(i) answer = i or 0 end)
	local i = wait_for(function() return answer or nil end)
	return i ~= 0 and i or nil
end

-- A list to pick from (in a coroutine, waits): items = { {name, description} | "name" ... } -> index | nil.
local function choose_player(text, items)
	local answer = false
	local list = {}
	for i, it in ipairs(items) do
		local t = type(it) == "table" and it or { name = tostring(it) }
		list[i] = { name = tostring(t.name or t[1] or i), description = t.description, Do = function() answer = i end }
	end
	Dialog_Menu(text, list, function() answer = 0 end)
	local i = wait_for(function() return answer or nil end)
	return i ~= 0 and i or nil
end

-- Waits (in a coroutine) for a program started with Saber's Run: its exit code.
local function run_wait(exe, args, dir)
	local id, err = Run(exe, args, dir)
	if not id then error(tostring(err), 0) end
	return wait_for(function()
		local s = Run_Status(id)
		if s ~= "running" then return tonumber(s) or -1 end
	end)
end

local function win_path(p) return (p:gsub("/", "\\")) end

-- 7-Zip's 7z.exe (installed, or as a Saber app), else the 7zr.exe ModHack fetched (.7z only).
local function find_7zip(for_rar)
	local cands = {}
	for _, v in ipairs({ "ProgramW6432", "ProgramFiles", "ProgramFiles(x86)" }) do
		local d = os.getenv(v)
		if d then cands[#cands + 1] = d .. "\\7-Zip\\7z.exe" end
	end
	cands[#cands + 1] = SABER_DIR .. "/apps/7-Zip/7z.exe"
	if not for_rar then cands[#cands + 1] = TOOLS .. "/7zr.exe" end
	for _, c in ipairs(cands) do if Exists(c) then return c end end
	return nil
end

-- Unpacks a downloaded archive into dest (in a coroutine): .zip with Saber's Unzip; .7z / .rar with
-- 7-Zip, Windows' own tar.exe (.rar), or 7zr.exe, which ModHack offers to fetch from 7-zip.org.
-- Anything else is copied in as it is. -> true when it was an archive.
-- A download whose name says nothing (Blossom links are a bare hash) is told by its first bytes.
local ARCHIVE_MAGIC = { { "PK\3\4", "zip" }, { "7z\188\175\39\28", "7z" }, { "Rar!\26\7", "rar" } }

local function unpack(archive, dest)
	local ext = K.ext_of(archive)
	if ext ~= "zip" and ext ~= "7z" and ext ~= "rar" then
		local f = io.open(archive, "rb")
		local head = f and f:read(8) or ""
		if f then f:close() end
		for _, m in ipairs(ARCHIVE_MAGIC) do
			if head:sub(1, #m[1]) == m[1] then
				local named = archive .. "." .. m[2]
				if os.rename(archive, named) then archive, ext = named, m[2] end
				break
			end
		end
	end
	Make_Dir(dest)
	if ext == "zip" then
		-- a big one with Windows' tar.exe, in the background (Unzip holds the frame until it's done)
		local tar = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\tar.exe"
		if Run and (K.size(archive) or 0) > P.BIG_ZIP and Exists(tar) then
			local code = run_wait(tar, '-xf "' .. win_path(archive) .. '" -C "' .. win_path(dest) .. '"')
			if code == 0 then return true end
			saber.log("ModHack: tar.exe couldn't unpack " .. K.base_of(archive) .. " (exit " .. code .. "), trying Unzip")
		end
		local ok, err = Unzip(archive, dest)
		if not ok then error("Couldn't unpack " .. K.base_of(archive) .. ": " .. tostring(err), 0) end
		return true
	end
	if ext ~= "7z" and ext ~= "rar" then
		K.copy_file(archive, dest .. "/" .. K.base_of(archive))
		return false
	end
	if not Run then error("Unpacking a ." .. ext .. " needs a newer Saber (Run). Update Saber and try again.", 0) end
	local exe = find_7zip(ext == "rar")
	if not exe and ext == "rar" then
		local tar = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\tar.exe"
		if Exists(tar) then
			local code = run_wait(tar, '-xf "' .. win_path(archive) .. '" -C "' .. win_path(dest) .. '"')
			if code == 0 then return true end
			error("Windows couldn't unpack " .. K.base_of(archive) .. " (tar.exe exit " .. code .. "). Install 7-Zip " ..
				"(7-zip.org) and try again: ModHack uses it when it's there.", 0)
		end
		error(K.base_of(archive) .. " is a .rar: install 7-Zip (7-zip.org) and try again.", 0)
	end
	if not exe then
		local i = ask_player(K.base_of(archive) .. " is a .7z archive. To open it, ModHack needs 7-Zip's small unpacker " ..
			"(7zr.exe, about 600 KB, from 7-zip.org). Download it now? It's kept in ModHack's data folder.",
			{ "Download 7zr.exe", "Cancel" })
		if i ~= 1 then error("cancelled", 0) end
		if job then job.phase, job.frac = "Downloading 7zr.exe...", -1 end
		fetch_file(SEVEN_ZR_URL, TOOLS .. "/7zr.exe")
		exe = TOOLS .. "/7zr.exe"
	end
	-- 7-Zip: 0 = fine, 1 = warnings (some file skipped), 2+ = failed
	local code = run_wait(exe, 'x -y -bd "-o' .. win_path(dest) .. '" "' .. win_path(archive) .. '"')
	if code > 1 then error("Couldn't unpack " .. K.base_of(archive) .. " (7-Zip exit " .. code .. ")", 0) end
	return true
end

-- A site soft mod's mod.ini and thumbnail (what Saber's Mods menu shows), next to its romfs / exefs.
local function site_mod_files(m, dir)
	local lines = { "; Installed by ModHack from " .. m.src.site.name, "name=" .. m.name }
	if m.author ~= "" then lines[#lines + 1] = "author=" .. m.author end
	if m.version ~= "" then lines[#lines + 1] = "version=" .. m.version end
	local n = 0
	for line in ((m.description ~= "" and m.description or m.summary or "") .. "\n"):gmatch("(.-)\n") do
		local p = line:gsub("%s+", " "):match("^%s*(.-)%s*$")
		if p ~= "" and n < 4 then
			if #p > 500 then p = p:sub(1, 497):gsub("[\128-\255]*$", "") .. "..." end
			lines[#lines + 1] = "description=" .. p
			n = n + 1
		end
	end
	if m.homepage then
		lines[#lines + 1] = "description=From " .. m.src.site.name .. ": " .. m.homepage
		lines[#lines + 1] = "homepage=" .. m.homepage
	end
	K.write(dir .. "/mod.ini", table.concat(lines, "\r\n") .. "\r\n")
	local pic = m.images and m.images[1] or m.art
	if pic and pic:match("^https?://") then
		local ext = K.ext_of((pic:gsub("[?#].*$", "")))
		if not IMAGE_EXTS[ext] then ext = "jpg" end
		if job then job.phase, job.frac = "Thumbnail...", -1 end
		local ok, err = pcall(fetch_file, pic, dir .. "/thumbnail." .. ext)
		if not ok then saber.log("ModHack: no thumbnail for " .. m.key .. ": " .. tostring(err)) end
	end
end

-- A GitHub release's asset whose name matches a Lua pattern (in a coroutine, waits): {url, name, size, tag},
-- or nil, err (doesn't raise, so a script can fall back to a pinned URL). tag = nil: the latest release, else
-- (repos that only make pre-releases) the newest release that has such a file.
function P.github_release(repo, pattern, tag)
	local base = "https://api.github.com/repos/" .. repo .. "/releases"
	local function pick(rel)
		if type(rel) ~= "table" or type(rel.assets) ~= "table" or rel.draft then return nil end
		for _, a in ipairs(rel.assets) do
			if type(a.name) == "string" and (a.name:match(pattern) or a.name:lower():match(pattern)) then
				return { url = a.browser_download_url, name = a.name, size = a.size, tag = rel.tag_name }
			end
		end
	end
	local ok, rel = pcall(web_json, base .. (tag and ("/tags/" .. tag) or "/latest"))
	local found = ok and pick(rel) or nil
	if found then return found end
	if tag then
		return nil, ok and ("release " .. tag .. " of " .. repo .. " has no file matching " .. pattern) or tostring(rel)
	end
	local ok2, list = pcall(web_json, base .. "?per_page=10")
	if not ok2 then return nil, tostring(list) end
	for _, r in ipairs(type(list) == "table" and list or {}) do
		found = pick(r)
		if found then return found end
	end
	return nil, "no release of " .. repo .. " has a file matching " .. pattern
end

-- A port's package into its folder (in the install coroutine), past the one folder a download often
-- wraps everything in: its files replace the old ones (moved, copied if they can't be), its folders merge
-- with the old ones, and what it doesn't ship (saves, a paths.txt, mods the player added) stays.
function P.place(from, to, inner)
	local dirs, files = List_Dirs(from) or {}, List_Dir(from) or {}
	if not inner and #dirs == 1 and #files == 0 then return P.place(from .. "/" .. dirs[1], to, true) end
	Make_Dir(to)
	for _, name in ipairs(files) do
		local src, dst = from .. "/" .. name, to .. "/" .. name
		if Exists(dst) then
			local ok, err = os.remove(dst)
			if not ok then error("Couldn't replace " .. dst .. " (is it running?): " .. tostring(err)) end
		end
		if not os.rename(src, dst) then
			local ok, err = K.copy_file(src, dst)
			if not ok then error("Couldn't copy " .. name .. ": " .. tostring(err)) end
		end
		K.step()
	end
	for _, name in ipairs(dirs) do
		local src, dst = from .. "/" .. name, to .. "/" .. name
		if Exists(dst) or not os.rename(src, dst) then P.place(src, dst, true) end
		K.step()
	end
end

-- A port into its folder in the library (in the install coroutine; ctx.mod_dir = GAMES_DIR/<Name>/): the
-- download's files (P.place: what it doesn't ship stays), the catalog's files over them (app.lua and the
-- art into _Saber/, mod.ini into _Saber/saber.ini: exe, args, workdir, console), _Saber/sources.ini
-- (where the games it uses are, ctx.sources), then its install.lua's install.
function P.install_port(m, ctx, stage, download, script)
	local dir = ctx.mod_dir
	local sdir = dir .. "/_Saber"
	if download then
		job.phase = "Moving the files in..."
		P.place(ctx.files, dir)
		job.phase = "Installing..."
	end
	Make_Dir(sdir)
	local ini, art = {}, {}
	local ART = { box = "box", cover = "box", logo = "logo", thumbnail = "thumb", preview = "thumb" }
	for _, f in ipairs(m.files) do
		local lower = f.rel:lower()
		local from = stage .. "/repo/" .. f.rel
		local kind = not lower:find("/") and IMAGE_EXTS[K.ext_of(lower)] and ART[K.stem_of(lower)]
		local to
		if lower == "mod.ini" then
			ini = K.ini_parse(K.read(from) or "")
		elseif lower == "app.lua" then
			to = sdir .. "/app.lua"
		elseif kind then
			art[kind] = kind .. "." .. K.ext_of(lower)
			to = sdir .. "/" .. art[kind]
		elseif not HIDDEN_FILES[lower] then
			to = dir .. "/" .. f.rel
		end
		if to then
			local ok, err = K.copy_file(from, to)
			if not ok then error(err) end
		end
	end
	-- the library card's picture: the catalog's box / cover, else one the package has, else the thumbnail
	if not art.box then
		for _, name in ipairs(List_Dir(dir) or {}) do
			local stem = K.stem_of(name):lower()
			if (stem == "box" or stem == "cover") and IMAGE_EXTS[K.ext_of(name)] then
				art.box = "box." .. K.ext_of(name)
				K.copy_file(dir .. "/" .. name, sdir .. "/" .. art.box)
				break
			end
		end
		art.box = art.box or art.thumb
	end
	art.logo = art.logo or art.thumb -- the wide picture on top of the library's side panel
	local sini = sdir .. "/saber.ini"
	if not Exists(sini) then K.write(sini, "[game]\r\ntitle=" .. m.name .. "\r\ntags=port\r\n") end
	for _, k in ipairs({ "exe", "args", "workdir" }) do K.ini_set(sini, k, ini[k] or "") end
	K.ini_set(sini, "console", ini.console == "show" and "show" or "hide")
	if art.box then K.ini_set(sini, "box", art.box) end
	if art.logo then K.ini_set(sini, "logo", art.logo) end
	local lines = { "; The games " .. m.name .. " uses, where ModHack found them in Saber's library when it installed it" }
	for _, src in ipairs(ctx.sources) do
		lines[#lines + 1] = "[" .. src.key .. "]"
		lines[#lines + 1] = "name=" .. src.name
		lines[#lines + 1] = "path=" .. src.path
		lines[#lines + 1] = "dir=" .. src.dir
	end
	K.write(sdir .. "/sources.ini", table.concat(lines, "\r\n") .. "\r\n")
	if script and script.install then script.install(ctx) end
end

-- The table install.lua gets (MODS.md documents it).
local function make_ctx(m, stage, target, extra)
	local ctx = {
		mod = { name = m.name, author = m.author, version = m.version, type = m.type, url = m.url, key = m.key },
		repo = stage .. "/repo",
		files = stage .. "/files",
		download = extra.download,
		game = target,
		mod_dir = P.home(m),
		app_dir = m.type == "port" and P.home(m) or nil,
		sources = m.type == "port" and P.port_sources(m) or nil,
		is_copy = extra.is_copy or false,
		backups = {},
	}
	local bdir = BACKUPS .. "/" .. safe(m.key)
	-- file helpers raise on failure, so a script can't half-install without noticing
	local function must(fn, what)
		return function(...)
			local ok, err = fn(...)
			if not ok then error(what .. ": " .. tostring(err or select(1, ...))) end
			return ok
		end
	end
	ctx.copy = must(K.copy, "couldn't copy")
	ctx.write = must(K.write, "couldn't write")
	ctx.remove = must(K.remove, "couldn't remove")
	ctx.unzip = must(Unzip, "couldn't unpack")
	ctx.ini_set = must(K.ini_set, "couldn't edit")
	ctx.read, ctx.walk, ctx.size, ctx.is_dir, ctx.exists = K.read, K.walk, K.size, K.is_dir, Exists
	ctx.crc32 = K.crc32
	ctx.step = K.step
	ctx.log = function(text) saber.log("ModHack: " .. m.key .. ": " .. tostring(text)) end
	ctx.progress = function(frac, text)
		if job then job.frac, job.phase = frac, text or job.phase end
		K.step()
	end
	-- Saves a game file before the mod changes it (only when working on the original: a copy can just
	-- be deleted). Remove puts every backed-up file back.
	ctx.backup = function(path)
		if ctx.is_copy or ctx.backups[path] then return true end
		if not Exists(path) then return ctx.track_new(path) end -- a file the mod adds: Remove deletes it
		local saved = bdir .. "/" .. (#ctx.backups + 1) .. "_" .. safe(K.base_of(path))
		local ok, err = K.copy_file(path, saved)
		if not ok then error("Couldn't back up " .. path .. ": " .. tostring(err)) end
		ctx.backups[path] = saved
		ctx.backups[#ctx.backups + 1] = path
		return true
	end
	-- A file the mod adds to the game (not there before): Remove deletes it again. Nothing to record on a copy.
	ctx.created = {}
	ctx.track_new = function(path)
		if ctx.is_copy or Exists(path) or ctx.created[path] then return true end
		ctx.created[path] = true
		ctx.created[#ctx.created + 1] = path
		return true
	end
	-- A file that something else (an installer ctx.run started) already added to the game: Remove deletes
	-- it. Nothing to record on a copy.
	ctx.added = function(path)
		if ctx.is_copy or ctx.created[path] or ctx.backups[path] then return true end
		ctx.created[path] = true
		ctx.created[#ctx.created + 1] = path
		return true
	end
	-- Patches a file with an .ips / .bps (backs it up first).
	ctx.patch = function(file, patch, out)
		ctx.backup(out or file)
		local crc = (file == (target and target.rom) and target.crc and target.crc ~= "") and tonumber(target.crc, 16) or nil
		local ok, err = K.apply_patch(file, patch, out, { crc = crc })
		if not ok then error(err) end
		return true
	end
	-- Downloads another file (waits for it; the progress line follows it).
	ctx.fetch = function(url, path)
		return fetch_file(url, path, function(f) if job then job.frac = f end end)
	end
	-- Runs a program (no console window; a program's own window shows) and waits: its exit code.
	ctx.run = function(exe, args, dir)
		if not Run then error("This needs a newer Saber (Run). Update Saber and try again.", 0) end
		return run_wait(exe, args or "", dir)
	end
	-- Asks the player (waits for the answer): the picked option's index, nil if dismissed.
	ctx.ask = ask_player
	-- A list to pick from (waits): items = { {name, description} ... } -> index, nil if dismissed.
	ctx.choose = choose_player
	-- Unpacks a .zip / .7z / .rar into dest (waits).
	ctx.unpack = function(archive, dest) return unpack(archive, dest) end
	-- Loads a web page / API answer into memory (waits): returns the body, raises on failure.
	ctx.get = web_get
	-- ctx.get + Json_Decode.
	ctx.json = web_json
	-- A GitHub release's asset whose name matches a Lua pattern: {url, name, size, tag}, or nil, err.
	ctx.github_release = P.github_release
	ctx.rom_crc = K.rom_crc
	ctx.crc_hex = K.crc_hex
	ctx.patches = function(dir)
		local out = {}
		for _, rel in ipairs(K.walk(dir or ctx.files)) do
			local ext = K.ext_of(rel)
			if ext == "ips" or ext == "bps" then out[#out + 1] = (dir or ctx.files) .. "/" .. rel end
		end
		return out
	end
	return ctx
end

local function load_script(path)
	if not Exists(path) then return nil end
	local fn, err = loadfile(path)
	if not fn then error("install.lua: " .. tostring(err)) end
	local s = fn()
	if type(s) ~= "table" then error("install.lua must return a table") end
	s.install = s.install or s.OnInstall
	s.uninstall = s.uninstall or s.OnUninstall
	return s
end

-- manifest.txt: "<game file>\t<its backup>" per replaced file, "<game file>\t" per added one.
local function save_backups(m, ctx)
	local lines = {}
	for _, path in ipairs(ctx.backups) do lines[#lines + 1] = path .. "\t" .. ctx.backups[path] end
	for _, path in ipairs(ctx.created) do lines[#lines + 1] = path .. "\t" end
	local f = BACKUPS .. "/" .. safe(m.key) .. "/manifest.txt"
	if #lines > 0 then K.write(f, table.concat(lines, "\n") .. "\n") end
end

-- Hard mod with no install.lua: apply its one .ips / .bps to the game's ROM.
local function default_hard(m, ctx)
	local g = ctx.game
	if not g.rom then error("this mod has no install.lua, and " .. g.title .. " isn't a ROM it could patch") end
	local ext = K.ext_of(g.rom)
	if ext == "cue" or ext == "gdi" or ext == "m3u" then
		error("patching disc images needs an install.lua (which track to patch)")
	end
	local list = ctx.patches(ctx.files)
	if #list == 0 then list = ctx.patches(ctx.repo) end
	if #list == 0 then error("no .ips / .bps patch found in the mod") end
	if #list > 1 then -- several versions of the hack (regions, options): the player picks
		table.sort(list)
		local items = {}
		for i, p in ipairs(list) do items[i] = { name = K.base_of(p), description = human_size(K.size(p)) } end
		local i = ctx.choose(m.name .. " has " .. #list .. " patches. Which one?", items)
		if not i then error("cancelled") end
		list = { list[i] }
	end
	if m.crc and g.crc and g.crc ~= "" and g.crc:lower() ~= m.crc then
		local i = ctx.ask(m.name .. " was made for a different dump of " .. m.game.name .. " (CRC32 " .. m.crc ..
			", yours is " .. g.crc:lower() .. "). Patching it will probably break the game.", { "Patch anyway", "Cancel" })
		if i ~= 1 then error("cancelled") end
	end
	ctx.progress(-1, "Patching " .. K.base_of(g.rom) .. "...")
	ctx.patch(g.rom, list[1])
end

local function install_job(m, target, plan)
	local stage = STAGE .. "/" .. safe(m.key)
	K.remove(stage)
	Make_Dir(stage .. "/repo")
	Make_Dir(stage .. "/files")
	local made_copy = nil
	local function cleanup() K.remove(stage) end

	local ok, err = pcall(function()
		-- 1. the mod's own files from the repo (+ a soft mod's gameids.txt / presets.ini)
		job.phase, job.frac = "Downloading the mod...", 0
		local list = {}
		for _, f in ipairs(m.files) do list[#list + 1] = { src = m.source, path = f.path, to = stage .. "/repo/" .. f.rel } end
		if m.type == "soft" then
			for _, f in ipairs(m.game.files) do
				local lower = f.rel:lower()
				if lower == "gameids.txt" or lower == "presets.ini" then
					list[#list + 1] = { src = m.game.source, path = f.path, to = stage .. "/game/" .. f.rel }
				end
			end
		end
		local left, failed = #list, 0
		local nexti, inflight = 1, 0
		while left > 0 do
			while inflight < WORKERS and nexti <= #list do
				local f = list[nexti]
				nexti, inflight = nexti + 1, inflight + 1
				Make_Dir(K.dir_of(f.to))
				if f.src.dir then -- a local source: copied
					inflight, left = inflight - 1, left - 1
					if not K.copy_file(raw_url(f.src, f.path), f.to) then failed = failed + 1 end
				else
					Http_Download(raw_url(f.src, f.path), f.to, function(dl_ok)
						inflight, left = inflight - 1, left - 1
						if not dl_ok then failed = failed + 1 end
					end)
				end
			end
			job.frac = (#list - left) / math.max(1, #list)
			coroutine.yield()
		end
		if failed > 0 then error(failed .. " file(s) of the mod couldn't be downloaded") end

		-- 2. the external download (a port's: its repo's latest release, else its url)
		local download, tag
		if m.github and m.asset then
			job.phase, job.frac = "Asking GitHub for the latest release...", -1
			local a, a_err = P.github_release(m.github, m.asset)
			if a then
				m.url, m.file, tag = a.url, a.name, a.tag
				m.dl_size = tonumber(a.size) or m.dl_size
				P.tags[m.key] = a.tag
			elseif not m.url or m.url == "" then
				error(a_err)
			end
		end
		if m.url and m.url ~= "" then
			local name = K.clean_name(m.file or m.url:gsub("[?#].*$", ""):match("([^/]+)$") or "download")
			download = stage .. "/dl/" .. (name ~= "" and name or "download")
			Make_Dir(stage .. "/dl")
			-- a site whose links expire or need asking first (resolve), or need the player's cookie (headers)
			local headers = m.dl_file and m.dl_file.headers
			if m.src and m.dl_file and type(m.src.site.def.resolve) == "function" then
				job.phase, job.frac = "Asking " .. m.src.site.name .. " for the download...", -1
				local r = m.src.site.def.resolve(site_ctx(m.src.site), m.src.game, m.dl_file)
				if type(r) == "string" then m.url = r
				elseif type(r) == "table" then m.url, headers = r.url or m.url, r.headers or headers end
			end
			job.phase, job.frac = "Downloading " .. K.base_of(download) .. "...", -1
			local dl_ok, dl_err = Download(m.url, download, headers)
			if not dl_ok then error("Couldn't start the download: " .. tostring(dl_err)) end
			local st = wait_for(function()
				local s = Download_Status(download)
				if s and s.total and s.total > 0 then job.frac = s.got / s.total end
				if not s or s.state == "done" or s.state == "failed" then return s or false end
			end)
			if not st or st.state ~= "done" then error("The download failed: " .. tostring(st and st.error or "cancelled")) end
			-- a login page / "pick a mirror" page instead of the file (an expired cookie, a site change)
			local fh = io.open(download, "rb")
			local head = fh and fh:read(512) or ""
			if fh then fh:close() end
			if head:match("^%s*<!") or head:match("^%s*<[hH][tT][mM][lL]") then
				local where = m.src and m.src.site.name or "The site"
				local need = m.dl_file and m.dl_file.needs
				error({ need = need, text = where .. " sent a web page instead of the file" ..
					(need and (" (your " .. P.setting_def(m.src.site, need).name .. " may have expired)") or "") ..
					". Open the mod's page to download it." }, 0)
			end
			job.phase, job.frac = "Unpacking...", -1
			coroutine.yield()
			unpack(download, stage .. "/files")
		end

		-- 3. the copy of the game
		if plan then
			job.phase, job.frac = "Copying " .. target.title .. "...", 0
			made_copy = copy_game(target, plan, function(f) job.frac = f end)
			target = made_copy
		end

		-- 4. install
		local script = load_script(stage .. "/repo/install.lua") or m.installer -- a site mod's: installers.lua
		local ctx = make_ctx(m, stage, target, { download = download, is_copy = made_copy ~= nil })
		local made_dir = false
		if m.type == "port" then
			job.phase, job.frac = "Installing...", -1
			P.install_port(m, ctx, stage, download, script)
		elseif m.type == "soft" then
			job.phase, job.frac = "Installing...", -1
			local gdir = K.dir_of(ctx.mod_dir)
			made_dir = not Exists(gdir)
			-- a reinstall replaces the folder, so files dropped upstream don't linger
			if registry[m.key] then K.remove(ctx.mod_dir) end
			for _, f in ipairs(m.files) do
				if not HIDDEN_FILES[f.rel:lower()] then
					local c_ok, c_err = K.copy_file(stage .. "/repo/" .. f.rel, ctx.mod_dir .. "/" .. f.rel)
					if not c_ok then error(c_err) end
				end
			end
			-- the game's gameids.txt (how Saber finds the mods) and presets.ini, unless the folder has its own
			for _, name in ipairs({ "gameids.txt", "presets.ini" }) do
				local from = stage .. "/game/" .. name
				if Exists(from) and not Exists(gdir .. "/" .. name) then K.copy_file(from, gdir .. "/" .. name) end
			end
			if not Exists(gdir .. "/gameids.txt") then
				local ids = {}
				for id in pairs(m.game.ids) do ids[#ids + 1] = id end
				table.sort(ids)
				K.write(gdir .. "/gameids.txt", table.concat(ids, "\r\n") .. "\r\n")
			end
			if script and script.install then
				script.install(ctx)
			elseif download then
				K.copy(ctx.files, ctx.mod_dir)
			end
			if m.src then site_mod_files(m, ctx.mod_dir) end
		else
			job.phase, job.frac = "Installing...", -1
			K.remove(BACKUPS .. "/" .. safe(m.key))
			local inst_ok, inst_err = pcall(function()
				if script and script.install then script.install(ctx) else default_hard(m, ctx) end
			end)
			if not inst_ok then
				-- a failed install on the original: put back what it changed so far (a copy is just deleted)
				for i = #ctx.backups, 1, -1 do
					local path = ctx.backups[i]
					K.copy_file(ctx.backups[path], path)
				end
				for _, path in ipairs(ctx.created) do os.remove(path) end
				K.remove(BACKUPS .. "/" .. safe(m.key))
				error(inst_err, 0)
			end
			save_backups(m, ctx)
		end

		if Exists(stage .. "/repo/install.lua") then K.copy_file(stage .. "/repo/install.lua", SCRIPTS .. "/" .. safe(m.key) .. ".lua") end
		local old = registry[m.key]
		registry[m.key] = {
			sig = m.sig, type = m.type, copy = made_copy and "1" or "",
			target = ctx.mod_dir or (target and target.root or ""),
			title = m.type == "port" and m.name or (target and target.title or m.game.name), name = m.name,
			made_dir = (made_dir or (old and old.made_dir == "1")) and "1" or "",
			tag = tag or "",
		}
		save_registry()
		saber.log("ModHack: installed " .. m.key .. (target and (" on " .. target.root) or ""))
	end)

	cleanup()
	if not ok then
		if made_copy then K.remove(made_copy.root) end
		local need = type(err) == "table" and err.need
		err = type(err) == "table" and P.err_text(err) or tostring(err):gsub("^.-:%d+: ", "")
		if need and m.src then
			local st = P.setting_def(m.src.site, need)
			Dialog_Info("Couldn't install " .. m.name .. ":\n" .. err, { "Enter " .. st.name, "OK" }, function(i)
				if i == 1 then open_site_setting(m.src.site, need) end
			end)
		elseif err ~= "cancelled" then
			Dialog_Info("Couldn't install " .. m.name .. ":\n" .. err, { "OK" })
		end
		return
	end
	if m.type == "hard" or m.type == "port" then Rescan_Library() end
	refresh_library()
	Play_Sfx("start")
	if made_copy then
		say(m.name .. " installed on the copy \"" .. made_copy.title .. "\" (GAMES tab).")
	elseif m.type == "port" then
		say(m.name .. " installed: it's in GAMES, as a game of its own.")
	elseif m.type == "soft" then
		say(m.name .. " installed. Turn it on / off from the game's Mods menu.")
	else
		say(m.name .. " installed on " .. (target and target.title or m.game.name) .. ".")
	end
end

local function remove_job(m, how)
	local r = registry[m.key]
	local ok, err = pcall(function()
		job.phase, job.frac = "Removing...", -1
		local script = load_script(SCRIPTS .. "/" .. safe(m.key) .. ".lua")
		local target = nil
		for _, e in ipairs(library) do if r and e.root == r.target then target = e end end
		target = target or (r and r.target ~= "" and { root = r.target, title = r.title }) or nil
		local ctx = make_ctx(m, STAGE .. "/" .. safe(m.key), target, {})
		if script and script.uninstall then script.uninstall(ctx) end
		if P.home(m) then
			local dir = P.home(m)
			local rm_ok, rm_err = K.remove(dir)
			if not rm_ok then error(rm_err) end
			if m.type == "soft" then
				local gdir = K.dir_of(dir)
				soft_dirs[m.game.key] = nil
				if r and r.made_dir == "1" and #(List_Dirs(gdir) or {}) == 0 then K.remove(gdir) end
			end
		elseif how == "delete_copy" then
			local rm_ok, rm_err = K.remove(r.target)
			if not rm_ok then error(rm_err) end
			local base = r.target:gsub("%.[%w]+$", "")
			for _, ce in ipairs({ "png", "jpg", "jpeg", "webp" }) do os.remove(base .. "." .. ce) end
		elseif how == "restore" then
			local manifest = BACKUPS .. "/" .. safe(m.key) .. "/manifest.txt"
			for line in (K.read(manifest) or ""):gmatch("[^\r\n]+") do
				local orig, saved = line:match("^(.-)\t(.*)$")
				if orig and saved == "" then -- a file the mod added
					os.remove(orig)
				elseif orig then
					local c_ok, c_err = K.copy_file(saved, orig .. ".modhack")
					if not c_ok then error(c_err) end
					os.remove(orig)
					if not os.rename(orig .. ".modhack", orig) then error("couldn't restore " .. orig) end
				end
			end
		end
		K.remove(BACKUPS .. "/" .. safe(m.key))
		os.remove(SCRIPTS .. "/" .. safe(m.key) .. ".lua")
		registry[m.key] = nil
		save_registry()
	end)
	if not ok then
		Dialog_Info("Couldn't remove " .. m.name .. ":\n" .. tostring(err):gsub("^.-:%d+: ", ""), { "OK" })
		return
	end
	if m.type == "hard" or m.type == "port" then Rescan_Library() end
	refresh_library()
	say(m.name .. " removed.")
end

local function start_job(m, fn, ...)
	local args = { ... }
	job = { mod = m, phase = "Starting...", frac = -1 }
	job.co = coroutine.create(function() fn(m, table.unpack(args)) end)
end

local function pump_job()
	if not job then return end
	K.slice_begin()
	local ok, err = coroutine.resume(job.co)
	if not ok then
		saber.log("ModHack: " .. tostring(err))
		Dialog_Info("ModHack hit an error:\n" .. tostring(err), { "OK" })
		job = nil
	elseif coroutine.status(job.co) == "dead" then
		job = nil
	end
end

-- ---------------------------------------------------------------------------
-- flows

local function busy()
	if job then
		say("Wait for " .. job.mod.name .. " to finish.")
		return true
	end
	return false
end


-- "Install to Game...": a popup in steps (drawn by draw_picker):
--   game: the library games the mod fits, as cards    how: install directly or clone & install
--   name: the clone's name
local function picker_how(e)
	pick.target, pick.step = e, "how"
	local plan = copy_plan(e, e.title .. " - " .. pick.mod.name)
	pick.name = plan and plan.name or e.title
	pick.size = plan and plan_size(plan)
	want_focus = "pick_clone"
end

local function open_picker(m, targets)
	pick = { mod = m, targets = targets, step = "game" }
	Gui_Open("pick")
	if #targets == 1 then picker_how(targets[1]) end
end

local function close_picker()
	Gui_Close("pick")
	pick = nil
end

local install_site -- site mods (below)

-- A hard mod: pick the library game to install it to (Install to Game... popup).
local function install_to_library(m)
	if not has_library then
		Dialog_Info("Hard mods need a newer Saber (Library_Games). Update Saber and try again.", { "OK" })
		return
	end
	-- an inserted disc can't be changed or cloned: only the library / drive games with files
	local targets, discs = {}, 0
	for _, e in ipairs(owned(m.game)) do
		if e.kind == "disc" then discs = discs + 1 else targets[#targets + 1] = e end
	end
	if #targets == 0 and discs > 0 then
		Dialog_Info(m.name .. " is a hard mod: it changes the game's files, and a disc can't be changed. Install " ..
			m.game.name .. " to your library first (its card on Home > Install to Library), then come back.", { "OK" })
	elseif #targets == 0 then
		Dialog_Info(m.name .. " is a hard mod: it changes the game itself, so " .. m.game.name ..
			" has to be in your library (GAMES tab) or on a drive first. Install it from its disc or drive, then come back.", { "OK" })
	else
		open_picker(m, targets)
	end
end

-- Soft mods and ports can be installed for a game the player doesn't have: say so first, then go().
-- (Hard mods can't: they pick one of the player's copies.) Skipped on a Saber that can't list the library.
function P.confirm_owned(m, go)
	if not has_library then return go() end
	local text
	if m.type == "port" then
		local missing = P.port_missing(m)
		if #missing > 0 then
			text = m.name .. " needs " .. table.concat(missing, ", ") .. " to run, and " ..
				(#missing == 1 and "it isn't" or "they aren't") .. " in your library or on a drive. It installs, " ..
				"but won't start until you add " .. (#missing == 1 and "it" or "them") .. " to GAMES."
		end
	elseif m.type == "soft" and #owned(m.game) == 0 then
		text = "You don't have " .. m.game.name .. " in your library or on a drive. " .. m.name ..
			" installs, but it only does something once you play that game."
	end
	if not text then return go() end
	Dialog_Info(text .. "\n\nInstall anyway?", { "Install anyway", "Cancel" }, function(i)
		if i == 1 and not busy() then go() end
	end)
end

local function install(m)
	if busy() then return end
	if not Online() then
		Dialog_Info("Turn on Online Mode (Settings) to download mods.", { "OK" })
		return
	end
	if m.src then return install_site(m) end
	if status(m) == "local" and m.type ~= "port" then return end -- a port installs over it, keeping its files
	if m.type == "soft" or m.type == "port" then
		return P.confirm_owned(m, function() start_job(m, install_job, nil, nil) end)
	end
	install_to_library(m)
end

local function remove(m)
	if busy() then return end
	local r = registry[m.key]
	if not r then return end
	if m.type == "soft" or m.type == "port" then
		local text = "Remove " .. m.name .. "?"
		if m.type == "port" then
			text = text .. "\n\nIt leaves GAMES, and its whole folder goes, with any saves or settings it keeps there:\n" .. win_path(P.home(m))
		end
		Dialog_Info(text, { "Remove", "Cancel" }, function(i)
			if i == 1 and not busy() then start_job(m, remove_job, "soft") end
		end)
		return
	end
	local has_backup = Exists(BACKUPS .. "/" .. safe(m.key) .. "/manifest.txt")
	local has_script = Exists(SCRIPTS .. "/" .. safe(m.key) .. ".lua")
	if r.copy == "1" then
		Dialog_Info("Remove " .. m.name .. "?\n\nIt was installed on the copy \"" .. r.title ..
			"\". Deleting the copy removes the mod; your original game isn't affected.",
			{ "Delete the copy", "Only forget it", "Cancel" }, function(i)
			if busy() then return end
			if i == 1 then start_job(m, remove_job, "delete_copy") end
			if i == 2 then start_job(m, remove_job, "forget") end
		end)
	elseif has_backup or has_script then
		Dialog_Info("Remove " .. m.name .. " from " .. r.title .. "? The original files are put back.",
			{ "Remove", "Cancel" }, function(i)
			if i == 1 and not busy() then start_job(m, remove_job, "restore") end
		end)
	else
		Dialog_Info(m.name .. " changed " .. r.title .. " directly and left no backup, so ModHack can't undo it. " ..
			"Reinstall the game to get the original back.", { "Forget it", "Cancel" }, function(i)
			if i == 1 and not busy() then start_job(m, remove_job, "forget") end
		end)
	end
end

-- ---------------------------------------------------------------------------
-- site mods (sites/*.lua): shaped like catalog mods, plus src = {site, game}, id, downloads, check

-- installed.txt key of a site mod: "@<site>/<platform>/<the site game's first id>/<mod id>", so it
-- doesn't depend on the catalog folder the game is merged into.
local function site_key(src, g, id)
	local gid = tostring(src.game.ids and src.game.ids[1] or g.folder):lower()
	return "@" .. src.site.id .. "/" .. g.platform .. "/" .. gid .. "/" .. tostring(id)
end

-- The mod of a site's list item (one object per mod per session; details fill it in).
local function site_mod(src, g, it)
	local key = site_key(src, g, it.id)
	if site_mods[key] then return site_mods[key] end
	local method = I.method(g.platform, src.game)
	local name = tostring(it.name or it.id)
	local m = { key = key, game = g, src = src, id = it.id, name = name, folder = K.clean_name(name),
		author = it.author or "", version = it.version or "", description = "", category = it.category,
		type = I.TYPE[method] or "soft", method = method, files = {}, size = 0, sig = "", art = it.image,
		homepage = it.url, meta = { ini = {}, script = {} }, downloads = {}, checks = {}, nsfw = it.nsfw and true or nil }
	if m.folder == "" then m.folder = tostring(it.id) end
	if method == "layeredfs" then
		m.installer = { install = function(ctx) I.install_layeredfs(ctx, m.name, src.game.romfs_dirs) end }
	elseif method == "riivolution" then
		m.installer = { install = function(ctx) I.install_riivolution(ctx, m.name, src.game) end }
	elseif method == "textures" then
		m.installer = { install = function(ctx) I.install_textures(ctx, m.name) end }
	elseif method == "pcfiles" then
		m.installer = { install = function(ctx) I.install_pcfiles(ctx, m.name) end }
	end
	site_mods[key] = m
	return m
end

-- What a download holds (site's contents(), when it has one): m.checks[file] = I.check(...) result.
local function check_file(m, f)
	local def = m.src.site.def
	if not f or m.checks[f] ~= nil or not def.contents or not m.method then return end
	m.checks[f] = false -- loading
	spawn(function() return def.contents(site_ctx(m.src.site), m.src.game, f) end, function(ok, paths)
		if ok and type(paths) == "table" and #paths > 0 then
			m.checks[f] = I.check(m.method, paths, I.hints(m.src.game))
		else
			m.checks[f] = nil
			if not ok then saber.log("ModHack: contents of " .. tostring(f.name) .. ": " .. P.err_text(paths)) end
		end
	end)
end

local function load_details(m)
	if m.details == "loading" or m.details == "done" then return end
	if not Online() then
		m.details, m.details_err = "failed", "Turn on Online Mode (Settings) to see this mod."
		return
	end
	m.details = "loading"
	spawn(function() return m.src.site.def.details(site_ctx(m.src.site), m.src.game, m.id) end, function(ok, d)
		if not ok or type(d) ~= "table" then
			m.details, m.details_err = "failed", P.err_text(d)
			return
		end
		m.details = "done"
		if not registry[m.key] then m.name = d.name or m.name end
		m.author, m.version = d.author or m.author, d.version or m.version
		m.description, m.summary = d.description or "", d.summary
		m.category = d.category or m.category
		if d.nsfw then m.nsfw = true end
		m.images = type(d.images) == "table" and d.images or {}
		m.homepage = d.homepage or m.homepage
		m.downloads = type(d.files) == "table" and d.files or {}
		m.links = type(d.links) == "table" and d.links or {} -- downloads on file hosts ModHack can't fetch
		m.updated = d.updated
		-- the newest download is the mod's version: a newer one later shows the mod as Update
		local f = m.downloads[1]
		m.sig = f and ("file:" .. tostring(f.id or f.url)) or ""
		m.dl_size = f and f.size
		check_file(m, f)
	end)
end

-- Installs one download of a site mod.
local function install_site_file(m, f)
	if busy() then return end
	m.url, m.file, m.dl_size, m.dl_file = f.url, f.name, f.size, f
	if m.type == "hard" then return install_to_library(m) end
	if not registry[m.key] then -- a folder of its own in APP/mods/<platform>/<Game>/
		local base = K.clean_name(m.name)
		if base == "" then base = tostring(m.id) end
		local dir, folder, n = soft_game_dir(m.game), base, 1
		while Exists(dir .. "/" .. folder) do
			n = n + 1
			folder = base .. " (" .. n .. ")"
		end
		m.folder = folder
	end
	P.confirm_owned(m, function() start_job(m, install_job, nil, nil) end)
end

-- A download picked: asks for a setting the site needs to download it (f.needs = its key, f.needs_text
-- = why), warns when its contents check failed or the site flagged it.
local function confirm_site_file(m, f)
	local c = m.checks[f]
	local site = m.src.site.name
	if f.needs and not P.site_setting(m.src.site, f.needs) then
		local st = P.setting_def(m.src.site, f.needs)
		local opts = { "Enter " .. st.name, "Cancel" }
		if m.homepage then table.insert(opts, 2, "Open web page") end
		Dialog_Info(f.needs_text or (site .. " needs your " .. st.name .. " to download " .. f.name .. "."), opts, function(i)
			if i == 1 then open_site_setting(m.src.site, f.needs, function() confirm_site_file(m, f) end) end
			if i == 2 and opts[2] == "Open web page" then Open_Url(m.homepage) end
		end)
	elseif f.flagged then
		Dialog_Info(site .. "'s virus scan says \"" .. tostring(f.flagged) .. "\" for " .. f.name .. ". Install it anyway?",
			{ "Install anyway", "Cancel" }, function(i) if i == 1 then install_site_file(m, f) end end)
	elseif c and not c.ok then
		local opts = { "Try anyway", "Cancel" }
		if m.homepage then table.insert(opts, 2, "Open web page") end
		Dialog_Info(f.name .. ": " .. c.text .. ", so ModHack probably can't install it by itself. " ..
			"Its web page may explain another way.", opts, function(i)
			if i == 1 then install_site_file(m, f) end
			if i == 2 and m.homepage then Open_Url(m.homepage) end
		end)
	else
		install_site_file(m, f)
	end
end

function install_site(m)
	if not m.method then
		Dialog_Info("ModHack doesn't know how to install " .. platform_name(m.game.platform) .. " mods from " ..
			m.src.site.name .. " yet.", { "OK" })
		return
	end
	if m.details ~= "done" then
		load_details(m)
		say(m.details == "failed" and tostring(m.details_err) or ("Still loading " .. m.name .. "..."))
		return
	end
	if #m.downloads == 0 then
		local link = m.links and m.links[1]
		local host = link and link:match("^https?://([^/]+)")
		if host then
			Dialog_Info(m.name .. " is downloaded from " .. host .. ", which ModHack can't fetch by itself. Open the download " ..
				"in your browser? Afterwards, its page says how to install it.", { "Open the download", "Open its page", "Cancel" },
				function(i)
					if i == 1 then Open_Url(link) end
					if i == 2 and m.homepage then Open_Url(m.homepage) end
				end)
			return
		end
		Dialog_Info(m.name .. " has no download on " .. m.src.site.name .. ": it's hosted somewhere else. Open its page?",
			{ "Open web page", "Cancel" }, function(i) if i == 1 and m.homepage then Open_Url(m.homepage) end end)
		return
	end
	if #m.downloads == 1 then return confirm_site_file(m, m.downloads[1]) end
	file_pick = m
	Gui_Open("files")
end

-- ---------------------------------------------------------------------------
-- site browser

local function browse_fetch(reset)
	local b = browse
	if not b then return end
	if reset then
		b.gen = b.gen + 1
		b.items, b.page, b.more, b.total, b.err, b.loading = {}, 0, true, nil, nil, false
		b.hidden_n, b.nsfw_n = 0, 0
		Gui_Select("b_grid", 1)
	end
	if b.loading or not b.more then return end
	if not Online() then
		b.err, b.more = "Turn on Online Mode (Settings) to browse " .. b.src.site.name .. ".", false
		return
	end
	b.loading = true
	local gen, page = b.gen, b.page + 1
	local def = b.src.site.def
	local sort = type(def.sorts) == "table" and def.sorts[b.sort] or nil
	local q = { page = page, search = b.search, category = b.cat, sort = sort and sort.id }
	spawn(function() return def.list(site_ctx(b.src.site), b.src.game, q) end, function(ok, res)
		if b.gen ~= gen then return end
		b.loading = false
		if not ok or type(res) ~= "table" then
			b.err, b.more = P.err_text(res), false
			b.need = type(res) == "table" and res.need or nil
			return
		end
		local items = type(res.items) == "table" and res.items or {}
		for _, it in ipairs(items) do
			if item_shown(it, site_key(b.src, b.g, it.id)) then
				b.items[#b.items + 1] = it
			elseif not nsfw_ok(it.nsfw) then
				b.nsfw_n = b.nsfw_n + 1
			else
				b.hidden_n = b.hidden_n + 1
			end
		end
		b.page, b.total = page, tonumber(res.total) or b.total
		b.more = (res.more and #items > 0) and true or false
		-- a page the filters emptied (or nearly): fetch on, the grid only asks near its end
		if b.more and #b.items < 12 then browse_fetch(false) end
	end)
end

-- Categories (parent = nil: the top ones) into b.cats[parent or "top"].
local function browse_cats(parent)
	local b = browse
	local def = b.src.site.def
	local key = parent or "top"
	if not def.categories or b.cats[key] or not Online() then return end
	b.cats[key] = "loading"
	spawn(function() return def.categories(site_ctx(b.src.site), b.src.game, parent) end, function(ok, list)
		b.cats[key] = (ok and type(list) == "table") and list or {}
	end)
end

-- The site's page for a library game it searches itself (src.game.lookup): find_game once, cached in
-- P.SITE_GAMES (a miss is asked again after P.SITE_MISS_DAYS). query = the name to look for (default: the
-- game's). done(found, err, raw_err) when known.
function P.site_lookup(src, done, query)
	local sg, site = src.game, src.site
	if not sg.lookup or (sg.site_id and not query) then return done(true) end
	local ckey = sg.platform .. "/" .. P.title_words(sg.search)
	local function apply(r)
		sg.site_id, sg.site_name, sg.image = r.site_id, r.name, r.image
		if r.description and sg.description == nil then sg.description = r.description end
	end
	local cached = not query and Ini_Get(P.SITE_GAMES, site.id, ckey)
	if cached and cached ~= "" then
		local miss = cached:match("^%-(%d+)$")
		if not miss then
			local id, name, image = cached:match("^(.-)\t(.-)\t(.*)$")
			if id then
				apply({ site_id = tonumber(id) or id, name = name, image = image ~= "" and image or nil })
				return done(true)
			end
		elseif os.time() - tonumber(miss) < P.SITE_MISS_DAYS * 86400 then
			return done(false, site.name .. " has no page for " .. sg.search .. " (searched for \"" .. sg.search .. "\").")
		end
	end
	spawn(function()
		return site.def.find_game(site_ctx(site), { title = query or sg.search, platform = sg.platform })
	end, function(ok, r)
		if ok and type(r) == "table" and r.site_id then
			apply(r)
			Ini_Set(P.SITE_GAMES, site.id, ckey, tostring(r.site_id) .. "\t" .. tostring(r.name or "") .. "\t" .. tostring(r.image or ""))
			done(true)
		elseif ok then
			if not query then Ini_Set(P.SITE_GAMES, site.id, ckey, "-" .. os.time()) end
			done(false, site.name .. " has no page for " .. (query or sg.search) .. ".")
		else
			done(false, P.err_text(r), r)
		end
	end)
end

function P.browse_start(b)
	b.err, b.need, b.missing = nil, nil, nil
	if b.cats.top and #b.cats.top == 0 then b.cats.top = nil end
	browse_fetch(true)
	browse_cats(nil)
end

local function open_browse(g, i, query)
	local b = { src = g.sites[i], src_i = i, g = g, items = {}, page = 0, more = true, gen = 0, search = "", typed = "",
		sort = 1, cats = {}, focus_grid = true }
	browse = b
	mod_page = nil
	want_focus = "b_cats" -- the grid takes it once the first page is in (browse_view)
	if b.src.game.lookup and (query or not b.src.game.site_id) then
		b.finding, b.more = true, false
		P.site_lookup(b.src, function(found, err, raw)
			if browse ~= b then return end
			b.finding = false
			if found then
				b.more = true
				P.browse_start(b)
			else
				b.err = err
				b.need = type(raw) == "table" and raw.need or nil
				b.missing = not raw -- not found (rather than failed): offer to search by another name
			end
		end, query)
	else
		P.browse_start(b)
	end
end

-- Opens a game's page with the cursor on its top mod, or, when all its mods are on sites, on the
-- first site's Browse button.
local function open_game(g)
	game_page, mod_page, browse = g, nil, nil
	local shown = 0
	for _, m in ipairs(g.mods) do if not is_hidden(m.key) and nsfw_ok(m.nsfw) then shown = shown + 1 end end
	Gui_Select("mods_" .. g.key, 1)
	local first = nil -- the first site still listed (one with no mods for the game isn't)
	for i, src in ipairs(g.sites or {}) do if not first and P.has_mods(src) then first = i end end
	want_focus = shown == 0 and first and ("site_" .. first) or ("mods_" .. g.key)
end

local function open_mod(m)
	mod_page = m
	want_focus = "act_main"
	if m.src then load_details(m) end
end

local function go_back()
	if pick then return close_picker() end
	if mod_page then
		mod_page = nil
		if browse then want_focus = "b_grid"
		else want_focus = game_page and ("mods_" .. game_page.key) or P.TAB_FOCUS[tab] end
	elseif browse then
		-- opened from a game page (its site buttons) or from the SITES tab's site page
		want_focus = game_page and ("site_" .. browse.src_i) or (tab == P.SITES_TAB and "site_games") or P.TAB_FOCUS[tab]
		browse = nil
	elseif tab == P.SITES_TAB and P.site_open and not game_page then
		P.site_open = nil
		want_focus = "sites"
	elseif game_page then
		game_page = nil
		want_focus = P.TAB_FOCUS[tab]
	else
		Channel_Close()
	end
end

-- ---------------------------------------------------------------------------
-- drawing helpers (Saber Gui: src/saber/GUI.md in Saber's repo)

local ON_ACCENT = { 16, 18, 24, 255 }

-- A library game's own card art: its side cover (loose ROM) or _Saber/box.*; cached per game.
local function lib_art(e)
	local key = e.root or e.rom or ""
	if art_cache[key] == nil then
		local exts, cands = { "png", "jpg", "jpeg", "webp" }, {}
		if e.box and e.box ~= "" then cands[1] = e.box end -- the picture Saber shows (a disc's plugin art too)
		if e.saber and e.saber ~= "" then for _, x in ipairs(exts) do cands[#cands + 1] = e.saber .. "/box." .. x end end
		if e.rom and e.rom ~= "" then
			local base = e.rom:gsub("%.[%w]+$", "")
			for _, x in ipairs(exts) do cands[#cands + 1] = base .. "." .. x end
		end
		art_cache[key] = false
		for _, c in ipairs(cands) do if Exists(c) then art_cache[key] = c break end end
	end
	return art_cache[key] or nil
end

-- A catalog game's art: its own, else (a game a site found from the library) the library game's.
function P.game_art(g)
	return g.art or (g.lib_entry and lib_art(g.lib_entry)) or nil
end

-- A picture (file or URL) or, while it loads / when there's none, the title's initials.
local function art(r, path, title, fit, radius)
	radius = radius or 10
	if path and Gui_Image(r, path, { fit = fit or "cover", radius = radius }) then return true end
	Draw_Rect(r.x, r.y, r.w, r.h, Gui_Mix("panel", "accent", 0.22), radius)
	local s = ""
	for w in tostring(title or ""):gmatch("%w+") do
		s = s .. w:sub(1, 1):upper()
		if #s >= 2 then break end
	end
	local size = math.floor(math.min(r.h * 0.4, 72))
	Draw_Text(s, r.x + r.w / 2, r.y + (r.h - size) / 2, size, Gui_Alpha("text", 170), "center")
	return false
end

local function chip_w(text) return Text_Width(text, 14) + 22 end

-- A pill label at x, y (26 px high); solid = filled with the colour. -> its width
local function chip(x, y, text, color, solid)
	local w = chip_w(text)
	if solid then
		Draw_Rect(x, y, w, 26, color, 13)
		Draw_Text(text, x + w / 2, y + 6, 14, ON_ACCENT, "center")
	else
		Draw_Rect(x, y, w, 26, Gui_Alpha(color, 36), 13)
		Draw_Outline(x, y, w, 26, Gui_Alpha(color, 150), 1.5, 13)
		Draw_Text(text, x + w / 2, y + 6, 14, color, "center")
	end
	return w
end

-- chips(r, { {text, color, solid}, ... }) left to right (nil entries skipped)
local function chips(r, list)
	local x = r.x
	for i = 1, 8 do
		local c = list[i]
		if c then x = x + chip(x, r.y, c[1], c[2], c[3]) + 8 end
	end
end

-- Wrapped paragraphs ("\n" separated) down a Gui_Column.
local function paragraphs(col, text, size, color, w)
	local lh = math.floor(size * 1.4)
	for p in (text .. "\n"):gmatch("(.-)\n") do
		if p:match("%S") then
			local n = math.max(1, #(Text_Wrap(p, size, w) or {}))
			Gui_Label(col:next(n * lh), p, { size = size, color = color, wrap = true })
		else
			col:skip(math.floor(size * 0.5))
		end
	end
end

-- A card of label / value lines.
local function facts(r, rows)
	r = { x = r.x, y = r.y, w = r.w, h = math.min(r.h, 28 + 34 * #rows) }
	Gui_Panel(r, { color = Gui_Alpha("panel", 200) })
	local x, y, w = r.x + 22, r.y + 16, r.w - 44
	for _, row in ipairs(rows) do
		if y + 30 > r.y + r.h then break end
		Draw_Text(row[1]:upper(), x, y + 4, 13, "muted")
		Draw_Text_Fit(row[2], x + 140, y, w - 140, 18, "text")
		y = y + 34
	end
end

-- {label, value} rows, leaving out those with no value (the list may hold nils).
local function fact_rows(list, n)
	local out = {}
	for i = 1, n do
		local row = list[i]
		if row and row[2] and row[2] ~= "" then out[#out + 1] = row end
	end
	return out
end

-- Full-screen ambience from the page's art.
local function backdrop(path, w, h)
	if path then Draw_Image(path, 0, 0, w, h, { fit = "cover", alpha = 0.2 }) end
	Draw_Gradient(0, 0, w, h, { 0, 0, 0, 80 }, { 0, 0, 0, 190 })
end

local function mod_bits(m)
	local bits = {}
	if m.author ~= "" then bits[#bits + 1] = "by " .. m.author end
	if m.version ~= "" then bits[#bits + 1] = "v" .. m.version end
	local size = m.dl_size or (not m.url and m.size) or nil
	if human_size(size) then bits[#bits + 1] = human_size(size) end
	return table.concat(bits, "  ·  ")
end

-- The status chip of a mod: {text, color, solid} or nil.
local function status_chip(m)
	local st = status(m)
	if st == "installed" then return { "INSTALLED", "accent", true } end
	if st == "update" then return { "UPDATE", "warn", true } end
	if st == "local" then return { "ON THIS PC", "muted" } end
	if st == "busy" then return { "WORKING...", "accent" } end
	return nil
end

local function type_chip(m)
	if m.type == "hard" then return { "HARD MOD", "warn" } end
	if m.type == "port" then return { "PORT", "accent" } end
	return { "SOFT MOD", "accent" }
end

local function accent_button(id, r, label, o)
	o = o or {}
	o.size = o.size or 21
	o.color, o.color_hi = Gui_Mix("panel", "accent", 0.45), Gui_Mix("panel", "accent", 0.8)
	return Gui_Button(id, r, label, o)
end

-- A big two-line choice (the picker's install / clone buttons).
local function choice(id, r, title, text, tag)
	return Gui_Button(id, r, nil, { draw = function(rr, s)
		local on = s.focused or s.hovered
		Draw_Rect(rr.x, rr.y, rr.w, rr.h, on and Gui_Mix("panel", "accent", 0.32) or Gui_Alpha("panel", 235), 14)
		Draw_Rect(rr.x + 10, rr.y + 18, 5, rr.h - 36, on and "accent" or Gui_Alpha("text", 45), 3)
		Draw_Text(title, rr.x + 34, rr.y + 20, 25, "text")
		if tag then chip(rr.x + 34 + Text_Width(title, 25) + 14, rr.y + 21, tag, "accent", true) end
		local y = rr.y + 62
		for i, l in ipairs(Text_Wrap(text, 16, rr.w - 60) or {}) do
			if i > 3 then break end
			Draw_Text(l, rr.x + 34, y, 16, "muted")
			y = y + 23
		end
		if s.focused then Draw_Outline(rr.x, rr.y, rr.w, rr.h, "accent", 2.5, 14) end
	end })
end

-- A wide row of the game page's mod list.
local function mod_row(m, r, st)
	local active = st.selected and st.focused
	local fill = active and Gui_Mix("panel", "accent", 0.3) or (st.hovered and Gui_Mix("panel", "text", 0.08) or Gui_Alpha("panel", 205))
	Draw_Rect(r.x, r.y, r.w, r.h, fill, 12)
	local th = { x = r.x + 10, y = r.y + 10, w = math.floor((r.h - 20) * 16 / 9), h = r.h - 20 }
	art(th, m.art or m.game.art, m.name, "cover", 8)
	-- chips on the right
	local list = { type_chip(m), status_chip(m) }
	local cw = 0
	for i = 1, 2 do if list[i] then cw = cw + chip_w(list[i][1]) + 8 end end
	local cx = r.x + r.w - 16 - cw + 8
	for i = 1, 2 do
		local c = list[i]
		if c then cx = cx + chip(cx, r.y + 16, c[1], c[2], c[3]) + 8 end
	end
	local tx = th.x + th.w + 18
	Draw_Text_Fit(m.name, tx, r.y + 16, r.x + r.w - tx - cw - 24, 21, "text")
	local sub = mod_bits(m)
	if sub == "" then sub = m.type == "hard" and "Changes the game's files" or m.type == "port" and "Its own game in GAMES" or "Loads on top of the game" end
	Draw_Text_Fit(sub, tx, r.y + 46, r.x + r.w - tx - 16, 15, "muted")
	if job and job.mod == m then
		Gui_Progress({ x = tx, y = r.y + r.h - 24, w = r.x + r.w - tx - 16, h = 10 }, job.frac or -1)
	end
	if active then Draw_Outline(r.x, r.y, r.w, r.h, "accent", 2.5, 12) end
end

-- An empty-state card with an optional button. -> pressed
local function empty_card(r, title, text, button)
	local c = Gui_Center(r, math.min(r.w - 40, 620), button and 220 or 150)
	Gui_Panel(c)
	local col = Gui_Column(Gui_Inset(c, 28, 24), 10)
	Gui_Label(col:next(32), title, { size = 26, align = "center" })
	Gui_Label(col:next(48), text, { size = 16, color = "muted", align = "center", wrap = true })
	if button then return Gui_Button("empty_btn", Gui_Center(col:rest(), 320, 52), button) end
	return false
end

-- tile cell height for 16:9 art + two text lines, in a grid of `cols` across w
local function tile_h(w, cols, gap) return ((w - gap * (cols - 1)) / cols - 14) * 9 / 16 + 66 end

-- ---------------------------------------------------------------------------
-- pages

-- A five-pointed star (outline, or filled with lines when `fill`), centred in an s x s box at x, y.
local function star(x, y, s, color, fill)
	local cx, cy, ro, ri = x + s / 2, y + s / 2 + s * 0.04, s * 0.5, s * 0.21
	local pts = {}
	for k = 0, 9 do
		local a = -math.pi / 2 + k * math.pi / 5
		local r = k % 2 == 0 and ro or ri
		pts[#pts + 1] = { cx + math.cos(a) * r, cy + math.sin(a) * r }
	end
	for k = 1, 10 do
		local p, q = pts[k], pts[k % 10 + 1]
		if fill then Draw_Line(cx, cy, p[1], p[2], color, ri * 1.1) end
		Draw_Line(p[1], p[2], q[1], q[2], color, 2)
	end
end

-- The "every platform" tile beside the console icons: four squares, like Saber's GAMES rail.
local function all_tile(x, y, s)
	Draw_Rect(x, y, s, s, Gui_Alpha("accent", 46), math.floor(s * 0.3))
	Draw_Outline(x, y, s, s, Gui_Alpha("accent", 120), 1.5, math.floor(s * 0.3))
	local q = math.floor(s * 0.22)
	for k = 0, 3 do
		local sx = x + s / 2 + (k % 2 == 0 and (-q - 2) or 2)
		local sy = y + s / 2 + (k < 2 and (-q - 2) or 2)
		Draw_Rect(sx, sy, q, q, "accent", 2)
	end
end

-- A row of a left filter column (platforms, a site's categories); depth > 0 = a subcategory.
-- icon = a platform ("wii", "pc"...: Saber's console icon), "all" or "fav" (a star).
local function side_row(rr, st, text, count, on, depth, icon)
	depth = depth or 0
	local active = st.selected and st.focused
	if active then Draw_Rect(rr.x, rr.y, rr.w, rr.h, Gui_Mix("panel", "accent", 0.3), 10)
	elseif st.hovered then Draw_Rect(rr.x, rr.y, rr.w, rr.h, Gui_Alpha("text", 14), 10) end
	local x = rr.x + 20 + depth * 18
	local size = depth > 0 and 17 or 19
	if on then Draw_Rect(x - 16, rr.y + 13, 4, rr.h - 26, "accent", 2) end
	if icon and Draw_Platform_Icon then -- older Saber: names only
		local s = math.floor(rr.h * 0.62)
		local iy = rr.y + math.floor((rr.h - s) / 2)
		if icon == "all" then all_tile(x, iy, s)
		elseif icon == "fav" then star(x + s * 0.3, iy, s, "accent", true)
		else Draw_Platform_Icon(icon, x, iy, s) end
		x = x + math.floor(s * 1.6) + 10 -- the widest icon, so the names line up
	end
	Draw_Text_Fit(text, x, rr.y + (rr.h - size) / 2, rr.x + rr.w - x - 56, size, on and "text" or "muted")
	if count then Draw_Text(tostring(count), rr.x + rr.w - 16, rr.y + (rr.h - 15) / 2, 15, "muted", "right") end
	if active then Draw_Outline(rr.x, rr.y, rr.w, rr.h, "accent", 2, 10) end
end

local saber_page -- SABER MODS tab (below)
local TABS = { "MY GAMES", "ALL GAMES", "SABER MODS", "SITES", "INSTALLED", "HIDDEN" }

local function header(r)
	local logo, rest = Gui_Cut(r, "left", 260, 20)
	Draw_Text("MOD", logo.x, logo.y + 12, 36, "text")
	Draw_Text("HACK", logo.x + Text_Width("MOD", 36) + 2, logo.y + 12, 36, "accent")
	local info, mid = Gui_Cut(rest, "right", 260, 20)
	local sel, changed = Gui_Tabs("tabs", mid, TABS, tab)
	if changed then
		tab, game_page, mod_page, browse = sel, nil, nil, nil
		if pick then close_picker() end
		want_focus = (tab == P.SITES_TAB and P.site_open) and "site_games" or P.TAB_FOCUS[tab]
	end
	local n = 0
	for _ in pairs(registry) do n = n + 1 end
	local line = state == "loading" and "Loading the catalog..." or (#games .. " games  ·  " .. n .. " installed")
	for _, site in ipairs(sites) do
		if site.discovering then line = line .. "  ·  " .. site.name .. "..." end
	end
	Draw_Text_Fit(line, info.x, info.y + 22, info.w, 15, "muted")
end

-- A game is listed by the NSFW filter: "hide" drops games whose mods are all adult only, "only" keeps
-- the games a site knows has adult-only mods (site games with an `adult` count: DEG Mods).
local function game_listed(g)
	if nsfw_mode == "all" then return true end
	if nsfw_mode == "hide" then return not g.nsfw end
	for _, x in ipairs(g.sites or {}) do
		if (tonumber(x.game.adult) or 0) > 0 then return true end
	end
	return false
end

-- The games a tab lists before the platform / search filters: not hidden, through the NSFW filter, and
-- with mods found (mod_count; or installed ones). P.checking = those whose count is still being asked.
local function tab_games()
	local out = {}
	P.checking = 0
	for _, g in ipairs(games) do
		if (tab ~= 1 or #owned(g) > 0) and game_listed(g) and not game_hidden(g) then
			local n, known = mod_count(g)
			if n > 0 or installed_count(g) > 0 then
				out[#out + 1] = g
			elseif not known and Online() then
				P.checking = P.checking + 1
			end
		end
	end
	return out
end

-- The grid's games: the platform row ("fav" = favorites) and search, favorites first, then the
-- player's order (A to Z, most mods: mod_count, which also asks the sites for counts it lacks).
local function shown_games()
	local out = {}
	local q = query:lower()
	for _, g in ipairs(tab_games()) do
		if (not platform or g.platform == platform or (platform == "fav" and is_favorite(g)))
			and (q == "" or g.name:lower():find(q, 1, true)) then
			out[#out + 1] = g
		end
	end
	local by = GAME_SORTS[game_sort].id
	local n = {}
	if by == "mods" then for _, g in ipairs(out) do n[g] = mod_count(g) end end
	table.sort(out, function(a, b)
		local fa, fb = is_favorite(a), is_favorite(b)
		if fa ~= fb then return fa end
		if by == "mods" and n[a] ~= n[b] then return n[a] > n[b] end
		if by == "za" then return a.name:lower() > b.name:lower() end
		return a.name:lower() < b.name:lower()
	end)
	return out
end

-- Favorite / Hide game buttons for game g in r (game page and a site list's head).
local function game_actions(id, r, g)
	local cells = Gui_Split(r, "h", { 1, 1 }, 10)
	local fav = is_favorite(g)
	-- the star sits left of the label (spaces make room for it)
	local _, st = Gui_Button(id .. "_fav", cells[1], "         Favorite", { size = 16, align = "left" })
	star(cells[1].x + 16, cells[1].y + (cells[1].h - 20) / 2, 20, fav and "accent" or "muted", fav)
	if st.pressed then say(P.toggle_favorite(g) and (g.name .. " is a favorite: it's listed first.") or (g.name .. " isn't a favorite anymore.")) end
	if Gui_Button(id .. "_hide", cells[2], game_hidden(g) and "Unhide game" or "Hide game", { size = 16 }) then
		if game_hidden(g) then
			unhide_mod("game:" .. g.key)
			say(g.name .. " shows in the lists again.")
		else
			P.hide_game(g)
			say(g.name .. " is hidden. The HIDDEN tab brings it back.")
			browse, mod_page, game_page = nil, nil, nil
			want_focus = "games"
		end
	end
end

-- A dropdown: a button showing the current choice (items[cur]); pressing it lists the choices under it
-- (drawn last by draw_dropdown, over the page). pick(i) runs when another one is chosen.
local function dropdown(id, r, items, cur, pick)
	local pressed, st = Gui_Button(id, r, tostring(items[cur] or ""), { size = 17, align = "left" })
	local cx, cy = r.x + r.w - 22, r.y + r.h * 0.5
	Draw_Line(cx - 6, cy - 3, cx, cy + 3, "muted", 2)
	Draw_Line(cx, cy + 3, cx + 6, cy - 3, "muted", 2)
	if pressed then
		drop = { id = id .. "/drop", r = r, items = items, cur = cur, pick = pick }
		Gui_Open(drop.id)
	end
	return st
end

local function draw_dropdown(w, h)
	if not drop then return end
	if not Gui_Is_Open(drop.id) then drop = nil return end
	local row_h, pad = 46, 14
	local dw = math.max(drop.r.w, 300)
	local dh = #drop.items * (row_h + 4) + pad * 2
	local x = math.min(drop.r.x, w - dw - 12)
	local y = drop.r.y + drop.r.h + 6
	if y + dh > h - 12 then y = math.max(12, drop.r.y - dh - 6) end
	local open, content = Gui_Popup(drop.id, { x = x, y = y, w = dw, h = dh }, { dim = false })
	if not open then return end
	local d = drop
	local picked = Gui_List(d.id .. "/list", content, #d.items, row_h, function(i)
		return { text = tostring(d.items[i]), checked = i == d.cur }
	end, { sel = d.cur })
	Gui_Popup_End()
	if picked then
		Gui_Close(d.id)
		drop = nil
		if picked ~= d.cur then d.pick(picked) end
	end
end

P.NSFW_MODES = { "hide", "all", "only" }
P.NSFW_ITEMS = { "Hide NSFW", "Show All", "Show Only NSFW" }

-- The NSFW filter's dropdown. Leaving "Hide NSFW" asks first (18+); a change refreshes an open site list.
local function nsfw_button(id, r)
	local cur = 1
	for i, m in ipairs(P.NSFW_MODES) do if m == nsfw_mode then cur = i end end
	dropdown(id, r, P.NSFW_ITEMS, cur, function(i)
		local mode = P.NSFW_MODES[i]
		local function apply()
			P.set_nsfw(mode)
			say(mode == "hide" and "Adult-only mods are hidden." or mode == "all" and "Adult-only mods are shown with the rest."
				or "Only adult-only mods are shown.")
			if browse then browse_fetch(true) end
		end
		if mode == "hide" or nsfw_mode ~= "hide" then return apply() end
		Dialog_Info("Show adult-only (NSFW) mods?\n\nModHack hides every mod its site marks as adult only " ..
			"(and DEG Mods mods whose title or tags say so) unless you choose otherwise. Only continue if you are 18 or older.",
			{ "I'm 18+: " .. P.NSFW_ITEMS[i], "Keep them hidden" }, function(k)
			if k == 1 then apply() end
		end)
	end)
end

local function platform_rows(list_for)
	local counts, order = {}, {}
	for _, g in ipairs(list_for) do
		if not counts[g.platform] then order[#order + 1] = g.platform end
		counts[g.platform] = (counts[g.platform] or 0) + 1
	end
	table.sort(order, function(a, b) return platform_name(a) < platform_name(b) end)
	local rows = { { text = "All platforms", on = platform == nil, count = #list_for } }
	local favs = 0
	for _, g in ipairs(list_for) do if is_favorite(g) then favs = favs + 1 end end
	if favs > 0 then rows[#rows + 1] = { text = "Favorites", on = platform == "fav", count = favs, id = "fav" } end
	for _, p in ipairs(order) do rows[#rows + 1] = { text = platform_name(p), on = platform == p, count = counts[p], id = p } end
	return rows
end

-- The mod of an installed.txt key: a catalog mod, or a site mod (site_key).
local function installed_mod(key, r)
	if mods_by[key] or site_mods[key] then return mods_by[key] or site_mods[key] end
	local sid, plat, gid, id = key:match("^@([^/]+)/([^/]+)/([^/]+)/([^/]+)$")
	if not sid then return nil end
	for _, g in ipairs(games) do
		if g.platform == plat and g.ids[gid] then
			for _, src in ipairs(g.sites or {}) do
				if src.site.id == sid then return site_mod(src, g, { id = tonumber(id) or id, name = r.name }) end
			end
		end
	end
	return nil
end

local function installed_list()
	local out = {}
	for key, r in pairs(registry) do out[#out + 1] = { key = key, r = r, m = installed_mod(key, r) } end
	table.sort(out, function(a, b) return (a.r.name or a.key):lower() < (b.r.name or b.key):lower() end)
	return out
end

local function installed_page(body)
	local list = installed_list()
	if #list == 0 then
		if empty_card(body, "Nothing installed yet", "Mods you install show up here, with the game they're on.", "Browse all games") then
			tab, want_focus = 2, "games"
		end
		return
	end
	local cols = math.max(2, math.floor(body.w / 360))
	local picked = Gui_Grid("installed", body, #list, { cols = cols, cell_h = tile_h(body.w, cols, 18), gap = 18 }, function(i)
		local it = list[i]
		local m = it.m
		return {
			title = m and m.name or it.r.name, image = m and (m.art or m.game.art) or nil,
			sub = it.r.type == "port" and "Port  ·  its own game in GAMES" or
				((it.r.copy == "1" and "on the copy " or "on ") .. it.r.title .. "  ·  " .. (it.r.type == "hard" and "Hard" or "Soft")),
			badge = m and status(m) == "update" and "Update" or nil,
		}
	end)
	if picked then
		local it = list[picked]
		if it.m then open_mod(it.m) else say("This mod isn't in the catalog anymore" .. (state == "loading" and " (still loading)." or ".")) end
	end
end

-- The mods the player hid (Hide on a mod's page); opening one leads to Unhide.
local function hidden_page(body)
	local list = {}
	for key, h in pairs(hidden) do list[#list + 1] = { key = key, h = h } end
	table.sort(list, function(a, b) return (a.h.name or a.key):lower() < (b.h.name or b.key):lower() end)
	if #list == 0 then
		empty_card(body, "Nothing hidden", "Hide a mod or a game from its page and it stops showing up in the lists. It comes back from here.")
		return
	end
	local by_key = {}
	for _, g in ipairs(games) do by_key[g.key] = g end
	local cols = math.max(2, math.floor(body.w / 360))
	local picked = Gui_Grid("hidden", body, #list, { cols = cols, cell_h = tile_h(body.w, cols, 18), gap = 18 }, function(i)
		local it = list[i]
		local g = by_key[it.h.game]
		local is_game = it.key:sub(1, 5) == "game:"
		return { title = it.h.name ~= "" and it.h.name or it.key, image = it.h.art or (g and g.art) or nil,
			sub = is_game and ("Game" .. (g and ("  ·  " .. platform_name(g.platform)) or "")) or (g and g.name or ""),
			badge = is_game and "Hidden game" or "Hidden" }
	end)
	if picked then
		local it = list[picked]
		local g = by_key[it.h.game]
		local is_game = it.key:sub(1, 5) == "game:"
		local m = nil
		if not is_game then m = mods_by[it.key] or site_mods[it.key] or installed_mod(it.key, { name = it.h.name }) end
		if is_game and g then
			open_game(g) -- its page, with Unhide game
		elseif m then
			open_mod(m)
		else
			Dialog_Info((it.h.name ~= "" and it.h.name or "This") .. " isn't in the catalog right now" ..
				(state == "loading" and " (still loading)" or "") .. ". Unhide it anyway?", { "Unhide", "Cancel" }, function(i)
				if i == 1 then unhide_mod(it.key) end
			end)
		end
	end
end

-- SABER MODS: the catalog's own mods (the Games/ folders of the repos in sources.txt, set up for Saber),
-- not the ones the mod sites list, by kind: soft / hard / ports, a search over mod and game names.
P.SABER_KINDS = {
	{ id = "soft", name = "Soft mods", none = "No soft mods in the catalog yet." },
	{ id = "hard", name = "Hard mods", none = "No hard mods in the catalog yet." },
	{ id = "port", name = "Ports", none = "No ports in the catalog yet." },
}
P.saber_kind, P.saber_query = 1, ""

local function saber_mods(kind)
	local out, q = {}, P.saber_query:lower()
	for _, m in pairs(mods_by) do
		if m.type == kind and not m.src and not is_hidden(m.key) and (q == "" or m.name:lower():find(q, 1, true)
			or m.game.name:lower():find(q, 1, true)) then
			out[#out + 1] = m
		end
	end
	table.sort(out, function(a, b)
		if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
		return a.game.name:lower() < b.game.name:lower()
	end)
	return out
end

saber_page = function(body)
	local lists = {}
	for i, k in ipairs(P.SABER_KINDS) do lists[i] = saber_mods(k.id) end
	local side, main = Gui_Cut(body, "left", 320, 24)
	Gui_Panel(side, { color = Gui_Alpha("panel", 190) })
	Gui_Group("saber_kinds", { trap = "y" })
	local kp = Gui_List("saber_kinds", Gui_Inset(side, 10), #P.SABER_KINDS, 50, function(i, rr, st)
		side_row(rr, st, P.SABER_KINDS[i].name, #lists[i], P.saber_kind == i, 0)
	end, { sel = P.saber_kind })
	Gui_Group_End()
	if kp then P.saber_kind = kp end
	local kind = P.SABER_KINDS[P.saber_kind]
	local list = lists[P.saber_kind]

	local bar, rest = Gui_Cut(main, "top", 54, 14)
	P.saber_query = Gui_TextInput("saber_search", bar, P.saber_query, "Search Saber mods and their games")
	local line
	line, rest = Gui_Cut(rest, "top", 22, 12)
	Draw_Text_Fit(#list .. " " .. kind.name:lower() .. " from the Saber catalog" ..
		(kind.id == "port" and "  ·  each installs as its own game in GAMES" or kind.id == "hard" and
			"  ·  installed into a game in your library" or "  ·  turned on / off from the game's Mods menu"),
		line.x, line.y, line.w, 16, "muted")
	if #list == 0 then
		if state == "loading" then
			Gui_Progress(Gui_Center(rest, 420, 40), -1, "Loading the catalog...")
		else
			empty_card(rest, "Nothing here", P.saber_query ~= "" and ("Nothing matches \"" .. P.saber_query .. "\".") or kind.none)
		end
		return
	end
	local cols = math.max(2, math.floor(rest.w / 330))
	local picked = Gui_Grid("saber_mods", rest, #list, { cols = cols, cell_h = tile_h(rest.w, cols, 18), gap = 18 }, function(i)
		local m = list[i]
		local t = { title = m.name, image = m.art or P.game_art(m.game) }
		t.sub = m.game.name .. "  ·  " .. platform_name(m.game.platform) .. (m.author ~= "" and ("  ·  " .. m.author) or "")
		local st = status(m)
		t.badge = st == "update" and "Update" or st == "installed" and "Installed" or st == "local" and "On this PC" or nil
		return t
	end)
	if picked then open_mod(list[picked]) end
end

-- SITES: every mod site (sites/*.lua), then a site's games with their mods on it. Sites list mods per game
-- (their list(s, game, q)), so a site's mods are reached through its games; picking one opens the usual
-- site browser (categories, search, sort, more pages). Sites can have thousands, so the list filters
-- itself: your games first (when you have any of them), games it has no mods for left out, the NSFW
-- filter and hidden games applied, most mods first; platform, search and A to Z on top.
P.site_open = nil  -- the site whose games are shown
P.site_who = nil   -- "mine" | "all"; nil = mine when the player has any of its games
P.site_plat, P.site_query, P.site_sort = nil, "", 1
P.SITE_SORTS = { { id = "mods", name = "Most mods" }, { id = "az", name = "A to Z" } }
P.site_cache = {}  -- site.id -> { t, list = { {g, i, x, mine} } } (owned() is too slow for every frame)

-- A site's games: { g, i = its index in g.sites, x = that entry, mine = the player has it }, cached 2 s.
function P.site_games(site)
	local c = P.site_cache[site.id]
	if c and Time() - c.t < 2 then return c.list end
	local list = {}
	for _, g in ipairs(games) do
		for i, x in ipairs(g.sites or {}) do
			if x.site == site then
				list[#list + 1] = { g = g, i = i, x = x, mine = #owned(g) > 0 }
				break
			end
		end
	end
	P.site_cache[site.id] = { t = Time(), list = list }
	return list
end

-- The setting a site still needs (its first one, unset), for a badge: its name, else nil.
function P.site_needs(site)
	local st = type(site.def.settings) == "table" and site.def.settings[1] or nil
	if st and not P.site_setting(site, st.key) then return P.setting_def(site, st.key).name or st.key end
end

function P.sites_list(body)
	if #sites == 0 then
		empty_card(body, "No mod sites", "This ModHack has no sites/*.lua scripts.")
		return
	end
	local cols = math.max(2, math.floor(body.w / 360))
	local picked = Gui_Grid("sites", body, #sites, { cols = cols, cell_h = tile_h(body.w, cols, 18), gap = 18 }, function(i)
		local site = sites[i]
		local list, mine = P.site_games(site), 0
		for _, it in ipairs(list) do if it.mine then mine = mine + 1 end end
		local sub = #list .. (#list == 1 and " game" or " games") .. (mine > 0 and ("  ·  " .. mine .. " of yours") or "")
		if site.discovering then sub = sub .. "  ·  finding games..." end
		local need = P.site_needs(site)
		local art = nil -- the art of its first game of yours, else its first game
		for _, it in ipairs(list) do if it.mine then art = P.game_art(it.g) break end end
		if not art and list[1] then art = P.game_art(list[1].g) end
		return { title = site.name, image = art, sub = sub, badge = need and ("Needs " .. need) or nil }
	end)
	if picked then
		P.site_open, P.site_who, P.site_plat, P.site_query = sites[picked], nil, nil, ""
		want_focus = "site_games"
	end
end

function P.site_page(body, site)
	local all = P.site_games(site)
	local mine_n = 0
	for _, it in ipairs(all) do if it.mine then mine_n = mine_n + 1 end end
	local who = P.site_who or (mine_n > 0 and "mine" or "all")

	-- the automatic filters, then the player's (platform, search)
	local base, plats, plat_n = {}, {}, {}
	for _, it in ipairs(all) do
		if (who == "all" or it.mine) and game_listed(it.g) and not game_hidden(it.g) and P.has_mods(it.x) then
			base[#base + 1] = it
			local p = it.g.platform
			if not plat_n[p] then plats[#plats + 1] = p end
			plat_n[p] = (plat_n[p] or 0) + 1
		end
	end
	table.sort(plats, function(a, b) return platform_name(a) < platform_name(b) end)
	if P.site_plat and not plat_n[P.site_plat] then P.site_plat = nil end
	local q = P.site_query:lower()
	local list, counting = {}, 0
	for _, it in ipairs(base) do
		if (not P.site_plat or it.g.platform == P.site_plat) and (q == "" or it.g.name:lower():find(q, 1, true)) then
			local n, pending = site_count(it.x)
			it.n = n
			if pending then counting = counting + 1 end
			list[#list + 1] = it
		end
	end
	local by = P.SITE_SORTS[P.site_sort].id
	table.sort(list, function(a, b)
		if by == "mods" and (a.n or -1) ~= (b.n or -1) then return (a.n or -1) > (b.n or -1) end
		return a.g.name:lower() < b.g.name:lower()
	end)

	-- left: whose games, then platforms
	local rows = {
		{ text = "Your games", count = mine_n, on = who == "mine", who = "mine" },
		{ text = "All games", count = #all, on = who == "all", who = "all" },
	}
	if #plats > 1 then
		rows[#rows + 1] = { text = "All platforms", count = #base, on = P.site_plat == nil, plat = false, icon = "all" }
		for _, p in ipairs(plats) do
			rows[#rows + 1] = { text = platform_name(p), count = plat_n[p], on = P.site_plat == p, plat = p, icon = p }
		end
	end
	local side, main = Gui_Cut(body, "left", 320, 24)
	Gui_Panel(side, { color = Gui_Alpha("panel", 190) })
	Gui_Group("site_filters", { trap = "y" })
	local sp = Gui_List("site_filters", Gui_Inset(side, 10), #rows, 50, function(i, rr, st)
		local row = rows[i]
		side_row(rr, st, row.text, row.count, row.on, row.plat ~= nil and 1 or 0, row.icon)
	end)
	Gui_Group_End()
	if sp then
		local row = rows[sp]
		if row.who then P.site_who = row.who else P.site_plat = row.plat or nil end
	end

	-- head: Back, the site, its setting
	local head, rest = Gui_Cut(main, "top", 44, 10)
	local back_r
	back_r, head = Gui_Cut(head, "left", 120, 18)
	if Gui_Button("site_back", back_r, "Back", { size = 17 }) then go_back() end
	local need = P.site_needs(site)
	local st = type(site.def.settings) == "table" and site.def.settings[1] or nil
	if st then
		local set_r
		set_r, head = Gui_Cut(head, "right", 260, 12)
		local name = P.setting_def(site, st.key).name or st.key
		if Gui_Button("site_setting", set_r, (need and "Enter " or "Change ") .. name, { size = 16 }) then
			open_site_setting(site, st.key, function() P.site_cache[site.id] = nil end)
		end
	end
	Gui_Label(head, site.name, { size = 30, valign = "center" })

	local bar
	bar, rest = Gui_Cut(rest, "top", 54, 14)
	local nsfw_r, sort_r, search_r
	nsfw_r, search_r = Gui_Cut(bar, "right", 215, 12)
	sort_r, search_r = Gui_Cut(search_r, "right", 230, 12)
	P.site_query = Gui_TextInput("site_search", search_r, P.site_query, "Search " .. site.name .. "'s games")
	local names = {}
	for i, so in ipairs(P.SITE_SORTS) do names[i] = "Sort: " .. so.name end
	dropdown("site_sort", sort_r, names, P.site_sort, function(i) P.site_sort = i end)
	nsfw_button("site_nsfw", nsfw_r)

	local line
	line, rest = Gui_Cut(rest, "top", 22, 12)
	Draw_Text_Fit(#list .. (#list == 1 and " game" or " games") .. " with mods on " .. site.name ..
		(who == "mine" and " (yours)" or "") .. "  ·  pick one for its mods" ..
		(counting > 0 and ("  ·  counting mods for " .. counting .. " more...") or "") ..
		(need and ("  ·  needs your " .. need) or ""), line.x, line.y, line.w, 16, need and "warn" or "muted")
	if #list == 0 then
		if site.discovering or state == "loading" then
			Gui_Progress(Gui_Center(rest, 420, 40), -1, "Finding " .. site.name .. "'s games...")
		elseif who == "mine" and #all > 0 and q == "" then
			if empty_card(rest, "None of your games", site.name .. " has no mods for the games in your library or on your drives.", "Show all its games") then
				P.site_who = "all"
			end
		else
			empty_card(rest, "No games here", q ~= "" and ("Nothing matches \"" .. P.site_query .. "\".") or "Nothing for this filter.")
		end
		return
	end
	local cols = math.max(2, math.floor(rest.w / 330))
	local picked = Gui_Grid("site_games", rest, #list, { cols = cols, cell_h = tile_h(rest.w, cols, 18), gap = 18 }, function(i)
		local it = list[i]
		local t = { title = it.g.name, image = P.game_art(it.g) }
		t.sub = platform_name(it.g.platform) .. "  ·  " .. (it.n and (it.n .. (it.n == 1 and " mod" or " mods")) or "counting...")
		if it.n then t.count = it.n end
		if it.mine then t.badge = "In library" end
		return t
	end)
	if picked then open_browse(list[picked].g, list[picked].i) end
end

function P.sites_page(body)
	if P.site_open then return P.site_page(body, P.site_open) end
	return P.sites_list(body)
end

local function list_page(body)
	if tab == 3 then return saber_page(body) end
	if tab == P.SITES_TAB then return P.sites_page(body) end
	if tab == 5 then return installed_page(body) end
	if tab == 6 then return hidden_page(body) end
	local rows = platform_rows(tab_games())
	local still = platform == nil
	for _, row in ipairs(rows) do if row.id == platform then still = true end end
	if not still then platform = nil end -- its last game went (unfavorited, hidden...)
	local side, main = Gui_Cut(body, "left", 320, 24)
	Gui_Panel(side, { color = Gui_Alpha("panel", 190) })
	Gui_Group("platforms", { trap = "y" })
	local sp = Gui_List("platforms", Gui_Inset(side, 10), #rows, 50, function(i, rr, st)
		local row = rows[i]
		side_row(rr, st, row.text, row.count, row.on, 0, row.id or "all")
	end)
	Gui_Group_End()
	if sp then platform = rows[sp].id end

	local bar, rest = Gui_Cut(main, "top", 54, 14)
	local ref_r, search_r = Gui_Cut(bar, "right", 220, 12)
	local nsfw_r, sort_r
	nsfw_r, search_r = Gui_Cut(search_r, "right", 215, 12)
	sort_r, search_r = Gui_Cut(search_r, "right", 230, 12)
	query = Gui_TextInput("search", search_r, query, "Search games")
	local names = {}
	for i, s in ipairs(GAME_SORTS) do names[i] = "Sort: " .. s.name end
	dropdown("sort", sort_r, names, game_sort, function(i) P.set_game_sort(i) end)
	nsfw_button("nsfw", nsfw_r)
	if Gui_Button("refresh", ref_r, state == "loading" and "Refreshing..." or "Refresh catalog", { disabled = state == "loading" }) then
		refresh_library()
		refresh()
	end
	local line
	line, rest = Gui_Cut(rest, "top", 22, 12)
	local list = shown_games()
	if message then
		Draw_Text_Fit(message, line.x, line.y, line.w, 16, "warn")
	elseif not has_library then
		Draw_Text_Fit("This Saber can't list your library: hard mods need a newer Saber.", line.x, line.y, line.w, 16, "warn")
	else
		Draw_Text_Fit(#list .. (#list == 1 and " game" or " games") .. (tab == 1 and " in your library or drives with mods" or " with mods") ..
			(P.checking > 0 and ("  ·  looking for mods for " .. P.checking .. " more...") or ""), line.x, line.y, line.w, 16, "muted")
	end

	if #list == 0 then
		if state == "loading" then
			Gui_Progress(Gui_Center(rest, 420, 40), -1, "Loading the catalog...")
		elseif P.checking > 0 and query == "" then
			Gui_Progress(Gui_Center(rest, 420, 40), -1, "Looking for mods for your games...")
		elseif tab == 1 and #games > 0 and query == "" and not platform then
			if empty_card(rest, "No mods for your games yet", "None of the games in your library or on your drives have mods in the catalog. Have a look through all of them.", "Browse all games") then
				tab, want_focus = 2, "games"
			end
		else
			empty_card(rest, "No games here", query ~= "" and ("Nothing matches \"" .. query .. "\".") or "Nothing for this platform.")
		end
		return
	end
	local cols = math.max(2, math.floor(rest.w / 330))
	local picked = Gui_Grid("games", rest, #list, { cols = cols, cell_h = tile_h(rest.w, cols, 18), gap = 18 }, function(i)
		local g = list[i]
		local n = installed_count(g)
		local t = { title = g.name, image = P.game_art(g) }
		t.sub = platform_name(g.platform)
		local ports = 0
		for _, m in ipairs(g.mods) do if m.type == "port" then ports = ports + 1 end end
		local mods = #g.mods - ports
		if mods > 0 or not g.sites then t.sub = t.sub .. "  ·  " .. mods .. (mods == 1 and " mod" or " mods") end
		if ports > 0 then t.sub = t.sub .. "  ·  " .. ports .. (ports == 1 and " port" or " ports") end
		local named = {}
		for _, src in ipairs(g.sites or {}) do
			if not named[src.site.name] and P.has_mods(src) then t.sub = t.sub .. "  ·  " .. src.site.name end
			named[src.site.name] = true
		end
		if n > 0 then t.badge = n .. " installed" elseif tab ~= 1 and #owned(g) > 0 then t.badge = "In library" end
		if is_favorite(g) then t.badge = t.badge and ("Favorite  ·  " .. t.badge) or "Favorite" end
		local c = mod_count(g)
		if c > 0 then t.count = c end
		return t
	end)
	if picked then open_game(list[picked]) end
end

-- Left column head: Back, overline, title, chips. -> the column, for the rest
local function page_head(main, overline, title, chip_list)
	local col = Gui_Column(main, 10)
	local top = col:next(40)
	local back_r = { x = top.x, y = top.y, w = 120, h = 40 }
	if Gui_Button("back", back_r, "Back", { size = 17 }) then go_back() end
	Draw_Text_Fit(overline, back_r.x + back_r.w + 18, top.y + 11, top.w - back_r.w - 18, 16, "accent")
	col:skip(4)
	Gui_Label(col:next(54), title, { size = 44 })
	chips(col:next(26), chip_list)
	col:skip(8)
	return col
end

local function game_view(body)
	local g = game_page
	local mine = owned(g)
	local n = installed_count(g)
	local side, main = Gui_Cut(body, "right", math.floor(body.w * 0.36), 36)

	-- right: art + facts
	local art_r, rest = Gui_Cut(side, "top", math.floor(side.w * 9 / 16), 16)
	art(art_r, P.game_art(g), g.name, "cover", 14)
	local names = {}
	for _, e in ipairs(mine) do names[#names + 1] = e.title end
	facts(rest, fact_rows({
		{ "Platform", platform_name(g.platform) },
		{ "Mods", tostring(mod_count(g)) },
		{ "Installed", n > 0 and tostring(n) or nil },
		{ "Your copy", #mine > 0 and table.concat(names, ", ") or "Not in your library" },
	}, 4))

	-- left: about + mods
	local col = page_head(main, platform_name(g.platform):upper(), g.name, {
		#mine > 0 and { "IN YOUR LIBRARY", "accent", true } or { "NOT IN YOUR LIBRARY", "muted" },
		{ mod_count(g) .. (mod_count(g) == 1 and " MOD" or " MODS"), "text" },
		n > 0 and { n .. " INSTALLED", "accent" } or nil,
	})
	game_actions("game", col:next(44), g)
	col:skip(6)
	local about = g.description ~= "" and g.description:gsub("\n", " ") or nil
	if #mine == 0 then
		about = (about and (about .. " ") or "") .. "Soft mods can be installed now and load when you play it; hard mods need the game in GAMES first; ports need it to run."
	end
	if about then
		local lines = math.min(4, #(Text_Wrap(about, 17, main.w) or {}))
		Gui_Label(col:next(lines * 24), about, { size = 17, color = "muted", wrap = true })
		col:skip(8)
	end
	-- mod sites (sites/*.lua) that cover this game and have mods for it (a known 0 leaves the site out)
	local srcs = {}
	for i, src in ipairs(g.sites or {}) do if P.has_mods(src) then srcs[#srcs + 1] = i end end
	if #srcs > 0 then
		local cells = Gui_Split(col:next(64), "h", math.max(2, #srcs), 12)
		for k, i in ipairs(srcs) do
			if cells[k] and accent_button("site_" .. i, cells[k], "Browse " .. g.sites[i].site.name, { size = 20 }) then open_browse(g, i) end
		end
		col:skip(10)
	end
	if #g.mods == 0 and #srcs > 0 then return end
	local list = {}
	for _, m in ipairs(g.mods) do if not is_hidden(m.key) and nsfw_ok(m.nsfw) then list[#list + 1] = m end end
	local label = col:next(18)
	local head = #srcs > 0 and "PICKED BY MODHACK" or "MODS"
	if #list < #g.mods then head = head .. "  ·  " .. (#g.mods - #list) .. " HIDDEN" end
	Draw_Text(head, label.x, label.y, 14, "muted")
	local picked = Gui_List("mods_" .. g.key, col:rest(), #list, 92, function(i, rr, st) mod_row(list[i], rr, st) end, { gap = 10 })
	if picked then open_mod(list[picked]) end
end

-- The rows of a site browser's category column.
local function browse_rows(b)
	local rows = { { text = "All mods", on = b.cat == nil } }
	local top = b.cats.top
	if top == "loading" then rows[#rows + 1] = { text = "Loading...", dead = true } end
	for _, c in ipairs(type(top) == "table" and top or {}) do
		rows[#rows + 1] = { text = c.name, count = c.count, id = c.id, on = b.cat == c.id, more = c.more }
		if b.open == c.id then
			local subs = b.cats[c.id]
			if subs == "loading" then rows[#rows + 1] = { text = "Loading...", dead = true, depth = 1 } end
			for _, s in ipairs(type(subs) == "table" and subs or {}) do
				rows[#rows + 1] = { text = s.name, count = s.count, id = s.id, on = b.cat == s.id, depth = 1 }
			end
		end
	end
	return rows
end

-- A site's mods for one game: categories on the left, search / sort and the mod grid on the right.
-- More pages load as the grid nears its end (pad or wheel).
local function browse_view(body)
	local b = browse
	local site, g = b.src.site, b.g
	local side, main = Gui_Cut(body, "left", 300, 24)

	local top, list_r = Gui_Cut(side, "top", 40, 14)
	if Gui_Button("back", { x = top.x, y = top.y, w = 120, h = 40 }, "Back", { size = 17 }) then go_back() end
	Draw_Text_Fit(site.name:upper(), top.x + 138, top.y + 11, top.w - 138, 16, "accent")
	Gui_Panel(list_r, { color = Gui_Alpha("panel", 190) })
	local rows = browse_rows(b)
	Gui_Group("b_cats", { trap = "y" })
	local cp = Gui_List("b_cats", Gui_Inset(list_r, 10), #rows, 46, function(i, rr, st)
		local row = rows[i]
		side_row(rr, st, row.text, row.count, row.on, row.depth)
	end)
	Gui_Group_End()
	if cp and not rows[cp].dead then
		local row = rows[cp]
		b.cat, b.cat_name = row.id, row.id and row.text or nil
		if not row.depth then -- a top category opens its subcategories (another press on one keeps them)
			b.open = row.more and row.id or nil
			if row.more then browse_cats(row.id) end
		end
		browse_fetch(true)
	end

	local head, rest = Gui_Cut(main, "top", 44, 10)
	local acts
	acts, head = Gui_Cut(head, "right", 400, 12)
	game_actions("b_game", acts, g)
	for j = #g.sites, 1, -1 do -- the game's other sites
		if j ~= b.src_i and P.has_mods(g.sites[j]) then
			local sr
			sr, head = Gui_Cut(head, "right", math.max(150, Text_Width(g.sites[j].site.name, 16) + 70), 12)
			if Gui_Button("b_site_" .. j, sr, "On " .. g.sites[j].site.name, { size = 16 }) then open_browse(g, j) end
		end
	end
	Gui_Label(head, g.name, { size = 30, valign = "center" })
	local bar
	bar, rest = Gui_Cut(rest, "top", 54, 14)
	local sorts = type(site.def.sorts) == "table" and site.def.sorts or {}
	local nsfw_r, search_r = Gui_Cut(bar, "right", 215, 12)
	nsfw_button("b_nsfw", nsfw_r)
	bar = search_r
	local setting = type(site.def.settings) == "table" and site.def.settings[1] or nil
	if setting then -- the site's API key / login cookie, to change it later
		local set_r
		set_r, bar = Gui_Cut(bar, "right", 210, 12)
		search_r = bar
		local label = (P.site_setting(site, setting.key) and "Change " or "Add ") .. setting.name
		if Gui_Button("b_setting", set_r, label, { size = 16 }) then
			open_site_setting(site, setting.key, function() P.browse_start(b) end)
		end
	end
	if #sorts > 0 then
		local sort_r
		sort_r, search_r = Gui_Cut(bar, "right", 270, 12)
		local names = {}
		for i, so in ipairs(sorts) do names[i] = "Sort: " .. so.name end
		dropdown("b_sort", sort_r, names, b.sort, function(i)
			b.sort = i
			browse_fetch(true)
		end)
	end
	local text, changed, submitted = Gui_TextInput("b_search", search_r, b.typed, "Search " .. site.name)
	if changed then b.typed, b.typed_at = text, Time() end
	if b.typed ~= b.search and (submitted or (b.typed_at and Time() - b.typed_at > 0.8)) then
		b.search = b.typed
		browse_fetch(true)
	end

	local line
	line, rest = Gui_Cut(rest, "top", 22, 12)
	if b.err then
		Draw_Text_Fit(b.err, line.x, line.y, line.w, 16, "warn")
	elseif b.total then
		local s = b.total .. (b.total == 1 and " mod" or " mods")
		if b.cat_name then s = s .. " in " .. b.cat_name end
		if b.search ~= "" then s = s .. " matching \"" .. b.search .. "\"" end
		if (b.nsfw_n or 0) > 0 then s = s .. "  ·  " .. b.nsfw_n .. (nsfw_mode == "only" and " not adult only, not shown" or " adult only, not shown") end
		if (b.hidden_n or 0) > 0 then s = s .. "  ·  " .. b.hidden_n .. " hidden by you" end
		if b.loading and #b.items > 0 then s = s .. "  ·  loading more..." end
		Draw_Text_Fit(s, line.x, line.y, line.w, 16, "muted")
	end

	if #b.items == 0 then
		if b.finding then
			Gui_Progress(Gui_Center(rest, 520, 40), -1, "Finding " .. g.name .. " on " .. site.name .. "...")
		elseif b.loading then
			Gui_Progress(Gui_Center(rest, 420, 40), -1, "Loading " .. site.name .. "...")
		elseif b.need then
			local st = P.setting_def(site, b.need)
			if empty_card(rest, site.name .. " needs your " .. st.name, b.err, "Enter " .. st.name) then
				open_site_setting(site, b.need, function() if browse == b then open_browse(g, b.src_i) end end)
			end
		elseif b.missing then
			if empty_card(rest, "Not found on " .. site.name, tostring(b.err) .. " It may go by another name there.",
				"Search " .. site.name) then
				ask_text = { title = "Find " .. g.name .. " on " .. site.name, text = g.name, placeholder = "Game name on " .. site.name,
					help = "Type the game's name as " .. site.name .. " has it.",
					save = function(text) if text ~= "" and browse == b then open_browse(g, b.src_i, text) end end }
				Gui_Open("ask_text")
				want_focus = "ask_field"
			end
		elseif b.err then
			if empty_card(rest, "Couldn't load " .. site.name, b.err, "Try again") then open_browse(g, b.src_i) end
		else
			empty_card(rest, "No mods here", b.search ~= "" and ("Nothing matches \"" .. b.search .. "\".") or "Nothing in this category.")
		end
		return
	end
	local cols = math.max(2, math.floor(rest.w / 300))
	local seen = 0
	local picked = Gui_Grid("b_grid", rest, #b.items, { cols = cols, cell_h = tile_h(rest.w, cols, 18), gap = 18 }, function(i)
		seen = math.max(seen, i)
		local it = b.items[i]
		local bits = {}
		if it.category then bits[#bits + 1] = it.category end
		if it.author then bits[#bits + 1] = "by " .. it.author end
		local key = site_key(b.src, g, it.id)
		local r, m = registry[key], site_mods[key]
		local badge = nil
		if job and job.mod == m and m then badge = "Installing..."
		elseif r then badge = (m and status(m) == "update") and "Update" or "Installed"
		elseif it.files == false then badge = "Elsewhere" end
		return { title = it.name, sub = table.concat(bits, "  ·  "), image = it.image, badge = badge }
	end)
	if b.focus_grid then
		b.focus_grid = nil
		want_focus = "b_grid"
	end
	if seen >= #b.items - cols * 2 then browse_fetch(false) end
	if picked then open_mod(site_mod(b.src, g, b.items[picked])) end
end

-- The one-line input popup (a site's API key / cookie, a game's name on a site).
local function draw_ask_text(w, h)
	if not ask_text then return end
	if not Gui_Is_Open("ask_text") then ask_text = nil return end
	local a = ask_text
	local open, c = Gui_Popup("ask_text", Gui_Center(Gui_Screen(), math.min(960, w - 120), math.min(480, h - 150)), { title = a.title })
	if not open then ask_text = nil return end
	local col = Gui_Column(Gui_Inset(c, 0, 6), 14)
	if a.help then
		local lines = math.max(1, math.min(6, #(Text_Wrap(a.help, 16, c.w) or {})))
		Gui_Label(col:next(lines * 22), a.help, { size = 16, color = "muted", wrap = true })
	end
	a.text = Gui_TextInput("ask_field", col:next(58), a.text or "", a.placeholder or "")
	if a.note then
		local nr = col:next(20)
		Draw_Text_Fit(a.note, nr.x, nr.y, nr.w, 14, "muted")
	end
	col:skip(8)
	local cells = Gui_Split(col:next(60), "h", a.url and { 2, 1.5, 1 } or { 2, 1 }, 12)
	local save = accent_button("ask_save", cells[1], "Save")
	local i = 2
	if a.url then
		if Gui_Button("ask_web", cells[2], a.url_label or "Web page") then Open_Url(a.url) end
		i = 3
	end
	local cancel = Gui_Button("ask_cancel", cells[i], "Cancel")
	local back = Gui_Back()
	Gui_Popup_End()
	if save then
		Gui_Close("ask_text")
		ask_text = nil
		a.save((tostring(a.text or ""):gsub("^%s+", ""):gsub("%s+$", "")))
	elseif cancel or back then
		Gui_Close("ask_text")
		ask_text = nil
	end
end

-- Asks for a site's setting (its `settings` entry: name, help, url) and keeps it in sites.ini; after()
-- runs once it's saved.
open_site_setting = function(site, key, after)
	local st = P.setting_def(site, key)
	ask_text = { title = site.name .. ": " .. st.name, help = st.help, text = P.site_setting(site, key) or "",
		placeholder = st.name, url = st.url, url_label = st.url_label or "Get it",
		note = "Kept in ModHack's data folder and only sent to " .. site.name .. ". Empty = remove it.",
		save = function(text)
			Ini_Set(P.SITE_INI, site.id, key, text ~= "" and text or nil)
			say(site.name .. ": " .. st.name .. (text ~= "" and " saved." or " removed."))
			if text ~= "" and after then after() end
		end }
	Gui_Open("ask_text")
	want_focus = "ask_field"
end

-- "Which download?" for a site mod with several files.
local function draw_file_menu()
	if not file_pick then return end
	if not Gui_Is_Open("files") then file_pick = nil return end
	local m = file_pick
	local items = {}
	for i, f in ipairs(m.downloads) do
		local bits = {}
		if human_size(f.size) then bits[#bits + 1] = human_size(f.size) end
		if f.date then bits[#bits + 1] = os.date("%Y-%m-%d", f.date) end
		if f.version and f.version ~= "" then bits[#bits + 1] = "v" .. f.version end
		if f.description and f.description ~= "" then bits[#bits + 1] = f.description end
		if i == 1 then bits[#bits + 1] = "newest" end
		local c = m.checks[f]
		if c then bits[#bits + 1] = c.text end
		items[i] = { text = f.name, sub = table.concat(bits, "  ·  ") }
	end
	local picked = Gui_Menu("files", items, { title = "Which download of " .. m.name .. "?", width = 820, row_h = 66 })
	if picked then
		file_pick = nil
		confirm_site_file(m, m.downloads[picked])
	end
end

-- Hide / Unhide on a mod's page. Hiding leaves the page (the mod is out of the lists now).
local function toggle_hidden(m)
	if is_hidden(m.key) then
		unhide_mod(m.key)
		say(m.name .. " shows in the lists again.")
		return
	end
	hide_mod(m)
	if browse then
		local kept = {}
		for _, it in ipairs(browse.items) do
			if site_key(browse.src, browse.g, it.id) ~= m.key then kept[#kept + 1] = it end
		end
		browse.items = kept
		browse.hidden_n = (browse.hidden_n or 0) + 1
	end
	say(m.name .. " is hidden. The HIDDEN tab brings it back.")
	go_back()
end

local function mod_view(body)
	local m = mod_page
	local st = status(m)
	local r = registry[m.key]
	local port = m.type == "port"
	local miss = port and P.port_missing(m) or {}
	P.check_tag(m) -- a github= release (ports, and hard mods that install one)
	local side, main = Gui_Cut(body, "right", math.floor(body.w * 0.40), 36)

	-- right: the mod's picture (whole, letterboxed), its screenshots below it, then facts
	local art_r, rest = Gui_Cut(side, "top", math.floor(side.w * 9 / 16), 16)
	Draw_Rect(art_r.x, art_r.y, art_r.w, art_r.h, { 0, 0, 0, 150 }, 14)
	local pics = {}
	for _, u in ipairs(type(m.images) == "table" and m.images or {}) do pics[#pics + 1] = u end
	if #pics == 0 and m.art then pics[1] = m.art end
	m.shot = math.min(m.shot or 1, math.max(1, #pics))
	local pic = pics[m.shot]
	if not (pic and Gui_Image(art_r, pic, { fit = "contain", radius = 14 })) then art(art_r, m.game.art, m.name, "cover", 14) end
	if #pics > 1 then
		-- a strip of screenshots: focusing / clicking one shows it above; the strip scrolls with the choice
		local per, gap = 5, 10
		local tw = (side.w - gap * (per - 1)) / per
		local strip
		strip, rest = Gui_Cut(rest, "top", math.floor(tw * 9 / 16), 16)
		local first = math.max(1, math.min(m.shot - 2, #pics - per + 1))
		Gui_Group("shots", { trap = "x" })
		for k = 0, per - 1 do
			local i = first + k
			if pics[i] then
				local tr = { x = strip.x + k * (tw + gap), y = strip.y, w = tw, h = strip.h }
				local _, bst = Gui_Button("shot_" .. i, tr, "", { draw = function(br, s)
					Draw_Rect(br.x, br.y, br.w, br.h, { 0, 0, 0, 150 }, 8)
					Gui_Image(br, pics[i], { fit = "cover", radius = 8 })
					if i ~= m.shot then Draw_Rect(br.x, br.y, br.w, br.h, { 0, 0, 0, 90 }, 8) end
					if s.focused or s.hovered then Draw_Outline(br.x, br.y, br.w, br.h, "accent", 3, 8)
					elseif i == m.shot then Draw_Outline(br.x, br.y, br.w, br.h, "text", 2, 8) end
				end })
				if bst.pressed or (bst.focused and m.shot ~= i) then m.shot = i end
			end
		end
		Gui_Group_End()
		Draw_Text(m.shot .. " / " .. #pics, art_r.x + art_r.w - 14, art_r.y + art_r.h - 28, 15, "text", "right")
	end
	local size = m.dl_size or (not m.url and m.size) or nil
	local from = m.src and m.src.site.name or
		(m.url and m.url:match("^https?://([^/]+)") or (m.homepage and m.homepage:match("^https?://([^/]+)")))
	local check = m.src and m.checks[m.downloads[1] or false] or nil
	local contents = nil
	if check then contents = check.text elseif check == false then contents = "Checking..." end
	local latest = port and P.tags[m.key] or nil
	if latest and r and (r.tag or "") ~= "" and r.tag ~= latest then latest = latest .. "  (you have " .. r.tag .. ")" end
	-- a port: the games it uses, one a row (a missing one says so)
	local uses = {}
	for i, u in ipairs(port and P.port_uses(m) or {}) do
		local gone = u.game and #owned(u.game) == 0
		uses[i] = { i == 1 and "Uses" or "", u.name .. (gone and "  (not in your library)" or "") }
	end
	facts(rest, fact_rows({
		{ "Game", not port and m.game.name or nil }, uses[1], uses[2], uses[3], uses[4],
		{ "Type", m.type == "hard" and "Hard mod: changes the game" or port and "Port: its own game, on the game's files" or "Soft mod: loads on top" },
		{ "Author", m.author },
		{ "Version", not latest and m.version or nil },
		{ "Release", latest },
		{ "Category", m.category },
		{ "Download", human_size(size) and (human_size(size) .. (m.src and #m.downloads > 1 and ("  (" .. #m.downloads .. " files)") or "")) },
		{ "Contents", contents },
		{ "From", from },
		{ "Installed on", r and m.type == "hard" and r.title ~= "" and ((r.copy == "1" and "the copy " or "") .. r.title) or nil },
	}, 14))

	-- left: title, actions, about
	local over = m.game.name:upper() .. "  ·  " .. platform_name(m.game.platform):upper()
	if port then over = "PORT  ·  " .. platform_name(m.game.platform):upper() end
	if m.src then over = m.src.site.name:upper() .. "  ·  " .. m.game.name:upper() end
	local col = page_head(main, over, m.name,
		{ type_chip(m), status_chip(m), check and not check.ok and { "MAY NEED MANUAL INSTALL", "warn" } or nil,
			miss[1] and { "NEEDS " .. miss[1]:upper(), "warn" } or nil,
			m.nsfw and { "ADULT ONLY", "warn" } or nil, is_hidden(m.key) and { "HIDDEN", "muted" } or nil })
	local act = col:next(62)
	if st == "busy" then
		Gui_Panel(act, { color = Gui_Alpha("panel", 220) })
		Gui_Progress(Gui_Inset(act, 20, 10), job.frac or -1, job.phase or "Working...")
	elseif st == "local" and not port then
		Gui_Label(act, "A mod with this folder name is already in Saber's mods folder (not installed by ModHack), so ModHack leaves it alone.",
			{ size = 16, color = "muted", wrap = true })
	else
		local hard = m.type == "hard"
		local label = (hard and "Install to Game..." or "Install")
		if st == "update" then label = hard and "Update..." or "Update" end
		if st == "installed" then label = hard and "Reinstall..." or "Reinstall" end
		if st == "local" then label = "Install over it" end -- a port: keeps the folder's saves / data
		if m.src and #m.downloads > 1 and not hard then label = label .. "..." end
		if m.src and m.details == "loading" then label = "Loading..." end
		local can_remove = st == "installed" or st == "update"
		local web = m.homepage and m.homepage ~= ""
		local weights = { 1.5 }
		if can_remove then weights[#weights + 1] = 1 end
		if web then weights[#weights + 1] = 1 end
		weights[#weights + 1] = 0.8 -- Hide / Unhide
		local cells = Gui_Split(act, "h", weights, 12)
		if accent_button("act_main", cells[1], label) then install(m) end
		local i = 2
		if can_remove then
			if Gui_Button("act_remove", cells[i], "Remove") then remove(m) end
			i = i + 1
		end
		if web then
			if Gui_Button("act_web", cells[i], "Web page") then Open_Url(m.homepage) end
			i = i + 1
		end
		if Gui_Button("act_hide", cells[i], is_hidden(m.key) and "Unhide" or "Hide") then toggle_hidden(m) end
	end
	col:skip(4)
	local note = m.type == "hard"
		and "Installs to a game in your library, directly or on a clone you name. Remove puts things back."
		or "Kept apart from the game and loaded when it starts; turn it on / off from the game's Mods menu (X on its card > Mods)."
	if port then
		note = st == "local" and "A game with this name is already in GAMES (not from ModHack): installing over it keeps its saves and data."
			or "Installs as its own game in GAMES; the games it uses aren't changed. Updates keep its saves and data."
	end
	Gui_Label(col:next(22), note, { size = 15, color = "muted" })
	col:skip(10)
	local dr = col:rest()
	if dr.h > 60 then
		Gui_Panel(dr, { color = Gui_Alpha("panel", 150), shadow = false })
		local inner = Gui_Inset(dr, 24, 20)
		local sc = Gui_Scroll("about", inner)
		local bc = Gui_Column(sc, 10)
		local text = m.description ~= "" and m.description or "No description yet."
		if m.src and m.details == "loading" then text = "Loading from " .. m.src.site.name .. "..." end
		if m.src and m.details == "failed" then text = "Couldn't load this mod from " .. m.src.site.name .. ": " .. tostring(m.details_err) end
		paragraphs(bc, text, 18, "text", inner.w - 14)
		Gui_Scroll_End(bc:used())
	end
end

-- The "Install to Game..." popup. -> nothing; starts the job when the player is done
local function draw_picker(w, h)
	if not pick then return end
	if not Gui_Is_Open("pick") then pick = nil return end
	local m = pick.mod
	local titles = {
		game = "Install " .. m.name .. " to which game?",
		how = "Install " .. m.name .. " to " .. (pick.target and pick.target.title or "") .. "?",
		name = "Name the clone",
	}
	local open, c = Gui_Popup("pick", Gui_Center(Gui_Screen(), math.min(1100, w - 120), math.min(640, h - 150)), { title = titles[pick.step] })
	if not open then pick = nil return end
	local go = nil -- { target, plan } once picked

	if pick.step == "game" then
		local sub
		sub, c = Gui_Cut(c, "top", 22, 14)
		Draw_Text_Fit("Your games that match " .. m.game.name .. ". Pick one, then install directly or clone it first.", sub.x, sub.y, sub.w, 15, "muted")
		local cols = math.min(4, math.max(2, #pick.targets))
		local rr = registry[m.key]
		local picked = Gui_Grid("pick_games", c, #pick.targets, { cols = cols, cell_h = tile_h(c.w, cols, 18), gap = 18 }, function(i)
			local e = pick.targets[i]
			return { title = e.title, image = lib_art(e) or m.game.art,
				sub = (e.drive and ("On " .. (e.letter ~= "" and (e.letter .. ":") or "a drive") .. "  ·  ") or "") .. K.base_of(e.rom or e.root or ""),
				badge = (rr and rr.target == e.root) and "Has this mod" or nil }
		end)
		if picked then picker_how(pick.targets[picked]) end

	elseif pick.step == "how" then
		local e = pick.target
		local left, right = Gui_Cut(c, "left", math.floor(c.w * 0.4), 28)
		local ar, info = Gui_Cut(left, "top", math.floor(left.w * 9 / 16), 14)
		art(ar, lib_art(e) or m.game.art, e.title, "cover", 12)
		Gui_Label({ x = info.x, y = info.y, w = info.w, h = 28 }, e.title, { size = 22, valign = "top" })
		Draw_Text_Fit(e.rom or e.root or "", info.x, info.y + 34, info.w, 14, "muted")
		if #pick.targets > 1 then
			if Gui_Button("pick_change", { x = info.x, y = info.y + info.h - 48, w = info.w, h = 48 }, "Pick another game") then
				pick.step, want_focus = "game", "pick_games"
			end
		end
		local rc = Gui_Column(right, 16)
		local ch = math.floor((right.h - 16) / 2)
		local size = human_size(pick.size)
		if choice("pick_clone", rc:next(ch), "Clone & install",
			"Makes a full copy of " .. e.title .. (size and (" (" .. size .. ")") or "") .. " under a new name and installs " ..
			m.name .. " there. Your original stays exactly as it is; both show up in GAMES.", "SAFEST") then
			pick.step, want_focus = "name", "pick_go"
		end
		if choice("pick_direct", rc:next(ch), "Install directly",
			"Changes " .. e.title .. "'s own files. ModHack backs up what it replaces, so Remove can put the original back.") then
			go = { target = e }
		end

	else -- name
		local e = pick.target
		local col = Gui_Column(Gui_Inset(c, 0, 6), 14)
		Gui_Label(col:next(48), "The clone is a separate game in GAMES with its own saves, next to " .. e.title .. ". " ..
			m.name .. " is installed on the clone.", { size = 16, color = "muted", wrap = true })
		pick.name = Gui_TextInput("pick_name", col:next(58), pick.name, "Name of the clone")
		local plan, err = copy_plan(e, pick.name)
		if plan and Exists(plan.dest) then plan, err = nil, "\"" .. plan.name .. "\" already exists. Pick another name." end
		local info = col:next(22)
		local size = human_size(pick.size)
		Draw_Text_Fit(err or ("Saved as " .. K.base_of(plan.dest) .. (size and ("  ·  takes " .. size) or "")),
			info.x, info.y, info.w, 15, err and "warn" or "muted")
		col:skip(10)
		local b = Gui_Split(col:next(60), "h", { 2, 1 }, 12)
		if accent_button("pick_go", b[1], "Clone & install", { disabled = plan == nil }) and plan then
			go = { target = e, plan = plan }
		end
		if Gui_Button("pick_back", b[2], "Back") then pick.step, want_focus = "how", "pick_clone" end
	end
	local back = Gui_Back()
	Gui_Popup_End()

	if go then
		close_picker()
		if not busy() then start_job(m, install_job, go.target, go.plan) end
	elseif back then
		if pick.step == "name" then pick.step, want_focus = "how", "pick_clone"
		elseif pick.step == "how" and #pick.targets > 1 then pick.step, want_focus = "game", "pick_games"
		else close_picker() end
	end
end

-- Bottom-right cards: a job running away from its own page, and the last notice.
local function toasts(w, h)
	local y = h - 72
	if job and mod_page ~= job.mod then
		local r = { x = w - 500, y = y - 78, w = 460, h = 78 }
		Gui_Panel(r, { color = Gui_Alpha("panel", 245) })
		Gui_Progress(Gui_Inset(r, 20, 14), job.frac or -1, job.mod.name .. ": " .. (job.phase or ""))
		y = r.y - 12
	end
	if notice and Time() < notice["until"] then
		local tw = math.min(Text_Width(notice.text, 17) + 44, w - 80)
		local r = { x = w - 40 - tw, y = y - 52, w = tw, h = 52 }
		Gui_Panel(r, { color = Gui_Alpha("panel", 245), outline = Gui_Alpha("accent", 200) })
		Draw_Text_Fit(notice.text, r.x + 22, r.y + 16, r.w - 44, 17, "text")
	end
end

-- ---------------------------------------------------------------------------

return {
	on_start = function()
		for _, d in ipairs({ CACHE .. "/meta", SCRIPTS, BACKUPS, MODS_DIR }) do Make_Dir(d) end
		-- a game copy the last session didn't finish
		local left = K.read(COPYING)
		if left and left ~= "" then K.remove(left) end
		os.remove(COPYING)
		K.remove(STAGE)
		load_registry()
		P.load_prefs()
		load_sites()
		refresh_library()
		refresh()
		want_focus = "games"
	end,

	frame = function(dt, w, h)
		-- a focus asked for last frame (a page change): set before this frame draws the new page, so the
		-- Gui finds the widget (set after the old page, it fell back to the widget nearest the old one)
		if want_focus then
			Gui_Focus(want_focus)
			want_focus = nil
		end
		pump_job()
		pump_tasks()
		-- a disc / drive inserted or removed: My games follows (checked every 2 s)
		if not job and Time() >= (P.drives_at or 0) then
			P.drives_at = Time() + 2
			local sig = P.drives_sig()
			if P.drives_seen and sig ~= P.drives_seen then
				refresh_library()
				if state == "ready" then
					attach_library_sites()
					table.sort(games, function(a, b) return a.name:lower() < b.name:lower() end)
				end
			end
			P.drives_seen = sig
		end
		Draw_Wallpaper()
		local bg = game_page and game_page.art
		if browse then bg = browse.g.art end
		if mod_page then bg = mod_page.art or mod_page.game.art end
		backdrop(bg, w, h)
		local screen = Gui_Inset(Gui_Screen(), math.floor(w * 0.04), 22, math.floor(w * 0.04), 70)
		local head, body = Gui_Cut(screen, "top", 64, 22)
		header(head)
		if mod_page then mod_view(body)
		elseif browse then browse_view(body)
		elseif game_page then game_view(body)
		else list_page(body) end
		toasts(w, h)
		draw_picker(w, h)
		draw_file_menu()
		draw_ask_text(w, h)
		draw_dropdown(w, h)
		if Gui_Back() then go_back() end
		if pick or ask_text then
			Gui_Hints({ { "A", "Select" }, { "B", (pick and pick.step ~= "game") and "Back" or "Cancel" } })
		elseif mod_page or game_page or browse or (tab == P.SITES_TAB and P.site_open) then
			Gui_Hints({ { "A", "Select" }, { "LB / RB", "Tabs" }, { "B", "Back" } })
		else
			Gui_Hints({ { "A", "Open" }, { "LB / RB", "Tabs" }, { "B", "Close" } })
		end
	end,

	on_close = function()
		K.remove(STAGE)
	end,
}
