-- ModHack installers: how a mod downloaded from a site (sites/*.lua) goes into the game, per platform.
--
-- A site only lists and downloads mods; what to do with the unpacked download depends on the platform,
-- and for console games it's nearly always one of a few layouts, so ModHack works it out itself:
--
--   layeredfs (Switch)  the emulator overlays the mod's romfs/ (game files), exefs/ (code patches) and
--                       cheats/ on the game. Mods ship them in many shapes; roots() finds them all.
--                       Installed as a soft mod: APP/mods/<platform>/<Game>/<Mod>/, Saber hands it to
--                       the emulator (Eden: linked into its load folder) when the game starts.
--   patch (cartridges)  the download's .ips / .bps patches the ROM: a hard mod (ModHack's default_hard).
--
-- A site's game entry may pick another method (`method = "layeredfs"`) and give layout hints
-- (`romfs_dirs`: the game's top romfs folders, so a mod that ships them without the romfs/ folder
-- around them is still found).

local I = {}

I.BY_PLATFORM = {
	switch = "layeredfs",
	nes = "patch", snes = "patch", n64 = "patch", gb = "patch", gbc = "patch", gba = "patch", nds = "patch",
	md = "patch", sms = "patch", gg = "patch", pce = "patch", a2600 = "patch",
}

-- method -> mod type (soft = kept apart from the game, hard = changes the game's files)
I.TYPE = { layeredfs = "soft", patch = "hard" }

function I.method(platform, site_game)
	return (site_game and site_game.method) or I.BY_PLATFORM[platform]
end

-- ---------------------------------------------------------------------------
-- layeredfs

local PARTS = { romfs = true, exefs = true, cheats = true }
local SKIP = { ["__macosx"] = true }
-- folders of the Atmosphere / emulator layouts that sit above a mod's own folder
local WRAPPERS = { atmosphere = true, contents = true, mods = true, load = true, sdcard = true }

local function split(path)
	local segs = {}
	for s in path:gsub("\\", "/"):gmatch("[^/]+") do segs[#segs + 1] = s end
	return segs
end

local function lowset(list)
	local t = {}
	for _, v in ipairs(list or {}) do t[tostring(v):lower()] = true end
	return t
end

-- The mod folders in a download: every folder holding romfs/ / exefs/ / cheats/ (any depth: "romfs/",
-- "Mod v1.2/romfs/", "atmosphere/contents/<title id>/romfs/"...). With none and `romfs_dirs` hints, the
-- folders holding the game's own top folders ("Audio/", "Driver/"...) count as a bare romfs.
-- paths = file paths relative to the download ("/" or "\"). -> list of
--   { dir = "A/B" ("" = the top), name, parts = { romfs = "Romfs" (its real folder name) ... },
--     bare = { "Audio", "Driver" ... } (bare romfs only), files = n }
function I.roots(paths, hints)
	local by, order, loose = {}, {}, {}
	local function root(segs, n)
		local dir = table.concat(segs, "/", 1, n)
		local r = by[dir:lower()]
		if not r then
			r = { dir = dir, parts = {}, files = 0 }
			by[dir:lower()] = r
			order[#order + 1] = r
		end
		r.files = r.files + 1
		return r
	end
	for _, p in ipairs(paths) do
		local segs = split(p)
		if #segs > 0 and not SKIP[segs[1]:lower()] then
			local found = false
			for i = 1, #segs - 1 do
				local s = segs[i]:lower()
				if PARTS[s] then
					local r = root(segs, i - 1)
					r.parts[s] = r.parts[s] or segs[i]
					found = true
					break
				end
			end
			if not found then loose[#loose + 1] = segs end
		end
	end
	local want = lowset(hints)
	if #order == 0 and next(want) then
		for _, segs in ipairs(loose) do
			for i = 1, #segs - 1 do
				if want[segs[i]:lower()] then
					local r = root(segs, i - 1)
					r.bare = r.bare or {}
					r.seen = r.seen or {}
					if not r.seen[segs[i]:lower()] then
						r.seen[segs[i]:lower()] = true
						r.bare[#r.bare + 1] = segs[i]
					end
					r.parts.romfs = ""
					break
				end
			end
		end
	end
	for _, r in ipairs(order) do
		local segs = split(r.dir)
		local name = nil
		for i = #segs, 1, -1 do
			local s = segs[i]
			if not (WRAPPERS[s:lower()] or s:match("^%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x$")) then name = s break end
		end
		r.name = name
		r.seen = nil
	end
	return order
end

-- "romfs + exefs"
function I.parts_text(r)
	local out = {}
	for _, p in ipairs({ "romfs", "exefs", "cheats" }) do
		if r.parts[p] then out[#out + 1] = p end
	end
	return table.concat(out, " + ")
end

-- Roots that together make one mod: no two of them change the same kind of thing (one romfs/ folder
-- and one exefs/ folder with its code patch). Otherwise they're alternatives (one per character...).
function I.complementary(roots)
	local seen = {}
	for _, r in ipairs(roots) do
		for p in pairs(r.parts) do
			if seen[p] then return false end
			seen[p] = true
		end
	end
	return true
end

-- What a download holds, from its file list (before downloading it): { ok, text, roots }.
function I.check(method, paths, hints)
	if method == "layeredfs" then
		local roots = I.roots(paths, hints)
		if #roots == 0 then
			local text = "No romfs / exefs folder inside"
			for _, p in ipairs(paths) do
				local ext = (p:match("%.([%w]+)$") or ""):lower()
				if ext == "url" or p:lower():match("link") then text = "Only links to another site inside" break end
			end
			return { ok = false, text = text, roots = roots }
		end
		if #roots == 1 or I.complementary(roots) then
			local parts = {}
			for _, r in ipairs(roots) do parts[#parts + 1] = I.parts_text(r) end
			return { ok = true, text = table.concat(parts, " + ") .. (roots[1].bare and " (repacked)" or ""), roots = roots }
		end
		return { ok = true, text = #roots .. " versions to pick from", roots = roots }
	elseif method == "patch" then
		local n = 0
		for _, p in ipairs(paths) do
			local ext = (p:match("%.([%w]+)$") or ""):lower()
			if ext == "ips" or ext == "bps" then n = n + 1 end
		end
		if n == 0 then return { ok = false, text = "No .ips / .bps patch inside" } end
		return { ok = true, text = n == 1 and "One patch" or (n .. " patches to pick from") }
	end
	return { ok = false, text = "ModHack can't install these yet" }
end

-- Installs the unpacked download (ctx.files) into the soft mod's folder (ctx.mod_dir).
-- ctx = install.lua's context (MODS.md); name = the mod's name (for questions).
function I.install_layeredfs(ctx, name, hints)
	local roots = I.roots(ctx.walk(ctx.files), hints)
	if #roots == 0 then
		error(name .. " has no romfs / exefs folder in it, so ModHack can't tell how to install it. " ..
			"Its web page may explain how.")
	end
	local pick = roots
	if #roots > 1 and not I.complementary(roots) then
		local items = {}
		for i, r in ipairs(roots) do
			items[i] = { name = r.name or name, description = I.parts_text(r) .. "  ·  " .. r.files .. " files" ..
				(r.dir ~= "" and ("  ·  " .. r.dir) or "") }
		end
		items[#items + 1] = { name = "All of them", description = "Installs every version together (they may overwrite each other)" }
		local i = ctx.choose(name .. " comes in " .. #roots .. " versions. Which one?", items)
		if not i then error("cancelled") end
		if i <= #roots then pick = { roots[i] } end
	end
	for _, r in ipairs(pick) do
		local base = ctx.files .. (r.dir ~= "" and ("/" .. r.dir) or "")
		if r.bare then
			for _, sub in ipairs(r.bare) do ctx.copy(base .. "/" .. sub, ctx.mod_dir .. "/romfs/" .. sub) end
		else
			for part, real in pairs(r.parts) do ctx.copy(base .. "/" .. real, ctx.mod_dir .. "/" .. part) end
		end
		ctx.step()
	end
end

return I
