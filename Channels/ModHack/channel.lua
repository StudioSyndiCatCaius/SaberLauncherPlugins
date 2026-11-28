-- ModHack: download game mods and ROM hacks.
--
-- Catalog: each source repo's Channels/ModHack/mods/ folder (sources.txt, same format as the Channel
-- Shop; one GitHub tree call per source, cached in SAVE_DIR/cache so the catalog also shows offline).
-- info.toml's shop_exclude = "mods" keeps the Channel Shop from installing the catalog with the channel.
-- The layout mirrors Saber's own mods folder (APP/mods), see MODS.md:
--
--   mods/<platform>/<Game>/gameids.txt      serials / ROM names / CRC32s / titles the game matches
--   mods/<platform>/<Game>/game.ini         optional: name, description, image (web URL, fetched on demand, never saved)
--   mods/<platform>/<Game>/thumbnail.*      optional art (also cover.*)
--   mods/<platform>/<Game>/<Mod>/mod.ini    name, author, version, description, type = soft | hard,
--                                           url (external download), file, homepage, crc
--   mods/<platform>/<Game>/<Mod>/install.lua  optional install script (MODS.md); the table it returns
--                                           may also hold the mod.ini fields, so it can replace mod.ini
--   mods/<platform>/<Game>/<Mod>/...        any other files (a soft mod's mod.lua, a patch...)
--
-- SOFT mods live apart from the game, in APP/mods/<platform>/<Game>/<Mod>/, and Saber loads them when
-- the game starts (the game's Mods menu turns them on / off). HARD mods change the game's own files
-- (ROM patches, files dropped into a PC game folder); ModHack recommends a full copy of the game,
-- under another name, before one is installed, and keeps backups of what it changes in place.
--
-- Installs run as a coroutine resumed once per frame (modkit.lua's K.step() yields), so downloads,
-- copies and patches never freeze Saber. What ModHack installed is in SAVE_DIR/installed.txt.

local K = dofile(CHANNEL_DIR .. "/modkit.lua")

local DEFAULT_SOURCES = { "StudioSyndiCatCaius/SaberLauncherPlugins@main" }
local ROOT = "Channels/ModHack/mods/"
local MODS_DIR = SABER_DIR .. "/mods"
local STAGE = SAVE_DIR .. "/stage"
local CACHE = SAVE_DIR .. "/cache"
local SCRIPTS = SAVE_DIR .. "/scripts"   -- install.lua of installed mods, for Remove
local BACKUPS = SAVE_DIR .. "/backups"   -- files a hard mod replaced in place
local REGISTRY = SAVE_DIR .. "/installed.txt"
local COPYING = SAVE_DIR .. "/copying.txt" -- a game copy in progress (removed on the next start if left)
local WORKERS = 4

local PLATFORMS = {
	pc = "PC", ps1 = "PlayStation", ps2 = "PlayStation 2", ps3 = "PlayStation 3", psp = "PSP",
	nes = "NES", snes = "Super Nintendo", n64 = "Nintendo 64", gc = "GameCube", wii = "Wii",
	gb = "Game Boy", gbc = "Game Boy Color", gba = "Game Boy Advance", nds = "Nintendo DS",
	["3ds"] = "Nintendo 3DS", md = "Mega Drive", sms = "Master System", gg = "Game Gear",
	dc = "Dreamcast", pce = "PC Engine", a2600 = "Atari 2600",
}

local IMAGE_EXTS = { png = true, jpg = true, jpeg = true, webp = true, bmp = true, gif = true }
local HIDDEN_FILES = { ["install.lua"] = true } -- repo files that don't get copied into a soft mod

local games = {}     -- catalog games, sorted by name
local mods_by = {}   -- mod key -> mod
local registry = {}  -- mod key -> record (installed.txt)
local library = {}   -- Library_Games()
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

local has_library = Library_Games ~= nil

-- ---------------------------------------------------------------------------
-- helpers

local function say(text) notice = { text = text, ["until"] = Time() + 5 } end

local function safe(s) return (s:gsub("[^%w%-_%.]", "_")) end

local function url_encode(s)
	return (s:gsub("[^%w%-%._~/]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function raw_url(src, path)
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

-- ---------------------------------------------------------------------------
-- registry: key \t sig \t type \t target \t copy \t game title \t mod name \t made_game_dir

local REG_FIELDS = { "sig", "type", "target", "copy", "title", "name", "made_dir" }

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
-- library

local function refresh_library()
	library = has_library and (Library_Games() or {}) or {}
	art_cache = {}
end

local function matches(g, e)
	if g.platform == "pc" then
		if e.platform ~= "" or e.kind == "rom" then return false end
	elseif e.platform ~= g.platform then
		return false
	end
	local keys = { e.serial, e.file, e.crc, e.title, K.base_of(e.root or "") } -- may hold nils: no ipairs
	for i = 1, 5 do
		local v = keys[i]
		if v and v ~= "" and g.ids[v:lower()] then return true end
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

-- available | installed | update | local (in APP/mods but not from ModHack) | busy
local function status(m)
	if job and job.mod == m then return "busy" end
	local r = registry[m.key]
	if m.type == "soft" then
		local here = Exists(soft_dir(m))
		if here and not r then return "local" end
		if not here then return "available" end
	elseif not r then
		return "available"
	end
	if m.sig ~= "" and r.sig ~= m.sig then return "update" end
	return "installed"
end

local function badge(m)
	local st = status(m)
	if st == "update" then return "Update" end
	if st == "installed" then return "Installed" end
	if st == "local" then return "On this PC" end
	return m.type == "hard" and "HARD" or "SOFT"
end

local function installed_count(g)
	local n = 0
	for _, m in ipairs(g.mods) do
		local st = status(m)
		if st == "installed" or st == "update" then n = n + 1 end
	end
	return n
end

-- ---------------------------------------------------------------------------
-- catalog

local loading_done

-- Mod metadata comes from mod.ini and / or fields of the table install.lua returns (so a mod can be
-- just an install.lua); mod.ini wins. Kept as two layers since they arrive in any order.
local MOD_FIELDS = { "name", "author", "version", "description", "url", "file", "homepage", "crc", "size", "image" }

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

local function use_meta(target, text, kind)
	if kind == "ids" then
		for line in (text or ""):gmatch("[^\r\n]+") do
			local id = line:match("^%s*(.-)%s*$")
			if id ~= "" and not id:match("^#") then target.ids[id:lower()] = true end
		end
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

function loading_done()
	pending = pending - 1
	if pending > 0 then return end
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
		if e.type == "blob" and type(e.path) == "string" and e.path:sub(1, #ROOT) == ROOT then
			local plat, gfolder, rest = e.path:sub(#ROOT + 1):match("^([^/]+)/([^/]+)/(.+)$")
			if plat and not plat:match("^[_%.]") and not gfolder:match("^[_%.]") then
				plat = plat:lower()
				local gk = plat .. "/" .. gfolder
				local g = by_game[gk]
				if not g then
					g = { plat = plat, folder = gfolder, files = {}, mods = {} }
					by_game[gk] = g
				end
				local f = { path = e.path, sha = e.sha or "", size = tonumber(e.size) or 0 }
				local kind, mfolder, rel = rest:match("^([^/]+)/([^/]+)/(.+)$")
				kind = kind and kind:lower()
				if not rest:find("/") then
					f.rel = rest
					g.files[#g.files + 1] = f
				elseif (kind == "soft" or kind == "hard") and not mfolder:match("^[_%.]") then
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
				g.mods[#g.mods + 1] = m
			end
		end
	end
end

local function fetch_source(src)
	pending = pending + 1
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
	state = "loading"
	pending = pending + 1 -- held until every source has been started
	for _, src in ipairs(load_sources()) do fetch_source(src) end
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

-- The table install.lua gets (MODS.md documents it).
local function make_ctx(m, stage, target, extra)
	local ctx = {
		mod = { name = m.name, author = m.author, version = m.version, type = m.type, url = m.url, key = m.key },
		repo = stage .. "/repo",
		files = stage .. "/files",
		download = extra.download,
		game = target,
		mod_dir = m.type == "soft" and soft_dir(m) or nil,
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
		if ctx.is_copy or not Exists(path) or ctx.backups[path] then return true end
		local saved = bdir .. "/" .. (#ctx.backups + 1) .. "_" .. safe(K.base_of(path))
		local ok, err = K.copy_file(path, saved)
		if not ok then error("Couldn't back up " .. path .. ": " .. tostring(err)) end
		ctx.backups[path] = saved
		ctx.backups[#ctx.backups + 1] = path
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
	-- Downloads another file (waits for it).
	ctx.fetch = function(url, path)
		local ok, err = Download(url, path)
		if not ok then error("Couldn't download " .. url .. ": " .. tostring(err)) end
		local st = wait_for(function()
			local s = Download_Status(path)
			if not s or s.state == "done" or s.state == "failed" then return s or false end
		end)
		if not st or st.state ~= "done" then error("Couldn't download " .. url .. ": " .. tostring(st and st.error or "cancelled")) end
		return path
	end
	-- Asks the player (waits for the answer): returns the picked option's index, nil if dismissed.
	ctx.ask = function(text, options)
		local answer = false
		Dialog_Info(text, options or { "OK" }, function(i) answer = i or 0 end)
		local i = wait_for(function() return answer or nil end)
		return i ~= 0 and i or nil
	end
	-- Loads a web page / API answer into memory (waits): returns the body, raises on failure.
	ctx.get = function(url, headers)
		local res = nil
		Http_Get(url, function(ok, body, code) res = { ok = ok, body = body, code = code } end, headers)
		res = wait_for(function() return res end)
		if not res.ok then error("Couldn't load " .. url .. " (" .. tostring(res.code or res.body or "no answer") .. ")") end
		return res.body
	end
	-- ctx.get + Json_Decode.
	ctx.json = function(url, headers)
		local v = Json_Decode(ctx.get(url, headers))
		if v == nil then error(url .. " didn't answer with JSON") end
		return v
	end
	-- A GitHub release's asset whose name matches a Lua pattern: {url, name, size, tag}, or nil, err
	-- (doesn't raise, so a script can fall back to a pinned URL). tag = nil: the latest release.
	ctx.github_release = function(repo, pattern, tag)
		local api = "https://api.github.com/repos/" .. repo .. "/releases/" .. (tag and ("tags/" .. tag) or "latest")
		local ok, rel = pcall(ctx.json, api)
		if not ok then return nil, tostring(rel) end
		if type(rel) ~= "table" or type(rel.assets) ~= "table" then return nil, "no release on " .. repo end
		for _, a in ipairs(rel.assets) do
			if type(a.name) == "string" and (a.name:match(pattern) or a.name:lower():match(pattern)) then
				return { url = a.browser_download_url, name = a.name, size = a.size, tag = rel.tag_name }
			end
		end
		return nil, "release " .. tostring(rel.tag_name) .. " of " .. repo .. " has no file matching " .. pattern
	end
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

local function save_backups(m, ctx)
	local lines = {}
	for _, path in ipairs(ctx.backups) do lines[#lines + 1] = path .. "\t" .. ctx.backups[path] end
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
	if #list > 1 then error("the mod has " .. #list .. " patches; it needs an install.lua to pick one") end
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
				Http_Download(raw_url(f.src, f.path), f.to, function(dl_ok)
					inflight, left = inflight - 1, left - 1
					if not dl_ok then failed = failed + 1 end
				end)
			end
			job.frac = (#list - left) / math.max(1, #list)
			coroutine.yield()
		end
		if failed > 0 then error(failed .. " file(s) of the mod couldn't be downloaded") end

		-- 2. the external download
		local download
		if m.url and m.url ~= "" then
			local name = K.clean_name(m.file or m.url:gsub("[?#].*$", ""):match("([^/]+)$") or "download")
			download = stage .. "/dl/" .. (name ~= "" and name or "download")
			Make_Dir(stage .. "/dl")
			job.phase, job.frac = "Downloading " .. K.base_of(download) .. "...", -1
			local dl_ok, dl_err = Download(m.url, download)
			if not dl_ok then error("Couldn't start the download: " .. tostring(dl_err)) end
			local st = wait_for(function()
				local s = Download_Status(download)
				if s and s.total and s.total > 0 then job.frac = s.got / s.total end
				if not s or s.state == "done" or s.state == "failed" then return s or false end
			end)
			if not st or st.state ~= "done" then error("The download failed: " .. tostring(st and st.error or "cancelled")) end
			if K.ext_of(download) == "zip" then
				job.phase, job.frac = "Unpacking...", -1
				coroutine.yield()
				local z_ok, z_err = Unzip(download, stage .. "/files")
				if not z_ok then error("Couldn't unpack " .. K.base_of(download) .. ": " .. tostring(z_err)) end
			else
				K.copy_file(download, stage .. "/files/" .. K.base_of(download))
			end
		end

		-- 3. the copy of the game
		if plan then
			job.phase, job.frac = "Copying " .. target.title .. "...", 0
			made_copy = copy_game(target, plan, function(f) job.frac = f end)
			target = made_copy
		end

		-- 4. install
		local script = load_script(stage .. "/repo/install.lua")
		local ctx = make_ctx(m, stage, target, { download = download, is_copy = made_copy ~= nil })
		local made_dir = false
		if m.type == "soft" then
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
		else
			job.phase, job.frac = "Installing...", -1
			K.remove(BACKUPS .. "/" .. safe(m.key))
			if script and script.install then script.install(ctx) else default_hard(m, ctx) end
			save_backups(m, ctx)
		end

		if script then K.copy_file(stage .. "/repo/install.lua", SCRIPTS .. "/" .. safe(m.key) .. ".lua") end
		local old = registry[m.key]
		registry[m.key] = {
			sig = m.sig, type = m.type, copy = made_copy and "1" or "",
			target = m.type == "soft" and ctx.mod_dir or (target and target.root or ""),
			title = target and target.title or m.game.name, name = m.name,
			made_dir = (made_dir or (old and old.made_dir == "1")) and "1" or "",
		}
		save_registry()
		saber.log("ModHack: installed " .. m.key .. (target and (" on " .. target.root) or ""))
	end)

	cleanup()
	if not ok then
		if made_copy then K.remove(made_copy.root) end
		err = tostring(err):gsub("^.-:%d+: ", "")
		if err ~= "cancelled" then Dialog_Info("Couldn't install " .. m.name .. ":\n" .. err, { "OK" }) end
		return
	end
	if m.type == "hard" then Rescan_Library() end
	refresh_library()
	Play_Sfx("start")
	if made_copy then
		say(m.name .. " installed on the copy \"" .. made_copy.title .. "\" (GAMES tab).")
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
		if m.type == "soft" then
			local rm_ok, rm_err = K.remove(soft_dir(m))
			if not rm_ok then error(rm_err) end
			local gdir = K.dir_of(soft_dir(m))
			soft_dirs[m.game.key] = nil
			if r and r.made_dir == "1" and #(List_Dirs(gdir) or {}) == 0 then K.remove(gdir) end
		elseif how == "delete_copy" then
			local rm_ok, rm_err = K.remove(r.target)
			if not rm_ok then error(rm_err) end
			local base = r.target:gsub("%.[%w]+$", "")
			for _, ce in ipairs({ "png", "jpg", "jpeg", "webp" }) do os.remove(base .. "." .. ce) end
		elseif how == "restore" then
			local manifest = BACKUPS .. "/" .. safe(m.key) .. "/manifest.txt"
			for line in (K.read(manifest) or ""):gmatch("[^\r\n]+") do
				local orig, saved = line:match("^(.-)\t(.+)$")
				if orig then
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
	if m.type == "hard" then Rescan_Library() end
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

local function install(m)
	if busy() then return end
	if not Online() then
		Dialog_Info("Turn on Online Mode (Settings) to download mods.", { "OK" })
		return
	end
	if status(m) == "local" then return end
	if m.type == "soft" then return start_job(m, install_job, nil, nil) end
	if not has_library then
		Dialog_Info("Hard mods need a newer Saber (Library_Games). Update Saber and try again.", { "OK" })
		return
	end
	local targets = owned(m.game)
	if #targets == 0 then
		Dialog_Info(m.name .. " is a hard mod: it changes the game itself, so " .. m.game.name ..
			" has to be in your library (GAMES tab) first. Install it from its disc or drive, then come back.", { "OK" })
	else
		open_picker(m, targets)
	end
end

local function remove(m)
	if busy() then return end
	local r = registry[m.key]
	if not r then return end
	if m.type == "soft" then
		Dialog_Info("Remove " .. m.name .. "?", { "Remove", "Cancel" }, function(i)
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

local function open_game(g)
	game_page, mod_page = g, nil
	want_focus = "mods_" .. g.key
end

local function open_mod(m)
	mod_page = m
	want_focus = "act_main"
end

local function go_back()
	if pick then return close_picker() end
	if mod_page then
		mod_page = nil
		want_focus = game_page and ("mods_" .. game_page.key) or (tab == 3 and "installed" or "games")
	elseif game_page then
		game_page = nil
		want_focus = "games"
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
	if sub == "" then sub = m.type == "hard" and "Changes the game's files" or "Loads on top of the game" end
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

local TABS = { "MY GAMES", "ALL GAMES", "INSTALLED" }

local function header(r)
	local logo, rest = Gui_Cut(r, "left", 260, 20)
	Draw_Text("MOD", logo.x, logo.y + 12, 36, "text")
	Draw_Text("HACK", logo.x + Text_Width("MOD", 36) + 2, logo.y + 12, 36, "accent")
	local info, mid = Gui_Cut(rest, "right", 260, 20)
	local sel, changed = Gui_Tabs("tabs", mid, TABS, tab)
	if changed then
		tab, game_page, mod_page = sel, nil, nil
		if pick then close_picker() end
		want_focus = tab == 3 and "installed" or "games"
	end
	local n = 0
	for _ in pairs(registry) do n = n + 1 end
	local line = state == "loading" and "Loading the catalog..." or (#games .. " games  ·  " .. n .. " installed")
	Draw_Text_Fit(line, info.x, info.y + 22, info.w, 15, "muted")
end

local function shown_games()
	local out = {}
	local q = query:lower()
	for _, g in ipairs(games) do
		if (not platform or g.platform == platform)
			and (q == "" or g.name:lower():find(q, 1, true))
			and (tab ~= 1 or #owned(g) > 0) then
			out[#out + 1] = g
		end
	end
	return out
end

local function platform_rows(list_for)
	local counts, order = {}, {}
	for _, g in ipairs(list_for) do
		if not counts[g.platform] then order[#order + 1] = g.platform end
		counts[g.platform] = (counts[g.platform] or 0) + 1
	end
	table.sort(order, function(a, b) return platform_name(a) < platform_name(b) end)
	local rows = { { text = "All platforms", on = platform == nil, count = #list_for } }
	for _, p in ipairs(order) do rows[#rows + 1] = { text = platform_name(p), on = platform == p, count = counts[p], id = p } end
	return rows
end

local function installed_list()
	local out = {}
	for key, r in pairs(registry) do out[#out + 1] = { key = key, r = r, m = mods_by[key] } end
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
			sub = (it.r.copy == "1" and "on the copy " or "on ") .. it.r.title .. "  ·  " .. (it.r.type == "hard" and "Hard" or "Soft"),
			badge = m and status(m) == "update" and "Update" or nil,
		}
	end)
	if picked then
		local it = list[picked]
		if it.m then open_mod(it.m) else say("This mod isn't in the catalog anymore" .. (state == "loading" and " (still loading)." or ".")) end
	end
end

local function list_page(body)
	if tab == 3 then return installed_page(body) end
	local base = {}
	for _, g in ipairs(games) do if tab ~= 1 or #owned(g) > 0 then base[#base + 1] = g end end
	local rows = platform_rows(base)
	local side, main = Gui_Cut(body, "left", 270, 24)
	Gui_Panel(side, { color = Gui_Alpha("panel", 190) })
	Gui_Group("platforms", { trap = "y" })
	local sp = Gui_List("platforms", Gui_Inset(side, 10), #rows, 50, function(i, rr, st)
		local row = rows[i]
		local active = st.selected and st.focused
		if active then Draw_Rect(rr.x, rr.y, rr.w, rr.h, Gui_Mix("panel", "accent", 0.3), 10)
		elseif st.hovered then Draw_Rect(rr.x, rr.y, rr.w, rr.h, Gui_Alpha("text", 14), 10) end
		if row.on then Draw_Rect(rr.x + 4, rr.y + 13, 4, rr.h - 26, "accent", 2) end
		Draw_Text_Fit(row.text, rr.x + 20, rr.y + (rr.h - 19) / 2, rr.w - 76, 19, row.on and "text" or "muted")
		Draw_Text(tostring(row.count), rr.x + rr.w - 16, rr.y + (rr.h - 15) / 2, 15, "muted", "right")
		if active then Draw_Outline(rr.x, rr.y, rr.w, rr.h, "accent", 2, 10) end
	end)
	Gui_Group_End()
	if sp then platform = rows[sp].id end

	local bar, rest = Gui_Cut(main, "top", 54, 14)
	local ref_r, search_r = Gui_Cut(bar, "right", 220, 12)
	query = Gui_TextInput("search", search_r, query, "Search games")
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
		Draw_Text_Fit(#list .. (#list == 1 and " game" or " games") .. (tab == 1 and " in your library with mods" or " in the catalog"),
			line.x, line.y, line.w, 16, "muted")
	end

	if #list == 0 then
		if state == "loading" then
			Gui_Progress(Gui_Center(rest, 420, 40), -1, "Loading the catalog...")
		elseif tab == 1 and #games > 0 and query == "" and not platform then
			if empty_card(rest, "No mods for your games yet", "None of the games in your library have mods in the catalog. Have a look through all of them.", "Browse all games") then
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
		local t = { title = g.name, image = g.art }
		t.sub = platform_name(g.platform) .. "  ·  " .. #g.mods .. (#g.mods == 1 and " mod" or " mods")
		if n > 0 then t.badge = n .. " installed" elseif tab ~= 1 and #owned(g) > 0 then t.badge = "In library" end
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
	art(art_r, g.art, g.name, "cover", 14)
	local names = {}
	for _, e in ipairs(mine) do names[#names + 1] = e.title end
	facts(rest, fact_rows({
		{ "Platform", platform_name(g.platform) },
		{ "Mods", tostring(#g.mods) },
		{ "Installed", n > 0 and tostring(n) or nil },
		{ "Your copy", #mine > 0 and table.concat(names, ", ") or "Not in your library" },
	}, 4))

	-- left: about + mods
	local col = page_head(main, platform_name(g.platform):upper(), g.name, {
		#mine > 0 and { "IN YOUR LIBRARY", "accent", true } or { "NOT IN YOUR LIBRARY", "muted" },
		{ #g.mods .. (#g.mods == 1 and " MOD" or " MODS"), "text" },
		n > 0 and { n .. " INSTALLED", "accent" } or nil,
	})
	local about = g.description ~= "" and g.description:gsub("\n", " ") or nil
	if #mine == 0 then
		about = (about and (about .. " ") or "") .. "Soft mods can be installed now and load when you play it; hard mods need the game in GAMES first."
	end
	if about then
		local lines = math.min(4, #(Text_Wrap(about, 17, main.w) or {}))
		Gui_Label(col:next(lines * 24), about, { size = 17, color = "muted", wrap = true })
		col:skip(8)
	end
	local label = col:next(18)
	Draw_Text("MODS", label.x, label.y, 14, "muted")
	local picked = Gui_List("mods_" .. g.key, col:rest(), #g.mods, 92, function(i, rr, st) mod_row(g.mods[i], rr, st) end, { gap = 10 })
	if picked then open_mod(g.mods[picked]) end
end

local function mod_view(body)
	local m = mod_page
	local st = status(m)
	local r = registry[m.key]
	local side, main = Gui_Cut(body, "right", math.floor(body.w * 0.40), 36)

	-- right: the mod's picture (whole, letterboxed) + facts
	local art_r, rest = Gui_Cut(side, "top", math.floor(side.w * 9 / 16), 16)
	Draw_Rect(art_r.x, art_r.y, art_r.w, art_r.h, { 0, 0, 0, 150 }, 14)
	if not (m.art and Gui_Image(art_r, m.art, { fit = "contain", radius = 14 })) then art(art_r, m.game.art, m.name, "cover", 14) end
	local size = m.dl_size or (not m.url and m.size) or nil
	local from = m.url and m.url:match("^https?://([^/]+)") or (m.homepage and m.homepage:match("^https?://([^/]+)"))
	facts(rest, fact_rows({
		{ "Game", m.game.name },
		{ "Type", m.type == "hard" and "Hard mod: changes the game" or "Soft mod: loads on top" },
		{ "Author", m.author },
		{ "Version", m.version },
		{ "Download", human_size(size) },
		{ "From", from },
		{ "Installed on", r and m.type == "hard" and r.title ~= "" and ((r.copy == "1" and "the copy " or "") .. r.title) or nil },
	}, 7))

	-- left: title, actions, about
	local col = page_head(main, m.game.name:upper() .. "  ·  " .. platform_name(m.game.platform):upper(), m.name,
		{ type_chip(m), status_chip(m) })
	local act = col:next(62)
	if st == "busy" then
		Gui_Panel(act, { color = Gui_Alpha("panel", 220) })
		Gui_Progress(Gui_Inset(act, 20, 10), job.frac or -1, job.phase or "Working...")
	elseif st == "local" then
		Gui_Label(act, "A mod with this folder name is already in Saber's mods folder (not installed by ModHack), so ModHack leaves it alone.",
			{ size = 16, color = "muted", wrap = true })
	else
		local hard = m.type == "hard"
		local label = (hard and "Install to Game..." or "Install")
		if st == "update" then label = hard and "Update..." or "Update" end
		if st == "installed" then label = hard and "Reinstall..." or "Reinstall" end
		local can_remove = st == "installed" or st == "update"
		local web = m.homepage and m.homepage ~= ""
		local weights = { 1.5 }
		if can_remove then weights[#weights + 1] = 1 end
		if web then weights[#weights + 1] = 1 end
		local cells = Gui_Split(act, "h", weights, 12)
		if accent_button("act_main", cells[1], label) then install(m) end
		local i = 2
		if can_remove then
			if Gui_Button("act_remove", cells[i], "Remove") then remove(m) end
			i = i + 1
		end
		if web and Gui_Button("act_web", cells[i], "Web page") then Open_Url(m.homepage) end
	end
	col:skip(4)
	local note = m.type == "hard"
		and "Installs to a game in your library, directly or on a clone you name. Remove puts things back."
		or "Kept apart from the game and loaded when it starts; turn it on / off from the game's Mods menu (X on its card > Mods)."
	Gui_Label(col:next(22), note, { size = 15, color = "muted" })
	col:skip(10)
	local dr = col:rest()
	if dr.h > 60 then
		Gui_Panel(dr, { color = Gui_Alpha("panel", 150), shadow = false })
		local inner = Gui_Inset(dr, 24, 20)
		local sc = Gui_Scroll("about", inner)
		local bc = Gui_Column(sc, 10)
		paragraphs(bc, m.description ~= "" and m.description or "No description yet.", 18, "text", inner.w - 14)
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
			return { title = e.title, sub = K.base_of(e.rom or e.root or ""), image = lib_art(e) or m.game.art,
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
		refresh_library()
		refresh()
		want_focus = "games"
	end,

	frame = function(dt, w, h)
		pump_job()
		Draw_Wallpaper()
		backdrop(mod_page and (mod_page.art or mod_page.game.art) or (game_page and game_page.art), w, h)
		local screen = Gui_Inset(Gui_Screen(), math.floor(w * 0.04), 22, math.floor(w * 0.04), 70)
		local head, body = Gui_Cut(screen, "top", 64, 22)
		header(head)
		if mod_page then mod_view(body) elseif game_page then game_view(body) else list_page(body) end
		toasts(w, h)
		draw_picker(w, h)
		if want_focus then
			Gui_Focus(want_focus)
			want_focus = nil
		end
		if Gui_Back() then go_back() end
		if pick then
			Gui_Hints({ { "A", "Select" }, { "B", pick.step == "game" and "Cancel" or "Back" } })
		elseif mod_page or game_page then
			Gui_Hints({ { "A", "Select" }, { "LB / RB", "Tabs" }, { "B", "Back" } })
		else
			Gui_Hints({ { "A", "Open" }, { "LB / RB", "Tabs" }, { "B", "Close" } })
		end
	end,

	on_close = function()
		K.remove(STAGE)
	end,
}
