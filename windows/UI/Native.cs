using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Interop;

namespace Shoooot;

/// <summary>A hidden window that hears about shortcuts and the clipboard.</summary>
sealed class Ears : IDisposable
{
    private const int HotKeyMessage = 0x0312, ClipboardMessage = 0x031D;
    private const uint Alt = 1, Control = 2, NoRepeat = 0x4000;

    private readonly HwndSource window = new(new HwndSourceParameters("Shoooot") { ParentWindow = new IntPtr(-3) });
    private readonly Dictionary<int, Action> shortcuts = new();

    public event Action? Copied;

    public Ears()
    {
        window.AddHook(Hear);
        AddClipboardFormatListener(window.Handle);
    }

    /// <summary>Registers Alt and a number, or Ctrl+Alt if something else has that. Returns what it became, if anything.</summary>
    public string? Register(char digit, Action action)
    {
        var id = shortcuts.Count + 1;
        foreach (var (modifiers, label) in new[] { (Alt, "Alt+"), (Alt | Control, "Ctrl+Alt+") })
        {
            if (!RegisterHotKey(window.Handle, id, modifiers | NoRepeat, digit)) continue;
            shortcuts[id] = action;
            return label + digit;
        }
        return null;
    }

    private IntPtr Hear(IntPtr handle, int message, IntPtr wide, IntPtr low, ref bool handled)
    {
        if (message == HotKeyMessage && shortcuts.TryGetValue(wide.ToInt32(), out var action)) { handled = true; action(); }
        if (message == ClipboardMessage) Copied?.Invoke();
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        RemoveClipboardFormatListener(window.Handle);
        foreach (var id in shortcuts.Keys) UnregisterHotKey(window.Handle, id);
        window.Dispose();
    }

    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr window, int id);
    [DllImport("user32.dll")] private static extern bool AddClipboardFormatListener(IntPtr window);
    [DllImport("user32.dll")] private static extern bool RemoveClipboardFormatListener(IntPtr window);
}

static class Native
{
    /// <summary>Keeps a window from ever taking the keyboard, and out of Alt+Tab.</summary>
    public static void NeverActivate(Window window)
    {
        const int extendedStyle = -20, noActivate = 0x08000000, toolWindow = 0x80;
        var handle = new WindowInteropHelper(window).Handle;
        SetWindowLong(handle, extendedStyle, GetWindowLong(handle, extendedStyle) | noActivate | toolWindow);
    }

    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr window, int index, int value);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder name, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string? type, string? title);

    public static string ClassOf(IntPtr window)
    {
        var name = new StringBuilder(128);
        GetClassName(window, name, name.Capacity);
        return name.ToString();
    }

    /// <summary>The clipboard belongs to whoever opened it last, so it's sometimes busy for a moment.</summary>
    public static T? WithClipboard<T>(Func<T> work)
    {
        for (var tries = 0; ; tries++)
        {
            try { return work(); }
            catch (COMException) when (tries < 8) { System.Threading.Thread.Sleep(30); }
            catch (COMException) { return default; }
        }
    }
}

/// <summary>The files picked in File Explorer or on the desktop, if that's what you're looking at.</summary>
static class ExplorerSelection
{
    public static List<string>? Files()
    {
        var front = Native.GetForegroundWindow();
        var type = Native.ClassOf(front);
        // A folder that was just minimised still counts as the one in front, though nobody can see it.
        if (type is not ("CabinetWClass" or "Progman" or "WorkerW") || Native.IsIconic(front)) return null;
        try
        {
            dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
            dynamic windows = shell.Windows();
            dynamic? view = null;
            if (type == "CabinetWClass")
            {
                // Tabs share one window. The one in front comes first among its children.
                var tab = Native.FindWindowEx(front, IntPtr.Zero, "ShellTabWindowClass", null);
                for (var i = 0; i < windows.Count; i++)
                {
                    dynamic window = windows.Item(i);
                    if (window == null || new IntPtr((long)window.HWND) != front) continue;
                    if (tab == IntPtr.Zero || TabOf((object)window) == tab) { view = window; break; }
                }
            }
            else
            {
                object place = 0, none = Type.Missing;
                int handle = 0;
                view = windows.FindWindowSW(ref place, ref none, 8, ref handle, 1);
            }
            if (view == null) return null;
            var files = new List<string>();
            foreach (dynamic item in view.Document.SelectedItems()) files.Add((string)item.Path);
            return files.Count > 0 ? files : null;
        }
        catch (Exception e) when (e is COMException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException or InvalidCastException or ArgumentException)
        {
            return null;
        }
    }

    private static IntPtr TabOf(object window)
    {
        var service = new Guid("4C96BE40-915C-11CF-99D3-00AA004AE837");
        var kind = new Guid("000214E2-0000-0000-C000-000000000046");
        if (window is not IServiceProvider provider || provider.QueryService(ref service, ref kind, out var browser) != 0) return IntPtr.Zero;
        return browser is IOleWindow tab && tab.GetWindow(out var handle) == 0 ? handle : IntPtr.Zero;
    }

