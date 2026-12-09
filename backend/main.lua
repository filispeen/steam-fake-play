-- Fake Play — Steam Millennium v3 LuaJIT Backend
-- Cross-platform (Windows & Linux) game simulation manager with clean IPC teardown.

local millennium = require("millennium")
local cjson = (function()
    local ok_j, j = pcall(require, "json")
    if ok_j and j and j.encode and j.decode then return j end
    local ok_cj, cj = pcall(require, "cjson")
    if ok_cj and cj and cj.encode and cj.decode then return cj end

    -- Minimal pure-Lua JSON fallback (zero external dependencies)
    local M = {}
    local esc_map = {
        ['"'] = '\"', ['\\'] = '\\\\', ['\b'] = '\b',
        ['\f'] = '\f', ['\n'] = '\n', ['\r'] = '\r', ['\t'] = '\t',
    }
    local function esc_str(s)
        return '"' .. s:gsub('[%z\1-\31"\\]', function(c)
            return esc_map[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    end
    local function is_array(t)
        local n = 0
        for k in pairs(t) do
            if type(k) ~= "number" or k <= 0 or math.floor(k) ~= k then return false end
            if k > n then n = k end
        end
        return n > 0 or next(t) == nil
    end
    function M.encode(v)
        local tv = type(v)
        if tv == "nil" then return "null"
        elseif tv == "boolean" then return v and "true" or "false"
        elseif tv == "number" then
            if v ~= v or v == math.huge or v == -math.huge then return "null" end
            return tostring(v)
        elseif tv == "string" then return esc_str(v)
        elseif tv == "table" then
            if is_array(v) then
                local out = {}
                for i = 1, #v do out[i] = M.encode(v[i]) end
                return "[" .. table.concat(out, ",") .. "]"
            else
                local out = {}
                for k, val in pairs(v) do
                    table.insert(out, esc_str(tostring(k)) .. ":" .. M.encode(val))
                end
                return "{" .. table.concat(out, ",") .. "}"
            end
        end
        return "null"
    end
    function M.decode(str)
        if type(str) ~= "string" then return nil end
        local pos = 1
        local len = #str
        local function skip_ws()
            while pos <= len and str:sub(pos, pos):match("%s") do pos = pos + 1 end
        end
        local parse_val
        local function parse_str()
            pos = pos + 1
            local res = {}
            while pos <= len do
                local c = str:sub(pos, pos)
                if c == '"' then pos = pos + 1; return table.concat(res)
                elseif c == "\\" then
                    pos = pos + 1
                    local n = str:sub(pos, pos)
                    if n == "n" then table.insert(res, "\n")
                    elseif n == "r" then table.insert(res, "\r")
                    elseif n == "t" then table.insert(res, "\t")
                    else table.insert(res, n) end
                    pos = pos + 1
                else
                    table.insert(res, c)
                    pos = pos + 1
                end
            end
            return table.concat(res)
        end
        local function parse_obj()
            pos = pos + 1
            local obj = {}
            skip_ws()
            if str:sub(pos, pos) == "}" then pos = pos + 1; return obj end
            while pos <= len do
                skip_ws()
                local k = parse_str()
                skip_ws()
                if str:sub(pos, pos) == ":" then pos = pos + 1 end
                obj[k] = parse_val()
                skip_ws()
                local c = str:sub(pos, pos)
                if c == "," then pos = pos + 1
                elseif c == "}" then pos = pos + 1; break
                else break end
            end
            return obj
        end
        local function parse_arr()
            pos = pos + 1
            local arr = {}
            skip_ws()
            if str:sub(pos, pos) == "]" then pos = pos + 1; return arr end
            while pos <= len do
                table.insert(arr, parse_val())
                skip_ws()
                local c = str:sub(pos, pos)
                if c == "," then pos = pos + 1
                elseif c == "]" then pos = pos + 1; break
                else break end
            end
            return arr
        end
        parse_val = function()
            skip_ws()
            local c = str:sub(pos, pos)
            if c == '"' then return parse_str()
            elseif c == "{" then return parse_obj()
            elseif c == "[" then return parse_arr()
            elseif str:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
            elseif str:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
            elseif str:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
            else
                local num_str = str:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
                if num_str then pos = pos + #num_str; return tonumber(num_str) end
                pos = pos + 1
                return nil
            end
        end
        return parse_val()
    end
    return M
end)()
local ok_fs, fs = pcall(require, "fs")
local ok_logger, logger = pcall(require, "logger")
local ok_ffi, ffi = pcall(require, "ffi")

local IS_WINDOWS = (jit and jit.os == "Windows") or (package.config:sub(1, 1) == "\\")
local SEP = IS_WINDOWS and "\\" or "/"

local function log_info(msg)
    if ok_logger and logger and logger.info then
        logger:info("[FakePlay] " .. tostring(msg))
    else
        print("[FakePlay] " .. tostring(msg))
    end
end

local function log_error(msg)
    if ok_logger and logger and logger.error then
        logger:error("[FakePlay] " .. tostring(msg))
    else
        print("[FakePlay][ERR] " .. tostring(msg))
    end
end

local function path_join(...)
    local parts = { ... }
    if ok_fs and fs and fs.join then
        return fs.join((table.unpack or unpack)(parts))
    end
    return table.concat(parts, SEP)
end

local function file_exists(path)
    if ok_fs and fs and fs.exists then
        return fs.exists(path)
    end
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function ensure_dir(dir)
    if ok_fs and fs and fs.create_directories then
        pcall(fs.create_directories, dir)
        return
    end
    if IS_WINDOWS then
        os.execute('mkdir "' .. dir .. '" >NUL 2>&1')
    else
        os.execute('mkdir -p "' .. dir .. '" >/dev/null 2>&1')
    end
end

local function shell_quote(str)
    if IS_WINDOWS then
        return '"' .. tostring(str):gsub('"', '\\"') .. '"'
    else
        return "'" .. tostring(str):gsub("'", "'\\''") .. "'"
    end
end

-- Windows FFI declarations for windowless process launching & PID lookup.
local win_ffi_ready = false
if IS_WINDOWS and ok_ffi and ffi then
    local ok_def = pcall(function()
        ffi.cdef([[
            typedef unsigned long DWORD;
            typedef int BOOL;
            typedef void* HANDLE;
            typedef void* LPVOID;
            typedef const char* LPCSTR;
            typedef char* LPSTR;
            typedef unsigned short WORD;
            typedef unsigned char BYTE;

            typedef struct {
                DWORD  cb;
                LPSTR  lpReserved;
                LPSTR  lpDesktop;
                LPSTR  lpTitle;
                DWORD  dwX;
                DWORD  dwY;
                DWORD  dwXSize;
                DWORD  dwYSize;
                DWORD  dwXCountChars;
                DWORD  dwYCountChars;
                DWORD  dwFillAttribute;
                DWORD  dwFlags;
                WORD   wShowWindow;
                WORD   cbReserved2;
                BYTE*  lpReserved2;
                HANDLE hStdInput;
                HANDLE hStdOutput;
                HANDLE hStdError;
            } STARTUPINFOA;

            typedef struct {
                HANDLE hProcess;
                HANDLE hThread;
                DWORD  dwProcessId;
                DWORD  dwThreadId;
            } PROCESS_INFORMATION;

            DWORD GetCurrentProcessId(void);
            BOOL CreateProcessA(
                LPCSTR lpApplicationName,
                LPSTR  lpCommandLine,
                LPVOID lpProcessAttributes,
                LPVOID lpThreadAttributes,
                BOOL   bInheritHandles,
                DWORD  dwCreationFlags,
                LPVOID lpEnvironment,
                LPCSTR lpCurrentDirectory,
                STARTUPINFOA* lpStartupInfo,
                PROCESS_INFORMATION* lpProcessInformation
            );
            DWORD WaitForSingleObject(HANDLE hHandle, DWORD dwMilliseconds);
            BOOL GetExitCodeProcess(HANDLE hProcess, DWORD* lpExitCode);
            BOOL CloseHandle(HANDLE hObject);
            HANDLE OpenProcess(DWORD dwDesiredAccess, BOOL bInheritHandle, DWORD dwProcessId);
            BOOL TerminateProcess(HANDLE hProcess, unsigned int uExitCode);
        ]])
    end)
    win_ffi_ready = ok_def
end

local linux_ffi_ready = false
if (not IS_WINDOWS) and ok_ffi and ffi then
    local ok_def = pcall(function()
        ffi.cdef([[
            int getpid(void);
            int kill(int pid, int sig);
        ]])
    end)
    linux_ffi_ready = ok_def
end

local function get_current_pid()
    if IS_WINDOWS and win_ffi_ready then
        return tonumber(ffi.C.GetCurrentProcessId()) or 0
    elseif (not IS_WINDOWS) and linux_ffi_ready then
        return tonumber(ffi.C.getpid()) or 0
    end
    return 0
end

local function win_spawn_hidden(cmd_line, wait_ms)
    if not win_ffi_ready then
        return false, 0, "Windows FFI is unavailable"
    end
    local si = ffi.new("STARTUPINFOA")
    si.cb = ffi.sizeof("STARTUPINFOA")
    local pi = ffi.new("PROCESS_INFORMATION")

    -- CREATE_NO_WINDOW (0x08000000) prevents any console flash.
    local CREATE_NO_WINDOW = 0x08000000
    local buf = ffi.new("char[?]", #cmd_line + 1, cmd_line)

    local ok = ffi.C.CreateProcessA(
        nil,
        buf,
        nil,
        nil,
        0,
        CREATE_NO_WINDOW,
        nil,
        nil,
        si,
        pi
    )

    if ok == 0 then
        return false, 0, "CreateProcessA failed"
    end

    local pid = tonumber(pi.dwProcessId) or 0
    if wait_ms and wait_ms > 0 then
        ffi.C.WaitForSingleObject(pi.hProcess, wait_ms)
        local exit_code = ffi.new("DWORD[1]")
        ffi.C.GetExitCodeProcess(pi.hProcess, exit_code)
        ffi.C.CloseHandle(pi.hThread)
        ffi.C.CloseHandle(pi.hProcess)
        return exit_code[0] == 0, pid, "exit=" .. tostring(exit_code[0])
    end

    ffi.C.CloseHandle(pi.hThread)
    ffi.C.CloseHandle(pi.hProcess)
    return true, pid, nil
end

local function is_pid_alive(pid)
    if not pid or pid <= 0 then
        return false
    end
    if IS_WINDOWS and win_ffi_ready then
        local PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        local STILL_ACTIVE = 259
        local h = ffi.C.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid)
        if h == nil then
            return false
        end
        local code = ffi.new("DWORD[1]")
        local ok = ffi.C.GetExitCodeProcess(h, code)
        ffi.C.CloseHandle(h)
        return ok ~= 0 and code[0] == STILL_ACTIVE
    elseif (not IS_WINDOWS) and linux_ffi_ready then
        return ffi.C.kill(pid, 0) == 0
    end
    return true
end

-- Runtime state
local state = {
    steam_path = "",
    plugin_dir = "",
    runtime_dir = "",
    active = {}, -- [appid_str] = { appid = number, name = string, started_at = number, stop_file = string, pid = number }
    settings = {
        auto_stop_on_real_launch = true,
        block_if_really_running = true,
    },
}

local function detect_paths()
    local ok_steam, sp = pcall(millennium.steam_path)
    if ok_steam and sp and sp ~= "" then
        state.steam_path = sp
    elseif IS_WINDOWS then
        state.steam_path = "C:\\Program Files (x86)\\Steam"
    else
        state.steam_path = (os.getenv("HOME") or "") .. "/.local/share/Steam"
    end

    -- Resolve plugin directory (where resources/ lives).
    local src = debug.getinfo(1, "S").source
    if src and src:sub(1, 1) == "@" then
        local file_path = src:sub(2)
        -- Strip /backend/main.lua or \backend\main.lua
        local dir = file_path:match("^(.*)[/\\]backend[/\\][^/\\]+$")
        if dir and dir ~= "" then
            state.plugin_dir = dir
        end
    end

    if state.plugin_dir == "" then
        local ok_mp, mp = pcall(millennium.get_install_path)
        if ok_mp and mp and mp ~= "" then
            state.plugin_dir = path_join(mp, "plugins", "com.user.fake-play")
        else
            state.plugin_dir = "."
        end
    end

    local tmp_base = os.getenv("TEMP") or os.getenv("TMP") or os.getenv("XDG_RUNTIME_DIR") or "/tmp"
    state.runtime_dir = path_join(tmp_base, "millennium-fake-play")
    ensure_dir(state.runtime_dir)
end

local function load_settings()
    local cfg_path = path_join(state.runtime_dir, "settings.json")
    local f = io.open(cfg_path, "r")
    if not f then
        return
    end
    local raw = f:read("*a")
    f:close()
    local ok, decoded = pcall(cjson.decode, raw)
    if ok and type(decoded) == "table" then
        if type(decoded.auto_stop_on_real_launch) == "boolean" then
            state.settings.auto_stop_on_real_launch = decoded.auto_stop_on_real_launch
        end
        if type(decoded.block_if_really_running) == "boolean" then
            state.settings.block_if_really_running = decoded.block_if_really_running
        end
    end
end

local function save_settings()
    local cfg_path = path_join(state.runtime_dir, "settings.json")
    local f = io.open(cfg_path, "w")
    if f then
        f:write(cjson.encode(state.settings))
        f:close()
    end
end


local EMBEDDED_WIN_HELPER_CS = [=====[
// Minimal, zero-dependency Windows Steamworks IPC idle helper.
// Compiled automatically on first run via built-in .NET Framework csc.exe.
// Connects to the running Steam client via steamclient64.dll and holds an
// In-Game session for the specified AppID until the stop-file is removed
// or the Steam parent process exits.

using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

namespace SteamIdleHelper
{
    internal static class Native
    {
        public const uint LOAD_WITH_ALTERED_SEARCH_PATH = 0x00000008;

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern IntPtr LoadLibraryExW(string lpFileName, IntPtr hFile, uint dwFlags);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Ansi)]
        public static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool FreeLibrary(IntPtr hModule);

        [UnmanagedFunctionPointer(CallingConvention.Cdecl, CharSet = CharSet.Ansi)]
        public delegate IntPtr CreateInterfaceFn(string pName, out int pReturnCode);

        // ISteamClient vtable slots (stable across SteamClient017..021):
        // 0: HSteamPipe CreateSteamPipe()
        // 1: bool BReleaseSteamPipe(HSteamPipe hSteamPipe)
        // 2: HSteamUser ConnectToGlobalUser(HSteamPipe hSteamPipe)
        // 3: HSteamUser CreateLocalUser(HSteamPipe *phSteamPipe, EAccountType eAccountType)
        // 4: void ReleaseUser(HSteamPipe hSteamPipe, HSteamUser hUser)
        [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
        public delegate int CreateSteamPipeFn(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
        [return: MarshalAs(UnmanagedType.I1)]
        public delegate bool BReleaseSteamPipeFn(IntPtr self, int hSteamPipe);

        [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
        public delegate int ConnectToGlobalUserFn(IntPtr self, int hSteamPipe);

        [UnmanagedFunctionPointer(CallingConvention.ThisCall)]
        public delegate void ReleaseUserFn(IntPtr self, int hSteamPipe, int hUser);
    }

    internal static class Program
    {
        private static readonly string[] InterfaceVersions =
        {
            "SteamClient021",
            "SteamClient020",
            "SteamClient019",
            "SteamClient018",
            "SteamClient017"
        };

        private static bool IsProcessAlive(int pid)
        {
            if (pid <= 0) return true;
            try
            {
                using (var p = Process.GetProcessById(pid))
                {
                    return !p.HasExited;
                }
            }
            catch
            {
                return false;
            }
        }

        private static T GetVTableDelegate<T>(IntPtr objPtr, int index) where T : class
        {
            IntPtr vtable = Marshal.ReadIntPtr(objPtr);
            IntPtr fnPtr = Marshal.ReadIntPtr(vtable, index * IntPtr.Size);
            return Marshal.GetDelegateForFunctionPointer(fnPtr, typeof(T)) as T;
        }

        private static int Main(string[] args)
        {
            if (args.Length < 3)
            {
                Console.Error.WriteLine("Usage: steam_idle_helper.exe <appid> <steam_path> <stop_file> [parent_pid]");
                return 2;
            }

            string appId = args[0].Trim();
            string steamPath = args[1].Trim();
            string stopFile = args[2].Trim();
            int parentPid = 0;
            if (args.Length >= 4)
            {
                int.TryParse(args[3], out parentPid);
            }

            // Steamclient reads SteamAppId / SteamGameId from process environment during IPC handshake.
            Environment.SetEnvironmentVariable("SteamAppId", appId);
            Environment.SetEnvironmentVariable("SteamGameId", appId);

            string dllName = Environment.Is64BitProcess ? "steamclient64.dll" : "steamclient.dll";
            string dllPath = Path.Combine(steamPath, dllName);
            if (!File.Exists(dllPath))
            {
                Console.Error.WriteLine("Could not find " + dllPath);
                return 3;
            }

            IntPtr module = Native.LoadLibraryExW(dllPath, IntPtr.Zero, Native.LOAD_WITH_ALTERED_SEARCH_PATH);
            if (module == IntPtr.Zero)
            {
                Console.Error.WriteLine("LoadLibraryExW failed with error " + Marshal.GetLastWin32Error());
                return 4;
            }

            IntPtr clientPtr = IntPtr.Zero;
            int pipe = 0;
            int user = 0;

            try
            {
                IntPtr createInterfacePtr = Native.GetProcAddress(module, "CreateInterface");
                if (createInterfacePtr == IntPtr.Zero)
                {
                    Console.Error.WriteLine("CreateInterface export not found.");
                    return 5;
                }

                var createInterface = (Native.CreateInterfaceFn)Marshal.GetDelegateForFunctionPointer(
                    createInterfacePtr, typeof(Native.CreateInterfaceFn));

                foreach (string ver in InterfaceVersions)
                {
                    int rc;
                    clientPtr = createInterface(ver, out rc);
                    if (clientPtr != IntPtr.Zero)
                        break;
                }

                if (clientPtr == IntPtr.Zero)
                {
                    Console.Error.WriteLine("Failed to acquire ISteamClient interface.");
                    return 6;
                }

                var createPipe = GetVTableDelegate<Native.CreateSteamPipeFn>(clientPtr, 0);
                var releasePipe = GetVTableDelegate<Native.BReleaseSteamPipeFn>(clientPtr, 1);
                var connectUser = GetVTableDelegate<Native.ConnectToGlobalUserFn>(clientPtr, 2);
                var releaseUser = GetVTableDelegate<Native.ReleaseUserFn>(clientPtr, 4);

                pipe = createPipe(clientPtr);
                if (pipe == 0)
                {
                    Console.Error.WriteLine("CreateSteamPipe returned 0.");
                    return 7;
                }

                user = connectUser(clientPtr, pipe);
                if (user == 0)
                {
                    Console.Error.WriteLine("ConnectToGlobalUser returned 0 (is Steam running and logged in?).");
                    releasePipe(clientPtr, pipe);
                    return 8;
                }

                // Write our PID into the stop-file so the Lua backend can verify liveness if needed.
                try
                {
                    File.WriteAllText(stopFile, Process.GetCurrentProcess().Id.ToString());
                }
                catch { }

                // Hold the session cleanly until the stop-file is deleted or Steam exits.
                while (File.Exists(stopFile) && IsProcessAlive(parentPid))
                {
                    Thread.Sleep(250);
                }

                releaseUser(clientPtr, pipe, user);
                releasePipe(clientPtr, pipe);
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("Helper error: " + ex.Message);
                return 9;
            }
            finally
            {
                if (module != IntPtr.Zero)
                {
                    Native.FreeLibrary(module);
                }
            }
        }
    }
}
]=====]

local EMBEDDED_LINUX_HELPER_PY = [=====[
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
]=====]

local function ensure_windows_helper_exe()
    local exe_path = path_join(state.runtime_dir, "steam_idle_helper.exe")
    if file_exists(exe_path) then
        return exe_path, nil
    end

    local cs_path = path_join(state.plugin_dir, "resources", "steam_idle_helper.cs")
    if not file_exists(cs_path) then
        cs_path = path_join(state.runtime_dir, "steam_idle_helper.cs")
        local f = io.open(cs_path, "w")
        if not f then
            return nil, "Cannot write embedded helper source to: " .. cs_path
        end
        f:write(EMBEDDED_WIN_HELPER_CS)
        f:close()
    end

    local win_dir = os.getenv("WINDIR") or "C:\\Windows"
    local csc_candidates = {
        path_join(win_dir, "Microsoft.NET", "Framework64", "v4.0.30319", "csc.exe"),
        path_join(win_dir, "Microsoft.NET", "Framework", "v4.0.30319", "csc.exe"),
    }

    local csc = nil
    for _, candidate in ipairs(csc_candidates) do
        if file_exists(candidate) then
            csc = candidate
            break
        end
    end

    if not csc then
        return nil, "Could not find .NET Framework csc.exe to build Windows helper."
    end

    local cmd = string.format(
        '%s /nologo /optimize+ /platform:x64 /target:winexe /out:%s %s',
        shell_quote(csc),
        shell_quote(exe_path),
        shell_quote(cs_path)
    )
    local ok, _, err = win_spawn_hidden(cmd, 15000)
    if not ok or not file_exists(exe_path) then
        return nil, "Failed to compile Windows helper (" .. tostring(err) .. ")"
    end

    return exe_path, nil
end

local function prune_dead()
    for key, entry in pairs(state.active) do
        local still_marked = file_exists(entry.stop_file)
        if not still_marked then
            state.active[key] = nil
        else
            -- Refresh PID from stop_file if helper wrote it
            if (not entry.pid or entry.pid == 0) then
                local f = io.open(entry.stop_file, "r")
                if f then
                    local txt = f:read("*a")
                    f:close()
                    local parsed = tonumber((txt or ""):match("%d+"))
                    if parsed then
                        entry.pid = parsed
                    end
                end
            end
            if entry.pid and entry.pid > 0 and (os.time() - entry.started_at > 2) and not is_pid_alive(entry.pid) then
                os.remove(entry.stop_file)
                state.active[key] = nil
            end
        end
    end
end

local function serialize_active()
    prune_dead()
    local list = {}
    for _, entry in pairs(state.active) do
        table.insert(list, {
            appid = entry.appid,
            name = entry.name,
            started_at = entry.started_at,
            pid = entry.pid or 0,
        })
    end
    table.sort(list, function(a, b)
        return a.started_at < b.started_at
    end)
    return list
end

-- ============================================================================
-- RPC Functions (callable from frontend)
-- ============================================================================

local function parse_args(args)
    if type(args) == "table" then
        return args
    elseif type(args) == "string" then
        local ok, decoded = pcall(cjson.decode, args)
        if ok and type(decoded) == "table" then
            return decoded
        end
        return { appid = tonumber(args) }
    elseif type(args) == "number" then
        return { appid = args }
    end
    return {}
end

---@ffi
---@param args table
---@return string
function start_simulation(args)
    local parsed = parse_args(args)
    local appid = parsed.appid or parsed[1]
    local name = parsed.name or parsed[2]
    local id_num = tonumber(appid)
    if not id_num or id_num <= 0 then
        local diag = "Invalid AppID (raw=" .. type(args) .. ":" .. tostring(args) .. ")"
        log_error(diag)
        return cjson.encode({ ok = false, error = diag, active = serialize_active() })
    end
    local key = tostring(math.floor(id_num))
    prune_dead()

    if state.active[key] then
        return cjson.encode({ ok = true, active = serialize_active() })
    end

    local stop_file = path_join(state.runtime_dir, "run_" .. key .. ".lock")
    local lf = io.open(stop_file, "w")
    if not lf then
        return cjson.encode({ ok = false, error = "Cannot create lock file: " .. stop_file, active = serialize_active() })
    end
    lf:write("starting")
    lf:close()

    local parent_pid = get_current_pid()
    local spawned_pid = 0

    if IS_WINDOWS then
        local exe_path, err = ensure_windows_helper_exe()
        if not exe_path then
            os.remove(stop_file)
            log_error(err)
            return cjson.encode({ ok = false, error = err, active = serialize_active() })
        end

        local cmd = string.format(
            "%s %s %s %s %d",
            shell_quote(exe_path),
            key,
            shell_quote(state.steam_path),
            shell_quote(stop_file),
            parent_pid
        )
        local ok, pid, spawn_err = win_spawn_hidden(cmd, 0)
        if not ok then
            os.remove(stop_file)
            log_error("Failed to start helper: " .. tostring(spawn_err))
            return cjson.encode({ ok = false, error = tostring(spawn_err), active = serialize_active() })
        end
        spawned_pid = pid
    else
        local py_helper = path_join(state.plugin_dir, "resources", "steam_idle_helper.py")
        if not file_exists(py_helper) then
            py_helper = path_join(state.runtime_dir, "steam_idle_helper.py")
            local f = io.open(py_helper, "w")
            if not f then
                os.remove(stop_file)
                local err = "Cannot write embedded Linux helper to: " .. py_helper
                log_error(err)
                return cjson.encode({ ok = false, error = err, active = serialize_active() })
            end
            f:write(EMBEDDED_LINUX_HELPER_PY)
            f:close()
        end

        local helper_args = string.format(
            "python3 %s %s %s %s %d",
            shell_quote(py_helper),
            key,
            shell_quote(state.steam_path),
            shell_quote(stop_file),
            parent_pid
        )

        -- Inside Steam's Linux Runtime container, route through steam-runtime-launch-client --host if available.
        local cmd = string.format(
            '(command -v steam-runtime-launch-client >/dev/null 2>&1 && nohup steam-runtime-launch-client --host -- %s >/dev/null 2>&1 & ) || (nohup %s >/dev/null 2>&1 &)',
            helper_args,
            helper_args
        )
        os.execute(cmd)
    end

    state.active[key] = {
        appid = math.floor(id_num),
        name = (name and name ~= "") and tostring(name) or ("App " .. key),
        started_at = os.time(),
        stop_file = stop_file,
        pid = spawned_pid,
    }

    log_info("Started simulation for AppID " .. key .. " (" .. state.active[key].name .. ")")
    return cjson.encode({ ok = true, active = serialize_active() })
end

---@ffi
---@param args table
---@return string
function stop_simulation(args)
    local parsed = parse_args(args)
    local id_num = tonumber(parsed.appid or parsed[1])
    if not id_num then
        local diag = "Invalid AppID (raw=" .. type(args) .. ":" .. tostring(args) .. ")"
        log_error(diag)
        return cjson.encode({ ok = false, error = diag, active = serialize_active() })
    end
    local key = tostring(math.floor(id_num))
    local entry = state.active[key]

    if entry then
        -- Deleting the stop_file signals the helper to call ReleaseUser + BReleaseSteamPipe and exit cleanly.
        os.remove(entry.stop_file)
        state.active[key] = nil
        log_info("Stopped simulation for AppID " .. key)
    else
        -- Clean up any leftover lock file just in case.
        os.remove(path_join(state.runtime_dir, "run_" .. key .. ".lock"))
    end

    return cjson.encode({ ok = true, active = serialize_active() })
end

---@ffi
---@return string
function stop_all_simulations()
    local keys = {}
    for key in pairs(state.active) do
        table.insert(keys, key)
    end
    for _, key in ipairs(keys) do
        local entry = state.active[key]
        if entry then
            os.remove(entry.stop_file)
            state.active[key] = nil
        end
    end
    log_info("Stopped all active simulations (" .. tostring(#keys) .. ")")
    return cjson.encode({ ok = true, active = {} })
end

---@ffi
---@return string
function get_active_simulations()
    return cjson.encode({ ok = true, active = serialize_active() })
end

---@ffi
---@return string
function get_settings()
    return cjson.encode(state.settings)
end

---@ffi
---@param args table
---@return string
function set_settings(args)
    local decoded = parse_args(args)
    if type(decoded) == "table" then
        if type(decoded.auto_stop_on_real_launch) == "boolean" then
            state.settings.auto_stop_on_real_launch = decoded.auto_stop_on_real_launch
        end
        if type(decoded.block_if_really_running) == "boolean" then
            state.settings.block_if_really_running = decoded.block_if_really_running
        end
        save_settings()
    end
    return cjson.encode(state.settings)
end

-- ============================================================================
-- Lifecycle Hooks
-- ============================================================================

local function on_load()
    detect_paths()
    load_settings()

    -- Remove any stale lock files from a previous unexpected Steam crash.
    if IS_WINDOWS then
        os.execute('del /Q "' .. path_join(state.runtime_dir, "run_*.lock") .. '" >NUL 2>&1')
    else
        os.execute('rm -f ' .. shell_quote(state.runtime_dir) .. '/run_*.lock >/dev/null 2>&1')
    end

    log_info("Loaded (OS=" .. (IS_WINDOWS and "Windows" or "Linux") .. ", Steam=" .. state.steam_path .. ")")
    millennium.ready()
end

local function on_unload()
    stop_all_simulations()
    log_info("Unloaded and cleaned up all simulated games.")
end

return {
    on_load = on_load,
    on_unload = on_unload,
    start_simulation = start_simulation,
    stop_simulation = stop_simulation,
    stop_all_simulations = stop_all_simulations,
    get_active_simulations = get_active_simulations,
    get_settings = get_settings,
    set_settings = set_settings,
}
