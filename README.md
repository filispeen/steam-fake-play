# Fake Play

A Steam Millennium v3 (Starlight) plugin for Windows and Linux that shows you as In-Game for any owned Steam title without installing or opening the game. Friends and your Steam profile see the game as running while the background helper uses about 2 to 5 MB of RAM and 0% CPU.

## Features

- Adds a Simulate / Stop Simulating button next to PLAY on every game page in your Steam Library.
- Lists all active simulations in the Millennium settings panel with elapsed timers, Stop and Stop All controls, and a search box to start games by title or AppID.
- Stops the simulation automatically and releases the Steamworks IPC session as soon as you launch the same game for real.
- Blocks starting a simulation if that game is already running.
- Runs on both Windows and Linux. On Windows, the helper compiles automatically on first run with the built-in `.NET Framework csc.exe` without opening a console window. On Linux, it runs with system `python3` (`ctypes`) and supports `steam-runtime-launch-client --host`.
- Calls `ReleaseUser` and `BReleaseSteamPipe` and exits all helper processes when you disable the plugin or close Steam.

## Requirements

- Steam Millennium `>= v3.4.0` (with `@steambrew/starlight`)
- Bun `>= v1.0.0` (for building)
- Windows 10 or 11 (uses the built-in `.NET Framework 4.x`, no extra tools needed)
- Linux with `python3` 3.8 or newer

## Build and install

1. Extract the archive outside `Steam/millennium/plugins/` and run:
   ```bash
   bun install
   bunx starlight
   ```
   Starlight builds the `.star` bundle, installs it into Millennium (`<Steam>\millennium\plugins\` on Windows or `~/.local/share/millennium/plugins/` on Linux), and reloads Steam.

   To build a standalone `.star` file without installing it:
   ```bash
   bun run pack
   ```

2. Open Millennium settings in Steam, go to Plugins, and enable Fake Play.

## Project structure

```text
steam-fake-play/
├── millennium.toml                 # Millennium v3 plugin manifest
├── package.json                    # Dependencies & Starlight scripts
├── tsconfig.json                   # TypeScript configuration
├── backend/
│   └── main.lua                    # LuaJIT backend (process manager, RPC, embedded helpers)
├── frontend/
│   ├── index.tsx                   # React UI (Library button, Millennium panel, launch guard)
│   └── types.d.ts                  # TypeScript declarations for Millennium & SteamClient
└── resources/
    ├── steam_idle_helper.cs        # Windows helper (steamclient64.dll IPC)
    └── steam_idle_helper.py        # Linux helper (linux64/steamclient.so IPC)
```

## Notes

- You must own the game (or have the free-to-play app on your account) for Steam to accept the IPC session.
- Steam counts playtime hours while a game is being simulated.
- Stop active simulations before joining a VAC-secured server.