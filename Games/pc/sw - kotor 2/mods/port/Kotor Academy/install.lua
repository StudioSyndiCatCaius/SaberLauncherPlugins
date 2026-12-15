-- KOTOR Academy (ModHack port, MODS.md). ModHack has already put the release into ctx.mod_dir (its folder in
-- GAMES), keeping what was there (paths.txt, movieduels\, jedi-academy\), and its app.lua finds the games
-- when it starts.
-- What's left is Movie Duels, the Jedi Academy mod KOTOR Academy borrows its assets from (about 10 GB on
-- ModDB, which only hands it out in a browser):
--   already here (movieduels\) or installed into Jedi Academy (the library's, or Steam's): nothing to do;
--   its archives in the Downloads folder (Update 8: parts 1 and 2): unpacked into movieduels\;
--   else the player can open its downloads page, then Reinstall here once they're downloaded.

local M = {}

local MD_PAGE = "https://www.moddb.com/mods/movie-duels/downloads"

local function strip(p) return (p:gsub("/", "\\"):gsub("\\+$", "")) end

-- The usual Steam folders and the libraries their libraryfolders.vdf lists.
local function steam_libraries()
	local libs, seen = {}, {}
	local function add(p)
		if not p or p == "" then return end
		p = strip(p)
		if not seen[p:lower()] then seen[p:lower()] = true; libs[#libs + 1] = p end
	end
	add((os.getenv("ProgramFiles(x86)") or "C:\\Program Files (x86)") .. "\\Steam")
	add((os.getenv("ProgramFiles") or "C:\\Program Files") .. "\\Steam")
	for i = 1, #libs do
		local f = io.open(libs[i] .. "\\steamapps\\libraryfolders.vdf", "r")
		if f then
			for path in f:read("a"):gmatch('"path"%s+"([^"]+)"') do add((path:gsub("\\\\", "\\"))) end
			f:close()
		end
	end
	return libs
end

-- Movie Duels installed into Jedi Academy (GameData\<its folder>\MD_Assets2.pk3): the one in Saber's
-- library (ctx.sources: its exe's folder, GameData), else a Steam one.
local function duels_in_ja(ctx)
	local dirs = {}
	for _, src in ipairs(ctx.sources or {}) do
		if src.key == "pc/sw - jedi academy" then dirs[#dirs + 1] = src.dir end
	end
	for _, lib in ipairs(steam_libraries()) do dirs[#dirs + 1] = lib .. "\\steamapps\\common\\Jedi Academy\\GameData" end
	for _, gd in ipairs(dirs) do
		for _, d in ipairs(List_Dirs(gd) or {}) do
			if Exists(gd .. "\\" .. d .. "\\MD_Assets2.pk3") then return true end
		end
	end
	return false
end

-- Movie Duels archives in the Downloads folder ("Movie_Duels_-_Update_8_Part_1.2.zip"...).
local function downloaded()
	local dir = (os.getenv("USERPROFILE") or "") .. "\\Downloads"
	local out = {}
	for _, name in ipairs(List_Dir(dir) or {}) do
		local lower = name:lower()
		local ext = lower:match("%.(%w+)$")
		if lower:match("^movie[%s_%-]*duels") and (ext == "zip" or ext == "7z" or ext == "rar") then
			out[#out + 1] = dir .. "\\" .. name
		end
	end
	table.sort(out)
	return out
end

function M.install(ctx)
	local dest = ctx.mod_dir .. "/movieduels"
	if ctx.exists(dest .. "/MD_Assets2.pk3") or duels_in_ja(ctx) then return end
	local files = downloaded()
	if #files == 0 then
		local i = ctx.ask("KOTOR Academy also needs Movie Duels, a Jedi Academy mod (about 10 GB, from ModDB). Download "
			.. "its parts into your Downloads folder, then press Reinstall here: ModHack unpacks them into place.",
			{ "Open Movie Duels' downloads", "Later" })
		if i == 1 then Open_Url(MD_PAGE) end
		return
	end
	local bytes = 0
	for _, f in ipairs(files) do bytes = bytes + (ctx.size(f) or 0) end
	local i = ctx.ask(string.format("Movie Duels is in your Downloads folder (%d file%s, %.1f GB). Unpack it for KOTOR "
		.. "Academy? It takes a few minutes; the downloads stay where they are.", #files, #files == 1 and "" or "s",
		bytes / 1024 ^ 3), { "Unpack", "Skip" })
	if i ~= 1 then return end
	local tmp = ctx.mod_dir .. "/movieduels.part"
	ctx.remove(tmp)
	for k, f in ipairs(files) do
		ctx.progress(-1, "Unpacking Movie Duels (" .. k .. " of " .. #files .. ")...")
		ctx.unpack(f, tmp)
	end
	-- the archives hold GameData\MD\ (Movie Duels' folder): find it by its main archive
	local found
	for _, rel in ipairs(ctx.walk(tmp)) do
		if rel:lower():match("md_assets2%.pk3$") then found = rel break end
	end
	if not found then
		ctx.remove(tmp)
		error("Movie Duels' downloads have no MD_Assets2.pk3: download every part (Update 8 has two) and Reinstall.")
	end
	local inner = found:match("^(.*)/[^/]*$")
	local from = inner and (tmp .. "/" .. inner) or tmp
	ctx.remove(dest)
	if not os.rename(from, dest) then ctx.copy(from, dest) end
	ctx.remove(tmp)
end

return M
