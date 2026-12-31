-- Game Vault: the games kept in folders anywhere on the computer (PC game folders, ROMs, disc images,
-- _Saber games, Steam's steamapps\common). From here they are copied to Saber's library or to a drive /
-- device, or played where they are.
--
-- Screens: filters on the left, the covers beside them, and a page per game (A) with what can be done with it.
-- Finding, copying and playing games are Saber's (Vault_* and Install_* functions, SaberLauncher
-- src/saber/vault.odin). Nothing in a vault folder is ever moved or deleted. Covers: covers.lua (fetched from
-- the web while they're on screen, never saved).
--
-- SAVE_DIR: paths.txt (the vault's folders), view.txt (sort, cover size, filters...), covers.txt (covers picked by hand)
--
-- UI: Saber's Gui library (SaberLauncher src/saber/GUI.md). Sizes are for a 1080p screen, scaled by u().

local Covers = dofile(CHANNEL_DIR .. "/covers.lua")

local PATHS = SAVE_DIR .. "\\paths.txt"
local VIEW = SAVE_DIR .. "\\view.txt"

-- Yellow is kept for the choice that isn't recommended (Play from Here); focus is blue.
local YELLOW, YELLOW_HI, ON_YELLOW = "#e2b322", "#ffd34a", "#1d1600"
local COPY, COPY_HI = "#24507c", "#3277b8"
local ACCENT, TEXT, MUTED = "#6fb4ff", "#eef2f9", "#9aa6bb"
local GOLD, GOOD, BAD = "#ffd34a", "#7fe3a2", "#ff8f8f"
local CARD = "#1a202b"

-- a cover's stand-in is tinted like its console
local TINT = {
	pc = "#2f7d4f", steam = "#2a5d86", ps1 = "#5a6478", ps2 = "#2b4fa8", ps3 = "#3a3f4d", psp = "#4a5a78", psvita = "#2b63b8",
	dc = "#c0662a", gb = "#6f8a3a", gbc = "#7a3fa0", gba = "#5148b0", nes = "#a03a3a", snes = "#6f5aa8", n64 = "#2f7a4a",
	md = "#33465f", sms = "#a8453f", gg = "#2f6f8f", nds = "#7f8a99", pce = "#b0562f", a2600 = "#8a5a33", gc = "#5a4aa8",
	wii = "#4f94b5", ["3ds"] = "#b03a44", switch = "#c2343a", xbox = "#3f8a3a", xbox360 = "#5f8f2f",
}

local U = 1
local function u(n) return math.floor(n * U + 0.5) end

local paths = {}      -- vault folders
local path_info = {}  -- path -> what its row in Vault folders says
local missing = {}    -- vault folders (lower case) the last scan couldn't open
local games = {}      -- Vault_Games(), sorted
local by_id = {}
local shown = {}      -- games after the filters
local shown_at = {}   -- id -> index in shown
local letters = {}    -- { { letter, index of its first game in shown } }, in order
local F = { status = "all", platform = "all", folder = "all" }
local query = ""
local side = {}       -- the filter rows: { head = } or { group, value, label, count, icon }
local platforms = {}  -- { id, name } in order, for LB / RB
local sel_id = nil    -- the selected game
local version = -1    -- Vault_State().version `games` is from
local installed = {}  -- id -> already in the library
local check_at = 1    -- games[check_at..] still have to be asked (a few per frame)
local armed = nil     -- id whose "copy again" was pressed once
local copying = nil   -- id of the copy that was running last frame
local flash = nil
local focus_grid = true
local focus_add = true  -- the empty vault's button
local prefs = { sort = "title", size = "medium", covers = "auto", names = "on", copies = "on" }
local cover_due = {}  -- id -> true: copied before its cover was found; the copy still gets it

local function say(text, color, secs) flash = { text = text, color = color or "#d5dcea", t = secs or 5 } end

-- ---------------------------------------------------------------------------
-- the folders

local function trim_slash(p)
	p = p:gsub("/", "\\"):gsub('^%s*"?', ""):gsub('"?%s*$', "")
	if p:match("^%a:\\*$") then return p:sub(1, 2):upper() .. "\\" end
	return (p:gsub("\\+$", ""))
end

local function folder_name(p) return p:match("([^\\]+)$") or p end

local function read_lines(path)
	local out, f = {}, io.open(path, "r")
	if not f then return out end
	for line in f:lines() do if line ~= "" then out[#out + 1] = line end end
	f:close()
	return out
end

local function scan() Vault_Scan(paths) end

local function save_paths()
	local f = io.open(PATHS, "w")
	if not f then return say("Couldn't save the vault's folders", BAD) end
	f:write(table.concat(paths, "\n"), "\n")
	f:close()
end

local function add_path(p)
	p = trim_slash(p)
	local low, saber = p:lower(), trim_slash(SABER_DIR):lower()
	if low == saber or low:sub(1, #saber + 1) == saber .. "\\" then
		return say("That's Saber's own folder: its games are on the GAMES tab already", GOLD)
	end
	for _, x in ipairs(paths) do
		if x:lower() == low then return say("That folder is in the vault already", GOLD) end
	end
	paths[#paths + 1] = p
	save_paths()
	scan()
	say("Added " .. p, GOOD)
end

local function remove_path(i)
	local p = table.remove(paths, i)
	save_paths()
	scan()
	say("Removed " .. p .. " from the vault (no files were deleted)")
end

-- ---------------------------------------------------------------------------
-- view options

local function load_view()
	for _, line in ipairs(read_lines(VIEW)) do
		local k, v = line:match("^(%w+)=(.+)$")
		if k and prefs[k] then prefs[k] = v end
		local group = line:match("^filter%.(%w+)=")
		if group and F[group] then F[group] = line:match("=(.+)$") or "all" end
	end
end

local function save_view()
	local f = io.open(VIEW, "w")
	if not f then return end
	for name, value in pairs(prefs) do f:write(name, "=", value, "\n") end
	for group, value in pairs(F) do f:write("filter.", group, "=", value, "\n") end
	f:close()
end

local function set_pref(k, v)
	prefs[k] = v
	save_view()
end

-- ---------------------------------------------------------------------------
-- sorting and filtering

local function by_title(a, b)
	if a.sort ~= b.sort then return a.sort < b.sort end
	return a.id < b.id
end

local SORTS = {
	{ id = "title", name = "Title, A to Z", less = by_title },
	{ id = "titledown", name = "Title, Z to A", less = function(a, b) return by_title(b, a) end },
	{ id = "added", name = "Newest first", less = function(a, b)
		if a.added ~= b.added then return a.added > b.added end
		return by_title(a, b)
	end },
	{ id = "platform", name = "Platform", less = function(a, b)
		if a.platform_name ~= b.platform_name then return a.platform_name < b.platform_name end
		return by_title(a, b)
	end },
}

local function sort_index()
	for i, s in ipairs(SORTS) do if s.id == prefs.sort then return i end end
	return 1
end

local STATUS = { { "all", "All games" }, { "new", "Not in library" }, { "library", "In library" } }

-- g passes every filter but `skip` (a group's counts say what picking a row would show)
local function passes(g, skip, q)
	if skip ~= "status" and F.status ~= "all" and (F.status == "library") ~= (installed[g.id] == true) then return false end
	if skip ~= "platform" and F.platform ~= "all" and g.platform ~= F.platform then return false end
	if skip ~= "folder" and F.folder ~= "all" and g.vault ~= F.folder then return false end
	return q == "" or g.find:find(q, 1, true) ~= nil
end

local function apply_filters()
	shown, shown_at, letters = {}, {}, {}
	local q, has = query:lower(), {}
	local n = { status = { all = 0 }, platform = { all = 0 }, folder = { all = 0 } }
	local function count(group, v)
		n[group].all = n[group].all + 1
		n[group][v] = (n[group][v] or 0) + 1
	end
	for _, g in ipairs(games) do
		if passes(g, nil, q) then
			shown[#shown + 1] = g
			shown_at[g.id] = #shown
			local l = g.sort:sub(1, 1):upper()
			if not l:match("%u") then l = "#" end
			if not has[l] then
				has[l] = true
				letters[#letters + 1] = { l, #shown }
			end
		end
		if passes(g, "status", q) then count("status", installed[g.id] and "library" or "new") end
		if passes(g, "platform", q) then count("platform", g.platform) end
		if passes(g, "folder", q) then count("folder", g.vault) end
	end
	if not (sel_id and shown_at[sel_id]) then
		sel_id = shown[1] and shown[1].id or nil
		Gui_Select("games", 1)
	end

	side = { { head = "SHOW" } }
	local function row(group, value, label, icon)
		side[#side + 1] = { group = group, value = value, label = label, icon = icon, count = n[group][value] or 0 }
	end
	for _, s in ipairs(STATUS) do row("status", s[1], s[2]) end
	if #platforms > 1 then
		side[#side + 1] = { head = "PLATFORM" }
		row("platform", "all", "All platforms")
		for _, p in ipairs(platforms) do row("platform", p.id, p.name, p.id == "steam" and "pc" or p.id) end
	end
	if #paths > 1 then
		side[#side + 1] = { head = "VAULT FOLDER" }
		row("folder", "all", "All folders")
		for _, p in ipairs(paths) do row("folder", p, folder_name(p)) end
	end
end

local function sort_games()
	table.sort(games, SORTS[sort_index()].less)
	apply_filters()
end

-- a filter the player changed: kept for the next time the channel opens
local function set_filter(group, value)
	F[group] = value
	save_view()
	apply_filters()
end

local function clear_filters()
	F = { status = "all", platform = "all", folder = "all" }
	query = ""
	save_view()
	apply_filters()
	focus_grid = true
end

local function cycle_platform(d)
	if #platforms < 2 then return end
	local at = 0
	for i, p in ipairs(platforms) do if p.id == F.platform then at = i end end
	at = (at + d) % (#platforms + 1)
	set_filter("platform", at == 0 and "all" or platforms[at].id)
	Play_Sfx("click")
end

local function fetch(state)
	missing, path_info = {}, {}
	for _, p in ipairs(state.missing) do missing[p:lower()] = true end
	games, by_id, platforms = Vault_Games(), {}, {}
	local seen = {}
	for _, g in ipairs(games) do
		by_id[g.id] = g
		g.path = g.path:gsub("^(%a:)\\+", "%1\\") -- a drive root's games come as T:\\x
		g.sort = g.title:lower():gsub("^the%s+", "")
		g.find = (g.title .. "\n" .. folder_name(g.path)):lower()
		if not seen[g.platform] then
			seen[g.platform] = true
			platforms[#platforms + 1] = { id = g.platform, name = g.platform_name }
		end
	end
	-- the computer's own games first, then the consoles by name
	local function rank(p) return p.id == "pc" and 0 or p.id == "steam" and 1 or 2 end
	table.sort(platforms, function(a, b)
		if rank(a) ~= rank(b) then return rank(a) < rank(b) end
		return a.name < b.name
	end)
	-- (not saved: the games may be on a drive that's unplugged today)
	if F.platform ~= "all" and not seen[F.platform] then F.platform = "all" end
	local vaults = {}
	for _, p in ipairs(paths) do vaults[p] = true end
	if F.folder ~= "all" and not vaults[F.folder] then F.folder = "all" end
	check_at = 1
	sort_games()
end

-- which games the library has already: asks the disk about a few per frame
local function check_installed()
	if check_at > #games then return end
	local changed = false
	for _ = 1, 40 do
		local g = games[check_at]
		if not g then break end
		local v = Vault_Installed(g.id)
		if v ~= (installed[g.id] == true) then changed = true end
		installed[g.id] = v
		check_at = check_at + 1
	end
	if check_at > #games or (changed and F.status == "all") then apply_filters() end
end

-- "12 games" for a vault folder (kept until the next scan: the disk isn't asked every frame)
local function describe_path(p, state)
	if state.scanning then return "Looking..." end
	if not path_info[p] then
		local n, low = 0, p:lower()
		for _, g in ipairs(games) do if g.vault:lower() == low then n = n + 1 end end
		path_info[p] = missing[low] and "Not there right now (drive unplugged or offline?)" or n == 1 and "1 game" or n .. " games"
	end
	return path_info[p]
end

-- The picture a copy of g gets: the one shown here, looked for if it has to be. -> path, state
local function cover_for_copy(g)
	if prefs.copies == "off" or Covers.picks[g.id] == "none" then return nil, "off" end
	if prefs.covers == "off" and not Covers.picks[g.id] then
		local own = Covers.own(g)
		return own ~= "" and own or nil, own ~= "" and "ready" or "off"
	end
	return Covers.art(g, true)
end

-- Covers that weren't there yet when their game was copied, and what became of those Saber was given.
local function update_covers(job)
	for id in pairs(cover_due) do
		local g = by_id[id]
		if g and not (job and job.id == id) and installed[id] ~= nil and check_at > #games then
			local path, state = nil, "none"
			if Vault_Installed(id) then path, state = cover_for_copy(g) end
			if path then Image_Size(path) end -- asks for it
			if state == "ready" then Vault_Cover(id, path, true) end
			if state ~= "loading" then cover_due[id] = nil end
		end
	end
	local res = Vault_Covered()
	if res then say(res.err and res.err .. " for " .. res.title or "Added the cover to " .. res.title .. " in your library", res.err and BAD or GOOD) end
end

local function copy_to_library(g)
	if installed[g.id] and armed ~= g.id then
		armed = g.id
		return
	end
	armed = nil
	local cover, state = cover_for_copy(g)
	local ok, err = Vault_Install(g.id, state == "ready" and cover or nil)
	if ok and state == "loading" then cover_due[g.id] = true end
	if ok then copying = g.id else say(err, BAD, 8) end -- Saber's own card shows the progress
end

-- ---------------------------------------------------------------------------
-- drawing helpers

local anim = {}  -- key -> 0..1, eased towards its target by ease()
local frame_dt = 0
local function ease(k, on, speed)
	local v = anim[k] or 0
	v = v + ((on and 1 or 0) - v) * (1 - math.exp(-(speed or 14) * frame_dt))
	if not on and v < 0.01 then v = 0 end
	anim[k] = v > 0 and v or nil
	return v
end

local function grow(r, d) return { x = r.x - d, y = r.y - d, w = r.w + d * 2, h = r.h + d * 2 } end
local function fill(r, c, rad) Draw_Rect(r.x, r.y, r.w, r.h, c, rad or 0) end
local function ring(r, c, th, rad) Draw_Outline(r.x, r.y, r.w, r.h, c, th, rad or 0) end

local function pill(x, y, text, size, bg, ink)
	local w = Text_Width(text, size) + size * 1.3
	Draw_Rect(x, y, w, size * 1.8, bg, size * 0.9)
	Draw_Text(text, x + w / 2, y + size * 0.4, size, ink, "center")
	return w
end

local function check_mark(cx, cy, r)
	Draw_Circle(cx, cy, r, "#1f9d57")
	Draw_Line(cx - r * 0.45, cy + r * 0.02, cx - r * 0.1, cy + r * 0.38, "white", r * 0.24)
	Draw_Line(cx - r * 0.1, cy + r * 0.38, cx + r * 0.48, cy - r * 0.32, "white", r * 0.24)
end

local icon_w = {} -- platform -> its tile's width at height 1 (known once drawn)
local function platform_icon(id, cx, y, h)
	id = id == "steam" and "pc" or id
	local w = Draw_Platform_Icon(id, cx - (icon_w[id] or 1) * h / 2, y, h)
	if w then icon_w[id] = w / h end
end

-- where g's cover comes from now; page = its own page is open, which may fetch it when browsing doesn't
local function cover_of(g, page)
	if prefs.covers == "off" then
		local own = Covers.own(g)
		if own ~= "" and not Covers.picks[g.id] then return own, "ready" end
		return nil, "off"
	end
	return Covers.art(g, prefs.covers == "auto" or page)
end

-- a picture in a card: filling it when it's shaped alike, else whole on its own blurred-out copy
local function draw_art(r, path, rad, a)
	local iw, ih = Image_Size(path)
	if not iw then return false end
	local k = (iw / ih) / (r.w / r.h)
	fill(r, Gui_Alpha(CARD, 255 * a), rad)
	if k > 0.82 and k < 1.2 then
		return Draw_Image(path, r.x, r.y, r.w, r.h, { fit = "cover", radius = rad, alpha = a })
	end
	Draw_Image(path, r.x, r.y, r.w, r.h, { fit = "cover", radius = rad, alpha = 0.16 * a })
	local p = math.floor(r.w * 0.05)
	return Draw_Image(path, r.x + p, r.y + p, r.w - p * 2, r.h - p * 2, { fit = "contain", radius = rad * 0.4, alpha = a })
end

local function draw_stand_in(r, g, rad, state)
	local tint = TINT[g.platform] or "#46536b"
	fill(r, Gui_Mix(CARD, tint, 0.34), rad)
	local h = r.w * 0.3
	platform_icon(g.platform, r.x + r.w / 2, r.y + r.h * 0.2, h)
	local size = math.max(12, math.floor(r.w * 0.088))
	local y = r.y + r.h * 0.2 + h + size * 1.3
	for i, line in ipairs(Text_Wrap(g.title, size, r.w - size * 2)) do
		if i > 4 or y > r.y + r.h - size * 2 then break end
		Draw_Text(line, r.x + r.w / 2, y, size, Gui_Alpha(TEXT, 225), "center")
		y = y + size * 1.35
	end
	if state == "loading" then -- a light running along the bottom while its cover is looked for
		local bw, t = r.w * 0.3, (Time() * 0.8) % 1
		local x = r.x + rad + (r.w - rad * 2 - bw) * (0.5 - 0.5 * math.cos(t * 2 * math.pi))
		Draw_Rect(x, r.y + r.h - u(8), bw, u(3), Gui_Alpha(ACCENT, 190), u(1.5))
	end
end

-- g's cover, or its stand-in; fades in when it arrives. -> the path when it was drawn
local function draw_cover(r, g, rad, page)
	local path, state = cover_of(g, page)
	local ready = path and Image_Size(path) ~= nil -- (asks for the picture)
	local a = ease((page and "page" or "cover") .. (path or g.id), ready, 7)
	if a < 0.99 then draw_stand_in(r, g, rad, (state == "loading" or (path and not ready)) and "loading" or state) end
	if ready then draw_art(r, path, rad, a) end
	return ready and path or nil, state
end

local ambient = { path = nil, t = 0, old = nil } -- the selected game's cover, huge and faint behind everything
local function draw_ambient(w, h, path)
	if path and path ~= ambient.path and ambient.t > 0.6 then
		ambient = { path = path, t = 0, old = ambient.path }
	elseif path and not ambient.path then
		ambient = { path = path, t = 0 }
	end
	ambient.t = math.min(1, ambient.t + frame_dt * 2)
	if ambient.old and ambient.t < 1 then Draw_Image(ambient.old, 0, 0, w, h, { fit = "cover", alpha = 0.14 * (1 - ambient.t) }) end
	if ambient.path then Draw_Image(ambient.path, 0, 0, w, h, { fit = "cover", alpha = 0.14 * ambient.t }) end
	Draw_Gradient(0, 0, w, h, { 13, 16, 23, 120 }, { 8, 10, 15, 225 })
end

-- ---------------------------------------------------------------------------
-- folder browser: br = { dir (nil = the drives and common places), items, text (the typed path), loading, ok }
-- Saber reads folders in the background, as an offline network drive can take half a minute to say so.

local br = nil

local function br_go(dir)
	local items = {}
	if not dir then
		local home = os.getenv("USERPROFILE")
		if home then
			for _, d in ipairs({ "Downloads", "Documents", "Desktop" }) do
				if Exists(home .. "\\" .. d) then items[#items + 1] = { text = d, sub = home .. "\\" .. d, path = home .. "\\" .. d } end
			end
		end
		for _, d in ipairs(Vault_Drives()) do
			items[#items + 1] = { text = "Drive " .. d.path:sub(1, 2), sub = d.network and "Network drive" or d.path, path = d.path }
		end
	else
		Vault_Browse(dir)
	end
	br = { dir = dir, items = items, text = dir or "", loading = dir ~= nil }
	Gui_Select("br_list", 1)
end

local function br_loaded()
	local res = Vault_Browsed()
	if not res or res.dir ~= br.dir then return end
	br.loading, br.ok = false, res.ok
	table.sort(res.dirs, function(a, b) return a:lower() < b:lower() end)
	for _, d in ipairs(res.dirs) do
		if not d:match("^[%.%$]") then br.items[#br.items + 1] = { text = d, path = (br.dir:gsub("\\$", "")) .. "\\" .. d } end
	end
end

local function br_up()
	if br.dir:match("^%a:\\$") then return br_go(nil) end
	local up = br.dir:match("^(.*)\\[^\\]+$")
	if not up or up:match("^\\*$") or up:match("^\\\\[^\\]+$") then return br_go(nil) end -- \\server\share has no parent folder
	br_go(trim_slash(up))
end

local function open_browser()
	br_go(nil)
	Gui_Open("browser")
	Gui_Focus("br_list")
end

local function draw_browser()
	if not br then return end
	local open, c = Gui_Popup("browser", Gui_Center(Gui_Screen(), u(900), u(740)), { title = "Add a folder to the vault" })
	if not open then br = nil return end
	if br.loading then br_loaded() end
	local bar, foot
	bar, c = Gui_Cut(c, "top", u(52), u(14))
	foot, c = Gui_Cut(c, "bottom", u(58), u(14))

	local typed, _, submitted = Gui_TextInput("br_path", bar, br.text, "Pick a folder below, or type its path here")
	br.text = typed
	if submitted and typed ~= "" and typed ~= br.dir then
		local p = trim_slash(typed)
		if p:match("^%a:\\") or p:match("^\\\\") then
			br_go(p)
		else
			say("Type a full path, like D:\\Games", GOLD)
		end
	end

	if #br.items == 0 then
		local text = br.loading and "Opening " .. br.dir .. " ..." or br.ok and "No folders in here" or "Couldn't open this folder. Is its drive connected?"
		Gui_Label(c, text, { color = MUTED, align = "center" })
	end
	local picked = Gui_List("br_list", c, #br.items, u(54), function(i) return br.items[i] end)
	if picked then br_go(br.items[picked].path) end

	local b = Gui_Split(foot, "h", { 2, 1, 1 }, u(12))
	if Gui_Button("br_use", b[1], br.dir and "Add this folder" or "Open a folder first", { disabled = not br.ok, color = COPY, color_hi = COPY_HI }) then
		add_path(br.dir)
		br = nil
		Gui_Close("browser")
	elseif Gui_Button("br_up", b[2], "Up", { disabled = not br.dir }) then
		br_up()
	elseif Gui_Button("br_cancel", b[3], "Cancel") then
		br = nil
		Gui_Close("browser")
	elseif Gui_Back() then -- up a folder; closes at the drives
		if br.dir then
			Play_Sfx("back")
			br_up()
		else
			br = nil
			Gui_Close("browser")
		end
	end
	Gui_Popup_End()
end

local path_pick = nil

local function draw_paths(state)
	local open, c = Gui_Popup("paths", Gui_Center(Gui_Screen(), u(860), u(620)), { title = "Vault folders" })
	if open then
		local hint, foot
		hint, c = Gui_Cut(c, "top", u(26), u(14))
		foot, c = Gui_Cut(c, "bottom", u(58), u(14))
		Gui_Label(hint, "Where your games are. Subfolders are looked through too.", { size = u(17), color = MUTED })
		if #paths == 0 then Gui_Label(c, "No folders yet", { color = MUTED, align = "center" }) end
		local picked = Gui_List("path_list", c, #paths, u(60), function(i)
			return { text = paths[i], sub = describe_path(paths[i], state) }
		end)
		local b = Gui_Split(foot, "h", 3, u(12))
		local add = Gui_Button("path_add", b[1], "Add folder...", { color = COPY, color_hi = COPY_HI })
		if Gui_Button("path_scan", b[2], "Look again", { disabled = #paths == 0 }) then scan() end
		if Gui_Button("path_done", b[3], "Done") then Gui_Close("paths") end
		Gui_Popup_End()
		if add then open_browser() end
		if picked then
			path_pick = picked
			Gui_Open("path_menu")
		end
	end
	if path_pick then
		local m = Gui_Menu("path_menu", { "Remove from the vault (keeps the files)", "Cancel" }, { title = paths[path_pick], width = u(660) })
		if m == 1 then remove_path(path_pick) end
		if m or not Gui_Is_Open("path_menu") then path_pick = nil end
	end
end

-- ---------------------------------------------------------------------------
-- view options popup

local OPTIONS = {
	{ key = "size", name = "Cover size", values = { { "small", "Small" }, { "medium", "Medium" }, { "large", "Large" } } },
	{ key = "names", name = "Names under covers", values = { { "on", "Show" }, { "off", "Hide" } } },
	{ key = "covers", name = "Covers from the web", values = { { "auto", "While browsing" }, { "open", "On a game's page" }, { "off", "Never" } } },
	{ key = "copies", name = "Give copied games their cover", values = { { "on", "Yes" }, { "off", "No" } } },
}

local function segment(id, r, label, on)
	return Gui_Button(id, r, nil, { draw = function(b, st)
		fill(b, on and Gui_Mix(COPY, COPY_HI, 0.4 + st.t * 0.6) or Gui_Mix("#232a37", "#33405a", st.t), u(10))
		Draw_Text(label, b.x + b.w / 2, b.y + b.h / 2 - u(9), u(18), on and "white" or MUTED, "center")
		if st.focused then ring(b, ACCENT, u(3), u(10)) end
	end })
end

local function open_view()
	Gui_Open("view")
	for i, v in ipairs(OPTIONS[1].values) do if v[1] == prefs.size then Gui_Focus("view_size" .. i) end end
end

local function draw_view()
	local open, c = Gui_Popup("view", Gui_Center(Gui_Screen(), u(760), u(600)), { title = "View options" })
	if not open then return end
	local col = Gui_Column(c, u(8))
	for _, o in ipairs(OPTIONS) do
		Gui_Label(col:next(u(24)), o.name, { size = u(17), color = MUTED })
		local cells = Gui_Split(col:next(u(50)), "h", #o.values, u(10))
		for i, v in ipairs(o.values) do
			if segment("view_" .. o.key .. i, cells[i], v[2], prefs[o.key] == v[1]) then set_pref(o.key, v[1]) end
		end
		col:skip(u(10))
	end
	Gui_Label(col:next(u(50)), "Web covers are fetched while you look at them. Only a game you copy keeps one, as its box art." ..
		(Online() and "" or " They need Online Mode (Saber's Settings)."), { size = u(15), color = MUTED, wrap = true })
	Gui_Popup_End()
end

-- ---------------------------------------------------------------------------
-- cover picker: pk = { g, text, items = {{ url, title, source }}, busy, err }

local pk = nil

local function pk_search()
	local mine = pk
	mine.gen = (mine.gen or 0) + 1
	local gen, seen = mine.gen, {}
	mine.items, mine.err = { { auto = true, title = "Automatic", source = "Saber finds one" }, { none = true, title = "No cover", source = "Name and platform" } }, nil
	Gui_Select("cov_grid", 1)
	if not Online() then return end
	mine.busy = true
	Covers.search(mine.g, mine.text, function(it)
		if gen ~= mine.gen or seen[it.url] then return end
		seen[it.url] = true
		mine.items[#mine.items + 1] = it
	end, function(err)
		if gen == mine.gen then mine.busy, mine.err = false, err end
	end)
end

local function open_picker(g)
	pk = { g = g, text = Covers.query(g) }
	pk_search()
	Gui_Open("covers")
	Gui_Focus("cov_grid")
end

local function draw_picker(w, h)
	if not pk then return end
	local open, c = Gui_Popup("covers", Gui_Center(Gui_Screen(), math.min(w - u(80), u(1360)), math.min(h - u(80), u(900))), { title = "Cover for " .. pk.g.title })
	if not open then pk = nil return end
	local bar, note
	bar, c = Gui_Cut(c, "top", u(52), u(12))
	note, c = Gui_Cut(c, "top", u(22), u(14))
	local typed, _, submitted = Gui_TextInput("cov_q", bar, pk.text, "Search by another name")
	pk.text = typed
	if submitted then
		pk_search()
		Gui_Focus("cov_grid")
	end
	local n = #pk.items - 2
	local text = not Online() and "Turn on Online Mode in Saber's Settings to look for covers"
		or pk.busy and "Looking..." .. (n > 0 and "  ·  " .. n .. " found so far" or "")
		or n == 0 and "Nothing found. Try a shorter or different name." or n .. " found  ·  pictures aren't saved, only which one you chose"
	Gui_Label(note, text, { size = u(16), color = (pk.err and n == 0) and GOLD or MUTED })

	local pick_now = Covers.picks[pk.g.id]
	local gap = u(20)
	local cols = math.max(3, math.floor((c.w + gap) / (u(190) + gap)))
	local cw = (c.w - gap * (cols - 1)) / cols
	local picked, sel = Gui_Grid("cov_grid", c, #pk.items, { cols = cols, cell_h = cw * 1.25 + u(50), gap = gap }, function(i, r, st)
		local it = pk.items[i]
		local hot = st.selected and st.focused
		local t = ease("pk" .. i, hot or st.hovered)
		local art = grow({ x = r.x, y = r.y, w = r.w, h = r.w * 1.25 }, t * u(4))
		fill(art, CARD, u(12))
		if it.auto or it.none then
			Draw_Text(it.auto and "Auto" or "None", art.x + art.w / 2, art.y + art.h / 2 - u(14), u(28), Gui_Alpha(TEXT, 170), "center")
		elseif not Draw_Image(it.url, art.x + u(8), art.y + u(8), art.w - u(16), art.h - u(16), { fit = "contain", radius = u(6) }) then
			Draw_Text(Image_State(it.url) == "failed" and "No picture" or "Loading...", art.x + art.w / 2, art.y + art.h / 2 - u(8), u(16), MUTED, "center")
		end
		local on = (it.auto and not pick_now) or (it.none and pick_now == "none") or (it.url and it.url == pick_now)
		if on then check_mark(art.x + art.w - u(20), art.y + u(20), u(13)) end
		if hot then ring(art, ACCENT, u(3), u(12)) end
		Draw_Text_Fit(it.title, r.x, r.y + r.w * 1.25 + u(10), r.w, u(16), hot and "white" or TEXT)
		Draw_Text_Fit(it.source, r.x, r.y + r.w * 1.25 + u(32), r.w, u(14), MUTED)
	end)
	-- a picture that isn't there leaves the list, unless that would move the one that's selected
	for i = #pk.items, (sel or 1) + 1, -1 do
		local it = pk.items[i]
		if it.url and Image_State(it.url) == "failed" then table.remove(pk.items, i) end
	end
	Gui_Popup_End()
	local it = picked and pk.items[picked]
	if it and not (it.url and Image_State(it.url) == "failed") then
		if not Covers.pick(pk.g, it.none and "none" or it.url) then say("Couldn't save the choice; it lasts until the channel closes", GOLD) end
		say(it.auto and "Cover back to automatic" or it.none and "Cover hidden" or "Cover changed", GOOD)
		pk = nil
		Gui_Close("covers")
	end
end

-- ---------------------------------------------------------------------------
-- a game's page

-- a long path without its middle: "C:\\Users\\...\\PC\\Celeste"
local function short_path(p, w, size)
	if Text_Width(p, size) <= w then return p end
	local head, tail = p:match("^(%a:\\)(.*)$")
	if not head then return p end
	while true do
		local rest = tail:match("^[^\\]*\\(.+)$")
		if not rest then return p end
		tail = rest
		if Text_Width(head .. "...\\" .. tail, size) <= w then return head .. "...\\" .. tail end
	end
end

local function size_text(n)
	if n >= 1 << 30 then return string.format("%.1f GB", n / (1 << 30)) end
	if n >= 1 << 20 then return string.format("%.0f MB", n / (1 << 20)) end
	return string.format("%.0f KB", math.max(1, n / 1024))
end

local function action(id, r, label, sub, o)
	return Gui_Button(id, r, nil, { disabled = o.disabled, draw = function(b, st)
		local bg = st.disabled and "#1d2430" or Gui_Mix(o.color, o.color_hi, st.t)
		if st.t > 0 then fill(grow(b, u(6) * st.t), Gui_Alpha(o.color_hi, 60 * st.t), u(20)) end
		fill(b, bg, u(16))
		if o.progress then
			local bar = { x = b.x + u(24), y = b.y + b.h - u(16), w = b.w - u(48), h = u(6) }
			fill(bar, { 255, 255, 255, 40 }, u(3))
			if o.progress > 0 then fill({ x = bar.x, y = bar.y, w = math.max(u(6), bar.w * o.progress), h = bar.h }, "white", u(3)) end
		end
		local ink = st.disabled and MUTED or o.ink or "white"
		local y = b.y + b.h / 2 - (o.progress and u(33) or u(27))
		Draw_Text_Fit(label, b.x + u(24), y, b.w - u(48), u(24), ink)
		Draw_Text_Fit(sub, b.x + u(24), y + u(32), b.w - u(48), u(16), o.ink and not st.disabled and ink or Gui_Alpha(TEXT, st.disabled and 110 or 190))
		if st.focused then ring(grow(b, u(4)), "white", u(3), u(19)) end
	end })
end

local function draw_page(w, h, job)
	if not Gui_Is_Open("game") then return end
	local g = by_id[sel_id or ""]
	if not g then return Gui_Close("game") end
	local open = Gui_Popup("game", { x = -u(40), y = -u(40), w = w + u(80), h = h + u(80) }, { color = { 10, 13, 18, 255 }, dim = false })
	if not open then return end
	draw_ambient(w, h, ambient.path)

	local area = Gui_Center(Gui_Screen(), math.min(w - u(160), u(1520)), h - u(200))
	area.y = u(80)
	local left, right = Gui_Cut(area, "left", math.min(u(540), area.w * 0.38), u(72))

	-- what can be done with it (first, so it has the focus)
	right.h = right.h - u(60) -- above Saber's own copy card
	local actions, info = Gui_Cut(right, "bottom", u(266), u(20))
	local row, warn = Gui_Cut(actions, "top", u(104), u(18))
	local two = Gui_Split(row, "h", 2, u(18))
	local mine = job and job.id == g.id
	if mine then
		local label = job.progress >= 0 and string.format("Copying... %d%%", math.floor(job.progress * 100)) or "Getting ready to copy..."
		if action("to_library", two[1], label, "To " .. (job.device ~= "" and job.device or "your library") .. "  ·  press to cancel", { color = COPY, color_hi = COPY_HI, progress = math.max(0, job.progress) }) then
			Install_Cancel()
		end
	else
		local again = installed[g.id]
		local label = armed == g.id and "Press again to copy over it" or again and "Copy to Library again" or "Copy to Saber Library"
		local sub = job and "Wait for " .. job.title .. " to finish copying" or again and "It's on the GAMES tab already" or "Recommended  ·  adds it to the GAMES tab"
		if action("to_library", two[1], label, sub, { color = COPY, color_hi = COPY_HI, disabled = job ~= nil }) then copy_to_library(g) end
	end
	if action("to_device", two[2], "Copy to a Drive or Device", "Recommended  ·  USB stick or SD card", { color = COPY, color_hi = COPY_HI, disabled = job ~= nil }) then
		local cover = cover_for_copy(g)
		local ok, err = Vault_Device(g.id, cover)
		if not ok then say(err, BAD, 8) end
	end
	local play, tip = Gui_Cut(warn, "top", u(92), u(14))
	if action("play_here", play, "Play from Here", "Not recommended  ·  runs straight from the vault folder", { color = YELLOW, color_hi = YELLOW_HI, ink = ON_YELLOW }) then
		Vault_Play(g.id)
	end
	Gui_Label(tip, "Better: copy it to a device or to your library, and play it from there.", { size = u(17), color = GOLD, valign = "top" })
	if Gui_Focused() ~= "to_library" then armed = nil end

	-- cover
	local under, art = Gui_Cut(left, "bottom", u(56), u(20))
	fill({ x = art.x + u(6), y = art.y + u(14), w = art.w, h = art.h }, { 0, 0, 0, 90 }, u(20))
	local path, state = draw_cover(art, g, u(18), true)
	local change, from = Gui_Cut(under, "right", u(180), u(12))
	if Gui_Button("change", change, "Change cover...", { size = u(17) }) then open_picker(g) end
	if installed[g.id] and path and not mine then -- the copy in the library can have this one too
		local use
		use, from = Gui_Cut(from, "right", u(170), u(12))
		if Gui_Button("use_cover", use, "Use in Library", { size = u(17) }) then
			local ok, err = Vault_Cover(g.id, path)
			if ok then say("Giving the library's copy this cover...") else say(err, BAD, 8) end
		end
	end
	local src = Covers.source(g)
	local caption = path and src ~= "" and (src == "Your choice" and "Cover you picked" or (src == "The game's own picture" or src == "Your ROM folder's picture") and src or "Cover from " .. src)
		or state == "loading" and "Looking for a cover..." or state == "offline" and "Covers need Online Mode (Settings)"
		or state == "off" and "Web covers are off" or "No cover found"
	Gui_Label(from, caption, { size = u(16), color = MUTED })

	-- what it is
	local col = Gui_Column(info, u(10))
	local head = col:next(u(40))
	local iw = Draw_Platform_Icon(g.platform == "steam" and "pc" or g.platform, head.x, head.y, head.h) or 0
	Gui_Label({ x = head.x + iw + u(14), y = head.y, w = head.w - iw, h = head.h }, g.platform_name, { size = u(20), color = MUTED })
	local size, lines = u(50), Text_Wrap(g.title, u(50), info.w)
	if #lines > 2 then size, lines = u(36), Text_Wrap(g.title, u(36), info.w) end
	for i = 1, math.min(#lines, 3) do Draw_Text(lines[i], info.x, col:next(size * 1.12).y, size, "white") end
	col:skip(u(4))
	local tags = col:next(u(32))
	local x = tags.x
	local function tag(text, bg, ink) x = x + pill(x, tags.y, text, u(16), bg, ink) + u(10) end
	if installed[g.id] then tag("In your library", "#1c5a3a", "#b9f5cf") else tag("Not in your library", { 255, 255, 255, 22 }, MUTED) end
	if g.disc ~= "" then tag(g.disc, { 255, 255, 255, 22 }, TEXT) end
	col:skip(u(12))
	local function fact(name, value)
		local r = col:next(u(26))
		if r.y + r.h > info.y + info.h then return end
		Gui_Label({ x = r.x, y = r.y, w = u(120), h = r.h }, name, { size = u(17), color = MUTED })
		Draw_Text_Fit(value, r.x + u(130), r.y + (r.h - u(17)) / 2, r.w - u(130), u(17), TEXT)
	end
	fact("Location", short_path(g.path, info.w - u(130), u(17)))
	if g.size > 0 then fact("Size", size_text(g.size)) end
	if g.added > 0 then fact("Added", os.date("%d %B %Y", g.added)) end
	if g.steam then
		col:skip(u(4))
		Gui_Label(col:next(u(48)), "A Steam game: a copy may still need Steam to run. Playing it from here goes through Steam.", { size = u(16), color = GOLD, wrap = true })
	end

	-- LB / RB: the game before / after it
	local inp, at = Gui_Input(), shown_at[g.id]
	if at and #shown > 1 and not Gui_Is_Open("covers") and (inp.lb or inp.rb) then
		at = (at - 1 + (inp.lb and -1 or 1)) % #shown + 1
		sel_id = shown[at].id
		Gui_Select("games", at)
		armed = nil
		Play_Sfx("click")
	end
	Gui_Popup_End()
	return path
end

-- ---------------------------------------------------------------------------
-- the main screen

local function draw_header(r)
	local logo, rest = Gui_Cut(r, "left", r.h, u(18))
	Draw_Shader("thumbnail.glsl", logo.x, logo.y, logo.w, logo.h, { radius = u(16) })
	local title
	title, rest = Gui_Cut(rest, "left", u(290), u(20))
	Draw_Text("Game Vault", title.x, title.y + u(2), u(34), "white")
	local n = #games == 1 and "1 game" or #games .. " games"
	Draw_Text_Fit(n .. "  ·  " .. (#paths == 1 and "1 folder" or #paths .. " folders"), title.x, title.y + u(42), title.w, u(16), MUTED)

	local b
	b, rest = Gui_Cut(rest, "right", u(190), u(12))
	b.y, b.h = b.y + u(4), b.h - u(8)
	if Gui_Button("folders", b, "Vault folders", { size = u(18) }) then Gui_Open("paths") end
	b, rest = Gui_Cut(rest, "right", u(110), u(12))
	b.y, b.h = b.y + u(4), b.h - u(8)
	if Gui_Button("view", b, "View", { size = u(18) }) then open_view() end
	b, rest = Gui_Cut(rest, "right", u(230), u(12))
	b.y, b.h = b.y + u(4), b.h - u(8)
	if Gui_Button("sort", b, "Sort: " .. SORTS[sort_index()].name, { size = u(18) }) then
		Gui_Open("sort_menu")
		Gui_Select("sort_menu/list", sort_index())
	end
	rest.y, rest.h = rest.y + u(4), rest.h - u(8)
	local q, changed = Gui_TextInput("search", rest, query, "Search the vault")
	if changed then
		query = q
		apply_filters()
	end
end

local function draw_side(r)
	Gui_Panel(r, { shadow = false, color = { 22, 27, 37, 190 } })
	local c = Gui_Scroll("side_scroll", Gui_Inset(r, u(12), u(12)))
	Gui_Group("side")
	local col = Gui_Column(c, u(3))
	for i, s in ipairs(side) do
		if s.head then
			if i > 1 then col:skip(u(16)) end
			local hr = col:next(u(28))
			Draw_Text(s.head, hr.x + u(10), hr.y + u(6), u(14), Gui_Alpha(MUTED, 170))
		else
			local on = F[s.group] == s.value
			local rr = col:next(u(42))
			if Gui_Button("side_" .. s.group .. s.value, rr, nil, { draw = function(b, st)
				if on and s.value ~= "all" then fill(b, Gui_Mix(COPY, COPY_HI, 0.25 + 0.6 * st.t), u(10))
				elseif on then fill(b, Gui_Mix({ 255, 255, 255, 20 }, { 255, 255, 255, 44 }, st.t), u(10))
				elseif st.t > 0 then fill(b, Gui_Alpha("#3a465c", 170 * st.t), u(10)) end
				local x = b.x + u(12)
				if s.icon then
					platform_icon(s.icon, x + u(17), b.y + u(9), b.h - u(18))
					x = x + u(44)
				end
				local n = tostring(s.count)
				local nw = Text_Width(n, u(15))
				local ink = on and "white" or s.count == 0 and Gui_Alpha(MUTED, 120) or TEXT
				Draw_Text_Fit(s.label, x, b.y + b.h / 2 - u(9), b.x + b.w - x - nw - u(24), u(18), ink)
				Draw_Text(n, b.x + b.w - u(12), b.y + b.h / 2 - u(8), u(15), on and "white" or MUTED, "right")
				if st.focused then ring(b, ACCENT, u(3), u(10)) end
			end }) then
				set_filter(s.group, s.value)
			end
		end
	end
	Gui_Group_End()
	Gui_Scroll_End()
end

-- how many games are shown, and what they were narrowed down by (press to undo)
local function draw_chips(r)
	local text = #shown == 1 and "1 game" or #shown .. " games"
	Draw_Text(text, r.x, r.y + r.h / 2 - u(11), u(22), "white")
	local x, on = r.x + Text_Width(text, u(22)) + u(22), 0
	local function chip(id, label, undo)
		on = on + 1
		local w = Text_Width(label, u(16)) + u(50)
		if x + w > r.x + r.w then return end
		if Gui_Button("chip_" .. id, { x = x, y = r.y, w = w, h = r.h }, nil, { draw = function(b, st)
			fill(b, Gui_Mix("#24334a", COPY_HI, st.t), b.h / 2)
			Draw_Text(label, b.x + u(16), b.y + b.h / 2 - u(8), u(16), TEXT)
			local cx, cy, d = b.x + b.w - u(19), b.y + b.h / 2, u(5)
			Draw_Line(cx - d, cy - d, cx + d, cy + d, MUTED, u(2))
			Draw_Line(cx - d, cy + d, cx + d, cy - d, MUTED, u(2))
			if st.focused then ring(b, ACCENT, u(3), b.h / 2) end
		end }) then
			undo()
			save_view()
			apply_filters()
			focus_grid = true
		end
		x = x + w + u(10)
	end
	if F.status ~= "all" then chip("status", F.status == "library" and "In library" or "Not in library", function() F.status = "all" end) end
	if F.platform ~= "all" then
		local name = F.platform
		for _, p in ipairs(platforms) do if p.id == F.platform then name = p.name end end
		chip("platform", name, function() F.platform = "all" end)
	end
	if F.folder ~= "all" then chip("folder", folder_name(F.folder), function() F.folder = "all" end) end
	if query ~= "" then chip("query", '"' .. query .. '"', function() query = "" end) end
	if on > 1 then chip("all", "Clear all", clear_filters) end
end

local TILE_W = { small = 160, medium = 205, large = 270 }

local function draw_grid(r, job)
	local names = prefs.names ~= "off"
	local gap = u(22)
	local cols = math.max(2, math.floor((r.w + gap) / (u(TILE_W[prefs.size] or 205) + gap)))
	local cw = (r.w - gap * (cols - 1)) / cols
	local art_h = math.floor(cw * 1.38)
	local sel_path = nil
	if focus_grid then
		focus_grid = false
		Gui_Focus("games")
	end
	local picked, sel = Gui_Grid("games", r, #shown, { cols = cols, cell_h = art_h + (names and u(56) or 0), gap = gap, sel = shown_at[sel_id or ""] or 1 }, function(i, cell, st)
		local g = shown[i]
		local hot = st.selected and st.focused
		local t = ease("tile" .. g.id, hot or st.hovered)
		local art = grow({ x = cell.x, y = cell.y, w = cell.w, h = art_h }, t * u(5))
		local rad = u(13)
		if t > 0 then fill(grow(art, u(7) * t), Gui_Alpha(ACCENT, 46 * t), rad + u(6)) end
		fill({ x = art.x, y = art.y + u(5), w = art.w, h = art.h }, { 0, 0, 0, 80 }, rad)
		local path = draw_cover(art, g, rad, false)
		if st.selected then sel_path = path end
		if g.disc ~= "" then pill(art.x + u(9), art.y + u(9), g.disc, u(13), { 0, 0, 0, 190 }, "white") end
		if installed[g.id] then check_mark(art.x + art.w - u(20), art.y + u(20), u(12)) end
		if job and job.id == g.id then
			fill(art, { 0, 0, 0, 120 }, rad)
			local bar = { x = art.x + u(14), y = art.y + art.h / 2, w = art.w - u(28), h = u(8) }
			Draw_Text("Copying", art.x + art.w / 2, bar.y - u(28), u(18), "white", "center")
			fill(bar, { 255, 255, 255, 60 }, u(4))
			if job.progress > 0 then fill({ x = bar.x, y = bar.y, w = math.max(u(8), bar.w * job.progress), h = bar.h }, ACCENT, u(4)) end
		end
		if hot then ring(art, ACCENT, u(3), rad) end
		if names then
			local y = cell.y + art_h + u(12)
			Draw_Text_Fit(g.title, cell.x, y, cell.w, u(17), hot and "white" or TEXT)
			Draw_Text_Fit(g.platform_name, cell.x, y + u(22), cell.w, u(14), MUTED)
		end
	end)
	if shown[sel] then sel_id = shown[sel].id end
	if picked then Gui_Open("game") end
	return sel_path
end

-- the letters down the right side of a long list: moving over them moves the covers
local rail_sel = 0
local function draw_letters(r)
	local at, cur = shown_at[sel_id or ""] or 1, 1
	for i, l in ipairs(letters) do if l[2] <= at then cur = i end end
	local rh = math.min(u(32), r.h / #letters)
	local box = { x = r.x, y = r.y + (r.h - rh * #letters) / 2, w = r.w, h = rh * #letters }
	local picked, sel, st = Gui_List("letters", box, #letters, rh, function(i, lr, s)
		local on = i == cur
		if s.selected and s.focused then fill(lr, COPY_HI, u(7)) end
		Draw_Text(letters[i][1], lr.x + lr.w / 2, lr.y + lr.h / 2 - u(7), u(15), (on or s.hovered) and "white" or Gui_Alpha(MUTED, 150), "center")
	end, { gap = 0, sel = cur, scrollbar = false })
	if (st.focused and sel ~= cur and sel ~= rail_sel) or picked then
		local i = letters[picked or sel][2]
		sel_id = shown[i].id
		Gui_Select("games", i)
	end
	rail_sel = sel
	if picked then focus_grid = true end
end

local function draw_empty(r, state)
	Gui_Panel(r, { shadow = false, color = { 22, 27, 37, 190 } })
	local c = Gui_Center(r, math.min(r.w - u(60), u(680)), u(460))
	local col = Gui_Column(c, u(14))
	local pic = Gui_Center(col:next(u(200)), u(330), u(200))
	local function headline(text, sub)
		Gui_Label(col:next(u(44)), text, { size = u(34), color = "white", align = "center" })
		Gui_Label(col:next(u(56)), sub, { size = u(18), color = MUTED, wrap = true, align = "center" })
		return Gui_Center(col:next(u(64)), u(320), u(64))
	end
	if #paths == 0 then
		Draw_Shader("thumbnail.glsl", pic.x, pic.y, pic.w, pic.h, { radius = u(20) })
		if focus_add then
			focus_add = false
			Gui_Focus("empty_add")
		end
		local b = headline("The vault is empty", "Add the folders where your games and ROMs are, like D:\\Games or your Steam library.")
		if Gui_Button("empty_add", b, "Add folder...", { color = COPY, color_hi = COPY_HI }) then open_browser() end
	elseif state.scanning and #games == 0 then
		Draw_Shader("thumbnail.glsl", pic.x, pic.y, pic.w, pic.h, { radius = u(20) })
		headline("Opening the vault...", state.found .. " found so far")
	elseif #games == 0 then
		Draw_Shader("thumbnail.glsl", pic.x, pic.y, pic.w, pic.h, { radius = u(20) })
		local b = headline("No games found", "Saber found no PC games, ROMs or disc images it knows in your vault folders.")
		if Gui_Button("empty_paths", b, "Vault folders") then Gui_Open("paths") end
	else
		local b = headline("No games match", "Nothing in the vault fits these filters together.")
		if Gui_Button("empty_clear", b, "Clear filters", { color = COPY, color_hi = COPY_HI }) then clear_filters() end
	end
end

local function draw_status(r, state)
	if flash then
		flash.t = flash.t - frame_dt
		Draw_Text_Fit(flash.text, r.x, r.y, r.w, u(17), flash.color)
		if flash.t <= 0 then flash = nil end
	elseif state.scanning then
		Draw_Text_Fit("Looking through " .. state.folder .. "  ·  " .. state.found .. " found", r.x, r.y, r.w, u(17), MUTED)
	elseif prefs.covers ~= "off" and not Online() and #games > 0 then
		Draw_Text_Fit("Turn on Online Mode in Saber's Settings to show covers from the web", r.x, r.y, r.w, u(17), MUTED)
	end
end

local TYPING = { search = true, br_path = true, cov_q = true }

local function frame(dt, w, h)
	frame_dt = dt
	U = math.max(0.6, math.min(h / 1080, w / 1700))
	Gui_Style({ accent = ACCENT, text = TEXT, muted = MUTED, panel = { 34, 41, 55, 225 }, popup = { 21, 26, 35, 252 }, dim = { 4, 6, 10, 170 },
		radius = u(12), size = u(20), small = u(15), pad = u(16), outline = u(3) })
	local state = Vault_State()
	if state.version ~= version then
		version = state.version
		fetch(state)
	end
	local job = Install_Status()
	if copying and not (job and job.id == copying) then check_at = 1 end -- a copy ended
	copying = job and job.id or nil
	check_installed()
	update_covers(job)

	-- the game's page covers everything: nothing else needs drawing
	local page = Gui_Is_Open("game")
	local art = nil
	if not page then
		draw_ambient(w, h, ambient.want)
		local screen = Gui_Inset(Gui_Screen(), u(48), u(30), u(48), u(72))
		local head, body = Gui_Cut(screen, "top", u(66), u(26))
		draw_header(head)
		if #games == 0 then
			draw_empty(body, state)
		else
			local side_r, main = Gui_Cut(body, "left", u(316), u(32))
			draw_side(side_r)
			local chips, grid = Gui_Cut(main, "top", u(38), u(18))
			draw_chips(chips)
			if #shown == 0 then
				draw_empty(grid, state)
			else
				if #shown > 60 and (prefs.sort == "title" or prefs.sort == "titledown") then
					local rail
					rail, grid = Gui_Cut(grid, "right", u(30), u(22))
					draw_letters(rail)
				end
				art = draw_grid(grid, job)
			end
		end
	else
		art = draw_page(w, h, job)
	end
	ambient.want = art or ambient.want
	draw_status({ x = u(48), y = h - u(46), w = w * 0.5 }, state)

	draw_paths(state)
	draw_browser()
	draw_view()
	draw_picker(w, h)
	if Gui_Is_Open("sort_menu") then
		local items = {}
		for i, s in ipairs(SORTS) do items[i] = s.name end
		local m = Gui_Menu("sort_menu", items, { title = "Sort by", width = u(440), row_h = u(52) })
		if m then
			set_pref("sort", SORTS[m].id)
			sort_games()
			focus_grid = true
		end
	end

	if page then
		Gui_Hints({ { "A", "Select" }, { "LB / RB", "Other games" }, { "B", "Back" } })
		return
	end
	local popup = Gui_Is_Open("paths") or Gui_Is_Open("browser") or Gui_Is_Open("view") or Gui_Is_Open("covers") or Gui_Is_Open("sort_menu") or Gui_Is_Open("game")
	if popup then
		Gui_Hints({ { "A", "Select" }, { "B", "Back" } })
		return
	end
	local inp, on = Gui_Input(), Gui_Focused()
	if not TYPING[on or ""] then
		if inp.lb then cycle_platform(-1) elseif inp.rb then cycle_platform(1) end
		if inp.y then open_view() end
		if inp.x and on == "games" and by_id[sel_id or ""] then open_picker(by_id[sel_id]) end
	end
	if Gui_Back() then
		if on and on ~= "games" and #shown > 0 then -- from the filters or the header: back to the covers
			Gui_Focus("games")
			Play_Sfx("back")
		elseif #shown == 0 and #games > 0 then
			clear_filters()
			Play_Sfx("back")
		else
			Channel_Close()
		end
	end
	local hints = { { "A", on == "games" and "Open" or "Select" } }
	if on == "games" then hints[2] = { "X", "Change cover" } end
	hints[#hints + 1] = { "Y", "View" }
	if #platforms > 1 then hints[#hints + 1] = { "LB / RB", "Platform" } end
	hints[#hints + 1] = { "B", "Back" }
	Gui_Hints(hints)
end

return {
	on_start = function()
		if not Vault_Cover then return end
		paths = read_lines(PATHS)
		load_view()
		Covers.load()
		version = Vault_State().version
		scan()
	end,

	frame = function(dt, w, h)
		if Vault_Cover then return frame(dt, w, h) end
		Draw_Gradient(0, 0, w, h, "#1b212c", "#0c0f15")
		Draw_Text("Game Vault needs a newer version of Saber.", w / 2, h / 2 - 20, 26, "white", "center")
		if Gui_Back() then Channel_Close() end
		Gui_Hints({ { "B", "Close" } })
	end,
}
