-- Mario Kart Wii: Saber's game setup, run before every start (Saber's gamedata.odin, Games/README.md).
-- Plays on Saber's built-in Dolphin (dolphin_libretro). These core options are for this game only and
-- win over the global ones; the emulation menu can still change them while it runs.
--
-- What makes Mario Kart Wii stutter is shader compilation: each new effect (a new track, items, the
-- start of a race) compiles shaders mid-frame. Async UberShaders draw with a slower general shader
-- until the real one is ready, so nothing hitches; Wait for Shaders compiles the cached ones up
-- front. The rest are the usual fast-path settings, safe for this game. Internal resolution is left
-- to the player (Emulation > Core Options).

return {
    core_options = {
        dolphin_shader_compilation_mode = "2", -- Async (UberShaders)
        dolphin_wait_for_shaders = true,
        dolphin_main_cpu_thread = true,         -- dual core
        dolphin_dsp_hle = true,                 -- HLE audio (LLE = slow)
        dolphin_texture_cache_accuracy = "128", -- Fast
        dolphin_gpu_texture_decoding = true,
        dolphin_fast_depth_calculation = true,
        dolphin_skip_dupe_frames = true,
    },
}
