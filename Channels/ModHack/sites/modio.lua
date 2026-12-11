-- mod.io: the cross-game mod hub (its REST API, https://docs.mod.io), browsed from ModHack.
--
-- The API needs the player's own read-only API key (free: mod.io account > API access), kept in
-- ModHack's site settings; nothing is read until it's there.
--   GET /games?_q=<name>                       finding the player's game (find_game)
--   GET /games/<id>/tags                       tag groups -> categories (a group, then its tags)
--   GET /games/<id>/mods?_sort&_q&tags-in...   the mods, 30 a page (result_total)
--   GET /games/<id>/mods/<id>                  one mod (description HTML, pictures)
--   GET /games/<id>/mods/<id>/files            its files, newest first; a file's binary_url expires,
--                                              so resolve() asks for the file again before downloading
-- Only mod.io games that allow their mods to be downloaded outside the game show files.

local API = "https://api.mod.io/v1"
local PER_PAGE = 30
local HEADERS = { ["X-Modio-Platform"] = "windows", Accept = "application/json" }

local KEY_HELP = "mod.io needs your own API key (free). Sign in on mod.io, open your account's API access " ..
	"page (mod.io/me/access), create a read-only API key and paste it here."

-- One API call: the decoded answer. The key never shows in an error (they're on screen).
local function call(s, path, params)
	local key = s.setting("api_key")
	if not key then s.need("api_key", KEY_HELP) end
	local url = API .. path .. (path:find("?", 1, true) and "&" or "?") .. "api_key=" .. s.encode(key)
	for k, v in pairs(params or {}) do url = url .. "&" .. k .. "=" .. s.encode(tostring(v)) end
	local ok, res = pcall(s.json, url, HEADERS)
	if ok then return res end
	local text = tostring(res):gsub(key:gsub("%p", "%%%0"), "<key>"):gsub("%?api_key=[^&%s)]*&?", "?")
	if text:find("%(401%)") or text:find("%(403%)") then
		s.need("api_key", "mod.io didn't accept the API key (" .. (text:match("%((%d+)%)") or "?") .. "): check or replace it.")
	end
	error(text, 0)
end

local function day(stamp) return tonumber(stamp) end

-- maturity_option is a bit set (1 alcohol, 2 drugs, 4 violence, 8 explicit): explicit = adult only
local function adult(m) return (math.tointeger(tonumber(m.maturity_option) or 0) or 0) & 8 ~= 0 or nil end

local function tag_names(m)
	local out = {}
	for _, t in ipairs(type(m.tags) == "table" and m.tags or {}) do
		if type(t) == "table" and t.name then out[#out + 1] = t.name end
	end
	return out
end

-- A modfile -> a download.
local function file_of(game, mod, f)
	local dl = type(f.download) == "table" and f.download or {}
	local bits = {}
	if f.changelog and f.changelog ~= "" then bits[#bits + 1] = (tostring(f.changelog):gsub("<[^>]+>", ""):gsub("%s+", " ")) end
	local flagged = tonumber(f.virus_positive) == 1
	return {
		id = tostring(f.id),
		name = f.filename or ("file " .. tostring(f.id)),
		url = dl.binary_url or ("https://mod.io/files/" .. tostring(f.id)), -- (resolve asks for the real one)
		size = tonumber(f.filesize),
		version = f.version ~= "" and f.version or nil,
		date = day(f.date_added),
		description = flagged and "flagged by mod.io's virus scan" or (bits[1] and bits[1]:sub(1, 120)) or nil,
		modio = { game = game, mod = mod, file = f.id },
		needs = "api_key",
		needs_text = KEY_HELP,
	}
end

-- The game's tag groups (cached per game): { { name, tags = { names } } }
local tag_cache = {}
local function tag_groups(s, game_id)
	if tag_cache[game_id] then return tag_cache[game_id] end
	local res = call(s, "/games/" .. game_id .. "/tags")
	local groups = {}
	for _, g in ipairs(type(res.data) == "table" and res.data or {}) do
		local tags = {}
		for _, t in ipairs(type(g.tags) == "table" and g.tags or {}) do
			if type(t) == "string" then tags[#tags + 1] = t end
		end
		if g.name and #tags > 0 and not g.hidden then groups[#groups + 1] = { name = g.name, tags = tags } end
	end
	tag_cache[game_id] = groups
	return groups
end

return {
	name = "mod.io",
	homepage = "https://mod.io",
	platforms = { "pc" },

	settings = {
		{ key = "api_key", name = "API key", help = KEY_HELP, url = "https://mod.io/me/access", url_label = "Get a key" },
	},

	find_game = function(s, q)
		local res = call(s, "/games", { _q = q.title, _limit = 20 })
		local cands = {}
		for _, g in ipairs(type(res.data) == "table" and res.data or {}) do
			local logo = type(g.logo) == "table" and g.logo or {}
			cands[#cands + 1] = { site_id = g.id, name = g.name, image = logo.thumb_640x360 or logo.original, url = g.profile_url }
		end
		return s.best_match(q.title, cands)
	end,

	sorts = {
		{ id = "-downloads_today", name = "Popular today" },
		{ id = "-downloads_total", name = "Most downloaded" },
		{ id = "-ratings_weighted_aggregate", name = "Top rated" },
		{ id = "-date_live", name = "Newest" },
		{ id = "-date_updated", name = "Recently updated" },
		{ id = "name", name = "A to Z" },
	},

	-- Categories: tag groups ("g:<n>"), each opening to its tags ("t:<tag>").
	categories = function(s, game, parent)
		local groups = tag_groups(s, game.site_id)
		local out = {}
		if parent == nil then
			for i, g in ipairs(groups) do out[#out + 1] = { id = "g:" .. i, name = g.name, more = #g.tags > 1 } end
			return out
		end
		local g = groups[tonumber(tostring(parent):match("^g:(%d+)$") or "")]
		for _, t in ipairs(g and g.tags or {}) do out[#out + 1] = { id = "t:" .. t, name = t } end
		return out
	end,

	list = function(s, game, q)
		local params = { _limit = PER_PAGE, _offset = (q.page - 1) * PER_PAGE, _sort = q.sort or "-downloads_today" }
		if q.search and q.search ~= "" then params._q = q.search end
		local cat = tostring(q.category or "")
		if cat:match("^t:") then
			params["tags-in"] = cat:sub(3)
		elseif cat:match("^g:") then
			local g = tag_groups(s, game.site_id)[tonumber(cat:sub(3))]
			if g then params["tags-in"] = table.concat(g.tags, ",") end
		end
		local res = call(s, "/games/" .. game.site_id .. "/mods", params)
		local items = {}
		for _, m in ipairs(type(res.data) == "table" and res.data or {}) do
			local logo = type(m.logo) == "table" and m.logo or {}
			local by = type(m.submitted_by) == "table" and m.submitted_by.username or nil
			items[#items + 1] = {
				id = tostring(m.id), name = m.name, author = by, image = logo.thumb_640x360 or logo.original,
				url = m.profile_url, category = table.concat(tag_names(m), ", "),
				files = type(m.modfile) == "table" and m.modfile.id and true or false,
				nsfw = adult(m),
			}
		end
		local total = tonumber(res.result_total)
		return { items = items, total = total, more = total and (params._offset + #items < total) or #items == PER_PAGE }
	end,

	details = function(s, game, id)
		local m = call(s, "/games/" .. game.site_id .. "/mods/" .. id)
		local images = {}
		local logo = type(m.logo) == "table" and m.logo or {}
		if logo.thumb_1280x720 or logo.original then images[1] = logo.thumb_1280x720 or logo.original end
		local media = type(m.media) == "table" and m.media or {}
		for _, im in ipairs(type(media.images) == "table" and media.images or {}) do
			if type(im) == "table" and im.original then images[#images + 1] = im.original end
		end
		local files = {}
		local ok, res = pcall(call, s, "/games/" .. game.site_id .. "/mods/" .. id .. "/files", { _sort = "-date_added", _limit = 10 })
		if ok and type(res.data) == "table" then
			for _, f in ipairs(res.data) do files[#files + 1] = file_of(game.site_id, id, f) end
		elseif type(m.modfile) == "table" and m.modfile.id then
			files[1] = file_of(game.site_id, id, m.modfile)
		end
		local mf = type(m.modfile) == "table" and m.modfile or {}
		local tags = tag_names(m)
		return {
			name = m.name,
			author = type(m.submitted_by) == "table" and m.submitted_by.username or nil,
			version = mf.version ~= "" and mf.version or nil,
			category = #tags > 0 and table.concat(tags, ", ") or nil,
			summary = m.summary,
			description = s.html_text(m.description or m.summary or ""),
			images = images,
			homepage = m.profile_url,
			updated = day(m.date_updated),
			files = files,
			nsfw = adult(m),
		}
	end,

	-- binary_url links expire: ask for the file again right before downloading.
	resolve = function(s, game, f)
		local r = f.modio
		if not r then return f.url end
		local mf = call(s, "/games/" .. r.game .. "/mods/" .. r.mod .. "/files/" .. r.file)
		local dl = type(mf.download) == "table" and mf.download or {}
		if not dl.binary_url then error("mod.io has no download for " .. tostring(f.name), 0) end
		return dl.binary_url
	end,
}
