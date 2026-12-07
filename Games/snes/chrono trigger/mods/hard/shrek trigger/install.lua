-- Shrek Trigger: mikola's parody hack of Chrono Trigger (USA). No mod.ini: the fields below are
-- the mod's catalog info, and install() is why it needs a script:
--   * the patch is a GitHub release asset (romhacking.net doesn't let scripts download), so the latest
--     release's .bps is looked up when installing, with 1.0.0 pinned as the fallback
--   * the ROM is checked first, so a wrong dump gets a clear message instead of a BPS error
--   * a copy gets the hack's title screen as its card art, so it stands apart from the original in GAMES

local REPO = "mikolalysenko/shrek-trigger"
local PINNED = "https://github.com/mikolalysenko/shrek-trigger/releases/download/v1.0.0/shrek-trigger-1.0.0.bps"
local ROM_CRC = "2d206bf7" -- Chrono Trigger (USA), no copier header
local TITLE_ART = "https://raw.githubusercontent.com/mikolalysenko/shrek-trigger/main/docs/media/title.png"

return {
	name = "Shrek Trigger",
	author = "mikola",
	version = "1.0.0",
	description = {
		"Chrono Trigger, but it's all ogre now. Shrek, Fiona, Donkey, Puss in Boots and friends replace the cast " ..
			"with new battle sprites, field sprites and portraits. More than 5,000 lines of dialogue are rewritten " ..
			"and all 116 techs renamed.",
		"Maps, music and battle balance are Chrono Trigger's own, so it plays the same. Needs Chrono Trigger (USA).",
	},
	homepage = "https://www.romhacking.net/hacks/10333/",
	image = TITLE_ART,
	size = 2201474, -- the 1.0.0 .bps
	crc = ROM_CRC,

	install = function(m)
		local g = m.game
		if not g.rom or not m.exists(g.rom) then error(g.title .. " isn't a ROM file ModHack can patch.") end

		m.progress(-1, "Checking your ROM...")
		local crc = m.rom_crc(g.rom)
		if crc ~= ROM_CRC then
			error("Shrek Trigger needs Chrono Trigger (USA): an unzipped .sfc / .smc with CRC32 2D206BF7 " ..
				"(not counting a copier header). Yours is " .. tostring(crc):upper() .. ", a different dump or version.")
		end

		m.progress(-1, "Looking for the latest release...")
		local url, name = PINNED, "shrek-trigger-1.0.0.bps"
		local rel, err = m.github_release(REPO, "%.bps$")
		if rel then
			url, name = rel.url, rel.name
		else
			m.log("using 1.0.0: " .. tostring(err))
		end

		m.progress(-1, "Downloading " .. name .. "...")
		local patch = m.fetch(url, m.files .. "/" .. name)

		-- BPS checks the ROM it's given and the result (an 8 MiB ExHiROM), and drops a copier header
		m.progress(-1, "Patching...")
		m.patch(g.rom, patch)

		if m.is_copy then
			m.progress(-1, "Card art...")
			local art = g.saber ~= "" and (g.saber .. "/box.png") or (g.rom:gsub("%.[%w]+$", "") .. ".png")
			local got = m.files .. "/title.png"
			-- nice to have: a failed download keeps the cover copied from the original
			local ok, why = pcall(m.fetch, TITLE_ART, got)
			if ok then
				local base = art:gsub("%.png$", "")
				for _, ext in ipairs({ "jpg", "jpeg", "webp" }) do -- the original's cover, copied with the game
					if m.exists(base .. "." .. ext) then m.remove(base .. "." .. ext) end
				end
				m.copy(got, art)
			else
				m.log("no card art: " .. tostring(why))
			end
		end
	end,
}
