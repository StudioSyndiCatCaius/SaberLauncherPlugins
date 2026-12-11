-- Unburger Mod Hub (unburger.dev): fan retranslation / restoration patches for a handful of Japanese
-- games (Xenoblade, Fire Emblem GBA, Senran Kagura, Blue Reflection...), on Switch, PC, GBA and DS.
--
-- The whole hub is one page: its mods are a JSON object in it (window.__INJECTED_DATA__ = {...}; with
-- slug, title, version, date, platforms, downloads {name, url}, tabs {title, content (markdown)},
-- gallery {baseName, count, ext} -> images/<slug>/<baseName>001.jpg). Downloads are GitHub release
-- assets (a few gbatemp attachments), so they install like any other mod:
--   Switch  romfs/ folders (layeredfs, soft mod)     GBA / DS  .bps patches (patch, hard mod)
--   PC      files that replace the game's own (files, hard mod: lined up with the game's folder)
--
-- Few games, so each is listed here by hand with its own test (match): Unburger's mods target one
-- release of a game, which ids alone (title IDs, ROM names) don't always pin down.

local HOME = "https://unburger.dev/"
local CACHE_SEC = 600

-- ---------------------------------------------------------------------------
-- matching library games

local function norm(s)
	s = tostring(s or ""):lower():gsub("[^%w]+", " ")
	return " " .. s:gsub("^%s+", ""):gsub("%s+$", "") .. " "
end

-- match = has(words, but): one of the library game's names (title, ROM name, folder name) has every
-- word and none of `but`.
local function has(words, but)
	return function(e)
		for _, n in ipairs({ norm(e.title), norm(e.file), norm((e.root or ""):match("([^/\\]+)[/\\]*$")) }) do
			local ok = true
			for _, w in ipairs(words) do if not n:find(" " .. w .. " ", 1, true) then ok = false break end end
			for _, w in ipairs(but or {}) do if n:find(" " .. w .. " ", 1, true) then ok = false break end end
			if ok then return true end
		end
		return false
	end
end

-- Fire Emblem 7 went west as just "Fire Emblem": the ROM name has nothing but regions after it.
local function fe7(e)
	if has({ "blazing" })(e) or has({ "rekka" })(e) then return has({ "fire", "emblem" })(e) end
	for _, n in ipairs({ norm(e.title), norm(e.file) }) do
		local t = n:gsub(" usa .*$", " "):gsub(" europe .*$", " "):gsub(" australia .*$", " "):gsub(" en .*$", " ")
		if t == " fire emblem " then return true end
	end
	return false
end

local function art(id) return id and ("https://api.nlib.cc/nx/" .. id .. "/banner/1280/720") or nil end

-- ---------------------------------------------------------------------------
-- the hub's data

local data, data_at = nil, 0

local function hub(s)
	if data and os.time() - data_at < CACHE_SEC then return data end
	local html = s.get(HOME)
	-- one line of JSON (strings can't hold a raw line break), ended by ";" and a line break
	local text = html:match("window%.__INJECTED_DATA__%s*=%s*(.-);%s*\n")
	local d = text and s.decode(text)
	if type(d) ~= "table" or type(d.mods) ~= "table" then error("Unburger's page changed: ModHack couldn't read its mod list", 0) end
	data, data_at = d, os.time()
	return d
end

local function mod_by_slug(s, slug)
	for _, m in ipairs(hub(s).mods) do if m.slug == slug or m.id == slug then return m end end
	error("Unburger doesn't list " .. tostring(slug) .. " any more", 0)
end

-- A page-relative picture ("graphics/S1.jpg") as the page shows it: the site's root (the page's own
-- per-mod folder answers with the page itself).
local function picture(url)
	if type(url) ~= "string" or url == "" or url:match("^ATTACHMENT_") then return nil end
	if url:match("^https?://") then return url end
	return HOME .. url:gsub("^%./", ""):gsub("^/", "")
end

