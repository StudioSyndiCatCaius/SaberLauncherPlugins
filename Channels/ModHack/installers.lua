-- ModHack installers: how a mod downloaded from a site (sites/*.lua) goes into the game, per platform.
--
-- A site only lists and downloads mods; what to do with the unpacked download depends on the platform,
-- and for console games it's nearly always one of a few layouts, so ModHack works it out itself:
--
--   layeredfs (Switch)  the emulator overlays the mod's romfs/ (game files), exefs/ (code patches) and
--                       cheats/ on the game. Mods ship them in many shapes; roots() finds them all.
--                       Installed as a soft mod: APP/mods/<platform>/<Game>/<Mod>/, Saber hands it to
--                       the emulator (Eden: linked into its load folder) when the game starts.
--   riivolution (Wii)   Dolphin patches the disc as it boots (Saber's mods_wii.odin hands it the "on"
--                       mods): a Riivolution pack (riivolution/*.xml + its files) is installed as it is;
--                       plain game files (.szs, .brres...) get a Riivolution XML written for them; Dolphin
--                       texture packs (tex1_*.png / .dds) go to textures/, which Saber links into Dolphin's
--                       Load/Textures. Soft mod in APP/mods/wii/<Game>/<Mod>/, the game image is never changed.
--   textures (GameCube) Dolphin texture packs (tex1_*.png / .dds) go to textures/, which Saber links into
--                       Dolphin's Load/Textures/<game id>/ (soft mod in APP/mods/gc/<Game>/<Mod>/). Mods
--                       that change the disc itself aren't supported yet and are flagged.
--   patch (cartridges)  the download's .ips / .bps patches the ROM: a hard mod (ModHack's default_hard).
--   pcfiles (PC)        the download's files go into the game's folder (a hard mod: Install to Game...).
--                       Most PC mods are laid out like the game folder ("Data/...", "bin/x64/..."), so the
--                       folder in the download whose entries match the game folder's own is copied over it;
--                       replaced files are backed up and added ones recorded, so Remove undoes it.
--
-- Platforms with no method (PS2, PSP, 3DS) can still be browsed; installing says it isn't supported yet.
--
-- A site's game entry may pick another method (`method = "layeredfs"`) and give layout hints
-- (`romfs_dirs`: the game's top romfs folders, so a mod that ships them without the romfs/ folder
-- around them is still found; `disc_dirs`: the same for a Wii disc's top folders).

local I = {}

I.BY_PLATFORM = {
	switch = "layeredfs",
	wii = "riivolution",
	gc = "textures",
	nes = "patch", snes = "patch", n64 = "patch", gb = "patch", gbc = "patch", gba = "patch", nds = "patch",
	md = "patch", sms = "patch", gg = "patch", pce = "patch", a2600 = "patch",
	pc = "pcfiles",
}

-- method -> mod type (soft = kept apart from the game, hard = changes the game's files)
I.TYPE = { layeredfs = "soft", riivolution = "soft", textures = "soft", patch = "hard", pcfiles = "hard" }

function I.method(platform, site_game)
	return (site_game and site_game.method) or I.BY_PLATFORM[platform]
end

-- The layout hints of a site game for its method (romfs_dirs / disc_dirs).
function I.hints(site_game)
	return site_game and (site_game.romfs_dirs or site_game.disc_dirs) or nil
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
	elseif method == "riivolution" then
		return I.riiv_check(paths, hints)
	elseif method == "textures" then
		return I.textures_check(paths)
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

-- ---------------------------------------------------------------------------
-- riivolution (Wii)
--
-- What a Wii mod download usually is, best first:
--   1. a Riivolution pack: riivolution/<name>.xml + the folders its XML points at, all relative to an SD
--      card root ("/mkw/Tracks/..."). The folder holding riivolution/ (or the loose .xml) becomes the mod
--      folder, which Saber gives Dolphin as that SD root.
--   2. game files in the disc's own folders (Race/Course/xxx.szs, Brawl's private/wii/app/RSBE/pf/fighter/
--      ...): the folder holding the game's top folders (site game's disc_dirs) is the disc root; copied
--      to files/ and replaced at their place on the disc.
--   3. loose game files (mr_mario.szs, Title_E.szs...): copied to files/ and replaced by file name,
--      wherever the disc has a file of that name (Riivolution's <folder> with no disc path).
-- Besides any of these, a Dolphin texture pack (tex1_<w>x<h>_<hash>_<fmt>.png / .dds) goes to textures/.

-- extensions of Wii game files (what a loose-file mod replaces)
local GAME_EXTS = {}
for e in ("szs arc carc u8 brres breff breft brfna brfnt brlyt brlan brctr bmg brstm brsar brwsd brbnk brseq " ..
	"bfstm bcstm tpl thp rel dol kmp kcl bin pac pcs lz lh cmpr bti bmd bdl rarc msbt msbf sarc cmp dat sawnd " ..
	"brasd brcha brtsa brtpa brclr brsha mdl0 tex0 chr0 clr0 pat0 srt0 brplt"):gmatch("%S+") do
	GAME_EXTS[e] = true
end
-- not game files: the pack's notes, pictures and the like
local NOT_GAME = { txt = true, md = true, pdf = true, png = true, jpg = true, jpeg = true, gif = true, webp = true,
	bmp = true, url = true, html = true, htm = true, ini = true, db = true, ds_store = true }
-- whole images / code lists ModHack can't turn into a Riivolution patch
local IMAGE_EXTS = { iso = true, wbfs = true, rvz = true, wia = true, gcz = true, ciso = true, nkit = true }
local DELTA_EXTS = { xdelta = true, vcdiff = true, ppf = true, ups = true, bps = true, ips = true }
-- what's left of a "100% save" download once its notes are skipped
local SAVE_EXTS = { bin = true, dat = true, vff = true }

-- A Dolphin custom texture: tex1_<w>x<h>_<hash>_<fmt>.png / .dds (+ _mip<n>, _arb).
local function is_texture(name)
	local n = name:lower()
	return n:match("^tex1_%d+x%d+_.+%.png$") ~= nil or n:match("^tex1_%d+x%d+_.+%.dds$") ~= nil
end

-- The texture files of a download, as { rel path from the folder they share ... }: the folders above
-- the deepest common one are dropped ("Pack v2/Load/Textures/RMC/x.png" -> "x.png").
local function texture_files(paths)
	local list, common = {}, nil
	for _, p in ipairs(paths) do
		local segs = split(p)
		if #segs > 0 and not SKIP[segs[1]:lower()] and is_texture(segs[#segs]) then
			list[#list + 1] = segs
			local dir = { table.unpack(segs, 1, #segs - 1) }
			if not common then
				common = dir
			else
				local n = 0
				while n < #common and n < #dir and common[n + 1]:lower() == dir[n + 1]:lower() do n = n + 1 end
				for i = #common, n + 1, -1 do common[i] = nil end
			end
		end
	end
	local out = {}
	for _, segs in ipairs(list) do
		out[#out + 1] = { from = table.concat(segs, "/"), to = table.concat(segs, "/", #common + 1) }
	end
	return out
end

-- A Homebrew Channel mod (apps/<x>/boot.elf|dol + Gecko codes, e.g. Project M): runs from the SD card
-- through its own launcher, which Dolphin's Riivolution can't stand in for.
local function is_homebrew(paths)
	local app, codes = false, false
	for _, p in ipairs(paths) do
		local l = p:lower():gsub("\\", "/")
		if l:match("^apps/[^/]+/boot%.[ed][lo][fl]$") or l:match("/apps/[^/]+/boot%.[ed][lo][fl]$") then app = true end
		if l:match("%.gct$") then codes = true end
	end
	return app and codes
end

local function K_base_name(p) return p:match("([^/\\]+)$") or p end

-- meta.xml = a Homebrew Channel app's description, never a patch
local function is_riiv_xml(segs)
	local n = #segs >= 1 and segs[#segs]:lower() or ""
	return n:match("%.xml$") ~= nil and n ~= "meta.xml"
end

-- Roots that aren't inside another one (a pack's "Alternate Models/<x>/" folders are its optional extras).
local function outermost(roots)
	local out = {}
	for _, r in ipairs(roots) do
		local inside = false
		for _, o in ipairs(roots) do
			if o ~= r and (o.dir == "" or r.dir:lower():sub(1, #o.dir + 1) == o.dir:lower() .. "/") then inside = true end
		end
		if not inside then out[#out + 1] = r end
	end
	return out
end

-- The SD card roots of the Riivolution XMLs in a download: the folder above riivolution/, else the
-- XML's own folder. -> list of { dir = "A/B" ("" = top), xmls = n, riiv = true when found through a
-- riivolution/ folder (surely a patch; a loose .xml may be anything) }
local function riiv_roots(paths)
	local by, order = {}, {}
	for _, p in ipairs(paths) do
		local segs = split(p)
		if #segs > 0 and not SKIP[segs[1]:lower()] and is_riiv_xml(segs) then
			local n = #segs - 1 -- the XML's folder
			local riiv = false
			for i = 1, n do
				if segs[i]:lower() == "riivolution" then n, riiv = i - 1, true break end
			end
			local dir = table.concat(segs, "/", 1, n)
			local r = by[dir:lower()]
			if not r then
				r = { dir = dir, xmls = 0 }
				by[dir:lower()] = r
				order[#order + 1] = r
			end
			r.xmls = r.xmls + 1
			r.riiv = r.riiv or riiv
		end
	end
	-- a root inside another root is the same pack (an XML kept in a sub-folder)
	return outermost(order)
end

-- The disc roots of game files laid out like the disc: the folders holding one of the game's top folders.
local function disc_roots(paths, hints)
	local want = lowset(hints)
	local by, order = {}, {}
	for _, p in ipairs(paths) do
		local segs = split(p)
		if #segs > 0 and not SKIP[segs[1]:lower()] and not is_texture(segs[#segs]) then
			for i = 1, #segs - 1 do
				-- "files/" = an extracted disc's file system (Dolphin's Extract Entire Disc, wit: DATA/files/)
				local extracted = segs[i]:lower() == "files" and i < #segs - 1
				if want[segs[i]:lower()] or extracted then
					local dir = table.concat(segs, "/", 1, extracted and i or i - 1)
					if not by[dir:lower()] then
						by[dir:lower()] = { dir = dir, files = 0 }
						order[#order + 1] = by[dir:lower()]
					end
					by[dir:lower()].files = by[dir:lower()].files + 1
					break
				end
			end
		end
	end
	return outermost(order)
end

-- Do disc roots overlap (the same disc path in two of them: alternative versions, not parts)?
local function roots_clash(paths, roots)
	if #roots < 2 then return false end
	local seen = {}
	for _, p in ipairs(paths) do
		local l = table.concat(split(p), "/"):lower()
		for _, r in ipairs(roots) do
			local d = r.dir:lower()
			if d == "" or l:sub(1, #d + 1) == d .. "/" then
				local rel = d == "" and l or l:sub(#d + 2)
				if seen[rel] and seen[rel] ~= r then return true end
				seen[rel] = r
				break
			end
		end
	end
	return false
end

-- The loose game files of a download, by folder (alternatives: "Mario version/", "Luigi version/").
-- -> groups = list of { dir, files = { rel paths } }, clash = some file name is in two groups
local function loose_groups(paths)
	local by, order, seen, clash = {}, {}, {}, false
	for _, p in ipairs(paths) do
		local segs = split(p)
		local ext = (segs[#segs] or ""):lower():match("%.([%w_]+)$") or ""
		if #segs > 0 and not SKIP[segs[1]:lower()] and GAME_EXTS[ext] then
			local top = table.concat(segs, "/", 1, #segs - 1) -- the file's folder: variants sit side by side
			local g = by[top:lower()]
			if not g then
				g = { dir = top, files = {} }
				by[top:lower()] = g
				order[#order + 1] = g
			end
			g.files[#g.files + 1] = table.concat(segs, "/")
			-- the same file name in two folders side by side ("Shoes/x.pac", "No shoes/x.pac") = versions
			local key = table.concat(segs, "/", 1, #segs - 2):lower() .. "|" .. segs[#segs]:lower()
			if seen[key] and seen[key] ~= g then clash = true end
			seen[key] = g
		end
	end
	return order, clash and #order > 1
end

function I.riiv_check(paths, hints)
	local tex = texture_files(paths)
	local with_tex = #tex > 0 and (" + " .. #tex .. " HD textures") or ""
	local roots = riiv_roots(paths)
	local sure = false
	for _, r in ipairs(roots) do sure = sure or r.riiv end
	if #roots > 0 and (sure or not is_homebrew(paths)) then
		if #roots == 1 then return { ok = true, text = "Riivolution patch" .. with_tex } end
		return { ok = true, text = #roots .. " Riivolution packs to pick from" .. with_tex }
	end
	if is_homebrew(paths) then
		return { ok = false, text = "A Homebrew Channel mod (its own launcher + Gecko codes)" }
	end
	local discs = disc_roots(paths, hints)
	if #discs > 0 then
		if roots_clash(paths, discs) then return { ok = true, text = #discs .. " versions to pick from" .. with_tex } end
		return { ok = true, text = "Game files (ModHack writes the Riivolution patch)" .. with_tex }
	end
	local groups, alts = loose_groups(paths)
	local n, saves = 0, true
	for _, g in ipairs(groups) do
		for _, f in ipairs(g.files) do
			n = n + 1
			if not SAVE_EXTS[(f:match("%.([%w_]+)$") or ""):lower()] then saves = false end
		end
	end
	if n > 0 and saves and #tex == 0 then return { ok = false, text = "Only save data inside (copy it to your Wii saves by hand)" } end
	if n > 0 then
		if alts then return { ok = true, text = #groups .. " versions to pick from" .. with_tex } end
		return { ok = true, text = n .. (n == 1 and " game file" or " game files") .. ", replaced by name" .. with_tex }
	end
	if #tex > 0 then return { ok = true, text = "Texture pack (" .. #tex .. " textures)" } end
	for _, p in ipairs(paths) do
		local ext = (p:match("%.([%w]+)$") or ""):lower()
		if IMAGE_EXTS[ext] then return { ok = false, text = "A whole game image inside (add it to your library instead)" } end
		if DELTA_EXTS[ext] then return { ok = false, text = "A patch for the whole disc image inside" } end
		if ext == "gct" then return { ok = false, text = "Only Gecko codes inside" } end
	end
	return { ok = false, text = "No Riivolution patch, game files or textures inside" }
end

local function xml_escape(s)
	return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

-- A Riivolution XML that puts files/ on the disc: at the same paths (disc = true) or by file name.
local function riiv_xml(name, game_code, disc)
	local folder = disc and '<folder external="/files" disc="/" recursive="true" create="true" />'
		or '<folder external="/files" recursive="true" />'
	return table.concat({
		'<wiidisc version="1">',
		game_code and ('\t<id game="' .. xml_escape(game_code) .. '" />') or nil,
		'\t<options>',
		'\t\t<section name="Saber">',
		'\t\t\t<option name="' .. xml_escape(name) .. '" default="1">',
		'\t\t\t\t<choice name="Enabled"><patch id="files" /></choice>',
		'\t\t\t</option>',
		'\t\t</section>',
		'\t</options>',
		'\t<patch id="files">',
		'\t\t' .. folder,
		'\t</patch>',
		'</wiidisc>',
		'',
	}, "\r\n")
end

-- Files a game loads in two copies (site game's `twins`: Lua patterns on a file's name without .szs;
-- Mario Kart Wii loads <track>_d.szs in single player and <track>.szs otherwise): a download that only
-- has one gets the other made from it, so the mod shows in every mode.
local function add_twins(ctx, dir, twins)
	if not twins or not ctx.is_dir(dir) then return end
	for _, rel in ipairs(ctx.walk(dir)) do
		local stem = rel:match("^(.-)%.szs$")
		local base = stem and stem:match("([^/]+)$")
		if base and not base:lower():match("_d$") then
			for _, pat in ipairs(twins) do
				if base:lower():match(pat) then
					local twin = dir .. "/" .. stem .. "_d.szs"
					if not ctx.exists(twin) then ctx.copy(dir .. "/" .. rel, twin) end
					break
				end
			end
		end
	end
end

-- Installs the unpacked download (ctx.files) into the soft mod's folder (ctx.mod_dir).
-- site_game = the site's game entry (ids, disc_dirs, twins).
function I.install_riivolution(ctx, name, site_game)
	-- only XMLs that are Riivolution patches count (a pack may carry other XML files)
	local paths = {}
	for _, p in ipairs(ctx.walk(ctx.files)) do
		if not p:lower():match("%.xml$") or (ctx.read(ctx.files .. "/" .. p) or ""):find("<wiidisc", 1, true) then
			paths[#paths + 1] = p
		end
	end
	local code = site_game and site_game.ids and site_game.ids[1] and tostring(site_game.ids[1]):sub(1, 3):upper() or nil

	-- Dolphin texture pack (alone or beside the rest): textures/, linked into Dolphin by Saber
	local tex = texture_files(paths)
	for i, t in ipairs(tex) do
		ctx.copy(ctx.files .. "/" .. t.from, ctx.mod_dir .. "/textures/" .. t.to)
		if i % 50 == 0 then ctx.step() end
	end
	if #tex > 0 then
		local rest = {}
		for _, p in ipairs(paths) do if not is_texture(K_base_name(p)) then rest[#rest + 1] = p end end
		paths = rest
	end

	-- 1. Riivolution packs
	local roots = riiv_roots(paths)
	if #roots > 0 then
		local pick = roots
		if #roots > 1 then
			local items = {}
			for i, r in ipairs(roots) do
				items[i] = { name = r.dir ~= "" and r.dir:match("([^/]+)$") or name,
					description = r.xmls .. " XML" .. (r.xmls == 1 and "" or "s") .. (r.dir ~= "" and ("  ·  " .. r.dir) or "") }
			end
			items[#items + 1] = { name = "All of them", description = "Installs every pack together (they may overwrite each other)" }
			local i = ctx.choose(name .. " holds " .. #roots .. " Riivolution packs. Which one?", items)
			if not i then error("cancelled") end
			if i <= #roots then pick = { roots[i] } end
		end
		for _, r in ipairs(pick) do
			-- its textures are already in textures/
			ctx.copy(ctx.files .. (r.dir ~= "" and ("/" .. r.dir) or ""), ctx.mod_dir,
				{ skip = function(rel) return #tex > 0 and is_texture(K_base_name(rel)) end })
			ctx.step()
		end
		return
	end

	-- 2. game files in the disc's layout
	local discs = disc_roots(paths, site_game and site_game.disc_dirs)
	if #discs > 0 then
		if roots_clash(paths, discs) then
			table.sort(discs, function(a, b) return a.files > b.files end)
			local items = {}
			for i, r in ipairs(discs) do
				items[i] = { name = r.dir ~= "" and r.dir or name, description = r.files .. " file" .. (r.files == 1 and "" or "s") }
			end
			local i = ctx.choose(name .. " comes in " .. #discs .. " versions. Which one?", items)
			if not i then error("cancelled") end
			discs = { discs[i] }
		end
		for _, r in ipairs(discs) do
			ctx.copy(ctx.files .. (r.dir ~= "" and ("/" .. r.dir) or ""), ctx.mod_dir .. "/files")
			ctx.step()
		end
		add_twins(ctx, ctx.mod_dir .. "/files", site_game and site_game.twins)
		ctx.write(ctx.mod_dir .. "/riivolution/saber.xml", riiv_xml(name, code, true))
		return
	end

	-- 3. loose game files, replaced by name
	local groups, alts = loose_groups(paths)
	if #groups == 0 then
		if #tex > 0 then return end -- a texture pack only
		error(name .. " has no Riivolution patch, game files or textures in it, so ModHack can't tell how to " ..
			"install it. Its web page may explain how.")
	end
	local pick = groups
	if alts then
		local items = {}
		for i, g in ipairs(groups) do
			items[i] = { name = g.dir ~= "" and g.dir or name, description = #g.files .. " file" .. (#g.files == 1 and "" or "s") }
		end
		local i = ctx.choose(name .. " comes in " .. #groups .. " versions. Which one?", items)
		if not i then error("cancelled") end
		pick = { groups[i] }
	end
	for _, g in ipairs(pick) do
		for _, rel in ipairs(g.files) do
			ctx.copy(ctx.files .. "/" .. rel, ctx.mod_dir .. "/files/" .. rel)
		end
		ctx.step()
	end
	add_twins(ctx, ctx.mod_dir .. "/files", site_game and site_game.twins)
	ctx.write(ctx.mod_dir .. "/riivolution/saber.xml", riiv_xml(name, code, false))
end

-- ---------------------------------------------------------------------------
-- textures (GameCube)
--
-- Saber links a GameCube mod's textures/ into Dolphin's Load/Textures/<game id>/ when the game starts
-- (mods.odin dolphin_texture_mods), so a download installs when it holds a Dolphin texture pack.
-- Anything else (a whole disc image, an xdelta patch for it, files to rebuild the disc with) is flagged.

function I.textures_check(paths)
	local tex = texture_files(paths)
	if #tex > 0 then return { ok = true, text = "Texture pack (" .. #tex .. " textures)" } end
	for _, p in ipairs(paths) do
		local ext = (p:match("%.([%w]+)$") or ""):lower()
		if IMAGE_EXTS[ext] then return { ok = false, text = "A whole game image inside (add it to your library instead)" } end
		if DELTA_EXTS[ext] then return { ok = false, text = "A patch for the whole disc image inside" } end
		if ext == "gct" then return { ok = false, text = "Only Gecko codes inside" } end
	end
	return { ok = false, text = "No Dolphin texture pack inside (GameCube mods that change the disc aren't supported yet)" }
end

-- Copies the download's texture pack into the soft mod's textures/ folder.
function I.install_textures(ctx, name)
	local tex = texture_files(ctx.walk(ctx.files))
	if #tex == 0 then
		error(name .. " has no Dolphin texture pack (tex1_*.png / .dds) in it, and ModHack can only install " ..
			"texture packs for GameCube games so far. Its web page may explain another way.")
	end
	for i, t in ipairs(tex) do
		ctx.copy(ctx.files .. "/" .. t.from, ctx.mod_dir .. "/textures/" .. t.to)
		if i % 50 == 0 then ctx.step() end
	end
end

-- ---------------------------------------------------------------------------
-- pcfiles (PC games)
--
-- A PC mod is copied into the game's own folder. Where it goes is found by matching: the folder of the
-- download (any depth, the top included) whose entries share the most names with the game folder's top
-- ("Data", "bin", "Engine", the .exe...) is laid over the game folder. A download that matches nothing
-- (loose .pak / .dll files, a mod for a mod manager) is only copied in when the player says so.

local PC_DOCS = { txt = true, md = true, pdf = true, url = true, html = true, htm = true, rtf = true, nfo = true }
local PC_INSTALLERS = { exe = true, msi = true }

local function lower_set(list, t)
	t = t or {}
	for _, n in ipairs(list or {}) do t[n:lower()] = true end
	return t
end

-- The download folder that mirrors the game folder: { dir = "A/B" ("" = the top), score }.
local function pc_root(paths, game_top)
	local kids = {} -- dir -> set of child names
	for _, p in ipairs(paths) do
		local segs = split(p)
		for n = 0, #segs - 1 do
			local dir = table.concat(segs, "/", 1, n)
			kids[dir] = kids[dir] or {}
			kids[dir][segs[n + 1]:lower()] = true
		end
	end
	local best = nil
	for dir, set in pairs(kids) do
		local first = dir:match("^([^/]+)")
		if not (first and SKIP[first:lower()]) then
			local score = 0
			for name in pairs(set) do
				-- a readme in both proves nothing
				if game_top[name] and not PC_DOCS[(name:match("%.([%w]+)$") or "")] then score = score + 1 end
			end
			local depth = select(2, dir:gsub("/", "")) + (dir == "" and 0 or 1)
			if score > 0 and (not best or score > best.score or (score == best.score and depth < best.depth)) then
				best = { dir = dir, score = score, depth = depth }
			end
		end
	end
	return best
end

-- Installs a PC mod into ctx.game.root (the game's folder; a library game).
function I.install_pcfiles(ctx, name)
	local game = ctx.game
	local root = game and game.root
	if not root or root == "" or not ctx.is_dir(root) then
		error(name .. " goes into a PC game's folder, and " .. tostring(game and game.title or "this game") .. " has none.")
	end
	local paths = ctx.walk(ctx.files)
	if #paths == 0 then error("the download is empty") end
	local top = lower_set(List_Dir(root))
	lower_set(List_Dirs(root), top)
	top["_saber"] = nil -- Saber's own folder in the game is no landmark
	local r = pc_root(paths, top)
	local base = r and r.dir or ""
	if not r then
		local installers, docs = {}, 0
		for _, p in ipairs(paths) do
			local ext = (p:match("%.([%w]+)$") or ""):lower()
			if PC_INSTALLERS[ext] then installers[#installers + 1] = p end
			if PC_DOCS[ext] then docs = docs + 1 end
		end
		local list = {}
		for i = 1, math.min(4, #paths) do list[#list + 1] = paths[i] end
		local what = #installers > 0 and #installers + docs == #paths
			and (name .. " comes as an installer (" .. installers[1] .. "). Copy it into " .. game.title ..
				"'s folder anyway, to run it from there yourself?")
			or (name .. "'s files don't match anything in " .. game.title .. "'s folder (" .. table.concat(list, ", ") ..
				(#paths > 4 and ", ..." or "") .. "), so ModHack can't tell where they go. Its page may say. " ..
				"Copy them into the top of the game's folder anyway?")
		if ctx.ask(what, { "Copy into the game folder", "Cancel" }) ~= 1 then error("cancelled") end
	end
	local prefix = base == "" and "" or (base .. "/")
	local files = {}
	for _, p in ipairs(paths) do
		local rel = p:gsub("\\", "/")
		if rel:sub(1, #prefix) == prefix then
			rel = rel:sub(#prefix + 1)
			local ext = (rel:match("%.([%w]+)$") or ""):lower()
			-- the mod's readme / licence next to the game files stays out of the game folder
			local loose_doc = not rel:find("/") and PC_DOCS[ext] and not top[rel:lower()]
			local first = rel:match("^([^/]+)/")
			if not loose_doc and not (first and SKIP[first:lower()]) then files[#files + 1] = { from = p, to = rel } end
		end
	end
	if #files == 0 then error("nothing to copy from the download") end
	for i, f in ipairs(files) do
		local dest = root .. "/" .. f.to
		if ctx.exists(dest) then ctx.backup(dest) else ctx.track_new(dest) end
		ctx.copy(ctx.files .. "/" .. f.from, dest)
		ctx.progress(i / #files, "Copying into " .. game.title .. "...")
	end
end

return I
