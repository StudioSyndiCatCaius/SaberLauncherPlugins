-- AyakaMods (ayakamods.com): an uncensored mod hub for PC games (XenForo), browsed from ModHack.
--
-- No API: pages are read as HTML.
--   /games/?search=<name>                          finding the player's game (find_game): /games/<slug>.<id>/
--   /?game_id=<id>&order=<sort>&direction=desc&page=<n>   the game's mods, 18 a page (cards with
--                                                  title, picture, category, author, downloads)
--   /mods/<slug>.<id>/                             one mod: description, pictures, version, last update
--   /mods/<slug>.<id>/download                     the file: members only. The player signs in on the
--                                                  site with a browser and gives ModHack the login
--                                                  cookie (settings), sent with the download.
-- The site has no text search for guests, so a search filters the game's mods page by page.
-- Adult mods only show to signed-in members who allowed them (on the site, so only with the login
-- cookie); their cards have a blurred picture, which marks them nsfw for ModHack's NSFW filter.

local BASE = "https://ayakamods.com"
local PER_PAGE = 18
local SEARCH_PAGES = 6 -- pages read per list() call while a search finds nothing

local COOKIE_HELP = "AyakaMods only lets members download. Sign in on ayakamods.com in your browser (tick " ..
	"\"Stay logged in\"), then copy its login cookie: press F12, open Application (Chrome / Edge) or Storage " ..
	"(Firefox) > Cookies > https://ayakamods.com, and copy the value of xf_user. Paste it here (just the value, " ..
	"or xf_user=... and other cookies separated by \"; \")."

local function abs(url)
	if not url or url == "" then return nil end
	if url:match("^https?://") then return url end
	return BASE .. url
end

local function cookie_header(s)
	local c = s.setting("cookie")
	if not c then return nil end
	if not c:find("=", 1, true) then c = "xf_user=" .. c end
	return { Cookie = c }
end