local function gallery(m)
	local out, g = {}, type(m.gallery) == "table" and m.gallery or {}
	if g.enabled and (tonumber(g.count) or 0) > 0 and g.baseName then
		for i = 1, math.min(tonumber(g.count), 12) do
			out[#out + 1] = HOME .. "images/" .. (m.slug or m.id) .. "/" .. g.baseName .. string.format("%03d", i) .. (g.ext or ".jpg")
		end
	end
	return out
end

local function markdown_images(md, out)
	for url in tostring(md or ""):gmatch("!%[[^%]]*%]%(([^%)%s]+)") do
		local p = picture(url)
		if p then out[#out + 1] = p end
	end
	return out
end

-- Markdown as plain paragraphs: no pictures, links as their text, no heading / emphasis marks.
local function plain(md)
	local t = tostring(md or ""):gsub("\r", "")
	t = t:gsub("!%[[^%]]*%]%([^%)]*%)", "")
	t = t:gsub("%[([^%]]*)%]%([^%)]*%)", "%1")
	t = t:gsub("\n#+%s*", "\n"):gsub("^#+%s*", "")
	t = t:gsub("%*%*", ""):gsub("__", ""):gsub("\n>%s?", "\n"):gsub("\n%s*[%-%*]%s+", "\n- ")
	t = t:gsub("<[^>]*>", ""):gsub("\n\n\n+", "\n\n")
	return (t:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function date_of(s)
	local y, mo, d = tostring(s or ""):match("^(%d+)%-(%d+)%-(%d+)")
	if y then return os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }) end
end

-- A download link that is a file (not "Documentation" / "Full comparison site" links), with the
-- file's name. gbatemp attachments: "unburger_v0-95f_pc-zip.476454/" -> "unburger_v0-95f_pc.zip".
local function file_of(dl)
	local url = type(dl) == "table" and dl.url
	if type(url) ~= "string" then return nil end
	local base = url:gsub("[?#].*$", ""):match("([^/]+)/?$") or ""
	local stem, ext = base:match("^(.-)%-(%w+)%.%d+$")
	if url:find("/attachments/", 1, true) and stem then return stem .. "." .. ext end
	if base:lower():match("%.zip$") or base:lower():match("%.7z$") or base:lower():match("%.rar$")
		or url:find("/releases/download/", 1, true) then return base end
	return nil
end

-- Which platform a download is for, from its label: "pc", "switch", "switch2" or nil (any).
local function dl_platform(label)
	local l = " " .. tostring(label or ""):lower():gsub("[^%w]+", " ") .. " "
	if l:find(" sw2 ") or l:find(" switch2 ") or l:find(" switch 2 ") or l:find(" sw 2 ") then return "switch2" end
	if l:find(" pc ") then return "pc" end
	if l:find(" sw ") or l:find(" sw1 ") or l:find(" switch ") or l:find(" switch1 ") or l:find(" atmosphere ")
		or l:find(" emulator ") then return "switch" end
end

-- The downloads of mod m that fit this game's platform (Switch 2 builds never: Saber's emulator is a
-- Switch 1 one).
local function files_for(m, game)
	local out = {}
	for _, dl in ipairs(type(m.downloads) == "table" and m.downloads or {}) do
		local name = file_of(dl)
		local p = dl_platform(dl.name) or (name and dl_platform(name)) -- the label, else the file's name
		local plat = game.platform
		if name and p ~= "switch2" and (p == nil or p == plat or (plat == "nds" or plat == "gba")) then
			local label = tostring(dl.name or name):gsub("^[Dd][Oo][Ww][Nn][Ll][Oo][Aa][Dd]%s*", "")
			out[#out + 1] = { id = dl.url, name = name, url = dl.url, version = m.version and m.version:gsub("^[vV]", "") or nil,
				date = date_of(m.date), description = label ~= "" and label or nil }
		end
	end
	return out
end

-- ---------------------------------------------------------------------------

