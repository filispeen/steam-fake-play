# Fake Play — Steam Millennium Plugin (Windows & Linux)

A **Steam Millennium v3 (Starlight)** plugin that simulates the "In-Game" status for any owned game in your Steam library without installing or opening it. Friends and your Steam profile see you as playing the game while using minimal resources (~2–5 MB RAM, 0% CPU).

## Features

- **Library Page Button** — Adds a **Simulate Game / Stop Simulating** button directly next to **PLAY** on every game's Library page.
- **Millennium Settings Panel** — Displays all active simulations with live elapsed timers, **Stop** / **Stop All** controls, and a Library search / AppID launcher so you never lose track of simulated games.
- **Auto-Stop on Real Launch** — Automatically stops the simulation and releases the Steamworks IPC session the moment you launch the same game for real.
- **Conflict Protection** — Prevents starting a simulation for a game that is already genuinely running.
- **Cross-Platform (Windows & Linux)** — On Windows, the lightweight helper compiles automatically on first run via built-in `.NET Framework csc.exe` (windowless, no console popup); on Linux, it uses system `python3` (`ctypes`) with `steam-runtime-launch-client --host` support.
- **Clean Shutdown** — Disabling the plugin or exiting Steam cleanly calls `ReleaseUser` + `BReleaseSteamPipe` and terminates all helper processes.

## Requirements

- **Steam Millennium** `>= v3.4.0` (with `@steambrew/starlight`)
- **Bun** `>= v1.0.0` (for building)
- **Windows**: Windows 10/11 (built-in `.NET Framework 4.x`, no extra tools needed)
- **Linux**: `python3` (3.8+)

## Build & Install

1. Extract the archive (outside `Steam/millennium/plugins/`) and run:
   ```bash
   bun install
   bunx starlight
   ```
   Starlight builds the `.star` bundle, installs it into Millennium (`<Steam>\millennium\plugins\` on Windows or `~/.local/share/millennium/plugins/` on Linux), and reloads Steam.

   To pack a standalone `.star` archive without installing:
   ```bash
   bun run pack
   ```

2. Enable **Fake Play** in **Steam → Millennium → Plugins**.

## Project Structure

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
- Playtime hours will accumulate while a game is being simulated.
- It is recommended to stop all simulations before joining VAC-secured servers.
