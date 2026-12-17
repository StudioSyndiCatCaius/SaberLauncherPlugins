# Adding mods to ModHack

ModHack reads the `Games/` folder of every repo in its `sources.txt`: the repo's one folder per game,
shared with Saber's own game data (`preconfig.lua`, see `Games/README.md` at the repo's top). To add a
mod, add a folder under the game's `mods/` and push. No index file to update.

To try a catalog before pushing it, put the checkout's folder in `sources.txt` (`D:\Github\SaberLauncherPlugins`,
above the GitHub line): ModHack reads its `Games/` from disk, and installs copy the mod files from there.

```
Games/<platform>/<game>/
    gameids.txt          which games this is (required)
    game.ini             name, description, image (optional)
    thumbnail.png        game art, 16:9 (optional; also preview.* / cover.*)
    presets.ini          Mods-menu presets for its soft mods (optional, Saber's format)
    <site>.ini           the game on a mod site, e.g. gamebanana.ini (optional; "Mod sites" below)
    preconfig.lua        Saber's setup for the game (not ModHack's: Games/README.md)
    mods/soft/<Mod>/     soft mods
    mods/hard/<Mod>/     hard mods
    mods/port/<Name>/    ports: new apps that run on this game's files (installed as their own game)
```

ModHack lists a game only when mods were found for it: catalog mods or ports (a port counts for every
game it uses), or a mod site's count for it (sites that find games by name are asked in the background,
see "The game grid"), so games with only Saber data, or that no site has mods for, don't show up empty.
Repos with the older layout, `Channels/ModHack/mods/<platform>/<game>/<soft|hard>/<Mod>/`,
are still read.

`<platform>` is Saber's platform folder: `pc`, `ps1`, `ps2`, `psp`, `nes`, `snes`, `n64`, `gb`,
`gbc`, `gba`, `nds`, `3ds`, `gc`, `wii`, `switch`, `md`, `sms`, `gg`, `pce`, `dc`, `a2600`, `ps3`. Folders
starting with `_` or `.` are ignored, so you can keep drafts there.

## game.ini

`name`, `description` (repeat for paragraphs) and `image`: an `http(s)://` URL of a 16:9 picture
used as the game's tile art. It's fetched only while the tile is on screen and kept in memory, never
saved to disk, so no art needs to live in the repo. A picture file in the game folder is the fallback
when there's no `image`.

## gameids.txt

