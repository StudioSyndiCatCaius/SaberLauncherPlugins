-- ModDB (moddb.com): addons (maps, models, skins, audio...) and mods of PC games, browsed from ModHack.
--
-- ModDB has no API: its pages are read as HTML (no key needed; Saber's own user agent gets the pages,
-- a browser-like one gets a Cloudflare check).
--   /games?filter=t&kw=<name>                      finding the player's game (find_game)
--   /games/<game>/addons[/page/<n>]?filter=t&category=<id>&kw=<text>&sort=<sort>   addons
--   /games/<game>/mods[/page/<n>]?filter=t&kw=...  mods (total conversions...), their files on
--   /mods/<mod>/downloads                          (each its own download)
--   /addons/start/<id>, /downloads/start/<id>      the download page: a mirror link made for this
--                                                  visit (/downloads/mirror/<id>/<n>/<hash>), which
--                                                  redirects to the file. Asked for when installing
--                                                  (resolve), since it expires.
-- Every PC game in the library gets a "Browse ModDB" button (platforms + find_game); ModHack copies
-- the download into the game's folder, lined up with its files (installers.lua, files).

local BASE = "https://www.moddb.com"
local MODS = "mods" -- the category id that lists the game's mods instead of its addons

local function abs(url)
	if not url or url == "" then return nil end
	if url:match("^https?://") then return url end
	return BASE .. url
end

-- The parts of a list page, one per `<div class="row rowcontent ...">`.
local function rows(html)
	local out, starts = {}, {}
	local i = 1
	while true do
		local a = html:find('<div class="row rowcontent', i, true)
		if not a then break end
		starts[#starts + 1] = a
		i = a + 1
	end
	for k, a in ipairs(starts) do out[#out + 1] = html:sub(a, (starts[k + 1] or (a + 4000)) - 1) end
	return out
end

local function iso_time(s)
	local y, mo, d, h, mi = tostring(s or ""):match("(%d+)%-(%d+)%-(%d+)T(%d+):(%d+)")
	if y then return os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h), min = tonumber(mi) }) end
end

-- One list row: { id = its page path, name, image, category, summary, date, file = its download id }
local function row_item(s, chunk)
	local href, name = chunk:match('<h4><a href="([^"]+)">(.-)</a>')
	if not href then return nil end
	local img = chunk:match('class="image"><img src="([^"]+)"')
	local cat = chunk:match('<span class="subheading">%s*(.-)%s*[<\n]')
	local item = {
		id = href,
		name = s.html_text(name),
		image = img,
		category = cat and cat ~= "" and s.html_text(cat) or nil,
		summary = s.html_text(chunk:match("<p>(.-)</p>") or ""),
		date = iso_time(chunk:match('datetime="([^"]+)"')),
		-- the download's number is in its picture's path: /images/downloads/1/319/318679/...
		file = img and img:match("/downloads/%d+/%d+/(%d+)/"),
	}
	return item
end

-- "<h5>Size</h5> <span class="summary"> 157.97kb (161,763 bytes) </span>" rows of a download page.
local function fields(s, html)
	local out = {}
	for k, v in html:gmatch("<h5>(.-)</h5>%s*<span class=\"summary\">(.-)</span>") do out[s.html_text(k)] = v end
	return out
end

