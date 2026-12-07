-- LaunchBox Games Database (gamesdb.launchbox-app.com): the free Metadata.zip it publishes daily
-- (no account) lists every game with its platform and its pictures by type and region; pictures are
-- https://images.launchbox-app.com/<FileName>.
--
-- The Cover Browser downloads the zip, has Windows' tar pull Metadata.xml out of it, and this file
-- turns that (about 530 MB) into small per-platform index files, a slice per frame:
--   <dir>/<plat>.tsv   one game per line:  id \t name \t alt|alt \t T~Region~file;T~Region~file
-- T = F (Box - Front), R (Box - Front - Reconstructed), A (Fanart - Box - Front), 3 (Box - 3D).
-- Only Saber's platforms and only those picture types are kept, so the index is a few MB.

local LB = {}

LB.ZIP_URL = "https://gamesdb.launchbox-app.com/Metadata.zip"
LB.IMAGE_URL = "https://images.launchbox-app.com/"

-- LaunchBox platform name -> Saber platform
LB.PLATFORMS = {
	["Windows"] = "pc", ["MS-DOS"] = "pc", ["Windows 3.X"] = "pc",
	["Sony Playstation"] = "ps1", ["Sony Playstation 2"] = "ps2", ["Sony Playstation 3"] = "ps3", ["Sony PSP"] = "psp",
	["Sega Dreamcast"] = "dc", ["Nintendo Game Boy"] = "gb", ["Nintendo Game Boy Color"] = "gbc",
	["Nintendo Game Boy Advance"] = "gba", ["Nintendo Entertainment System"] = "nes",
	["Super Nintendo Entertainment System"] = "snes", ["Nintendo 64"] = "n64", ["Sega Genesis"] = "md",
	["Sega Master System"] = "sms", ["Sega Game Gear"] = "gg", ["Nintendo DS"] = "nds",
	["NEC TurboGrafx-16"] = "pce", ["Atari 2600"] = "a2600", ["Nintendo GameCube"] = "gc", ["Nintendo Wii"] = "wii",
	["Nintendo 3DS"] = "3ds", ["Nintendo Switch"] = "switch", ["Microsoft Xbox"] = "xbox",
}

LB.TYPES = {
	["Box - Front"] = "F", ["Box - Front - Reconstructed"] = "R", ["Fanart - Box - Front"] = "A", ["Box - 3D"] = "3",
}
LB.TYPE_NAMES = { F = "box front", R = "reconstructed box", A = "fan-made box", ["3"] = "3D box" }

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }
local function unescape(s)
	if not s:find("&", 1, true) then return s end
	return (s:gsub("&(#?x?)(%w+);", function(kind, v)
		if kind == "" then return ENTITIES[v] end
		local n = tonumber(v, kind == "#x" and 16 or 10)
		return n and n < 0x110000 and utf8.char(n) or nil
	end))
end

local KEEP = { Name = true, DatabaseID = true, Platform = true, AlternateName = true, FileName = true, Type = true, Region = true }

