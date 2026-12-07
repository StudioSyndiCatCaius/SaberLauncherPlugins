-- RecompLauncher (github.com/elripalda/RecompLauncher): finds, installs, updates and starts
-- recompiled / decompiled PC ports of console games, with a controller-first Big Picture mode.
-- Replaces Big Quiver Launcher as Saber's recomp front end.
-- An existing install (its per-user NSIS installer puts it in %LOCALAPPDATA%\RecompLauncher) is just
-- linked. Otherwise Saber downloads the release's Tauri NSIS installer and runs it silently into
-- APP/apps/RecompLauncher/app (per-user, no admin). `--bigpicture` opens straight into Big Picture.
-- Remove runs its uninstaller first, so the Start menu entry and the Windows "Apps" entry go too.
-- Not portable: settings live in %APPDATA%\com.recomplauncher.app and survive Remove; the recomp
-- library is wherever the player picked in RecompLauncher.
-- Fields are plain strings on purpose: the store reads them from the text before running the file.

return {
    name = "RecompLauncher",
    version = "0.95.0-beta.1",
    author = "Ripalda",
    description = "Recompiled and decompiled PC ports of console games, installed and updated from each "
        .. "developer's GitHub. Opens in Big Picture mode. Every game needs your own copy.",
    locate = {
        "%LOCALAPPDATA%\\RecompLauncher",
        "%ProgramFiles%\\RecompLauncher",
    },
    download = "https://github.com/elripalda/RecompLauncher/releases/download/v0.95.0-beta.1/RecompLauncher_0.95.0-beta.1_x64-setup.exe",
    installer = "/S /D={dir}", -- NSIS: silent, into APP/apps/RecompLauncher/app (/D must be last, unquoted)
    uninstall = "uninstall.exe /S _?={dir}", -- _?= runs it in place, so Saber can wait for it
    exe = "recomplauncher.exe", -- Tauri names the program after the crate (Cargo.toml: recomplauncher)
    args = "--bigpicture",
    -- official art, fetched from the project's repo by Saber (not redistributed here)
    icon = "https://raw.githubusercontent.com/elripalda/RecompLauncher/v0.95.0-beta.1/src-tauri/icons/128x128@2x.png",
    thumb = "https://raw.githubusercontent.com/elripalda/RecompLauncher/v0.95.0-beta.1/docs/images/banner.jpg",
}
