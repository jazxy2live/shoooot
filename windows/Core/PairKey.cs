using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Shoooot;

/// <summary>The secret a computer shares with its phones. Everything else derives from it; see PROTOCOL.md.</summary>
sealed class PairKey
{
    public byte[] Bytes { get; }
    private readonly byte[] sealKey;
    /// <summary>Says where a phone on another network can call this PC.</summary>
    public byte[] FarSecret { get; }
    /// <summary>Gets it past the door when it does.</summary>
    public byte[] FarPass { get; }

    public PairKey(byte[] bytes)
    {
        if (bytes.Length != 32) throw new ArgumentException("A pair key is 32 bytes");
        Bytes = bytes;
        sealKey = Derive("seal", 32);
        FarSecret = Derive("far", 32);
        FarPass = Derive("far-pass", 32);
    }

    public static PairKey Create() => new(RandomBytes(32));

    public static byte[] RandomBytes(int count)
    {
        var bytes = new byte[count];
        using var random = RandomNumberGenerator.Create();
        random.GetBytes(bytes);
        return bytes;
    }

    /// <summary>HKDF-SHA256 with an empty salt. One block is all we ever need.</summary>
    private byte[] Derive(string info, int length)
    {
        using var extract = new HMACSHA256(new byte[32]);
        using var expand = new HMACSHA256(extract.ComputeHash(Bytes));
        var label = Encoding.UTF8.GetBytes("shoooot/v1/" + info).Concat(new byte[] { 1 }).ToArray();
        return expand.ComputeHash(label).Take(length).ToArray();
    }

    public byte[] Seal(byte[] plain, string purpose, string context)
    {
        var nonce = RandomBytes(12);
        var (cipher, tag) = AesGcm.Encrypt(sealKey, nonce, plain, Label(purpose, context));
        var box = new byte[12 + cipher.Length + 16];
        Buffer.BlockCopy(nonce, 0, box, 0, 12);
        Buffer.BlockCopy(cipher, 0, box, 12, cipher.Length);
        Buffer.BlockCopy(tag, 0, box, 12 + cipher.Length, 16);
        return box;
    }

    public byte[] Open(byte[] box, string purpose, string context)
    {
        if (box.Length < 28) throw new CryptographicException("Too short to be a sealed box");
        var nonce = new byte[12];
        var tag = new byte[16];
        var cipher = new byte[box.Length - 28];
        Buffer.BlockCopy(box, 0, nonce, 0, 12);
        Buffer.BlockCopy(box, 12, cipher, 0, cipher.Length);
        Buffer.BlockCopy(box, box.Length - 16, tag, 0, 16);
        return AesGcm.Decrypt(sealKey, nonce, cipher, tag, Label(purpose, context));
    }

    private static byte[] Label(string purpose, string context) => Encoding.UTF8.GetBytes($"shoooot/v1/{purpose}/{context}");

    /// <summary>
    /// The address in the QR code. It has a page for installing the app: the one on the website, or this
    /// computer's own if there's no site. The key is after the #, which browsers never send.
    /// </summary>
    public string PairLink(string name, IReadOnlyList<string> hosts, int port, string? site = null)
    {
        var key = Convert.ToBase64String(Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        return $"{site ?? $"http://{hosts[0]}:{port}/"}#v=1&k={key}&h={Encode(string.Join(",", hosts))}&p={port}&n={Encode(name)}";
    }

    private static string Encode(string text) => Uri.EscapeDataString(text).Replace("!", "%21").Replace("'", "%27")
        .Replace("(", "%28").Replace(")", "%29").Replace("*", "%2A");
}

/// <summary>AES-256-GCM from Windows itself. .NET Framework has no class for it.</summary>
static class AesGcm
{
    private static readonly IntPtr algorithm = OpenAlgorithm();

    private static IntPtr OpenAlgorithm()
    {
        Check(BCryptOpenAlgorithmProvider(out var handle, "AES", null, 0));
        var mode = Encoding.Unicode.GetBytes("ChainingModeGCM\0");
        Check(BCryptSetProperty(handle, "ChainingMode", mode, mode.Length, 0));
        return handle;
    }

    public static (byte[] cipher, byte[] tag) Encrypt(byte[] key, byte[] nonce, byte[] plain, byte[] label)
    {
        var cipher = new byte[plain.Length];
        var tag = new byte[16];
        Check(Run(key, nonce, plain, cipher, tag, label, encrypt: true));
        return (cipher, tag);
    }

    public static byte[] Decrypt(byte[] key, byte[] nonce, byte[] cipher, byte[] tag, byte[] label)
    {
        var plain = new byte[cipher.Length];
        if (Run(key, nonce, cipher, plain, tag, label, encrypt: false) != 0) throw new CryptographicException("Not sealed with this key");
        return plain;
    }

    private static int Run(byte[] key, byte[] nonce, byte[] input, byte[] output, byte[] tag, byte[] label, bool encrypt)
    {
        Check(BCryptGenerateSymmetricKey(algorithm, out var handle, IntPtr.Zero, 0, key, key.Length, 0));
        var pins = new[] { nonce, label, tag }.Select(bytes => GCHandle.Alloc(bytes, GCHandleType.Pinned)).ToArray();
        try
        {
            var info = new AuthInfo
            {
                cbSize = Marshal.SizeOf(typeof(AuthInfo)), dwInfoVersion = 1,
                pbNonce = pins[0].AddrOfPinnedObject(), cbNonce = nonce.Length,
                pbAuthData = pins[1].AddrOfPinnedObject(), cbAuthData = label.Length,
                pbTag = pins[2].AddrOfPinnedObject(), cbTag = tag.Length,
            };
            return encrypt
                ? BCryptEncrypt(handle, input, input.Length, ref info, null, 0, output, output.Length, out _, 0)
                : BCryptDecrypt(handle, input, input.Length, ref info, null, 0, output, output.Length, out _, 0);
        }
        finally
        {
            foreach (var pin in pins) pin.Free();
            BCryptDestroyKey(handle);
        }
    }

    private static void Check(int status)
    {
        if (status != 0) throw new Win32Exception(status, $"Windows cryptography failed (0x{status:X8})");
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct AuthInfo
    {
        public int cbSize, dwInfoVersion;
        public IntPtr pbNonce; public int cbNonce;
        public IntPtr pbAuthData; public int cbAuthData;
        public IntPtr pbTag; public int cbTag;
        public IntPtr pbMacContext; public int cbMacContext;
        public int cbAAD;
        public long cbData;
        public int dwFlags;
    }

    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)] private static extern int BCryptOpenAlgorithmProvider(out IntPtr handle, string id, string? provider, int flags);
    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)] private static extern int BCryptSetProperty(IntPtr handle, string property, byte[] value, int size, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptGenerateSymmetricKey(IntPtr algorithm, out IntPtr key, IntPtr work, int workSize, byte[] secret, int secretSize, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptEncrypt(IntPtr key, byte[] input, int inputSize, ref AuthInfo info, byte[]? iv, int ivSize, byte[] output, int outputSize, out int written, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptDecrypt(IntPtr key, byte[] input, int inputSize, ref AuthInfo info, byte[]? iv, int ivSize, byte[] output, int outputSize, out int written, int flags);
    [DllImport("bcrypt.dll")] private static extern int BCryptDestroyKey(IntPtr key);
}
