using System;
using System.Runtime.InteropServices;

namespace Shoooot;

/// <summary>Where phones on other networks come in. The work is done by the bridge in far/.</summary>
sealed class FarDoor
{
    private readonly object turn = new();
    private IntPtr handle;

    private FarDoor(IntPtr handle) => this.handle = handle;

    /// <summary>Passes them on to a port on this PC. Null if it can't, and then there's still Wi-Fi.</summary>
    public static FarDoor? Open(PairKey key, int port)
    {
        try
        {
            var handle = shoooot_far_start(key.FarSecret, key.FarPass, (ushort)port);
            return handle == IntPtr.Zero ? null : new FarDoor(handle);
        }
        // There's none for 32 bit Windows.
        catch (Exception e) when (e is DllNotFoundException or BadImageFormatException or EntryPointNotFoundException) { return null; }
    }

    /// <summary>Whether phones can find it at the moment. Takes a few seconds to say no.</summary>
    public bool IsReachable()
    {
        lock (turn) return handle != IntPtr.Zero && shoooot_far_is_reachable(handle, 4000);
    }

    public void Close()
    {
        lock (turn)
        {
            if (handle != IntPtr.Zero) shoooot_far_stop(handle);
            handle = IntPtr.Zero;
        }
    }

    [DllImport("shoooot_far.dll", CallingConvention = CallingConvention.Cdecl)] private static extern IntPtr shoooot_far_start(byte[] secret, byte[] pass, ushort port);
    [DllImport("shoooot_far.dll", CallingConvention = CallingConvention.Cdecl)] [return: MarshalAs(UnmanagedType.I1)] private static extern bool shoooot_far_is_reachable(IntPtr far, uint milliseconds);
    [DllImport("shoooot_far.dll", CallingConvention = CallingConvention.Cdecl)] private static extern void shoooot_far_stop(IntPtr far);
}
