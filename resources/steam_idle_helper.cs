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