One ID per line (`#` lines are comments, case doesn't matter). A game in the player's library matches if
any of these equals a line:

- disc serial (`SCUS-94163`): discs, installed discs, `_Saber` games with `serial=`
- ROM file name without extension (`Super Mario World (USA)`)
- ROM CRC32 (`b19ed489`)
- the game's title or its folder name: how **PC** games are matched
- a PC game's exe file name, with or without `.exe` (`swkotor2.exe`, `swkotor2`; newer Sabers)

Soft mods also use this file: it's copied to `APP/mods/<platform>/<Game>/gameids.txt`, which is how
Saber finds the mods when the game starts.

## The mod folder

Every file in the mod folder is part of the mod. These are special:

| File | |
|---|---|
| `mod.ini` | `name`, `author`, `version`, `description` (repeat the line for more paragraphs), `url`, `file`, `size`, `homepage`, `crc` |
| `install.lua` | optional install script (below); can also hold the `mod.ini` fields, so a mod can be just an `install.lua` |
| `thumbnail.*` / `preview.*` | 16:9 art |

- `url`: an external download (most mods: the archive from the author's own site, GitHub release,
  etc.). Downloaded through Saber (resumable, shows a progress card). A `.zip` is unpacked; anything
  else is kept as-is.
- `file`: the downloaded file's name, when the URL doesn't end in one.
- `size`: download size in bytes, shown before installing.
- `homepage`: shown as an "Open web page" button (credit the author!).
- `crc`: hard mods: the CRC32 of the ROM the patch was made for. A mismatch warns before patching.
- `requires`, `github`, `asset`, `exe`, `args`, `workdir`, `console`: ports (below). `github` / `asset`
  also work for a hard mod: the release file is its download (`m.download`; an `.exe` stays as it is),
  and a newer release shows the mod as **Update**.

Changing any file in the mod folder (including `mod.ini`) shows the mod as **Update** for people who
installed it.

## Soft mods (`soft/<Mod>/`)

Kept apart from the game in `APP/mods/<platform>/<Game>/<Mod>/` and loaded by Saber when the game
starts; players turn them on and off from the game's **Mods** menu. This is Saber's own mod format
(`mod.lua`, see Saber's `docs/mods.md`). If the player already has a folder in `APP/mods/<platform>/`
whose `gameids.txt` lists the game, mods go into it, so Saber never loads two copies.

Install: ModHack copies the mod folder (minus `install.lua`) to the mod's folder. If `mod.ini` has a
`url` and there's no `install.lua`, the download (unpacked) is copied in as well. Remove deletes the
folder.

## Hard mods (`hard/<Mod>/`)

Change the game's own files: ROM hacks, files dropped into a PC game's folder. The game must be in the
player's library (GAMES tab). **Install to Game...** shows the library games the mod fits as cards
(skipped when there's only one); after picking one, the player chooses **Clone & install** (a full
copy of the game under a name they type, default `<Game> - <Mod>`, which shows up in GAMES as its own
game) or **Install directly** (changes that game, with backups). Copies are made like this:

- loose ROM: `<name>.<ext>` next to the original (side cover copied too)
- `.cue` / `.gdi` / `.m3u` image: a folder `<name>/` with the image's files + `_Saber/saber.ini`
- `_Saber` folder game (PC games, installed discs): the whole folder, `title=` renamed, play records left out

Install with no `install.lua`: the mod's `.ips` or `.bps` (from the download or the mod folder) is
applied to the game's ROM; with several, the player picks one. BPS checks it's the right ROM and that the
result is correct; a SNES ROM with a 512-byte copier header is handled. Anything else needs an
`install.lua`.

Remove: a copy is deleted. On the original, the files the mod backed up are put back. An install that
fails on the original puts back what it had changed so far (its backups, and the files it added).

## The three kinds

- **Soft mod**: installed alongside the game as an add-on Saber loads when it starts; the game's own
  files aren't touched, and the game's Mods menu turns it on and off.
- **Hard mod**: installed into the game, possibly replacing its files; ModHack recommends a clone first.
- **Port**: a new app that uses one or more games' (or ROMs') files, generally without changing them:
  static recompilations, source ports, engine mixes that run one game in another's engine. It's its own
  game in Saber's library.

## Ports (`port/<Name>/`)

A port is listed on the page of every game it uses, with that game's mods (a **PORT** chip; the tile
counts "N ports"), and its page lists the games it uses, each marked when it isn't in the library. It
lives in one of those games' folders (`Games/pc/sw - kotor 2/mods/port/Kotor Academy/`) and installs as
**its own game in GAMES**: `GAMES_DIR/<its name>/` (`APP/games/KOTOR Academy/`), next to the player's
other games, with its own playtime; the games it uses stay as they are.

`mod.ini`, besides the usual fields:

- `exe`: its program, relative to its folder (`kjk.exe`); `args` / `workdir` as in Saber's `saber.ini`;
  `console=show` keeps a console program's window (hidden otherwise).
- `requires`: the other games it uses, comma-separated: a catalog key (`pc/sw - jedi academy`, its
  `Games/` folder), a catalog game's name, or plain text for things that aren't games in the catalog
  (`Movie Duels`; shown, not checked).
- `github` (`owner/repo`) and `asset` (a Lua pattern for the release file, e.g. `windows%-x86_64%.zip$`):
  every install downloads the latest release with such a file (repos that only make pre-releases: the
  newest one); `url` is the fallback. ModHack asks for the latest release once a session and shows
  **Update** when it's newer than the installed one.
