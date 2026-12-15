-- KMRP: KOTOR Modern Restoration Patch (RaymanGT; deadlystream.com/files/file/3096). No mod.ini: the
-- fields below are its catalog info, and install() is why it needs a script:
--   * KMRP is an installer program, not files to copy: github= / asset= make ModHack download its latest
--     Windows release (KMRP-Windows-<version>.exe, the same build DeadlyStream hosts), and install() runs
--     its Headless Mode (`install --game-dir`, 1.6.1+), the window's Start Patching with default settings
--   * KMRP keeps its own backups (KMRP\backups in the game folder), so Remove is its `uninstall`
--     (Restore Original), with the installer kept in ModHack's SAVE_DIR/tools/KMRP/ for that
--   * the game's real folder is found from the library entry's saber.ini exe= (a Steam / GOG install
--     outside APP/games), which a clone doesn't copy, so a clone of such a game is refused
-- Its exit codes (docs/headless-install-guide.md in its repo) are turned into messages below.

local REPO = "RayesDiyab/KMRP-KOTOR-Modern-Restoration-Patch"
local KEEP = "/tools/KMRP" -- below SAVE_DIR: the installer Remove runs

-- Exit codes of KMRP's Headless Mode.
local WHY = {
	[1] = "KMRP's installation failed.",
	[2] = "KMRP didn't accept its command line (a newer KMRP may have changed it).",
	[3] = "This swkotor.exe isn't one KMRP supports (Steam, GOG, disc 1.03 and the European build are; the " ..
		"Microsoft Store edition isn't).",
	[4] = "Something is in the way: close KOTOR (and any other mod installer), or a newer KMRP is installed, or " ..
		"KOTOR Patch Manager manages this game.",
	[5] = "Something is missing: start KOTOR once (so swkotor.ini exists), or let Steam / GOG verify the game, " ..
		"then install again.",
	[7] = "An undo didn't finish: close KOTOR and anything using its files, then try again.",
}

