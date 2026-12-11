-- DEG Mods (degmods.com): browse and download its mods from ModHack.
--
-- DEG Mods has no web API: it is built on Nostr, so every mod is a signed event that relays keep
-- (wss:// servers). ModHack reads the whole set once (Saber's Ws_Exchange, s.ws) and browses that:
--
--   kind 31142  a mod (docs/game-mod-event.md in github.com/DEGMods/DEGMods): g = the game, title,
--               summary, image, screenshots, t = tags, download = one JSON object per file,
--               content-warning (or the older nsfw = "true") = adult only, emulation = "true" + the
--               console it's for, port = a native port, deleted = "true" when the author removed it
--   kind 30402  older mods (t = GameMod, published before 2026-08-01): game, title, summary,
--               featuredImageUrl, screenshotsUrls, tags, downloadUrls (JSON), nsfw = "true". Skipped
--               once migrated (legacy = "yes", or a 31142 with the same author and d tag).
--
-- The site's own moderation applies: its admin's blocked mods, blocked authors (mute list) and
-- excluded tags, plus a few tags that are never shown. Adult-only mods are marked (item.nsfw) for
-- ModHack's NSFW filter; besides the site's flag, a title or tag that says so marks a mod too.
--
-- The games are the ones DEG Mods has mods for (discover(), merged into ModHack's catalog by name).
-- PC mods install into the game's folder (installers.lua pcfiles); mods for an emulated console game
-- go by that console's method. Downloads on file hosts that need a browser (Mega, MediaFire...) are
-- offered as links.

local MOD_RELAYS = { "wss://brs.degmods.com", "wss://nos.lol", "wss://relay.primal.net" }
local INFO_RELAYS = { "wss://nos.lol", "wss://relay.primal.net", "wss://brs.degmods.com" }
local ADMIN = "f4bf1fb5ba8be839f70c7331733e309f780822b311f63e01f9dc8abbb428f8d5"
local LEGACY_CUTOFF = 1785542400 -- 2026-08-01 00:00 UTC
local PAGE = 500                 -- events per relay answer (relays cap it about there)
local PER_PAGE = 30
local CACHE_NAME = "events.txt"
local CACHE_FRESH = 3 * 3600     -- seconds the saved set is used without asking the relays again

-- never shown, whatever the site's list says
local ALWAYS_EXCLUDED = { loli = true, shota = true, cp = true }

-- words in a title / summary / tag that mark a mod adult only when the author didn't
local ADULT_WORDS = { "nsfw", "nude", "nudes", "nudity", "naked", "porn", "porno", "pornographic", "hentai", "lewd",
	"erotic", "erotica", "xxx", "topless", "boobs", "breasts", "genitals", "genitalia", "penis", "vagina", "fetish",
	"bdsm", "r18", "18+", "sexy", "sexual", "futa", "futanari", "loverslab" }

-- emulation tag -> ModHack platform
local CONSOLES = {
	["nintendo switch"] = "switch", switch = "switch", wii = "wii", ["nintendo wii"] = "wii",
	gamecube = "gc", ["nintendo gamecube"] = "gc",
	["playstation 2"] = "ps2", ps2 = "ps2", ["playstation"] = "ps1", ["playstation 1"] = "ps1", ps1 = "ps1", psx = "ps1",
	["playstation 3"] = "ps3", ps3 = "ps3", psp = "psp", ["playstation portable"] = "psp",
	["nintendo 64"] = "n64", n64 = "n64", snes = "snes", ["super nintendo"] = "snes", nes = "nes",
	["game boy advance"] = "gba", gba = "gba", ["game boy"] = "gb", ["game boy color"] = "gbc",
	["nintendo ds"] = "nds", nds = "nds", ["nintendo 3ds"] = "3ds", ["3ds"] = "3ds",
	dreamcast = "dc", ["sega dreamcast"] = "dc", genesis = "md", ["mega drive"] = "md", ["sega genesis"] = "md",
}

-- downloads from these need a browser (a page with a button, a login, a captcha)
local BROWSER_HOSTS = {
	["mega.nz"] = true, ["mediafire.com"] = true, ["www.mediafire.com"] = true, ["drive.google.com"] = true,
	["docs.google.com"] = true, ["nexusmods.com"] = true, ["www.nexusmods.com"] = true, ["sharemods.com"] = true,
	["multiup.io"] = true, ["moddb.com"] = true, ["www.moddb.com"] = true, ["gamebanana.com"] = true,
	["buzzheavier.com"] = true, ["cyberdrop.me"] = true, ["gofile.io"] = true, ["1fichier.com"] = true,
	["f.rpghq.org"] = true, ["loverslab.com"] = true, ["www.loverslab.com"] = true,
}

-- file types a download link may end in and still be the file itself
local FILE_EXTS = {
	zip = true, ["7z"] = true, rar = true, pak = true, dll = true, asi = true, esp = true, esm = true, esl = true,
	bsa = true, ba2 = true, vpk = true, wad = true, big = true, utoc = true, ucas = true, ini = true, exe = true,
	bin = true, lua = true, json = true, xml = true, txt = true, cfg = true, upk = true, gz = true, xz = true,
}

-- ---------------------------------------------------------------------------
-- small helpers

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

local function jstr(v)
	return '"' .. tostring(v):gsub('[%c"\\]', function(c)
		if c == '"' then return '\\"' end
		if c == "\\" then return "\\\\" end
		return string.format("\\u%04x", c:byte())
	end) .. '"'
end

-- A Nostr filter as JSON (only the keys used here).
local function filter_json(f)
	local parts = {}
	for _, k in ipairs({ "kinds", "authors", "#d", "#t", "limit", "until" }) do
		local v = f[k]
		if type(v) == "table" then
			local items = {}
			for i, x in ipairs(v) do items[i] = type(x) == "number" and string.format("%d", x) or jstr(x) end
			parts[#parts + 1] = jstr(k) .. ":[" .. table.concat(items, ",") .. "]"
		elseif type(v) == "number" then
			parts[#parts + 1] = jstr(k) .. ":" .. string.format("%d", v)
		end
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

local function tag_first(e, name)
	for _, t in ipairs(e.tags) do
		if t[1] == name and type(t[2]) == "string" then return t[2] end
	end
	return nil
end

-- Every value of every tag with this name.
local function tag_values(e, name)
	local out = {}
	for _, t in ipairs(e.tags) do
		if t[1] == name then
			for i = 2, #t do
				if type(t[i]) == "string" and t[i] ~= "" then out[#out + 1] = t[i] end
			end
		end
	end
	return out
end

local function has_tag(e, name, value)
	for _, t in ipairs(e.tags) do
		if t[1] == name and (value == nil or t[2] == value) then return true end
	end
	return false
end

-- ---------------------------------------------------------------------------
-- naddr (NIP-19): the address DEG Mods' pages use, /mod/<naddr>

local BECH32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
local GEN = { 0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3 }

local function polymod(values)
	local chk = 1
	for _, v in ipairs(values) do
		local b = chk >> 25
		chk = ((chk & 0x1ffffff) << 5) ~ v
		for i = 0, 4 do
			if (b >> i) & 1 == 1 then chk = chk ~ GEN[i + 1] end
		end
	end
	return chk
end

local function bech32(hrp, bytes)
	local data, acc, bits = {}, 0, 0
	for _, byte in ipairs(bytes) do -- 8-bit groups to 5-bit groups
		acc = ((acc << 8) | byte) & 0xffff
		bits = bits + 8
		while bits >= 5 do
			bits = bits - 5
			data[#data + 1] = (acc >> bits) & 31
		end
	end
	if bits > 0 then data[#data + 1] = (acc << (5 - bits)) & 31 end
	local values = {}
	for i = 1, #hrp do values[#values + 1] = hrp:byte(i) >> 5 end
	values[#values + 1] = 0
	for i = 1, #hrp do values[#values + 1] = hrp:byte(i) & 31 end
	for _, d in ipairs(data) do values[#values + 1] = d end
	for _ = 1, 6 do values[#values + 1] = 0 end
	local pm = polymod(values) ~ 1
	local out = { hrp, "1" }
	for _, d in ipairs(data) do out[#out + 1] = BECH32:sub(d + 1, d + 1) end
	for i = 0, 5 do
		local d = (pm >> (5 * (5 - i))) & 31
		out[#out + 1] = BECH32:sub(d + 1, d + 1)
	end
	return table.concat(out)
end

local function naddr(kind, pubkey, d)
	local bytes = {}
	local function tlv(t, list)
		bytes[#bytes + 1] = t
		bytes[#bytes + 1] = #list
		for _, b in ipairs(list) do bytes[#bytes + 1] = b end
	end
	local ident = {}
	for i = 1, #d do ident[i] = d:byte(i) end
	tlv(0, ident)
	local pk = {}
	for i = 1, #pubkey, 2 do pk[#pk + 1] = tonumber(pubkey:sub(i, i + 1), 16) or 0 end
	tlv(2, pk)
	tlv(3, { (kind >> 24) & 255, (kind >> 16) & 255, (kind >> 8) & 255, kind & 255 })
	return bech32("naddr", bytes)
end

-- ---------------------------------------------------------------------------
-- relays

-- The events of one filter from one relay, paged back through time.
local function fetch_events(s, relay, filter, raw_out)
	local seen, out = {}, {}
	local before = nil
	for _ = 1, 30 do
		local f = {}
		for k, v in pairs(filter) do f[k] = v end
		f.limit, f["until"] = PAGE, before
		local msgs = s.ws(relay, '["REQ","m",' .. filter_json(f) .. "]", { stop = { '["EOSE"', '["CLOSED"' }, timeout = 20 })
		local fresh, oldest = 0, nil
		for i, raw in ipairs(msgs) do
			local m = s.decode(raw)
			if type(m) == "table" and m[1] == "EVENT" and type(m[3]) == "table" then
				local e = m[3]
				if type(e.id) == "string" and type(e.tags) == "table" and not seen[e.id] then
					seen[e.id] = true
					out[#out + 1] = e
					fresh = fresh + 1
					if raw_out then raw_out[#raw_out + 1] = raw end
				end
				local t = tonumber(e.created_at)
				if t and (not oldest or t < oldest) then oldest = t end
			end
			if i % 50 == 0 then s.step() end
		end
		if fresh < 2 or not oldest then break end
		before = oldest - 1
	end
	return out
end

-- The first relay of the list that answers.
local function from_relays(s, relays, filter, raw_out)
	local last = nil
	for _, relay in ipairs(relays) do
		local ok, res = pcall(fetch_events, s, relay, filter, raw_out)
		if ok and #res > 0 then return res end
		last = ok and "no answer" or res
	end
	error("DEG Mods' relays didn't answer (" .. tostring(last) .. ")", 0)
end

-- ---------------------------------------------------------------------------
-- reading mods

local function adult_words(text)
	local t = " " .. text:lower():gsub("[^%w%+]", " ") .. " "
	for _, w in ipairs(ADULT_WORDS) do
		if t:find(" " .. w:gsub("%+", "%%+") .. " ") then return true end
	end
	return false
end

-- A download link: the file itself (url), or a page to open in the browser (nil, link).
-- Picture hosts. degmods.com's own Blossom server (bs.degmods.com) often doesn't answer at all, and
-- each try holds one of Saber's few picture downloads for its whole timeout; Blossom files are named
-- by their hash, and the ones it holds are mirrored on blossom.primal.net. DEAD_PICS no longer serve.
local PIC_MIRRORS = { ["bs.degmods.com"] = "blossom.primal.net" }
local DEAD_PICS = { ["files.sovbit.host"] = true }

-- A mod picture's URL as Saber should load it, nil = none / a host that's gone.
local function picture(u)
	u = trim(u or "")
	local host, path = u:match("^https?://([^/]+)(/.*)$")
	if not host then return nil end
	host = host:lower()
	if DEAD_PICS[host] then return nil end
	if PIC_MIRRORS[host] and path:match("^/%x+") and #path:match("^/(%x+)") == 64 then
		return "https://" .. PIC_MIRRORS[host] .. path
	end
	return u
end

local function direct_url(u)
	if type(u) ~= "string" then return nil end
	local host, path = u:match("^https?://([^/:?#]+)[^/?#]*([^?#]*)")
	if not host then return nil end
	host = host:lower()
	if host == "localhost" or host:match("^127%.") or host:match("^192%.168%.") or host:match("placehold") then return nil end
	if host:match("dropbox%.com$") then return (u:gsub("([?&])dl=0", "%1dl=1")) end
	if host == "pixeldrain.com" then
		local id = path:match("^/u/(%w+)")
		if id then return "https://pixeldrain.com/api/file/" .. id .. "?download" end
		return path:match("^/api/file/") and u or nil, u
	end
	if host == "github.com" then
		local ok = path:find("/releases/download/", 1, true) or path:find("/archive/", 1, true) or path:find("/raw/", 1, true)
		return ok and u or nil, u
	end
	if host == "archive.org" then return path:match("^/download/") and u or nil, u end
	if BROWSER_HOSTS[host] then return nil, u end
	local last = path:match("([^/]*)$") or ""
	if #last >= 64 and last:sub(1, 64):match("^%x+$") then return u end -- Blossom: /<sha256>[.ext]
	local ext = last:match("%.([%w]+)$")
	if ext and FILE_EXTS[ext:lower()] then return u end
	return nil, u
end

-- A file name for a download: the link's own when it has one, else its title.
local function file_name(url, title)
	local last = (url:gsub("[?#].*$", "")):match("([^/]+)$") or ""
	last = last:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
	if last:match("%.[%w]+$") and #last < 120 and not last:sub(1, 64):match("^%x+$") then return last end
	local t = trim(title)
	if t == "" then t = last ~= "" and last or "download" end
	return t
end

local function md_text(s)
	s = tostring(s or ""):gsub("\r", "")
	s = s:gsub("!%[[^%]]*%]%([^%)]*%)", "")           -- pictures
	s = s:gsub("%[([^%]]*)%]%(([^%)]*)%)", "%1")       -- [text](link) -> text
	s = s:gsub("<[^>]+>", "")
	s = ("\n" .. s):gsub("\n#+%s*", "\n")              -- headings
	s = s:gsub("%*%*(.-)%*%*", "%1"):gsub("__(.-)__", "%1"):gsub("`+", "")
	s = s:gsub("\n%s*[%*%+]%s+", "\n- ")
	s = s:gsub("\n%s*%-%-%-+%s*", "\n"):gsub("\n\n\n+", "\n\n")
	return trim(s)
end

-- A mod event -> a mod, or nil (deleted, not a DEG mod).
local function read_mod(e, legacy)
	local m = { pubkey = e.pubkey, kind = math.tointeger(e.kind) or 0, created = tonumber(e.created_at) or 0, legacy = legacy }
	m.d = tag_first(e, "d")
	if type(m.pubkey) ~= "string" or not m.d or m.d == "" then return nil end
	if has_tag(e, "deleted", "true") then return nil end
	m.title = trim(tag_first(e, "title"))
	if m.title == "" then return nil end
	m.summary = trim(tag_first(e, "summary"))
	m.content = type(e.content) == "string" and e.content or ""
	m.published = tonumber(tag_first(e, "published_at")) or m.created
	m.downloads = {}
	if legacy then
		if m.created >= LEGACY_CUTOFF or not has_tag(e, "t", "GameMod") or has_tag(e, "legacy", "yes") then return nil end
		m.game = trim(tag_first(e, "game"))
		m.image = tag_first(e, "featuredImageUrl")
		m.screenshots = tag_values(e, "screenshotsUrls")
		m.tags = tag_values(e, "tags")
		m.nsfw = tag_first(e, "nsfw") == "true"
		for _, raw in ipairs(tag_values(e, "downloadUrls")) do
			local d = Json_Decode(raw)
			if type(d) == "table" and type(d.url) == "string" then
				m.downloads[#m.downloads + 1] = { file = d.url, title = d.title, version = d.modVersion, note = d.customNote }
			end
		end
		m.notes = tag_first(e, "publisherNotes")
	else
		m.game = trim(tag_first(e, "g"))
		m.image = tag_first(e, "image")
		m.screenshots = tag_values(e, "screenshots")
		m.tags = tag_values(e, "t")
		m.nsfw = has_tag(e, "content-warning") or tag_first(e, "nsfw") == "true"
		for _, raw in ipairs(tag_values(e, "download")) do
			local d = Json_Decode(raw)
			if type(d) == "table" and type(d.file) == "string" then
				m.downloads[#m.downloads + 1] = { file = d.file, title = d.title, version = d.version, note = d.note }
			end
		end
		m.updated = tonumber(tag_first(e, "updated_at"))
		m.notes = tag_first(e, "notes")
		local emu = nil
		for _, t in ipairs(e.tags) do if t[1] == "emulation" then emu = t end end
		if emu and emu[2] == "true" then
			m.platform = CONSOLES[trim(emu[3]):lower()]
			if not m.platform then return nil end -- a console ModHack can't tell or doesn't do
		end
		for _, t in ipairs(e.tags) do
			if t[1] == "c" and type(t[2]) == "string" and not m.category then
				local chain = Json_Decode(t[2])
				m.category = type(chain) == "table" and table.concat(chain, " > ") or t[2]
			end
		end
	end
	m.image = picture(m.image)
	local shots = {}
	for _, u in ipairs(m.screenshots or {}) do shots[#shots + 1] = picture(u) end
	m.screenshots = shots
	if not m.image then m.image = shots[1] end
	if m.game == "" or m.game:lower() == "(unlisted game)" then return nil end
	if not m.platform then m.platform, m.guess = "pc", true end -- no emulation tag: most likely PC
	if not m.nsfw then m.nsfw = adult_words(m.title .. " " .. m.summary .. " " .. table.concat(m.tags, " ")) end
	m.id = tostring(m.kind) .. ":" .. m.pubkey:sub(1, 16) .. ":" .. m.d:gsub("[/%s]", "_")
	m.version = nil
	for _, d in ipairs(m.downloads) do
		if d.version and d.version ~= "" then m.version = d.version break end
	end
	return m
end

-- ---------------------------------------------------------------------------
-- the index: every mod, by game

local index = nil   -- { by_id = {}, by_game = { ["pc\0game name"] = { mods } }, games = { site games } }
local building = false
local profiles = {} -- pubkey -> display name (false = none)

local function slug(s) return (s:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")) end

-- A game name as one key: posts spell the same game differently ("Assassin's" / "Assassin’s", "Fallout: 4").
local function game_key(platform, name)
	return tostring(platform or "pc") .. "\0" .. (tostring(name or ""):lower():gsub("[^%w]", ""))
end

local function build_index(s, events, legacy_events, moderation)
	local blocked_mods, blocked_users, excluded = {}, {}, {}
	for k in pairs(ALWAYS_EXCLUDED) do excluded[k] = true end
	for _, e in ipairs(moderation) do
		if e.kind == 10000 then
			for _, t in ipairs(e.tags) do if t[1] == "p" and t[2] then blocked_users[t[2]] = true end end
		elseif tag_first(e, "d") == "blocked-mods" then
			for _, t in ipairs(e.tags) do if t[1] == "a" and t[2] then blocked_mods[t[2]] = true end end
		elseif tag_first(e, "d") == "moderation-excluded-tags" then
			for _, t in ipairs(e.tags) do if t[1] == "t" and t[2] then excluded[t[2]:lower()] = true end end
		end
	end

	-- the newest revision of each mod (author + d tag)
	local newest = {}
	local function take(list, legacy)
		for i, e in ipairs(list) do
			local m = read_mod(e, legacy)
			if m then
				local key = (legacy and "L" or "N") .. m.pubkey .. ":" .. m.d
				if not newest[key] or newest[key].created < m.created then newest[key] = m end
			end
			if i % 100 == 0 then s.step() end
		end
	end
	take(events, false)
	take(legacy_events, true)

	local idx = { by_id = {}, by_game = {}, games = {} }
	local game_of = {}
	for _, m in pairs(newest) do
		local keep = not blocked_users[m.pubkey] and not blocked_mods[m.kind .. ":" .. m.pubkey .. ":" .. m.d]
		if keep and m.legacy and newest["N" .. m.pubkey .. ":" .. m.d] then keep = false end -- migrated
		if keep then
			for _, t in ipairs(m.tags) do
				if excluded[trim(t):lower()] then keep = false break end
			end
		end
		if keep then
			idx.by_id[m.id] = m
			local gk = game_key(m.platform, m.game)
			local list = idx.by_game[gk]
			if not list then
				list = {}
				idx.by_game[gk] = list
				game_of[gk] = { platform = m.platform, name = m.game, guess = true }
			end
			if not m.guess then game_of[gk].guess = nil end
			list[#list + 1] = m
		end
	end
	for gk, list in pairs(idx.by_game) do
		table.sort(list, function(a, b) return a.published > b.published end)
		local g = game_of[gk]
		local adult, image = 0, nil
		for _, m in ipairs(list) do
			if m.nsfw then adult = adult + 1 elseif not image and m.image then image = m.image end
		end
		idx.games[#idx.games + 1] = {
			platform = g.platform, name = g.name, site_id = g.name,
			ids = { g.platform .. "-" .. slug(g.name), g.name:lower() },
			image = image,
			description = #list .. (#list == 1 and " mod" or " mods") .. " on DEG Mods.",
			nsfw = adult == #list,
			guess = g.guess, -- platform not stated: ModHack may merge it with a same-named console game
			adult = adult, -- how many are adult only (ModHack's "Show Only NSFW" lists games with some)
			count = #list, -- how many mods in all (the tile's bubble)
		}
	end
	table.sort(idx.games, function(a, b) return a.name:lower() < b.name:lower() end)
	return idx
end

-- Reads the set: from the saved copy while it's fresh (or the relays don't answer), else the relays.
local function load(s, force)
	local raw_new, raw_old, raw_mod = {}, {}, {}
	local events, legacy, moderation = nil, nil, {}
	local age = s.cache_age(CACHE_NAME)
	local function from_cache()
		local text = s.cache_read(CACHE_NAME)
		if not text then return false end
		events, legacy, moderation = {}, {}, {}
		local n = 0
		for line in text:gmatch("[^\n]+") do
			local tag, raw = line:match("^(%a)(.*)$")
			local m = raw and s.decode(raw)
			local e = type(m) == "table" and m[3]
			if type(e) == "table" and type(e.tags) == "table" then
				if tag == "N" then events[#events + 1] = e
				elseif tag == "L" then legacy[#legacy + 1] = e
				elseif tag == "M" then moderation[#moderation + 1] = e end
			end
			n = n + 1
			if n % 100 == 0 then s.step() end
		end
		return #events + #legacy > 0
	end
	if not force and age and age < CACHE_FRESH and from_cache() then
		return build_index(s, events, legacy, moderation)
	end
	local ok, err = pcall(function()
		events = from_relays(s, MOD_RELAYS, { kinds = { 31142 } }, raw_new)
		legacy = from_relays(s, MOD_RELAYS, { kinds = { 30402 }, ["#t"] = { "GameMod" } }, raw_old)
		for _, f in ipairs({
			{ kinds = { 30078 }, authors = { ADMIN }, ["#d"] = { "blocked-mods" } },
			{ kinds = { 30078 }, authors = { ADMIN }, ["#d"] = { "moderation-excluded-tags" } },
			{ kinds = { 10000 }, authors = { ADMIN } },
		}) do
			local raws = {}
			local got = pcall(function()
				local list = from_relays(s, INFO_RELAYS, f, raws)
				local best, best_raw = nil, nil
				for i, e in ipairs(list) do
					if not best or (e.created_at or 0) > (best.created_at or 0) then best, best_raw = e, raws[i] end
				end
				if best then
					moderation[#moderation + 1] = best
					raw_mod[#raw_mod + 1] = best_raw
				end
			end)
			if not got then s.log("a moderation list is unavailable") end
		end
	end)
	if not ok then
		if from_cache() then
			s.log("relays failed (" .. tostring(err) .. "), using the saved set")
			return build_index(s, events, legacy, moderation)
		end
		error(err, 0)
	end
	local lines = {}
	for _, r in ipairs(raw_new) do lines[#lines + 1] = "N" .. r end
	for _, r in ipairs(raw_old) do lines[#lines + 1] = "L" .. r end
	for _, r in ipairs(raw_mod) do lines[#lines + 1] = "M" .. r end
	s.cache_write(CACHE_NAME, table.concat(lines, "\n"))
	s.cache_stamp(CACHE_NAME)
	return build_index(s, events, legacy, moderation)
end

local function ensure(s, force)
	while building do coroutine.yield() end
	if index and not force then return index end
	building = true
	local ok, res = pcall(load, s, force)
	building = false
	if not ok then error(res, 0) end
	index = res
	return index
end

local function mods_of(s, game)
	local idx = ensure(s)
	return idx.by_game[game_key(game.platform, game.site_id or game.name)] or {}
end

-- The author's display name (kind 0 profile), looked up once.
local function author(s, pubkey)
	if profiles[pubkey] ~= nil then return profiles[pubkey] or nil end
	profiles[pubkey] = false
	for _, relay in ipairs(INFO_RELAYS) do
		local ok, msgs = pcall(s.ws, relay, '["REQ","p",' .. filter_json({ kinds = { 0 }, authors = { pubkey }, limit = 1 }) .. "]",
			{ stop = { '["EOSE"', '["CLOSED"' }, timeout = 8 })
		for _, raw in ipairs(ok and msgs or {}) do
			local m = s.decode(raw)
			local p = type(m) == "table" and m[1] == "EVENT" and type(m[3]) == "table" and s.decode(m[3].content or "")
			if type(p) == "table" then
				local name = trim(p.display_name or p.displayName or p.name)
				if name ~= "" then
					profiles[pubkey] = name
					return name
				end
			end
		end
		if ok then break end
	end
	return nil
end

local function page_url(m) return "https://degmods.com/mod/" .. naddr(m.kind, m.pubkey, m.d) end

-- ---------------------------------------------------------------------------

return {
	name = "DEG Mods",
	homepage = "https://degmods.com",

	-- Every game DEG Mods has mods for (ModHack merges them into its catalog by name). A refresh of
	-- ModHack's catalog reads the relays again (once the saved set is a few hours old).
	discover = function(s)
		return ensure(s, index ~= nil).games
	end,

	sorts = {
		{ id = "new", name = "Newest" },
		{ id = "updated", name = "Recently updated" },
		{ id = "az", name = "A to Z" },
	},

	list = function(s, game, q)
		local all = mods_of(s, game)
		local want = trim(q.search):lower()
		local list = {}
		for _, m in ipairs(all) do
			if want == "" or (m.title .. " " .. m.summary .. " " .. table.concat(m.tags, " ")):lower():find(want, 1, true) then
				list[#list + 1] = m
			end
		end
		if q.sort == "updated" then
			table.sort(list, function(a, b) return (a.updated or a.created) > (b.updated or b.created) end)
		elseif q.sort == "az" then
			table.sort(list, function(a, b) return a.title:lower() < b.title:lower() end)
		end
		local items = {}
		local first = (q.page - 1) * PER_PAGE
		for i = first + 1, math.min(#list, first + PER_PAGE) do
			local m = list[i]
			local direct = false
			for _, d in ipairs(m.downloads) do if direct_url(d.file) then direct = true break end end
			items[#items + 1] = {
				id = m.id, name = m.title, category = m.category or (m.tags[1] and trim(m.tags[1])) or nil,
				image = m.image, version = m.version, url = page_url(m), files = direct, nsfw = m.nsfw,
			}
		end
		return { items = items, total = #list, more = first + PER_PAGE < #list }
	end,

	details = function(s, game, id)
		ensure(s)
		local m = index.by_id[id]
		if not m then error("this mod isn't on DEG Mods anymore", 0) end
		local files, links = {}, {}
		for _, d in ipairs(m.downloads) do
			local url, link = direct_url(d.file)
			if url then
				local name = file_name(url, d.title or "")
				local note = trim(d.note)
				local title = trim(d.title)
				files[#files + 1] = { id = d.file, name = name, url = url, version = d.version,
					description = note ~= "" and note or (title ~= "" and title ~= name and title or nil),
					date = m.updated or m.created }
			elseif link then
				links[#links + 1] = link
			end
		end
		local images, seen = {}, {}
		for _, u in ipairs({ m.image or false, table.unpack(m.screenshots) }) do
			if type(u) == "string" and u:match("^https?://") and not seen[u] then
				seen[u] = true
				images[#images + 1] = u
			end
		end
		local text = md_text(m.content)
		if text == "" then text = m.summary end
		if m.notes and trim(m.notes) ~= "" then text = text .. "\n\nNotes from the author: " .. trim(m.notes) end
		if #links > 0 then
			text = text .. "\n\nAlso downloadable from: " .. table.concat(links, "\n")
		end
		return {
			name = m.title,
			author = author(s, m.pubkey),
			version = m.version,
			category = m.category,
			summary = m.summary,
			description = text,
			images = images,
			homepage = page_url(m),
			updated = m.updated or m.created,
			files = files,
			links = links,
			nsfw = m.nsfw,
		}
	end,

	-- for offline tests (ModHack doesn't use it)
	_test = { naddr = naddr, direct_url = direct_url, read_mod = read_mod, build_index = build_index, md_text = md_text,
		file_name = file_name, adult_words = adult_words, filter_json = filter_json },
}