- `size`: the download's size, shown before the release has been asked for.

Other files in the port's catalog folder:

- `app.lua`: installed as its `_Saber/app.lua`, the game's app script (Saber's `docs/library.md`): run
  around every start, `preconfig(ctx)` may return the start's arguments and `Set_Env` for it,
  `boot_error(ctx)` explains a start that failed. `PLUGIN_DIR` = the port's folder.
- `box.*` / `cover.*` (portrait) and `logo.*`: its library art (`_Saber/box.*`, `_Saber/logo.*`); without
  them, a `box.*` / `cover.*` the package has, else the thumbnail (which is also the logo when
  there is none: the wide picture on top of the library's side panel).
- `install.lua` (below), and anything else, copied into the port's folder.

Install: the download is unpacked (past the single folder archives often wrap everything in) and moved
into the port's folder, its files replacing the old ones and its folders merging with them, so saves,
settings and data the player put there stay through updates. Then the catalog's files go in (they win
over the package's), `_Saber/saber.ini` is written from `mod.ini` (`title` and `tags=port` only the first
time, so the player's edits stay), and `_Saber/sources.ini` records where the games it uses are in the
player's library (`[<catalog key>]` with `name`, `path` = the exe or ROM file, `dir`), for its `app.lua`;
then `install.lua`'s `install` runs for anything else (`m.sources` holds the same; a download from a
site ModHack can't fetch, for example: `Kotor Academy/install.lua` unpacks Movie Duels from the
Downloads folder). Saber's library is rescanned, so it shows up in GAMES right away. A folder of that
name already in GAMES but not from ModHack can be installed over the same way (**Install over it**).
Remove deletes the whole folder (the dialog says so). Large `.zip` downloads (over 200 MB) are unpacked
by Windows' `tar.exe` in the background.

## install.lua

For mods whose install is more than "apply the one patch" / "copy the download": patches hosted
somewhere `url` can't point to (latest GitHub release), checks with clear messages, several files or
patches, editing a game's config, picking options with `m.ask`...

Returns a table with `install(m)` and optionally `uninstall(m)` (`OnInstall` / `OnUninstall` work
too). Both run as a coroutine, so long loops are fine; call `m.step()` in tight ones so Saber keeps
drawing. Raise an error (`error("...")`) to fail; the player sees the message and a copy made for the
install is deleted.

The table can also hold the mod's catalog info, the same fields as `mod.ini`: `name`, `author`,
`version`, `description` (a string or a list of paragraphs), `url`, `file`, `size`, `homepage`, `crc`,
plus `image` (an `http(s)://` picture for the mod's tile, like `game.ini`'s). `mod.ini` wins when both
set a field. ModHack reads these while browsing by running the file with no file / network / Saber API
(only `string`, `table`, `math`...), so keep the top level to plain values and local constants; the
install functions get the full API when they run.

```lua
-- hard/Restored Content/install.lua: a PC mod whose zip holds an "override" folder
return {
	install = function(m)
		local src = m.files .. "/override"
		for _, rel in ipairs(m.walk(src)) do
			local dest = m.game.root .. "/override/" .. rel
			m.backup(dest)                 -- only backs up on the original game, never on a copy
			m.copy(src .. "/" .. rel, dest)
		end
	end,
}
```

What `m` holds:

| Field | |
|---|---|
| `m.mod` | `{name, author, version, type, url, key}` |
| `m.repo` | the mod folder's files, downloaded |
| `m.files` | the `url` download, unpacked if it was a zip (empty without `url`) |
| `m.download` | path of the downloaded file itself (nil without `url`) |
| `m.game` | hard mods: the target game: `{title, platform, kind, root, rom, file, crc, serial, saber}` (`root == rom` for a loose ROM; `saber` = its `_Saber` folder) |
| `m.is_copy` | true when installing on a fresh copy |
| `m.mod_dir` | soft mods: the mod's folder in `APP/mods`, already holding the repo files; ports: its folder in GAMES (also `m.app_dir`), already holding its release and files |
| `m.sources` | ports: the games it uses that the player has: `{key, name, title, path, dir, entry}` (`path` = the exe or ROM file) |