-- The game's addon categories from its addons page: { {id, name, subs = {...}} }.
local cats_cache = {}
local function addon_categories(s, slug)
	if cats_cache[slug] then return cats_cache[slug] end
	local html = s.get(BASE .. "/games/" .. slug .. "/addons")
	local top, cur = {}, nil
	-- the category <select>: bold options are the top categories, " - Name" ones belong to the last
	local select = html:match('<select[^>]-name="category"[^>]*>(.-)</select>') or html
	for value, style, label in select:gmatch('<option value="(%d+)"([^>]*)>([^<]*)') do
		label = s.html_text(label)
		if style:find("bold", 1, true) or not label:match("^%-") then
			cur = { id = value, name = label, subs = {} }
			top[#top + 1] = cur
		elseif cur then
			cur.subs[#cur.subs + 1] = { id = value, name = (label:gsub("^%-%s*", "")) }
		end
	end
	cats_cache[slug] = top
	return top
end

local function list_url(slug, q, kind)
	local url = BASE .. "/games/" .. slug .. "/" .. kind
	if q.page > 1 then url = url .. "/page/" .. q.page end
	url = url .. "?filter=t"
	if kind == "addons" and q.category then url = url .. "&category=" .. q.category end
	if q.search and q.search ~= "" then url = url .. "&kw=" .. q.search end
	if q.sort then url = url .. "&sort=" .. q.sort end
	return url
end

-- A mod's files (its /downloads page): newest first.
local function mod_files(s, path)
	local html = s.get(BASE .. path .. "/downloads")
	local files = {}
	for _, chunk in ipairs(rows(html)) do
		local it = row_item(s, chunk)
		if it then
			local bits = {}
			if it.category then bits[#bits + 1] = it.category end
			if it.summary ~= "" then bits[#bits + 1] = it.summary end
			files[#files + 1] = { id = it.id, name = it.name, date = it.date,
				description = #bits > 0 and table.concat(bits, ": ") or nil,
				url = it.file and (BASE .. "/downloads/start/" .. it.file) or (BASE .. it.id) }
		end
	end
	table.sort(files, function(a, b) return (a.date or 0) > (b.date or 0) end)
	return files
end

return {
	name = "ModDB",
	homepage = BASE,
	platforms = { "pc" },

	-- The player's game on ModDB: its search, the closest name.
	find_game = function(s, q)
		local html = s.get(BASE .. "/games?filter=t&kw=" .. s.encode(q.title))
		local cands = {}
		for _, chunk in ipairs(rows(html)) do
			local slug, name = chunk:match('<h4><a href="/games/([%w%-]+)">(.-)</a>')
			if slug then cands[#cands + 1] = { site_id = slug, name = s.html_text(name), image = chunk:match('class="image"><img src="([^"]+)"') } end
		end
		local c = s.best_match(q.title, cands)
		if c then c.image = nil end -- 120x90 thumbnails: the library's own art looks better
		return c
	end,

	sorts = {
		{ id = nil, name = "Newest" },
		{ id = "visitstotal-desc", name = "Most visited" },
		{ id = "ranktoday-asc", name = "Popular today" },
		{ id = "dateup-desc", name = "Recently updated" },
		{ id = "name-asc", name = "A to Z" },
	},

	categories = function(s, game, parent)
		local top = addon_categories(s, game.site_id)
		if parent == nil then
			local out = { { id = MODS, name = "Mods" } }
			for _, c in ipairs(top) do out[#out + 1] = { id = c.id, name = c.name, more = #c.subs > 0 } end
			return out
		end
		for _, c in ipairs(top) do
			if c.id == parent then return c.subs end
		end
		return {}
	end,

	list = function(s, game, q)
		local kind = q.category == MODS and "mods" or "addons"
		local html = s.get(list_url(game.site_id, { page = q.page, search = q.search and s.encode(q.search), sort = q.sort,
			category = kind == "addons" and q.category or nil }, kind))
		local items = {}
		for _, chunk in ipairs(rows(html)) do
			local it = row_item(s, chunk)
			if it and (it.id:find("/addons/", 1, true) or it.id:find("^/mods/")) then
				items[#items + 1] = { id = it.id, name = it.name, category = it.category or (kind == "mods" and "Mod" or nil),
					image = it.image, url = BASE .. it.id }
			end
		end
		local more = html:find("/" .. kind .. "/page/" .. (q.page + 1), 1, true) ~= nil
		local total = tonumber(((html:match('<span class="heading">[^<]-%(%d+%s*%-%s*%d+%s+of%s+([%d,]+)%)') or ""):gsub(",", ""))) -- "Addons (0 - 30 of 856)"
		return { items = items, more = more, total = total }
	end,

	details = function(s, game, id)
		local html = s.get(BASE .. id)
		local name = html:match('<meta property="og:title" content="([^"]*)"')
		if name then -- "X addon - Half-Life 2", "X mod for Half-Life 2"
			local g = tostring(game.name or ""):gsub("%p", "%%%0")
			name = name:gsub("%s+%a+%s+%-%s+" .. g .. "$", ""):gsub("%s+%a+%s+for%s+" .. g .. "$", "")
		end
		local images, seen = {}, {}
		for url in html:gmatch('<a href="(https://media%.moddb%.com/images/[^"]+)" title="[^"]*" class="thickbox"') do
			if not seen[url] then seen[url], images[#images + 1] = true, url end
		end
		local og = html:match('<meta property="og:image" content="([^"]*)"')
		if #images == 0 and og then images[1] = og end
		if id:find("/addons/", 1, true) then
			-- an addon: one download
			local f = fields(s, html)
			local summary = s.html_text(html:match('<p id="downloadsummary">(.-)</p>') or "")
			local more = s.html_text(html:match('<div id="downloaddescription"[^>]*>(.-)</div>') or "")
			local start = html:match('href="(/[%w]+/start/%d+)"')
			local size = tonumber(((f["Size"] or ""):match("%(([%d,]+) bytes%)") or ""):gsub(",", ""), 10)
			local fname = s.html_text(f["Filename"] or "")
			local files = {}
			if start then
				files[1] = { id = start .. "|" .. (f["MD5 Hash"] and s.html_text(f["MD5 Hash"]) or ""), name = fname ~= "" and fname or (name or "download"),
					size = size, url = BASE .. start, date = iso_time((f["Added"] or ""):match('datetime="([^"]+)"')) }
			end
			return {
				name = name and s.html_text(name),
				author = f["Uploader"] and s.html_text(f["Uploader"]) or nil,
				category = f["Category"] and s.html_text(f["Category"]) or nil,
				summary = summary,
				description = (summary .. (more ~= "" and ("\n\n" .. more) or "")):gsub("^%s+", ""),
				images = images,
				homepage = BASE .. id,
				updated = files[1] and files[1].date,
				files = files,
			}
		end
		-- a mod: its profile and its files
		local summary = s.html_text(html:match('<meta name="description" content="([^"]*)"') or "")
		local body = html:match('<div id="readarticle"[^>]*>(.-)</div>%s*</div>') or ""
		local text = s.html_text(body)
		return {
			name = name and s.html_text(name),
			summary = summary,
			description = text ~= "" and text or summary,
			images = images,
			homepage = BASE .. id,
			files = mod_files(s, id),
		}
	end,

	-- The download's file: its start page names a mirror link made for this visit, which redirects to the
	-- file. A mod's file without a known number: its page first, for the start link.
	resolve = function(s, game, f)
		local url = f.url
		if not url:find("/start/", 1, true) then
			local page = s.get(url)
			local start = page:match('href="(/[%w]+/start/%d+)"')
			if not start then error("ModDB's page for " .. tostring(f.name) .. " has no download", 0) end
			url = BASE .. start
		end
		local page = s.get(url)
		local mirror = page:match('href="(/downloads/mirror/[^"]+)"') or page:match('href="(https://www%.moddb%.com/downloads/mirror/[^"]+)"')
		if not mirror then error("ModDB didn't offer a download mirror for " .. tostring(f.name) .. " (try its web page)", 0) end
		return abs(mirror)
	end,
}
