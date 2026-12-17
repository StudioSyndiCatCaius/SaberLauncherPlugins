-- RE:Enhance for Resident Evil 2 (1998) (SonicB00M; moddb.com/mods/reenhance-re2). No mod.ini: the fields
-- below are its catalog info, and install() is why it needs a script:
--   * the "for GOG version" package (RE-ENHANCE_RE2_v3.0_GOG.zip, 5.3 GB, its files at the zip's top:
--     Resident Evil 2.exe, Classic REbirth's ddraw.dll, Pl0\ Pl1\ common\ zmovie\ hires\...) is ModDB file
--     279073, whose download link is made per visit, so it's asked for when installing (its
--     /downloads/start/<n> page names the mirror link, as in sites/moddb.lua's resolve) instead of a url=
--   * it goes over the GOG install (any language: it brings its own game data), found by the GOG launcher
--     (RE2Launcher.exe / BH2Launcher.exe) or an earlier RE:Enhance's Resident Evil 2.exe, so the 2019
--     remake or a wrong folder gets a clear message
--   * its readme warns it turns GOG's version into the Sourcenext one (no more GOG cloud saves), which the
--     player is told before anything changes
--   * its files are laid over the game folder with backups (Remove puts the originals back), and the
--     library entry is pointed at Resident Evil 2.exe, as its readme says to start it
--   * the game's real folder comes from the library entry's saber.ini exe= (a Steam / GOG install outside
--     APP/games), which a clone doesn't copy, so a clone of such a game is refused

local START = "https://www.moddb.com/downloads/start/279073"
local ZIP = "RE-ENHANCE_RE2_v3.0_GOG.zip"
local EXE = "Resident Evil 2.exe"
local LAUNCHERS = { "RE2Launcher.exe", "BH2Launcher.exe", EXE }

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

local function has_launcher(m, d)
	for _, n in ipairs(LAUNCHERS) do if m.exists(d .. "\\" .. n) then return true end end
	return false
end

-- RE2's GOG folder: the one with its launcher, also from one of its language folders (<game>\japanese).
local function re2_dir(m, dirs)
	for _, d in ipairs(dirs) do
		if has_launcher(m, d) then return d end
		local parent = d:match("^(.*)\\[^\\]+$")
		if parent and has_launcher(m, parent) then return parent end
	end
end

local function inside(path, dir)
	path, dir = path:lower(), dir:lower()
	return path == dir or path:sub(1, #dir + 1) == dir .. "\\"
end

-- A ModDB download (its /downloads/start/<n> page) -> the file, through the mirror link ModDB makes for
-- this visit.
local function moddb_fetch(m, start_url, to)
	m.progress(-1, "Asking ModDB for the download...")
	local start_page = m.get(start_url)
	local mirror = start_page:match('href="(/downloads/mirror/[^"]+)"')
		or start_page:match('href="https://www%.moddb%.com(/downloads/mirror/[^"]+)"')
	if not mirror then error("ModDB didn't offer a download mirror for RE:Enhance (try its web page).", 0) end
	m.progress(0, "Downloading " .. ZIP .. " (5.3 GB)...")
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
	version = "3.0",
	description = {
		"Resident Evil 2's pre-rendered backgrounds rebuilt in high resolution: upscaled with AI tools, then " ..
			"thousands of edits by hand, true to the originals, with updated character, enemy and door textures " ..
			"and better portraits. Built on Classic REbirth, the TeamX HD mod and the Seamless HD Project. No " ..
			"levels, items or music are changed.",
		"For the GOG release (any language), unmodified. It turns it into the Sourcenext version, so GOG's " ..
			"cloud saves stop working. Downloads the 5.3 GB package from ModDB; keep about 16 GB free while it " ..
			"installs.",
	},
	homepage = "https://www.moddb.com/mods/reenhance-re2",
	size = 5685234287, -- RE-ENHANCE_RE2_v3.0_GOG.zip

	install = function(m)
		local dirs, root, ini, exe = game_dirs(m)
		local dir = re2_dir(m, dirs)
		if not dir then
			error("RE:Enhance goes into Resident Evil 2 (1998)'s GOG folder (the one with RE2Launcher.exe or " ..
				"BH2Launcher.exe), and " .. m.game.title .. " doesn't point at one. The 2019 remake isn't the same game.", 0)
		end
		if m.is_copy and not inside(dir, root) then
			error("This game's files are in " .. dir .. " (its Steam / GOG folder), which a clone doesn't copy. " ..
				"Use Install directly instead: Remove puts the original files back.", 0)
		end
		if not m.is_copy and m.ask("RE:Enhance turns GOG's Resident Evil 2 into the Sourcenext version: GOG's cloud " ..
				"saves stop working for it (your save files stay). Remove puts the GOG version back.",
				{ "Install", "Cancel" }) ~= 1 then
			error("cancelled", 0)
		end

		local stage = m.files:match("^(.*)[/\\][^/\\]+$")
		local zip = moddb_fetch(m, START, stage .. "/re2dl/" .. ZIP)
		m.progress(-1, "Unpacking (a few minutes)...")
		m.unpack(zip, m.files .. "/pkg")
		m.remove(zip)
		local src = package_root(m.files .. "/pkg")
		if not m.exists(src .. "/" .. EXE) then
			error("RE:Enhance's package isn't laid out as expected (no " .. EXE .. " at its top).", 0)
		end

		-- over the game folder, every replaced file backed up and every added one remembered
		local files = m.walk(src)
		for i, rel in ipairs(files) do
			if i % 25 == 1 then m.progress(i / #files, "Copying RE:Enhance into the game (" .. i .. " of " .. #files .. ")...") end
			local dest = dir .. "\\" .. win(rel)
			m.backup(dest)
			m.copy(src .. "/" .. rel, dest)
		end

		-- the library starts Resident Evil 2.exe (Classic REbirth), not GOG's launcher
		local want = dir .. "\\" .. EXE
		if m.exists(ini) and (not exe or exe:lower() ~= want:lower()) then
			m.backup(ini)
			m.ini_set(ini, "exe", inside(want, root) and want:sub(#root + 2) or want)
		end
	end,
}