-- The parts of a page starting with `marker`, each up to the next one.
local function chunks(html, marker)
	local out, starts, i = {}, {}, 1
	while true do
		local a = html:find(marker, i, true)
		if not a then break end
		starts[#starts + 1] = a
		i = a + 1
	end
	for k, a in ipairs(starts) do out[#out + 1] = html:sub(a, (starts[k + 1] or #html + 1) - 1) end
	return out
end

local function num(s) return tonumber(((tostring(s or "")):gsub("[,%s]", ""))) end

-- "12.5 MB" -> bytes
local UNITS = { b = 1, kb = 1024, mb = 1024 ^ 2, gb = 1024 ^ 3 }
local function bytes(text)
	local n, u = tostring(text or ""):gsub(",", ""):match("([%d%.]+)%s*(%a+)")
	local k = u and UNITS[u:lower()]
	return k and math.floor(tonumber(n) * k) or nil
end

-- One mod card of a list page.
local function card(s, c)
	local id = c:match('<a href="/mods/([^"]-%.%d+)/"')
	if not id then return nil end
	local category = c:match('class="cMMCategoryText">(.-)</span>')
	return {
		id = id,
		name = s.html_text(c:match('class="cMMBodyTitle"[^>]*>(.-)</div>') or id),
		summary = s.html_text(c:match('class="cMMBodyText">(.-)</div>') or ""),
		author = c:match('data%-author="([^"]*)"'),
		image = abs(c:match('<img src="(/data/mod_icons/[^"]+)"')),
		category = category and s.html_text(category) or nil,
		downloads = num(c:match('aria%-label="Downloads">([%d,]+)')),
		size = bytes(c:match('aria%-label="File size">([^<]+)')),
		-- adult mods (only listed for signed-in members who allow them): a blurred picture
		nsfw = (c:find("nsfw-container", 1, true) or c:find("nsfw-blur", 1, true)) and true or nil,
	}
end

return {
	name = "AyakaMods",
	homepage = BASE,
	platforms = { "pc" },

	settings = {
		{ key = "cookie", name = "login cookie", help = COOKIE_HELP, url = BASE .. "/login/", url_label = "Sign in" },
	},

	find_game = function(s, q)
		local html = s.get(BASE .. "/games/?search=" .. s.encode(q.title))
		local cands = {}
		for _, c in ipairs(chunks(html, '<div class="gameCard">')) do
			local id = c:match('<a href="/games/[^"]-%.(%d+)/"')
			local name = c:match('class="gameCard%-title">(.-)</div>')
			if id and name then
				cands[#cands + 1] = { site_id = tonumber(id), name = s.html_text(name), image = c:match('<img src="([^"]+)"') }
			end
		end
		local g = s.best_match(q.title, cands)
		if g then g.image = nil end -- portrait covers: the library's own art fits the tiles better
		return g
	end,

	sorts = {
		{ id = "last_update", name = "Recently updated" },
		{ id = "resource_date", name = "Newest" },
		{ id = "download_count", name = "Most downloaded" },
		{ id = "rating_weighted", name = "Top rated" },
		{ id = "title", name = "A to Z" },
	},

	-- q.page counts list() calls; a search may read several site pages per call (q.page_site keeps the place).
	list = function(s, game, q)
		local sort = q.sort or "last_update"
		local want = (q.search or ""):lower()
		local items, page, more = {}, nil, false
		local key = want .. "|" .. sort
		local resume = game._search and game._search.key == key and q.page > 1 and game._search.next or 1
		local first = want == "" and q.page or resume
		local last = want == "" and first or (first + SEARCH_PAGES - 1)
		for p = first, last do
			page = p
			local url = BASE .. "/?game_id=" .. game.site_id .. "&order=" .. sort .. "&direction=" .. (sort == "title" and "asc" or "desc")
			if p > 1 then url = url .. "&page=" .. p end
			local html = s.get(url, cookie_header(s))
			for _, c in ipairs(chunks(html, '<div class="cardModMainWrapperLink')) do
				local m = card(s, c)
				if m and (want == "" or (m.name .. " " .. m.summary .. " " .. tostring(m.category)):lower():find(want, 1, true)) then
					local bits = {}
					if m.category then bits[#bits + 1] = m.category end
					if m.downloads then bits[#bits + 1] = m.downloads .. " downloads" end
					items[#items + 1] = { id = m.id, name = m.name, author = m.author, category = table.concat(bits, "  ·  "),
						image = m.image, url = BASE .. "/mods/" .. m.id .. "/", size = m.size, nsfw = m.nsfw }
				end
			end
			more = html:find("page=" .. (p + 1), 1, true) ~= nil
			if not more or (want ~= "" and #items > 0) then break end
		end
		game._search = { key = key, next = (page or 0) + 1 }
		return { items = items, more = more and (want == "" or #items > 0) }
	end,

	details = function(s, game, id)
		local html = s.get(BASE .. "/mods/" .. id .. "/", cookie_header(s))
		local title = html:match('<meta property="og:title" content="([^"]*)"') or id
		title = s.html_text(title):gsub("%s+%-%s+Mod for .-$", "")
		local function pair(label)
			local v = html:match("<dt>" .. label .. "</dt>%s*<dd>(.-)</dd>")
			return v and s.html_text(v) or nil
		end
		local updated = tonumber(html:match('<dt>Last update</dt>%s*<dd>.-data%-timestamp="(%d+)"'))
			or tonumber(html:match('data%-timestamp="(%d+)"'))
		local images, seen = {}, {}
		for href in html:gmatch('class="file%-preview js%-lbImage"%s*href="([^"]+)"') do
			local url = abs(href)
			if not seen[url] then seen[url], images[#images + 1] = true, url end
		end
		local og = html:match('<meta property="og:image" content="([^"]*)"')
		if #images == 0 and og then images[1] = og end
		local desc = s.html_text(html:match('<div class="bbWrapper">%s*<div class="bbWrapper">(.-)</div>') or
			html:match('<div class="bbWrapper">(.-)</div>') or "")
		local version = pair("Version")
		local size = bytes(pair("Total Size"))
		return {
			name = title,
			author = pair("Uploaded by"),
			version = version,
			category = pair("Category"),
			summary = desc:match("^[^\n]*"),
			description = desc,
			images = images,
			homepage = BASE .. "/mods/" .. id .. "/",
			updated = updated,
			files = { {
				-- a new version of the mod (or a newer upload) shows it as Update
				id = id .. "@" .. tostring(version or updated or ""),
				name = title,
				url = BASE .. "/mods/" .. id .. "/download",
				size = size,
				version = version,
				date = updated,
				needs = "cookie",
				needs_text = COOKIE_HELP,
			} },
		}
	end,

	-- The download is only for members: their login cookie goes with it.
	resolve = function(s, game, f)
		local headers = cookie_header(s)
		if not headers then s.need("cookie", "AyakaMods only lets members download: add your login cookie first.") end
		return { url = f.url, headers = headers }
	end,
}
