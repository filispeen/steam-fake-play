#!/usr/bin/env python3
"""Minimal Linux Steamworks IPC idle helper.

Connects to the running Steam client via steamclient.so using Python's built-in
ctypes and holds an In-Game session for the specified AppID until the stop-file
is removed, SIGTERM/SIGINT arrives, or the Steam parent process exits.
"""

import ctypes
import os
import signal
import sys
import time
from pathlib import Path

INTERFACE_VERSIONS = (
    b"SteamClient021",
    b"SteamClient020",
    b"SteamClient019",
    b"SteamClient018",
    b"SteamClient017",
)

_running = True


def _handle_signal(_signum, _frame):
    global _running
    _running = False


def _is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return True
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def _find_steamclient_so(steam_path: str) -> str | None:
    home = Path.home()
    candidates = [
        Path(steam_path) / "linux64" / "steamclient.so",
        home / ".steam" / "sdk64" / "steamclient.so",
        home / ".local" / "share" / "Steam" / "linux64" / "steamclient.so",
        home / ".steam" / "steam" / "linux64" / "steamclient.so",
        home / ".var" / "app" / "com.valvesoftware.Steam" / ".local" / "share" / "Steam" / "linux64" / "steamclient.so",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return str(candidate)
    return None


def main() -> int:
    if len(sys.argv) < 4:
        sys.stderr.write("Usage: steam_idle_helper.py <appid> <steam_path> <stop_file> [parent_pid]\n")
        return 2

    app_id = sys.argv[1].strip()
    steam_path = sys.argv[2].strip()
    stop_file = Path(sys.argv[3].strip())
    parent_pid = int(sys.argv[4]) if len(sys.argv) >= 5 and sys.argv[4].isdigit() else 0

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    # Set SteamAppId / SteamGameId before loading steamclient.so.
    os.environ["SteamAppId"] = app_id
    os.environ["SteamGameId"] = app_id

    so_path = _find_steamclient_so(steam_path)
    if not so_path:
        sys.stderr.write(f"Could not find linux64/steamclient.so (checked {steam_path} and standard Steam paths)\n")
        return 3

    lib = ctypes.CDLL(so_path)
    create_interface = lib.CreateInterface
    create_interface.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_int)]
    create_interface.restype = ctypes.c_void_p

    rc = ctypes.c_int(0)
    client_ptr = None
    for ver in INTERFACE_VERSIONS:
        ptr = create_interface(ver, ctypes.byref(rc))
        if ptr:
            client_ptr = ptr
            break

    if not client_ptr:
        sys.stderr.write("Failed to acquire ISteamClient interface.\n")
        return 4

    # Read ISteamClient vtable slots (0..4):
    # 0: CreateSteamPipe() -> int32
    # 1: BReleaseSteamPipe(pipe) -> bool
    # 2: ConnectToGlobalUser(pipe) -> int32
    # 4: ReleaseUser(pipe, user) -> void
    vtable_ptr = ctypes.cast(client_ptr, ctypes.POINTER(ctypes.c_void_p))[0]
    vtable = ctypes.cast(vtable_ptr, ctypes.POINTER(ctypes.c_void_p))

    create_pipe = ctypes.CFUNCTYPE(ctypes.c_int32, ctypes.c_void_p)(vtable[0])
    release_pipe = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_int32)(vtable[1])
    connect_user = ctypes.CFUNCTYPE(ctypes.c_int32, ctypes.c_void_p, ctypes.c_int32)(vtable[2])
    release_user = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_int32, ctypes.c_int32)(vtable[4])

    pipe = create_pipe(client_ptr)
    if pipe == 0:
        sys.stderr.write("CreateSteamPipe returned 0.\n")
        return 5

    user = connect_user(client_ptr, pipe)
    if user == 0:
        sys.stderr.write("ConnectToGlobalUser returned 0 (is Steam running and logged in?).\n")
        release_pipe(client_ptr, pipe)
        return 6

    try:
        stop_file.write_text(str(os.getpid()), encoding="utf-8")
    except OSError:
        pass

    try:
        while _running and stop_file.exists() and _is_pid_alive(parent_pid):
            time.sleep(0.25)
    finally:
        release_user(client_ptr, pipe, user)
        release_pipe(client_ptr, pipe)

    return 0


if __name__ == "__main__":
    sys.exit(main())