return {
	name = "Unburger",
	homepage = HOME,

	-- slugs = the hub's mods for the game. platform = Saber's platform folder.
	games = {
		{ platform = "switch", name = "Xenoblade Chronicles 2", ids = { "0100E95004038000" }, image = art("0100E95004038000"),
		  match = has({ "xenoblade", "2" }, { "torna" }), slugs = { "xenoblade-2-retranslation-delocalization-mod" },
		  description = "Unburger's complete retranslation from the Japanese script, Torna included. Made for the US " ..
		  	"release, version 2.1 or later with all DLC." },
		{ platform = "switch", name = "Xenoblade Chronicles 3", ids = { "010074F013262000" }, image = art("010074F013262000"),
		  match = has({ "xenoblade", "3" }), slugs = { "xenoblade-3-retranslation-delocalization-mod" } },
		{ platform = "switch", name = "Xenoblade Chronicles X: Definitive Edition", ids = { "0100453019AA8000" },
		  image = art("0100453019AA8000"), match = has({ "xenoblade", "x" }),
		  slugs = { "xenoblade-x-de-retranslation-uncensor-delocalization-mod" } },
		{ platform = "switch", name = "Xenoblade Chronicles: Definitive Edition", ids = { "0100FF500E34A000" },
		  image = art("0100FF500E34A000"), match = has({ "xenoblade", "definitive" }, { "x", "2", "3" }),
		  slugs = { "xenoblade-de-delocalization-and-retranslation-mod" } },
		{ platform = "switch", name = "NieR:Automata The End of YoRHa Edition", ids = { "0100B8E016F76000" },
		  image = art("0100B8E016F76000"), match = has({ "nier", "automata" }), slugs = { "nier-automata-retranslation-uncensor-mod" } },
		{ platform = "switch", name = "Star Ocean The Second Story R", match = has({ "star", "ocean", "second", "story" }),
		  slugs = { "star-ocean-the-second-story-r-translation-mod" } },
		{ platform = "switch", name = "Mary Skelter 2 / Finale", match = has({ "mary", "skelter" }),
		  slugs = { "mary-skelter-2-finale-retranlation-patch" } },
		{ platform = "switch", name = "Unicorn Overlord", match = has({ "unicorn", "overlord" }),
		  slugs = { "unicorn-overlord-unburger-fan-re-translation-mod" },
		  description = "Unburger's re-translation for the Western release, with or without honorifics." },

		{ platform = "pc", name = "Dohna Dohna", match = has({ "dohna" }), slugs = { "dohna-dohna-delocalization-mod" } },
		{ platform = "pc", name = "Senran Kagura Burst Re:Newal", match = has({ "senran", "kagura", "burst" }),
		  slugs = { "senran-kagura-burst-renewal-retranslation-mod" } },
		{ platform = "pc", name = "Senran Kagura Shinovi Versus", match = has({ "senran", "kagura", "shinovi" }),
		  slugs = { "senran-kagura-shinovi-versus-retranslation-mod" } },
		{ platform = "pc", name = "Blue Reflection", match = has({ "blue", "reflection" }),
		  slugs = { "blue-reflection-quartet-translation-uncensor-restoration-mod" },
		  description = "One mod for every PC BLUE REFLECTION: the original, Second Light, and Quartet's SUN and RAY." },
		{ platform = "pc", name = "NieR:Automata", match = has({ "nier", "automata" }), slugs = { "nier-automata-retranslation-uncensor-mod" } },
		{ platform = "pc", name = "Star Ocean The Second Story R", match = has({ "star", "ocean", "second", "story" }),
		  slugs = { "star-ocean-the-second-story-r-translation-mod" } },
		{ platform = "pc", name = "Evenicle", match = has({ "evenicle" }), slugs = { "evenicle-delocalizarion-retranslation-mod" } },
		{ platform = "pc", name = "Mary Skelter 2 / Finale", match = has({ "mary", "skelter" }),
		  slugs = { "mary-skelter-2-finale-retranlation-patch" } },

		{ platform = "gba", name = "Fire Emblem: The Binding Blade",
		  match = function(e)
		  	return has({ "fire", "emblem" })(e) and (has({ "binding" })(e) or has({ "fuuin" })(e) or has({ "sword", "of", "seals" })(e))
		  end, slugs = { "fire-emblem-6-the-binding-blade" } },
		{ platform = "gba", name = "Fire Emblem: The Blazing Blade", match = fe7, slugs = { "fire-emblem-7-the-blazing-blade" } },
		{ platform = "gba", name = "Fire Emblem: The Sacred Stones",
		  match = function(e) return has({ "sacred", "stones" })(e) or has({ "seima" })(e) end,
		  slugs = { "fire-emblem-8-the-sacred-stones" } },
		{ platform = "nds", name = "Chrono Trigger", match = has({ "chrono", "trigger" }),
		  slugs = { "chrono-trigger-kajar-retranslation-ds-port" } },
	},

	sorts = {
		{ id = "date", name = "Newest" },
		{ id = "name", name = "A to Z" },
	},

	list = function(s, game, q)
		local items, want = {}, (q.search or ""):lower()
		for _, slug in ipairs(game.slugs or {}) do
			local m = mod_by_slug(s, slug)
			local hay = (tostring(m.title) .. " " .. tostring(m.tags) .. " " .. tostring(m.description)):lower()
			if want == "" or hay:find(want, 1, true) then
				local pics = gallery(m)
				for _, tab in ipairs(type(m.tabs) == "table" and m.tabs or {}) do markdown_images(tab.content, pics) end
				items[#items + 1] = { id = m.slug or m.id, name = m.title or m.slug, author = "Unburger",
					category = m.tags, image = pics[1], version = m.version, url = HOME .. "mod/" .. (m.slug or m.id),
					files = #files_for(m, game) > 0, date = date_of(m.date) }
			end
		end
		if q.sort == "name" then
			table.sort(items, function(a, b) return a.name:lower() < b.name:lower() end)
		else
			table.sort(items, function(a, b) return (a.date or 0) > (b.date or 0) end)
		end
		return { items = items, total = #items, more = false }
	end,

	details = function(s, game, id)
		local m = mod_by_slug(s, id)
		local pics, text = gallery(m), {}
		for _, tab in ipairs(type(m.tabs) == "table" and m.tabs or {}) do
			markdown_images(tab.content, pics)
			local t = plain(tab.content)
			if t ~= "" then text[#text + 1] = t end
		end
		local desc = #text > 0 and table.concat(text, "\n\n") or plain(m.description)
		return {
			name = m.title,
			author = "Unburger",
			version = m.version,
			category = m.tags,
			summary = m.description,
			description = desc,
			images = pics,
			homepage = HOME .. "mod/" .. (m.slug or m.id),
			updated = date_of(m.date),
			files = files_for(m, game),
		}
	end,
}