    [ComImport, Guid("6D5140C1-7436-11CE-8034-00AA006009FA"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IServiceProvider
    {
        [PreserveSig] int QueryService(ref Guid service, ref Guid kind, [MarshalAs(UnmanagedType.IUnknown)] out object result);
    }

    [ComImport, Guid("00000114-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IOleWindow
    {
        [PreserveSig] int GetWindow(out IntPtr handle);
    }
}

/// <summary>Something to send to the phone, taken from a drop or the clipboard.</summary>
static class Parcel
{
    public const int MaxFile = 10 * 1024 * 1024;

    public sealed class Refusal : Exception
    {
        public Refusal(string words) : base(words) { }
    }

    /// <summary>One loader for each thing, so that a big pile of files isn't in memory all at once.</summary>
    public static List<Func<(Meta meta, byte[]? file)>> Unpack(IDataObject data)
    {
        if (data.GetDataPresent(DataFormats.FileDrop) && data.GetData(DataFormats.FileDrop) is string[] files && files.Length > 0) return Files(files);
        if (data.GetData(DataFormats.UnicodeText) is string text && text.Trim() != "")
        {
            var isLink = System.Text.RegularExpressions.Regex.IsMatch(text.Trim(), @"^https?://\S+$");
            if (!isLink && Encoding.UTF8.GetByteCount(text) > 256 * 1024)
                return One(Describe("file", "Text.txt", "text/plain", Encoding.UTF8.GetBytes(text)));
            var meta = Describe(isLink ? "link" : "text", "", "text/plain", Array.Empty<byte>()).meta;
            meta.text = isLink ? text.Trim() : text;
            meta.size = meta.text.Length;
            return One((meta, null));
        }
        if (data.GetDataPresent("PNG") && data.GetData("PNG") is MemoryStream png) return One(Picture(png.ToArray()));
        if (data.GetDataPresent(DataFormats.Bitmap) && data.GetData(DataFormats.Bitmap) is System.Windows.Media.Imaging.BitmapSource bitmap)
        {
            var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder();
            encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(bitmap));
            using var stream = new MemoryStream();
            encoder.Save(stream);
            return One(Picture(stream.ToArray()));
        }
        throw new Refusal("Copy something first.");
    }

    public static List<Func<(Meta, byte[]?)>> Files(IEnumerable<string> paths) =>
        paths.Select(path => (Func<(Meta, byte[]?)>)(() =>
        {
            if (Directory.Exists(path)) throw new Refusal("I can't carry folders. Zip it first.");
            if (new FileInfo(path).Length > MaxFile) throw new Refusal("Over 10 MB. That's too heavy for me.");
            var extension = Path.GetExtension(path).ToLowerInvariant();
            var mime = extension switch
            {
                ".png" => "image/png", ".jpg" or ".jpeg" => "image/jpeg", ".gif" => "image/gif", ".webp" => "image/webp", ".bmp" => "image/bmp",
                ".heic" => "image/heic", ".pdf" => "application/pdf", ".txt" => "text/plain", ".mp4" => "video/mp4", ".zip" => "application/zip",
                _ => "application/octet-stream",
            };
            return Describe(mime.StartsWith("image/") ? "image" : "file", Path.GetFileName(path), mime, File.ReadAllBytes(path));
        })).ToList();

    private static (Meta meta, byte[]? file) Picture(byte[] png) =>
        Describe("image", $"From PC {DateTime.Now:yyyy-MM-dd} at {DateTime.Now:HH.mm.ss}.png", "image/png", png);

    private static (Meta meta, byte[]? file) Describe(string kind, string name, string mime, byte[] file)
    {
        if (file.Length > MaxFile) throw new Refusal("Over 10 MB. That's too heavy for me.");
        return (new Meta
        {
            kind = kind, name = name, mime = mime, size = file.Length, from = Environment.MachineName,
            sentAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
        }, file);
    }

    private static List<Func<(Meta, byte[]?)>> One((Meta, byte[]?) parcel) => new() { () => parcel };

    /// <summary>Puts prints on the clipboard or into a drag: files as files, words as words.</summary>
    public static DataObject Wrap(IEnumerable<Item> items, Func<Item, string> path, bool withPicture = false)
    {
        var data = new DataObject();
        var list = items.Where(item => item.IsReady).ToList();
        var files = new StringCollection();
        files.AddRange(list.Where(item => item.Meta.HasFile()).Select(path).ToArray());
        if (files.Count > 0) data.SetFileDropList(files);
        var words = list.Where(item => !item.Meta.HasFile()).Select(item => item.Meta.text).ToList();
        if (words.Count > 0) data.SetText(string.Join(Environment.NewLine, words), TextDataFormat.UnicodeText);
        if (withPicture && list.Count == 1 && list[0].Meta.kind == "image" && Pictures.Load(path(list[0]), 0) is { } picture) data.SetImage(picture);
        return data;
    }
}
