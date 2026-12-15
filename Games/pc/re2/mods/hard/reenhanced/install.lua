-- RE:Enhance for Resident Evil 2 (1998) (SonicB00M; moddb.com/mods/reenhance-re2). No mod.ini: the fields
-- below are its catalog info, and install() is why it needs a script:
--   * since 4.0 RE:Enhance installs with its own small installer (RE_ENHANCE_Setup), which downloads the
--     assets, Classic REbirth and the rest itself and works on the Steam, GOG and Sourcenext versions.
--     It's a ModDB file, whose download link is made per visit, so it's asked for when installing (the
--     file page names a /downloads/start/<n> page, which names the mirror link; the same steps as
--     sites/moddb.lua's resolve) instead of a fixed url=
--   * the installer is a window of its own: ModHack says which folder to give it, opens it in the game's
--     folder and waits for it to close
--   * what the installer changes isn't known ahead, so the game folder's files up to BACKUP_MAX are backed
--     up first and the files it adds are remembered afterwards (m.added): Remove puts the folder back.
--     Bigger files (movies...) it replaces can't be put back; the end message says so if any were
--   * the game's real folder comes from the library entry's saber.ini exe= (a Steam / GOG install outside
--     APP/games), which a clone doesn't copy, so a clone of such a game is refused

local PAGE = "https://www.moddb.com/mods/reenhance-re2/downloads/re-enhance-re2-installer"
local SETUP = "RE_ENHANCE_Setup.exe"
local BACKUP_MAX = 32 * 1024 * 1024
local LAUNCHERS = { "RE2Launcher.exe", "BH2Launcher.exe", "bio2.exe", "bio2 1.10.exe" }

local function win(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- The folders a library PC game's files can be in: its exe's (saber.ini exe=, absolute or in the game
-- folder), then the game folder. -> list, the game folder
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
	return out, root
end

local function has_launcher(m, d)
	for _, n in ipairs(LAUNCHERS) do if m.exists(d .. "\\" .. n) then return true end end
	return false
end

-- RE2's folder: the one with its launcher (GOG: RE2Launcher.exe / BH2Launcher.exe; Classic REbirth's
-- bio2.exe), else one with its data (Pl0\, or the GOG language folders' japanese\Pl0\).
local function re2_dir(m, dirs)
	for _, d in ipairs(dirs) do
		if has_launcher(m, d) then return d end
		local parent = d:match("^(.*)\\[^\\]+$") -- a language folder (GOG: <game>\japanese)
		if parent and has_launcher(m, parent) then return parent end
	end
	for _, d in ipairs(dirs) do
		if m.is_dir(d .. "\\Pl0") or m.is_dir(d .. "\\japanese\\Pl0") then return d end
	end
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
	m.progress(0, "Downloading RE:Enhance's installer...")
	m.fetch("https://www.moddb.com" .. mirror:gsub("&amp;", "&"), to)
	local f = io.open(to, "rb")
	local head = f and f:read(2) or ""
	if f then f:close() end
	if head ~= "MZ" then error("ModDB sent something other than RE:Enhance's installer. Try again later, or its web page.", 0) end
	return to
end

local function mb(n) return string.format("%.0f MB", n / 1048576) end

return {
	name = "RE:Enhance",
	author = "SonicB00M",
	version = "4",
	description = {
		"Resident Evil 2's pre-rendered backgrounds rebuilt in high resolution: upscaled with AI tools, then " ..
			"thousands of edits by hand, true to the originals, with widescreen support (Steam Deck too). Built " ..
			"on Classic REbirth, the TeamX HD mod and the Seamless HD Project; every part can be turned off. No " ..
			"levels, items or music are changed.",
		"Installs with RE:Enhance's own installer, which ModHack opens on your game's folder: it downloads the " ..
			"rest (about 760 MB of assets) itself. Works on the GOG, Steam and Sourcenext versions. ModHack backs " ..
			"the game's files up first, so Remove puts the game back.",
	},
	homepage = "https://www.moddb.com/mods/reenhance-re2",
	size = 2285895, -- RE_ENHANCE_Setup.4.exe; it downloads the rest itself

	install = function(m)
		local dirs, root = game_dirs(m)
		local dir = re2_dir(m, dirs)
		if not dir then
			error("RE:Enhance goes into Resident Evil 2 (1998)'s folder (the one with RE2Launcher.exe or " ..
				"BH2Launcher.exe), and " .. m.game.title .. " doesn't point at one. The 2019 remake isn't the same game.", 0)
		end
		if m.is_copy and not inside(dir, root) then
			error("This game's files are in " .. dir .. " (its Steam / GOG folder), which a clone doesn't copy. " ..
				"Use Install directly instead: Remove puts the game's files back.", 0)
		end

		local stage = m.files:match("^(.*)[/\\][^/\\]+$")
		local setup = win(moddb_fetch(m, PAGE, stage .. "/re2dl/" .. SETUP))

		if m.ask("RE:Enhance's installer opens next, in a window of its own. When it asks for your Resident Evil 2 " ..
				"folder, choose:\n\n" .. dir .. "\n\nLet it download and finish, then close it to come back here." ..
				(m.is_copy and "" or " ModHack backs up the game's files first, so Remove can put them back."),
				{ "Continue", "Cancel" }) ~= 1 then
			error("cancelled", 0)
		end

		-- the folder as it is now: its files' sizes, and backups of all but the big ones
		local before, big = {}, {}
		local files = m.walk(dir)
		for i, rel in ipairs(files) do
			local path = dir .. "\\" .. win(rel)
			local size = m.size(path) or 0
			before[path:lower()] = size
			if size <= BACKUP_MAX then
				if i % 25 == 1 then m.progress(i / #files, "Backing up the game's files (" .. i .. " of " .. #files .. ")...") end
				m.backup(path)
			else
				big[path:lower()] = true
			end
		end

		m.progress(-1, "Waiting for RE:Enhance's installer (close it when it's done)...")
		local ran, code = pcall(m.run, setup, "", dir)
		if not ran then
			-- Windows refused (an installer that asks for administrator rights can't be started this way):
			-- keep it where the player can run it by hand
			local keep = SAVE_DIR .. "/tools/" .. SETUP
			m.copy(setup, keep)
			error("Saber couldn't start RE:Enhance's installer (" .. tostring(code):gsub("^.-:%d+: ", "") .. "). It's " ..
				"kept here, to run yourself on " .. dir .. ":\n\n" .. win(keep), 0)
		end
		m.log("RE_ENHANCE_Setup exited with " .. tostring(code))

		-- what it did: added files are remembered (Remove deletes them); big replaced ones can't be put back
		m.progress(-1, "Looking at what the installer changed...")
		local added, changed, lost = 0, 0, {}
		for _, rel in ipairs(m.walk(dir)) do
			local path = dir .. "\\" .. win(rel)
			local was = before[path:lower()]
			if not was then
				added = added + 1
				m.added(path)
			elseif (m.size(path) or 0) ~= was then
				changed = changed + 1
				if big[path:lower()] then lost[#lost + 1] = rel end
			end
		end
		if added == 0 and changed == 0 then
			error("RE:Enhance's installer didn't change anything in " .. dir .. " (closed before it finished, or " ..
				"given another folder?). Install again to retry.", 0)
		end
		if #lost > 0 and not m.is_copy then
			local sz = 0
			for _, rel in ipairs(lost) do sz = sz + (before[(dir .. "\\" .. win(rel)):lower()] or 0) end
			m.ask("RE:Enhance is installed. It also replaced " .. #lost .. " big file(s) (" .. lost[1] ..
				(#lost > 1 and ", ..." or "") .. ", " .. mb(sz) .. ") that weren't backed up: after Remove, let " ..
				"Steam / GOG verify the game to get those back.", { "OK" })
		end
	end,
}