| Helper | |
|---|---|
| `m.copy(from, to)` | file or whole folder (raises on failure) |
| `m.read(path)` / `m.write(path, data)` | whole files |
| `m.remove(path)` | file or folder (folders only below Saber's APP folder) |
| `m.walk(dir)` | every file below dir, relative paths |
| `m.exists(path)`, `m.is_dir(path)`, `m.size(path)` | |
| `m.unzip(zip, dest)` | |
| `m.ini_set(path, key, value)` | edit one line of an ini (e.g. a `_Saber/saber.ini`'s `exe=`) |
| `m.backup(path)` | save a game file before changing it; Remove restores it (no-op on a copy) |
| `m.patch(file, patch [, out])` | apply an `.ips` / `.bps` (backs `file` up first) |
| `m.patches([dir])` | the `.ips` / `.bps` files below dir (default `m.files`) |
| `m.fetch(url, path)` | download another file (waits; the progress line follows it); returns path |
| `m.run(exe [, args [, dir]])` | run a program and wait: its exit code (no console window; a program's own window shows). For mods that ship an installer with a command line, or one the player clicks through |
| `m.added(path)` | a file something else (an installer `m.run` started) already added to the game: Remove deletes it (no-op on a copy) |
| `m.get(url [, headers])` / `m.json(url [, headers])` | load a page / API answer into memory (waits; raises on failure) |
| `m.github_release(repo, pattern [, tag])` | the asset of a release (default: the latest) whose name matches a Lua pattern: `{url, name, size, tag}`, or `nil, err` (doesn't raise, so you can fall back to a pinned URL) |
| `m.rom_crc(path)` | CRC32 hex of a ROM file without its 512-byte copier header, and whether it had one |
| `m.ask(text, {options})` | ask the player; returns the picked index or nil |
| `m.choose(text, {{name, description}, ...})` | a longer list to pick from; the picked index or nil |
| `m.unpack(archive, dest)` | unpack a `.zip`, `.7z` or `.rar` (how: below) |
| `m.progress(frac, text)` | the progress line (`frac < 0` = busy) |
| `m.crc32(data)`, `m.crc_hex(n)`, `m.step()`, `m.log(text)` | |

A full example, a hack whose patch is a GitHub release asset: `Games/snes/chrono trigger/mods/hard/shrek trigger/install.lua`.
PC examples: `Games/pc/re1/mods/hard/reenhanced` and `Games/pc/re2/mods/hard/reenhanced` (ModDB downloads:
the mirror link ModDB makes per visit is read from the file's `/downloads/start/<n>` page with `m.get`, the
package's files are laid over the game with backups, the library entry is pointed at the mod's exe) and
`Games/pc/sw - kotor/mods/hard/KMRP` (a `github=` installer run headless with `m.run`; its `uninstall` is the
installer's own restore). All three find the game's real folder from the
library entry's `saber.ini` `exe=` (a Steam / GOG install outside GAMES) and refuse a clone that wouldn't
copy it.

Archives: a `url` download (or `m.unpack`) that is a `.zip` is unpacked by Saber; `.7z` and `.rar`
use 7-Zip when it's installed (`Program Files\7-Zip`, or `APP/apps/7-Zip/`), else Windows' own
`tar.exe` for `.rar`, and for `.7z` ModHack asks to download 7-Zip's small `7zr.exe` from 7-zip.org
(kept in `SAVE_DIR/tools/`). Needs a Saber with `Run`.

Not built in yet: xdelta / UPS patches.

## Mod sites (`sites/`)

Besides the catalog, ModHack browses mod sites live. Each site is one script in the channel's `sites/`
folder (`sites/gamebanana.lua` is the example); a game page gets a **Browse <site>** button for every
site that covers it, which opens the site's mods with its categories, a search box, sorting, and more
pages loading as you scroll. Picking a mod shows its page (pictures, description, files) with the usual
Install / Remove / Web page.

Which games a site covers is game data, kept in the game's folder like everything else: a
`<site>.ini` named after the site script (`gamebanana.ini` for `sites/gamebanana.lua`) next to its
`gameids.txt` and `game.ini`, which give the game's ids, name, description and art.

```ini
; Games/switch/mario kart 8 deluxe/gamebanana.ini
; the game's number on the site (gamebanana.com/games/6507)
id = 6507
; optional, else by platform (installers.lua)
method = layeredfs
; optional layout hints, comma lists: romfs_dirs, disc_dirs, twins
romfs_dirs = Audio, Course, Driver, Kart, UI
```

Comments go on their own line (`;` or `#`); a value runs to the end of its line.

The site script sees it as `game`: `game.site_id` (= `id`), `game.ids` (gameids.txt, in order),
`game.platform`, `game.name`, plus every other key of the ini.

A site only lists and downloads; ModHack installs, by platform (`installers.lua`), so the same few ways
console mods are packed work for every site:

- **Switch** (`layeredfs`, soft mod): ModHack finds the mod's `romfs/`, `exefs/` and `cheats/`
  folders anywhere in the download (`romfs/` at the top, inside a folder, in
  `atmosphere/contents/<title id>/`...). A mod shipped without the `romfs/` folder around the game's
  folders is found from the game's `romfs_dirs`. Several alternative versions in one download
  (one per character it replaces...) are offered as a list; a `romfs/` folder and an `exefs/` folder
  that go together are installed together. The result is a soft mod in
  `APP/mods/switch/<Game>/<Mod>/` with a `mod.ini` and thumbnail from the site, so it shows in the
  game's Mods menu and Saber hands it to the emulator.
- **Wii** (`riivolution`, soft mod): Dolphin applies a Riivolution patch as the game boots, so the game
  image is never changed. A download with a `riivolution/` folder (or a loose Riivolution `.xml`) is
  installed as it is: the folder above `riivolution/` is the patch's SD card root. Game files laid out
  like the disc (found from the site game's `disc_dirs`, or an extracted disc's `files/` folder: Brawl's
  `pf/`, `Race/Course/...`) go to `files/` and are put back at the same place on the disc; loose game
  files (`mr_mario.szs`...) replace the disc's files of the same name. For both, ModHack writes
  `riivolution/saber.xml`. A site game's `twins` (name patterns) makes the second copy a game loads a
  file under: Mario Kart Wii reads `<track>_d.szs` in single player, so a track mod that ships only
  `<track>.szs` gets a `_d` copy. Dolphin texture packs (`tex1_*.png` / `.dds`) go to `textures/`, which Saber
  links into Dolphin's `Load/Textures/<game id>/`. Homebrew Channel mods (a launcher in `apps/` + Gecko
  codes, like Project M) and save files are flagged as not installable.
- **GameCube** (`textures`, soft mod): Dolphin texture packs (`tex1_*.png` / `.dds`) go to `textures/`,
  which Saber links into Dolphin's `Load/Textures/<game id>/`. Mods that change the disc itself (xdelta
  patches, files to rebuild the image with) are flagged as not installable yet.
- **PS2, PSP, 3DS**: GameBanana's top games for them can be browsed (mod pages, Open web page), but
  there's no install method yet, so Install says so.
- **Cartridge platforms** (`patch`, hard mod): the download's `.ips` / `.bps` patches a game in the
  library, with the same Install to Game... popup as catalog hacks.
- **PC** (`pcfiles`, hard mod): the download's files are copied into a PC game's folder in the library
  (Install to Game...). ModHack finds the download folder that lines up with the game folder (the one
  whose entries match the most top-level names of the game: `Mods/`, `Data/`, `BepInEx/`...); with no
  match it asks before copying the download into the game folder as it is. Loose readmes are skipped.
  Every file it replaces is backed up and every file it adds is remembered, so Remove puts the game
  back the way it was.

Before downloading, ModHack checks what the newest file holds (when the site can list an archive's
contents) and shows it on the mod's page: "romfs", "exefs + romfs", "Riivolution patch", "Texture
pack (28 textures)", "3 versions to pick from", or a
warning when there's nothing it can install (links to another host, save files...).

A site script returns a table:

```lua
return {
	name = "GameBanana",
	-- the games come from the game folders' <site>.ini (above); a `games` list of the same fields
	-- ({ platform, ids, name, site_id, ... }) still works for a site kept outside the catalog
	sorts = { { id = "Generic_MostDownloaded", name = "Most downloaded" }, ... },  -- optional
	-- optional: the player's library games of these platforms get the site too, looked up by name
	platforms = { "pc" },
	find_game = function(s, q)           -- q = { title, platform }; nil when the site doesn't have it
		return s.best_match(q.title, { { site_id = 119, name = "Helldivers 2", image = nil }, ... })
	end,
	settings = {                         -- optional: what the player gives it (an API key, a cookie)
		{ key = "api_key", name = "API key", help = "Create one on ...", url = "https://...", url_label = "Get a key" },
	},

	discover = function(s)               -- optional: games the site itself lists, fetched once per refresh
		return { { platform, name, site_id, ids = { ... }, image, description, nsfw, adult, guess }, ... }
	end,
	count = function(s, game)            -- optional: how many mods the game has (the tile's bubble;
		return 4532                      -- asked once per game shown, cached a day)
	end,
	list = function(s, game, q)          -- q = { page (1..), search, category, sort }
		return { items = { { id, name, author, category, image, version, url, files = false?, nsfw }, ... },
		         total = 4532, more = true }
	end,
	details = function(s, game, id)
		return { name, author, version, category, summary, description, images = { url, ... },
		         homepage, updated, nsfw,
		         files = { { id, name, size, url, date, version, description, flagged,
		                     headers = { ... }?, needs = "api_key"?, needs_text? }, ... },  -- newest first
		         links = { url, ... } }  -- downloads on pages ModHack can't fetch (offered to open)
	end,
	resolve = function(s, game, file)     -- optional: right before downloading (expiring / per-visit links)
		return "https://..."  -- or { url = "https://...", headers = { Cookie = "..." } }
	end,
	categories = function(s, game, parent)  -- optional; parent = nil: the top ones
		return { { id, name, count, more = has_subcategories }, ... }
	end,
	contents = function(s, game, file)      -- optional: the paths inside a file, before downloading
		return { "Mod/romfs/Driver/Mario.szs", ... }
	end,
}
```

The functions run in a coroutine and can wait: `s.get(url [, headers])` (body), `s.json(url [, headers])`,
`s.ws(url, send [, opts])` (a WebSocket exchange through Saber's `Ws_Exchange`: sends the `send` strings,
returns the replies; `opts` = `{ stop = { text, ... }, count, timeout, partial = true }`, with `partial`
it returns `replies, err` instead of raising), `s.step()` (yield one frame in a long loop),
`s.decode(json)`, `s.encode(value)` (for a URL query), `s.html_text(html)` (plain paragraphs),
`s.cache_read(name)` / `s.cache_write(name, text)` / `s.cache_stamp(name)` / `s.cache_age(name)`
(seconds since stamped, nil = never; files in `SAVE_DIR/cache/sites/<site>/`), `s.norm(name)` (lowercase words, for comparing titles),
`s.best_match(title, candidates)` (the candidate whose `name` is the title, else the closest longer /
shorter one), `s.setting(key)` / `s.need(key, text)` (site settings, below), `s.log(text)`. Raise an
error to fail; the player sees the message. Installed site mods are listed in `installed.txt` under
`@<site>/<platform>/<game id>/<mod id>`; a newer file on the site shows the mod as **Update**.

A game in `games` can also carry `match = function(e) return true end` (e = a library game: `title`,
`file`, `root`...) for games IDs and names can't pin down (a patch for one particular release); ModHack
tries it after the IDs.

**Site settings.** `s.setting(key)` reads one of the site's `settings` (nil when not set; kept in
`SAVE_DIR/sites.ini`, never in the channel folder); the browser has a button to add / change the first
one. `s.need(key, text)` stops with "needs <setting>": the browser shows an **Enter <setting>** card, and
an install that fails that way offers the same button. A file with `needs = key` asks for the setting
(showing `needs_text`) before downloading. A download that turns out to be a web page (an expired login,
a mirror page) fails with a message saying so instead of being unpacked.

**Not found.** When `find_game` finds nothing for a library game, the browser offers **Search <site>**
with another name; lookups are cached in `CACHE/site_games.ini` (misses are retried after 3 days).

### The sites

| Script | Games | Needs | Notes |
|---|---|---|---|
| `gamebanana.lua` | its listed games (catalog `gamebanana.ini`) | - | API; archive contents before downloading |
| `degmods.lua` | the PC games it has mods for (`discover`) | - | Nostr over WebSocket (below) |
| `unburger.lua` | Unburger's games (Xenoblade, NieR, Fire Emblem GBA, Chrono Trigger DS, PC visual novels...) | - | one JSON blob on unburger.dev; games matched by hand (`match`); downloads from GitHub releases; Switch 2 builds skipped |
| `moddb.lua` | any PC game on ModDB (by name) | - | HTML; **Mods** (whole mods, all their files) + addon categories; downloads go through ModDB's per-visit mirror link (`resolve`) |
| `ayakamods.lua` | any PC game on AyakaMods (by name) | login cookie | HTML (XenForo); downloads are members-only, so the player's `xf_user` cookie goes with them (`resolve`); no guest search, so a search filters the game's pages (6 per load) |
| `modio.lua` | any PC game on mod.io (by name) | API key | REST API; tag groups as categories; download links expire, so `resolve` asks for a fresh one; files flagged by mod.io's virus scan say so |

### Games a site lists itself (`discover`)

A site that isn't tied to the catalog's game folders (DEG Mods: Nostr events, any PC game) returns its
games from `discover`. Each is merged with a catalog game of the same platform and id or name, else
added as a new game. A game whose mods are all adult-only is marked `nsfw`; `adult` = how many of its
mods are adult only (the games **Show Only NSFW** lists); `count` = how many mods it has (the bubble
on the game's tile, without asking `count()`). `guess = true` says the site couldn't tell the
platform (a DEG Mods post with no console named is taken as PC): such a game merges with the game of
the same name on any platform, so Fire Emblem Engage from DEG Mods joins the catalog's Switch game
instead of being listed twice, and its mods install the Switch way.

### Adult content and hidden mods

The **NSFW** dropdown next to the search box picks **Hide NSFW** (the default: adult-only mods and games
with nothing else are never shown), **Show All**, or **Show Only NSFW** (only adult-only mods, and only
games a site knows have some). Leaving Hide NSFW asks first (18+). The choice is kept in
`SAVE_DIR/settings.ini` (`nsfw = hide | all | only`). A site marks them with `nsfw = true` on list items, details and
discovered games. GameBanana does it from the mod's content rating (`_sInitialVisibility` "warn" /
"hide"); DEG Mods from the mod's `content-warning` tag, its NSFW flag, and words in the title and tags. DEG
Mods also applies degmods.com's own moderation: its blocked-mods list, its excluded tags, its admin's
mute list, and a few tags that are never shown at all, NSFW or not.

**Hide mod** on a mod's page takes it out of every list (a game page shows "N HIDDEN"); **Hide game**
(on a game's page, or the head of its site list) does the same for a whole game. The **HIDDEN** tab
lists both and can unhide them. They are kept in `SAVE_DIR/hidden.txt` (a game as `game:<key>`).

### The game grid

- Tabs: MY GAMES, ALL GAMES, SABER MODS, SITES, INSTALLED, HIDDEN. **Saber Mods** lists the catalog's own mods
  (the `Games/` folders of the repos in `sources.txt`, nothing from the mod sites), split into Soft mods,
  Hard mods and Ports (a left column with their counts), with a search over mod and game names; a tile
  shows the game, platform and author and an Installed / Update badge, and opens the mod's page. Hidden mods
  are left out. **Sites** lists every mod site (its games, how many are yours, a "Needs <setting>" badge);
  picking one shows that site's games, since sites list their mods per game. Sites can have thousands, so
  the list filters itself: **Your games** first when you have any of them (else All games), games the site
  has no mods for left out, hidden games and the NSFW filter applied, most mods first; a platform column,
  search, A to Z and the site's setting button on top. Picking a game opens its mods on that site (the
  usual browser), and Back returns to the site. Both game tabs list only games with mods found:
  catalog mods / ports, a site's count (DEG Mods, GameBanana), or for sites that find games by name
  (ModDB, mod.io, AyakaMods: every library game of their platforms) the site's page for the game and its
  first page of mods, looked up in the background one at a time ("looking for mods for N more..." while
  it runs). Counts are kept in `SAVE_DIR/cache/counts.txt` and asked again after a day, the old count
  showing meanwhile; a site that fails (mod.io without its API key) is left out until the next session.
- **My games** lists the catalog games you have: the GAMES tab's games (`Library_Games`) and the games
  on Home right now (`Drive_Games`: inserted discs, ROMs and `_Saber` games on USB / SD drives). It
  follows a disc or drive coming or going while ModHack is open (checked every 2 s). Soft mods work
  for all of them. A hard mod can go into a drive game's files (in place or as a clone on the same
  drive; the picker says "On F:"), but not into an inserted disc: ModHack asks you to Install to
  Library first.
- **Sort** (next to the search box): A to Z, Most mods (the count bubble: catalog mods plus what the
  sites report, as filtered by NSFW), Z to A; kept in `settings.ini` (`sort =`).
- **Favorite** (a star button on a game's page or site list) lists the game first in every order and
  adds a **Favorites** row to the platform column. Kept in `SAVE_DIR/favorites.txt`.
- A game page offers **Browse <site>** only for sites that have mods for it: a site whose count for the
  game is known to be 0 isn't listed (there, on a game's tile, or as an "On <site>" button); one whose
  count isn't known yet still is.
- Installing a soft mod or a port for a game you don't have (not in GAMES or on a drive; a port: any game
  it needs) asks first: it installs, but does nothing / won't start until you have the game. Hard mods
  already need one of your copies.
- Opening a game puts the cursor on its top mod, or, when all its mods are on sites, on the first
  site's Browse button. A site's list has buttons for the game's other sites in its head.
- A mod page shows the site's screenshots in a strip under the main picture; focusing or clicking one
  shows it big.

### DEG Mods (`sites/degmods.lua`)

degmods.com keeps its mods as Nostr events (kind 31142, and the older kind 30402 posts tagged
`GameMod`). The script reads them over WebSocket from `brs.degmods.com` (falling back to `nos.lol` /
`relay.primal.net`), paging past the relays' 500-event cap, and caches them for 3 hours. Direct file
links (Blossom, GitHub, Dropbox, pixeldrain, archive.org...) are offered as files to install; links to
pages (Mega, Google Drive, Nexus...) are listed as links to open. A mod's page links to
`degmods.com/mod/<naddr>`. Pictures on degmods.com's own Blossom server (`bs.degmods.com`, which often
doesn't answer) load from its mirror on `blossom.primal.net` (same hash), and hosts that are gone
(`PIC_MIRRORS` / `DEAD_PICS`) are skipped. Posts that spell a game differently ("Assassin's" /
"Assassin’s") are one game.