-- Builder: b = LB.builder(xml, dir); repeat done, frac, err = b:step(seconds) until done
function LB.builder(xml, dir)
	local f, err = io.open(xml, "rb")
	if not f then return nil, err end
	local size = f:seek("end")
	f:seek("set", 0)
	local b = { f = f, size = size, dir = dir, games = {}, section = nil, cur = {}, done = false, lines = f:lines() }

	function b:finish_section(name)
		local cur = self.cur
		if name == "Game" then
			local plat = cur.Platform and LB.PLATFORMS[unescape(cur.Platform)]
			if plat and cur.DatabaseID and cur.Name then
				self.games[cur.DatabaseID] = { plat = plat, name = unescape(cur.Name), alts = nil, imgs = nil }
			end
		elseif name == "GameAlternateName" then
			local g = cur.DatabaseID and self.games[cur.DatabaseID]
			if g and cur.AlternateName then
				g.alts = g.alts or {}
				g.alts[#g.alts + 1] = unescape(cur.AlternateName):gsub("[|\t]", "/")
			end
		elseif name == "GameImage" then
			local g = cur.DatabaseID and self.games[cur.DatabaseID]
			local t = cur.Type and LB.TYPES[cur.Type]
			if g and t and cur.FileName then
				g.imgs = g.imgs or {}
				g.imgs[#g.imgs + 1] = t .. "~" .. (cur.Region and unescape(cur.Region) or "") .. "~" .. cur.FileName
			end
		end
		self.cur = {}
	end

	function b:write()
		local out = {}
		for id, g in pairs(self.games) do
			if g.imgs then
				local list = out[g.plat]
				if not list then list = {} out[g.plat] = list end
				list[#list + 1] = id .. "\t" .. g.name:gsub("[\t\r\n]", " ") .. "\t" .. table.concat(g.alts or {}, "|") .. "\t" .. table.concat(g.imgs, ";")
			end
		end
		local n = 0
		for plat, list in pairs(out) do
			table.sort(list)
			local fh = io.open(self.dir .. "/" .. plat .. ".tsv", "wb")
			if not fh then return "can't write the index" end
			fh:write(table.concat(list, "\n"), "\n")
			fh:close()
			n = n + #list
		end
		local fh = io.open(self.dir .. "/built.txt", "wb")
		if fh then fh:write(tostring(os.time()), "\n", tostring(n), "\n") fh:close() end
		return nil, n
	end

	-- works for up to `budget` seconds; returns done, fraction, error
	function b:step(budget)
		if self.done then return true, 1 end
		local stop = os.clock() + (budget or 0.03)
		local lines = self.lines
		local count = 0
		while true do
			local line = lines()
			if not line then
				self.f:close()
				local werr, n = self:write()
				self.done, self.count = true, n
				self.games = nil
				return true, 1, werr
			end
			-- only lines starting with a tag matter (Overview text runs over many lines)
			local slash, tag, rest = line:match("^%s*<(/?)(%w+)>(.*)$")
			if tag then
				if slash == "/" then
					if tag == self.section then self:finish_section(tag) self.section = nil end
				elseif rest == "" or rest == "\r" then
					if tag == "Game" or tag == "GameImage" or tag == "GameAlternateName" then
						self.section, self.cur = tag, {}
					end
				elseif self.section and KEEP[tag] then
					local v = rest:match("^(.-)</" .. tag .. ">")
					if v then self.cur[tag] = v end
				end
			end
			count = count + 1
			if count % 4096 == 0 and os.clock() > stop then break end
		end
		local pos = self.f:seek("cur") or 0
		return false, math.min(pos / math.max(self.size, 1), 0.999)
	end

	function b:cancel()
		pcall(function() self.f:close() end)
		self.done = true
	end

	return b
end

-- The index of one platform: { {id, name, alts, hay, imgs = "T~Region~file;..."}, ... } (nil if not built)
local loaded = {}
function LB.load(dir, plat)
	if loaded[plat] ~= nil then return loaded[plat] or nil end
	local fh = io.open(dir .. "/" .. plat .. ".tsv", "rb")
	if not fh then
		loaded[plat] = false
		return nil
	end
	local list = {}
	for line in fh:lines() do
		local id, name, alts, imgs = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t\r]*)")
		if id then list[#list + 1] = { id = id, name = name, alts = alts, imgs = imgs } end
	end
	fh:close()
	loaded[plat] = list
	return list
end

function LB.forget() loaded = {} end

-- "F~North America~abc.jpg;A~~def.png" -> { {type = "F", region = "North America", url = ...}, ... }
-- fronts first, then reconstructed, 3D, fan-made; the preferred region first within each.
local ORDER = { F = 1, R = 2, ["3"] = 3, A = 4 }
function LB.images(imgs, region)
	local out = {}
	for t, r, file in imgs:gmatch("([^~;]+)~([^~;]*)~([^;]+)") do
		out[#out + 1] = { type = t, region = r, url = LB.IMAGE_URL .. file }
	end
	table.sort(out, function(a, b)
		if a.type ~= b.type then return (ORDER[a.type] or 9) < (ORDER[b.type] or 9) end
		local ar, br = a.region == region, b.region == region
		if ar ~= br then return ar end
		return a.region < b.region
	end)
	return out
end

return LB