local function win(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- The folders a library PC game's files can be in: its exe's (saber.ini exe=, absolute or in the game
-- folder), then the game folder. -> list, the game folder
local function game_dirs(m)
	local g = m.game or {}
	local root = win(g.root or "")
	local saber = (g.saber and g.saber ~= "") and g.saber or (root .. "\\_Saber")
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

-- KOTOR's folder: the one holding swkotor.exe.
local function kotor_dir(m)
	local dirs, root = game_dirs(m)
	for _, d in ipairs(dirs) do
		if m.exists(d .. "\\swkotor.exe") then return d, root end
	end
	return nil, root
end

local function inside(path, dir)
	path, dir = path:lower(), dir:lower()
	return path == dir or path:sub(1, #dir + 1) == dir .. "\\"
end

-- The last meaningful line of KMRP's own log, for a failure message.
local function log_tail(m, dir)
	local last
	for line in (m.read(dir .. "\\KMRP\\logs\\install.log") or ""):gmatch("[^\r\n]+") do
		if line:match("%S") then last = line end
	end
	return last
end

local function failed(m, dir, what, code)
	local tail = log_tail(m, dir)
	error(what .. " " .. (WHY[code] or ("KMRP stopped with exit code " .. tostring(code) .. ".")) ..
		(tail and ("\n\n" .. tail) or "") .. "\n\nLog: " .. dir .. "\\KMRP\\logs\\install.log", 0)
end

local function q(p) return '"' .. p .. '"' end

-- The KMRP-Windows-*.exe ModHack downloaded (github= / asset=).
local function downloaded(m)
	if m.download and m.download:lower():match("%.exe$") and m.exists(m.download) then return m.download end
	for _, rel in ipairs(m.walk(m.files)) do
		if rel:match("^KMRP%-Windows%-.+%.[Ee][Xx][Ee]$") then return m.files .. "/" .. rel end
	end
end

-- The installer kept for Remove (nil when there's none).
local function kept(m)
	for _, rel in ipairs(m.walk(SAVE_DIR .. KEEP)) do
		if rel:lower():match("%.exe$") and not rel:find("/") then return SAVE_DIR .. KEEP .. "/" .. rel end
	end
end

return {
	name = "KMRP: KOTOR Modern Restoration Patch",
	author = "RaymanGT",
	version = "1.6.1",
	description = {
		"An unofficial patch that makes KOTOR fit modern screens, from 800x600 to 8K and 4:3 to 32:9: the game " ..
			"starts at your screen's resolution, which you can change in-game without restarting, with " ..
			"adjustable text, HUD and icon sizes and menus that adapt to the screen.",
		"Native controller support: the original Xbox controls, remapping, Xbox / PlayStation / Switch / Steam Deck " ..
			"button prompts, controller play in Pazaak, swoop racing and the turrets, an optional Xbox-style HUD.",
		"Room reverb on any sound device (OpenAL Soft) with a Headphones 3D option, an HD font for more languages, " ..
			"crash and UI fixes, and a High FPS fix above 60 Hz. The story, quests and balance aren't changed.",
		"Installs with KMRP's default settings (KMRP's own installer, run for you). Install your other KOTOR mods " ..
			"(K1CP, K1R, translations) first and start the game once before. Works on the Steam, GOG and disc " ..
			"versions, not the Microsoft Store one. Remove is KMRP's Restore Original.",
	},
	homepage = "https://deadlystream.com/files/file/3096-kmrp-kotor-modern-restoration-patch/",
	image = "https://raw.githubusercontent.com/RayesDiyab/KMRP-KOTOR-Modern-Restoration-Patch/master/releases/v1.6.0/press-kit/01-cover.png",
	github = REPO,
	asset = "^KMRP%-Windows%-.+%.exe$",
	size = 68095488, -- KMRP-Windows-1.6.1.exe

	install = function(m)
		local dir, root = kotor_dir(m)
		if not dir then
			error("KMRP goes into KOTOR's folder (the one with swkotor.exe), and " .. tostring(m.game and m.game.title) ..
				" doesn't point at one. Set its exe to swkotor.exe in GAMES and try again.", 0)
		end
		if m.is_copy and not inside(dir, root) then
			error("This KOTOR's files are in " .. dir .. " (its Steam / GOG folder), which a clone doesn't copy, so " ..
				"KMRP would change the original anyway. Use Install directly instead: Remove puts it back with " ..
				"KMRP's own Restore Original.", 0)
		end
		local exe = downloaded(m)
		if not exe then error("ModHack didn't get KMRP's Windows installer from GitHub.", 0) end
		exe = win(exe)

		-- an upgrade keeps the player's KMRP settings; a first install takes KMRP's recommended ones
		m.progress(-1, "Installing KMRP into " .. dir .. "...")
		local args = "install --game-dir " .. q(dir) .. " --non-interactive --quiet"
		local code = m.exists(dir .. "\\KMRP") and m.run(exe, args .. " --preset installed") or 2
		if code == 2 then code = m.run(exe, args .. " --preset recommended") end
		if code ~= 0 then failed(m, dir, "KMRP wasn't installed.", code) end

		-- keep this installer for Remove (KMRP's uninstall), replacing an older one
		m.progress(-1, "Keeping KMRP's installer for Remove...")
		local old = kept(m)
		if old and win(old):lower() ~= exe:lower() then m.remove(old) end
		m.copy(exe, SAVE_DIR .. KEEP .. "/" .. exe:match("([^\\]+)$"))
	end,

	uninstall = function(m)
		local dir = kotor_dir(m)
		if not dir or not m.exists(dir .. "\\KMRP") then return end -- the game or KMRP is gone already
		local exe = kept(m)
		local function fresh()
			m.progress(-1, "Downloading KMRP's installer to restore the game...")
			local rel, err = m.github_release(REPO, "^KMRP%-Windows%-.+%.exe$")
			if not rel then error("KMRP's installer is needed to restore KOTOR, and GitHub didn't give it: " .. tostring(err), 0) end
			return m.fetch(rel.url, SAVE_DIR .. KEEP .. "/" .. rel.name)
		end
		local was_kept = exe ~= nil
		exe = exe or fresh()
		m.progress(-1, "Restoring KOTOR's original files...")
		local args = "uninstall --game-dir " .. q(dir) .. " --quiet"
		local code = m.run(win(exe), args)
		if code == 4 and was_kept then -- maybe a newer KMRP than the kept one (updated by hand): its installer can
			code = m.run(win(fresh()), args)
		end
		if code ~= 0 then failed(m, dir, "KOTOR couldn't be restored.", code) end
		m.remove(SAVE_DIR .. KEEP)
	end,
}
