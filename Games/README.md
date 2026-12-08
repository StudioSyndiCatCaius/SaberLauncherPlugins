# Games

One folder per game, holding everything Saber and its channels know about it:

```
Games/<platform>/<Game>/
    gameids.txt      which games this is (required): one ID per line, # = comment
    game.ini         name, description, image (optional; ModHack's game page)
    thumbnail.png    16:9 art (optional; also preview.* / cover.*)
    presets.ini      Mods-menu presets for its soft mods (optional)
    gamebanana.ini   the game on GameBanana: id = <its number there> (optional; ModHack browses it)
    preconfig.lua    Saber's setup before the game starts (optional, below)
    mods/soft/<Mod>/ ModHack catalog: soft mods (Channels/ModHack/MODS.md)
    mods/hard/<Mod>/ ModHack catalog: hard mods
```

`<platform>` is Saber's platform folder: `pc`, `ps1`, `ps2`, `ps3`, `psp`, `nes`, `snes`, `n64`, `gb`, `gbc`,
`gba`, `nds`, `3ds`, `gc`, `wii`, `switch`, `xbox`, `md`, `sms`, `gg`, `pce`, `dc`, `a2600`. Folders starting
with `_` or `.` are ignored (drafts).

`gameids.txt` matches a game in the player's library by disc serial (`RMCE01`, `SCUS-94163`), ROM file name
without extension (`Super Mario World (USA)`) or title (PC games).

## How Saber gets it

Saber mirrors the text files at the top of each game folder (`.lua`, `.ini`, `.txt`, `.toml`, `.json`, `.cfg`,
up to 256 KB) into `APP/gamedata/<platform>/<Game>/`. It checks every repo in `public/pluginrepos.lua` at
startup (at most every 12 hours) and whenever GET PLUGINS / GET APPS refreshes, and downloads only the files
that changed. A file removed here is removed there. When two repos have the same file, the one listed first in
`pluginrepos.lua` wins. Files you put in `APP/gamedata` yourself are never touched, so you can write your own
`preconfig.lua` there to try one out. `mods/` isn't mirrored: ModHack fetches mods when they're installed.

## preconfig.lua

Runs before an emulated game starts, both on Saber's built-in emulation (libretro cores) and on external
emulators (Eden, xemu). PC games don't run it. It returns a table, and every field is optional:

```lua
return {
    -- libretro core options for this game only. They win over the global ones (options.ini and the
    -- emulation menu). true / false mean "enabled" / "disabled". Keys and values: the core's own
    -- (Emulation > Core Options shows them while the game runs).
    core_options = {
        dolphin_shader_compilation_mode = "2",
        dolphin_wait_for_shaders = true,
    },

    -- runs before the game starts, after the emulator's own app.lua preconfig, so it can override
    -- what that set
    preconfig = function(ctx)
        -- ctx.platform  "wii"            ctx.title / ctx.serial / ctx.rom
        -- ctx.emulator  "retroarch" (Saber's built-in emulation), else "Eden", "xemu"...
        -- ctx.core      the libretro core's file ("dolphin_libretro.dll"), built-in emulation only
        -- ctx.exe / ctx.exe_dir   the external emulator
        -- ctx.game_dir  this folder (APP/gamedata/<platform>/<Game>)
        if ctx.emulator == "retroarch" then
            Core_Option_Set("dolphin_efb_scale", "2")
        end
    end,

    -- after the game ends: undo changes made to an emulator's shared config in preconfig
    restore = function(ctx) end,
}
```

The functions get Saber's plugin API (`Ini_Get` / `Ini_Set` on an emulator's config, `Exists`, `Send_Keys`...)
plus `Core_Option_Set(key, value)`. `SAVE_DIR` is `APP/savedata/games/<platform>/<Game>/`. A call that
runs for more than 5 seconds is stopped. If a script fails, the game still starts and the error goes to
`APP/plugins/plugins.log`.

Example: `wii/mario kart wii/preconfig.lua`, which sets Dolphin up for smooth play.
