-- Xenia Canary (Xbox 360 emulator), the actively developed build, from
-- github.com/xenia-canary/xenia-canary-releases (release tag = commit). Not portable mode, so content,
-- saves and config stay in Documents\Xenia and survive Remove (create portable.txt next to the exe
-- to keep them in the app folder instead).
-- Saber's Xbox 360 games find it with no setup (EXT_EMU_DEFAULT looks for xenia_canary.exe) and play with
-- xenia_canary.exe --fullscreen=true "<game>". No big-picture UI: without a game it opens an empty window (File > Open). Canary updates often; this
-- recipe is pinned so Saber's Update badge is accurate.
-- Fields are plain strings on purpose: the store reads them from the text before running the file.

return {
    name = "Xenia Canary",
    version = "02d2cb5",
    author = "Xenia Canary team",
    description = "Xbox 360 emulator (experimental Canary build). Plays Saber's Xbox 360 games; on its own it opens a game with File > Open.",
    download = "https://github.com/xenia-canary/xenia-canary-releases/releases/download/02d2cb5/xenia_canary_windows_.zip",
    exe = "xenia_canary.exe",
    args = "",
    icon = "https://raw.githubusercontent.com/xenia-canary/xenia-canary/canary_experimental/assets/icon/256.png",
}
