-- GameBanana (gamebanana.com): browse and download its mods from ModHack.
--
-- API v11, the same calls Reloaded II's GameBanana provider makes (no key needed):
--   Mod/Index?_aFilters[Generic_Game]=<game>     a page of mods (+ Generic_Category, Generic_Name, _sSort)
--   Mod/Categories?_idGameRow= / _idCategoryRow= a game's categories / a category's subcategories
--   Mod/<id>/ProfilePage                         one mod: text, pictures, files
--   File/<id>/RawFileList                        what an archive holds, before downloading it
--
-- Installing is ModHack's (installers.lua, by platform): this file only says which games to browse and
-- turns GameBanana's answers into ModHack's tables (sites section of MODS.md).

local API = "https://gamebanana.com/apiv11/"
local PER_PAGE = 30

-- A GameBanana picture: its 530 px version for tiles, the full one otherwise.
local function picture(im, small)
	if type(im) ~= "table" or type(im._sBaseUrl) ~= "string" or type(im._sFile) ~= "string" then return nil end
	return im._sBaseUrl .. "/" .. ((small and im._sFile530) or im._sFile)
end

local function pictures(media)
	local out = {}
	for _, im in ipairs(type(media) == "table" and media._aImages or {}) do
		local url = picture(im)
		if url then out[#out + 1] = url end
	end
	return out
end

local function name_of(t) return type(t) == "table" and type(t._sName) == "string" and t._sName or nil end

local function check(d)
	if type(d) ~= "table" then error("GameBanana sent something unexpected", 0) end
	if d._sErrorCode then error("GameBanana: " .. tostring(d._sErrorCode), 0) end
	return d
end

return {
	name = "GameBanana",
	homepage = "https://gamebanana.com",

	-- The games browsed here. platform = Saber's platform folder; ids = what gameids.txt would list
	-- (Switch: the title ID; Wii: the disc IDs of every region, first one's 3 letters = the game code
	-- in the Riivolution XML ModHack writes); site_id = the game's number on GameBanana
	-- (gamebanana.com/games/<id>). Optional: name, description, image (16:9), method (installers.lua),
	-- romfs_dirs / disc_dirs (layout hints: the game's top romfs / disc folders).
	games = {
		{
			platform = "switch",
			ids = { "0100152000022000" },
			name = "Mario Kart 8 Deluxe",
			site_id = 6507,
			description = "Nintendo's 2017 Switch kart racer. GameBanana has thousands of mods for it: new racers " ..
				"and karts (Skins), custom and retextured courses, music and UI. They load on top of your game " ..
				"in Eden, and each one can be turned on or off from the game's Mods menu.",
			image = "https://api.nlib.cc/nx/0100152000022000/banner/1280/720",
			-- the game's top romfs folders, for mods packed without the romfs/ folder around them
			romfs_dirs = { "Audio", "Common", "Course", "Demo", "Driver", "Effect", "Item", "Kart", "Mii",
				"Object", "RaceCommon", "UI" },
		},
		-- Wii (Dolphin): installed as Riivolution patches, applied when the game boots (installers.lua)
		{
			platform = "wii",
			ids = { "RMCE01", "RMCP01", "RMCJ01", "RMCK01", "RMCC01", "RMCR01" },
			name = "Mario Kart Wii",
			site_id = 5896,
			description = "Nintendo's 2008 Wii kart racer and one of the most modded Wii games: custom tracks and " ..
				"track packs, character and kart skins, music and menus. Each mod becomes a Riivolution patch " ..
				"that Dolphin applies as the game boots, so your game image stays untouched and every mod can be " ..
				"turned on or off from the game's Mods menu.",
			image = "https://images.gamebanana.com/img/banners/games/5adf8fd91db24.jpg",
			disc_dirs = { "Boot", "Demo", "Race", "Scene", "Sound", "rel", "thp" },
			-- tracks (Race/Course/<name>.szs) are loaded as <name>_d.szs in single player: a mod with only
			-- one gets the other (installers.lua add_twins); "old_" = retro tracks / battle arenas
			twins = { "_course$", "^old_", "_battle$" },
		},
		{
			platform = "wii",
			ids = { "RSBE01", "RSBP01", "RSBJ01", "RSBK01" },
			name = "Super Smash Bros. Brawl",
			site_id = 5678,
			description = "The 2008 Smash Bros. GameBanana's Brawl section is its biggest Wii one: character " ..
				"skins and models, stages, music, menus and effects. Files made for the SD card (pf/ folder) are " ..
				"put on the disc where they belong; Riivolution packs install as they are.",
			image = "https://images.gamebanana.com/img/banners/games/67af43ec7e683.jpg",
			disc_dirs = { "fighter", "stage", "menu2", "menu", "sound", "item", "info", "info2", "module", "effect",
				"system", "toy", "movie", "minigame", "string" },
		},
		{
			platform = "wii",
			ids = { "SUKE01", "SUKP01", "SUKJ01", "SUKK01" },
			name = "Kirby's Return to Dream Land",
			site_id = 6231,
			description = "Kirby's 2011 four-player platformer (Kirby's Adventure Wii in Europe): character " ..
				"recolors and models, music and texture mods.",
			image = "https://images.gamebanana.com/img/banners/games/5a35b2029ad43.jpg",
			disc_dirs = { "g3d", "lyt", "effect", "map", "msg", "mint", "sound", "fnt" },
		},
		{
			platform = "wii",
			ids = { "SMNE01", "SMNP01", "SMNJ01", "SMNK01", "SMNW01", "SMNC01" },
			name = "New Super Mario Bros. Wii",
			site_id = 6247,
			description = "The 2009 four-player side-scroller: custom levels and level packs, character and " ..
				"enemy skins, music and menus.",
			image = "https://images.gamebanana.com/img/banners/games/64d413c98374f.jpg",
			disc_dirs = { "Stage", "Object", "Layout", "Env", "Effect", "MovieDemo", "Replay", "Sound", "Font" },
		},
		{
			platform = "wii",
			ids = { "SSQE01", "SSQP01", "SSQJ01", "SSQK01", "SSQW01" },
			name = "Mario Party 9",
			site_id = 6248,
			description = "The 2012 Mario Party: character skins, boards, music and menu mods.",
			image = "https://images.gamebanana.com/img/banners/games/5a50b658f1fff.jpg",
		},
		{
			platform = "wii",
			ids = { "SNCE8P", "SNCP8P", "SNCJ8P" },
			name = "Sonic Colors",
			site_id = 6243,
			description = "Sonic's 2010 Wii adventure (Sonic Colours in Europe): character skins, music and " ..
				"texture mods.",
			image = "https://images.gamebanana.com/img/banners/games/5a3d9c0c11239.jpg",
		},
		{
			platform = "wii",
			ids = { "RSPE01", "RSPP01", "RSPJ01", "RSPK01", "RSPW01" },
			name = "Wii Sports",
			site_id = 6532,
			description = "The Wii's 2006 pack-in: tennis, baseball, bowling, golf and boxing. Mods change " ..
				"courts, balls, music and menus.",
			image = "https://images.gamebanana.com/img/banners/games/5b3d1dc59da51.jpg",
		},
		{
			platform = "wii",
			ids = { "RZTE01", "RZTP01", "RZTJ01", "RZTK01", "RZTW01" },
			name = "Wii Sports Resort",
			site_id = 6332,
			description = "Wuhu Island's 2009 sports collection: texture, music and menu mods.",
			image = "https://images.gamebanana.com/img/banners/games/5b4a4e16984b5.jpg",
		},
		{
			platform = "wii",
			ids = { "SB4E01", "SB4P01", "SB4J01", "SB4K01", "SB4W01", "SB4C01" },
			name = "Super Mario Galaxy 2",
			site_id = 6867,
			description = "Mario's 2010 return to space: custom galaxies, character skins, music and texture mods.",
			image = "https://images.gamebanana.com/img/banners/games/5c2be63b7f305.jpg",
		},
		{
			platform = "wii",
			ids = { "RMGE01", "RMGP01", "RMGJ01", "RMGK01", "RMGC01", "RMGR01" },
			name = "Super Mario Galaxy",
			site_id = 5950,
			description = "Mario's 2007 trip through the galaxies: character skins, music and texture mods.",
			image = "https://images.gamebanana.com/img/banners/games/59761441465cf.jpg",
		},
		{
			platform = "wii",
			ids = { "R8PE01", "R8PP01", "R8PJ01", "R8PK01", "R8PC01" },
			name = "Super Paper Mario",
			site_id = 6576,
			description = "The 2007 Paper Mario that flips between 2D and 3D: character, texture and music mods.",
			image = "https://images.gamebanana.com/img/banners/games/5b48ba337f885.jpg",
		},
	},

	sorts = {
		{ id = "Generic_MostDownloaded", name = "Most downloaded" },
		{ id = "Generic_MostLiked", name = "Most liked" },
		{ id = "Generic_Newest", name = "Newest" },
		{ id = "Generic_LatestUpdated", name = "Recently updated" },
	},

	-- parent = nil: the game's top categories; else that category's subcategories.
	categories = function(s, game, parent)
		local url = API .. "Mod/Categories?" .. (parent and ("_idCategoryRow=" .. parent) or ("_idGameRow=" .. game.site_id)) ..
			"&_sSort=a_to_z&_bShowEmpty=false"
		local out = {}
		for _, c in ipairs(check(s.json(url))) do
			if type(c) == "table" and c._idRow and not c._bIsObsolete and (tonumber(c._nItemCount) or 0) > 0 then
				out[#out + 1] = { id = c._idRow, name = c._sName or "?", count = tonumber(c._nItemCount),
					more = (tonumber(c._nCategoryCount) or 0) > 0 }
			end
		end
		return out
	end,

	-- q = { page (1..), search, category (id or nil), sort (id or nil) }
	list = function(s, game, q)
		local url = API .. "Mod/Index?_nPage=" .. q.page .. "&_nPerpage=" .. PER_PAGE ..
			"&_aFilters%5BGeneric_Game%5D=" .. game.site_id
		if q.category then url = url .. "&_aFilters%5BGeneric_Category%5D=" .. q.category end
		if q.search and q.search ~= "" then url = url .. "&_aFilters%5BGeneric_Name%5D=" .. s.encode("contains," .. q.search) end
		if q.sort then url = url .. "&_sSort=" .. q.sort end
		local d = check(s.json(url))
		local items = {}
		for _, r in ipairs(d._aRecords or {}) do
			if type(r) == "table" and r._idRow and not r._bIsObsolete then
				local imgs = type(r._aPreviewMedia) == "table" and r._aPreviewMedia._aImages or nil
				items[#items + 1] = {
					id = r._idRow,
					name = r._sName or "?",
					author = name_of(r._aSubmitter),
					category = name_of(r._aRootCategory),
					image = picture(type(imgs) == "table" and imgs[1] or nil, true),
					version = r._sVersion,
					likes = tonumber(r._nLikeCount),
					url = r._sProfileUrl,
					files = r._bHasFiles ~= false,
				}
			end
		end
		local meta = type(d._aMetadata) == "table" and d._aMetadata or {}
		local total = tonumber(meta._nRecordCount)
		return { items = items, total = total, more = meta._bIsComplete == false and (not total or q.page * PER_PAGE < total) }
	end,

	details = function(s, game, id)
		local d = check(s.json(API .. "Mod/" .. id .. "/ProfilePage"))
		local files = {}
		for _, f in ipairs(type(d._aFiles) == "table" and d._aFiles or {}) do
			if type(f) == "table" and f._sDownloadUrl and f._sFile then
				files[#files + 1] = {
					id = f._idRow, name = f._sFile, size = tonumber(f._nFilesize), url = f._sDownloadUrl,
					date = tonumber(f._tsDateAdded), version = f._sVersion,
					description = f._sDescription ~= f._sVersion and f._sDescription or nil,
					-- GameBanana's virus scan: anything but "clean" is shown before installing
					flagged = f._sAvResult and f._sAvResult ~= "clean" and f._sAvResult or nil,
				}
			end
		end
		table.sort(files, function(a, b) return (a.date or 0) > (b.date or 0) end)
		local text = s.html_text(d._sText or "")
		if text == "" then text = d._sDescription or "" end
		return {
			name = d._sName,
			author = name_of(d._aSubmitter),
			version = d._sVersion,
			category = name_of(d._aCategory),
			summary = d._sDescription,
			description = text,
			images = pictures(d._aPreviewMedia),
			homepage = d._sProfileUrl,
			updated = tonumber(d._tsDateUpdated) or tonumber(d._tsDateModified),
			files = files,
		}
	end,

	-- The paths inside a file (archive), so ModHack can tell before downloading if it can install it.
	contents = function(s, game, file)
		local out = {}
		for line in s.get(API .. "File/" .. file.id .. "/RawFileList"):gmatch("[^\r\n]+") do out[#out + 1] = line end
		return out
	end,
}
