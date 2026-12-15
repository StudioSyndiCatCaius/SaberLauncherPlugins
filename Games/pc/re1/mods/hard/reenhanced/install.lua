-- RE:Enhance for Resident Evil (1996) (SonicB00M; moddb.com/mods/reenhance-re1). No mod.ini: the fields
-- below are its catalog info, and install() is why it needs a script:
--   * the "for GOG version" package is a ModDB file, whose download link is made per visit, so it's asked
--     for when installing (the file page names a /downloads/start/<n> page, which names the mirror link;
--     the same steps as sites/moddb.lua's resolve) instead of a fixed url=
--   * the package goes over the Japanese GOG install (Biohazard.exe + jpn\; on Steam the japanese\
--     folder), which is checked first so an English / remake install gets a clear message
--   * its files are laid over the game folder with backups (Remove puts the originals back), and the
--     library entry is pointed at Biohazard.exe, which the package's Classic REbirth runs
--   * the game's real folder comes from the library entry's saber.ini exe= (a Steam / GOG install outside
--     APP/games), which a clone doesn't copy, so a clone of such a game is refused

local PAGE = "https://www.moddb.com/mods/reenhance-re1/downloads/re-enhance-re1-v2-for-gog-version"
local ZIP = "RE-ENHANCE_RE1_v2.0_GOG.zip"

local function win(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- The folders a library PC game's files can be in: its exe's (saber.ini exe=, absolute or in the game
-- folder), then the game folder. -> list, the game folder, saber.ini's path, its exe
local function game_dirs(m)
	local g = m.game or {}
	local root = win(g.root or "")
	local saber = (g.saber and g.saber ~= "") and win(g.saber) or (root .. "\\_Saber")
	local exe
	for line in (m.read(saber .. "\\saber.ini") or ""):gmatch("[^\r\n]+") do
		local v = line:match("^%s*exe%s*=%s*(.-)%s*$")
		if v and v ~= "" then exe = win(v:gsub('^"(.*)"$', "%1")) end
	end
	local out = {}
	if exe then
		if not (exe:match("^%a:\\") or exe:match("^\\\\")) then exe = root .. "\\" .. exe end
		out[#out + 1] = exe:match("^(.*)\\[^\\]+$")
	end
	if root ~= "" then out[#out + 1] = root end
	return out, root, saber .. "\\saber.ini", exe
end

-- The Japanese install's folder (Biohazard.exe), looking beside a Steam language folder too
-- (4249100_Biohazard\english -> \japanese). -> dir | nil, whether an English one (ResidentEvil.exe) was seen
local function jp_dir(m, dirs)
	local english = false
	for _, d in ipairs(dirs) do
		local parent = d:match("^(.*)\\[^\\]+$")
		for _, c in ipairs({ d, d .. "\\japanese", parent and (parent .. "\\japanese") }) do
			if c and m.exists(c .. "\\Biohazard.exe") then return c end
			if c and m.exists(c .. "\\ResidentEvil.exe") then english = true end
		end
	end
	return nil, english
end

local function inside(path, dir)
	path, dir = path:lower(), dir:lower()
	return path == dir or path:sub(1, #dir + 1) == dir .. "\\"
end

-- A ModDB file page -> its download, through the mirror link ModDB makes for this visit.
local function moddb_fetch(m, page_url, to)
	m.progress(-1, "Asking ModDB for the download...")
	local page = m.get(page_url)
	local start = page:match('href="(/[%w]+/start/%d+)"')
	if not start then error("ModDB's page for RE:Enhance has no download any more: " .. page_url, 0) end
	local start_page = m.get("https://www.moddb.com" .. start)
	local mirror = start_page:match('href="(/downloads/mirror/[^"]+)"')
		or start_page:match('href="https://www%.moddb%.com(/downloads/mirror/[^"]+)"')
	if not mirror then error("ModDB didn't offer a download mirror for RE:Enhance (try its web page).", 0) end
	m.progress(0, "Downloading " .. ZIP .. " (2.1 GB)...")
	m.fetch("https://www.moddb.com" .. mirror:gsub("&amp;", "&"), to)
	local f = io.open(to, "rb")
	local head = f and f:read(4) or ""
	if f then f:close() end
	if head ~= "PK\3\4" then error("ModDB sent something other than RE:Enhance's zip. Try again later, or its web page.", 0) end
	return to
end

-- The package's top: past the single folder an archive may wrap everything in.
local function package_root(dir)
	while true do
		local files, dirs = List_Dir(dir) or {}, List_Dirs(dir) or {}
		if #files > 0 or #dirs ~= 1 then return dir end
		dir = dir .. "/" .. dirs[1]
	end
end

return {
	name = "RE:Enhance",
	author = "SonicB00M",
	version = "2.0",
	description = {
		"Resident Evil's pre-rendered backgrounds rebuilt in high resolution: upscaled with AI tools, then " ..
			"thousands of edits by hand, true to the originals. Comes with Classic REbirth, which makes the PC " ..
			"version run well on modern Windows. No levels or items are changed.",
		"Needs the GOG release installed in Japanese (GOG Galaxy: Manage installation > Configure > Language; " ..
			"on Steam, the game's japanese folder): RE:Enhance is built on that version. The Japanese release " ..
			"has English text and voices. Downloads the 2.1 GB package for it from ModDB.",
	},
	homepage = "https://www.moddb.com/mods/reenhance-re1",
	size = 2297807000, -- RE-ENHANCE_RE1_v2.0_GOG.zip, about 2.14 GB

	install = function(m)
		local dirs, root, ini, exe = game_dirs(m)
		local dir, english = jp_dir(m, dirs)
		if not dir then
			error(english
				and ("RE:Enhance needs the Japanese version of the game, and " .. m.game.title .. " is the English one. " ..
					"In GOG Galaxy: Manage installation > Configure > Language: Japanese (it still has English text " ..
					"and voices). On Steam, the japanese folder next to the english one has it.")
				or ("RE:Enhance goes into Resident Evil (1996)'s folder, the one with Biohazard.exe, and " ..
					m.game.title .. " doesn't point at one. The HD Remaster (2015) isn't the same game."), 0)
		end
		if m.is_copy and not inside(dir, root) then
			error("This game's files are in " .. dir .. " (its Steam / GOG folder), which a clone doesn't copy. " ..
				"Use Install directly instead: Remove puts the original files back.", 0)
		end

		local stage = m.files:match("^(.*)[/\\][^/\\]+$")
		local zip = moddb_fetch(m, PAGE, stage .. "/re1dl/" .. ZIP)
		m.progress(-1, "Unpacking (a few minutes)...")
		m.unpack(zip, m.files .. "/pkg")
		m.remove(zip)
		local src = package_root(m.files .. "/pkg")
		if not m.exists(src .. "/Biohazard.exe") and not m.is_dir(src .. "/hires") then
			error("RE:Enhance's package isn't laid out as expected (no Biohazard.exe or hires folder at its top).", 0)
		end

		-- over the game folder, every replaced file backed up and every added one remembered
		local files = m.walk(src)
		for i, rel in ipairs(files) do
			if i % 25 == 1 then m.progress(i / #files, "Copying RE:Enhance into the game (" .. i .. " of " .. #files .. ")...") end
			local dest = dir .. "\\" .. win(rel)
			m.backup(dest)
			m.copy(src .. "/" .. rel, dest)
		end

		-- the library starts Biohazard.exe (Classic REbirth), not a launcher or the English exe
		local want = dir .. "\\Biohazard.exe"
		if m.exists(ini) and (not exe or exe:lower() ~= want:lower()) then
			m.backup(ini)
			m.ini_set(ini, "exe", inside(want, root) and want:sub(#root + 2) or want)
		end
	end,
}
