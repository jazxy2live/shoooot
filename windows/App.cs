using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Windows;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace Shoooot;

static class App
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public sealed class Saved
    {
        public List<string> Phones { get; set; } = new();
    }

    private static readonly string home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Shoooot");
    private static Shelf shelf = null!, outgoing = null!;
    private static Engine engine = null!;
    private static PairKey key = null!;
    private static Road road = null!;
    private static Saved saved = new();
    private static PairWindow? pairing;
    private static Forms.NotifyIcon tray = null!;
    private static string? sendKeys, showKeys;

    [STAThread]
    private static int Main(string[] arguments)
    {
        if (arguments.Length == 2 && arguments[0] == "--check") return Check.Run(arguments[1]);

        // Opening it again brings out the one that's running.
        using var wake = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\Shoooot.Wake", out var isFirst);
        if (!isFirst) { wake.Set(); return 0; }

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try { Start(app, wake); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show(e.Message, "Shoooot can't open its storage");
            return 1;
        }
        app.Run();
        tray.Dispose();
        engine.Stop();
        return 0;
    }

    private static void Start(Application app, EventWaitHandle wake)
    {
        Directory.CreateDirectory(home);
        shelf = new Shelf(Path.Combine(home, "items"));
        outgoing = new Shelf(Path.Combine(home, "outgoing"));
        key = LoadKey();
        try { saved = Json.Read<Saved>(File.ReadAllText(SettingsPath)) ?? new Saved(); }
        catch (Exception e) when (e is IOException or ArgumentException or InvalidOperationException) { }

        road = new Road(shelf, () => engine, () => engine.Phone ?? saved.Phones.LastOrDefault() ?? "your phone", () => saved.Phones.Count > 0 || engine.Phone != null);
        road.PairAsked += ShowPairing;
        road.MenuAsked += () => Menu().Show(Forms.Cursor.Position);
        StartEngine();

        var ears = new Ears();
        ears.Copied += road.NoteCopy;
        showKeys = ears.Register('7', road.Toggle);
        sendKeys = ears.Register('8', road.Call);

        tray = new Forms.NotifyIcon { Icon = new System.Drawing.Icon(Resource("Shoooot.ico"), Forms.SystemInformation.SmallIconSize), Text = "Shoooot", Visible = true };
        tray.MouseUp += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left) road.Toggle();
            if (e.Button == Forms.MouseButtons.Right) tray.ContextMenuStrip = Menu();
        };
        tray.ContextMenuStrip = Menu();
        if (sendKeys == null || showKeys == null)
            tray.ShowBalloonTip(8000, "Shoooot", "Another app is using Alt+7 or Alt+8. Use the star in the taskbar instead.", Forms.ToolTipIcon.Info);

        ThreadPool.RegisterWaitForSingleObject(wake, (_, _) => app.Dispatcher.InvokeAsync(() =>
        {
            if (saved.Phones.Count > 0) road.ShowEverything(); else ShowPairing();
        }), null, -1, false);
        app.DispatcherUnhandledException += (_, e) =>
        {
            File.AppendAllText(Path.Combine(home, "errors.txt"), $"{DateTime.Now:s} {e.Exception}\r\n");
            e.Handled = true;
        };
        if (saved.Phones.Count == 0) ShowPairing();
    }

    private static string SettingsPath => Path.Combine(home, "settings.json");
    private static string KeyPath => Path.Combine(home, "pair.key");

    private static PairKey LoadKey()
    {
        if (File.Exists(KeyPath) && File.ReadAllBytes(KeyPath) is { Length: 32 } bytes) return new PairKey(bytes);
        var fresh = PairKey.Create();
        File.WriteAllBytes(KeyPath, fresh.Bytes);
        return fresh;
    }

    private static void StartEngine()
    {
        var site = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "web");
        engine = new Engine(shelf, outgoing, key, site);
        engine.Incoming += road.Expect;
        engine.Arrived += road.Print;
        engine.NotKept += road.SayNotKept;
        engine.Changed += () => { if (pairing is { IsVisible: true } && engine.Phone == null) pairing.ShowCode(); };
        engine.PhonePaired += name =>
        {
            saved.Phones.Remove(name);
            saved.Phones.Add(name);
            File.WriteAllText(SettingsPath, Json.Write(saved));
            if (pairing is { IsVisible: true }) pairing.ShowWelcome(name);
        };
        engine.Start();
    }

    private static void ShowPairing()
    {
        if (pairing is not { IsVisible: true })
            pairing = new PairWindow(PairingLink, () => engine.IsReachableFromAfar, () => sendKeys ?? "Alt+8", () => showKeys ?? "Alt+7");
        pairing.Show();
        pairing.Activate();
    }

    /// <summary>The setup page that works from any network. Without internet, this PC has one of its own.</summary>
    private const string Site = "https://jazxy2live.github.io/shoooot/app/";

    private static string? PairingLink()
    {
        if (engine.Hosts.Count > 0) return key.PairLink(Environment.MachineName, engine.Hosts, engine.Port, engine.IsReachableFromAfar ? Site : null);
        return engine.IsReachableFromAfar ? key.PairLink(Environment.MachineName, new[] { System.Net.Dns.GetHostName() + ".local" }, engine.Port, Site) : null;
    }

    /// <summary>Forgets every phone, makes a new key, and empties the shelf.</summary>
    private static void ResetPairing()
    {
        var answer = MessageBox.Show("Your phones will be disconnected, and everything they sent will be deleted from this PC.", "Reset pairing?", MessageBoxButton.OKCancel, MessageBoxImage.Warning);
        if (answer != MessageBoxResult.OK) return;
        engine.Stop();
        File.Delete(KeyPath);
        key = LoadKey();
        saved = new Saved();
        File.WriteAllText(SettingsPath, Json.Write(saved));
        shelf.Clear();
        outgoing.Clear();
        StartEngine();
        ShowPairing();
    }

    private static Forms.ContextMenuStrip Menu()
    {
        var menu = Theme.Now().Menu();
        void Add(string text, Action? action, string? keys = null) =>
            menu.Items.Add(new Forms.ToolStripMenuItem(text, null, (_, _) => action?.Invoke()) { Enabled = action != null, ShortcutKeyDisplayString = keys, Padding = new Forms.Padding(0, 4, 0, 4) });
        Add("Show everything", road.ShowEverything, showKeys);
        Add("Send to phone", road.Call, sendKeys);
        Add(outgoing.Items.Count > 0 ? $"{outgoing.Items.Count} waiting for your phone" : engine.Phone != null ? $"{engine.Phone} is listening" : "Open Shoooot on your phone to connect", null);
        menu.Items.Add(new Forms.ToolStripSeparator());
        Add("Pair a phone…", ShowPairing);
        if (saved.Phones.Count > 0) Add("Reset pairing…", ResetPairing);
        var startup = new Forms.ToolStripMenuItem("Start with Windows") { Checked = StartsWithWindows, CheckOnClick = true, Padding = new Forms.Padding(0, 4, 0, 4) };
        startup.CheckedChanged += (_, _) => StartsWithWindows = startup.Checked;
        menu.Items.Add(startup);
        menu.Items.Add(new Forms.ToolStripSeparator());
        Add("Quit", () => Application.Current.Shutdown());
        return menu;
    }

    private static bool StartsWithWindows
    {
        get { using var run = Registry.CurrentUser.OpenSubKey(RunKey); return run?.GetValue("Shoooot") != null; }
        set
        {
            using var run = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) run.SetValue("Shoooot", $"\"{Assembly.GetExecutingAssembly().Location}\""); else run.DeleteValue("Shoooot", false);
        }
    }

    public static Stream Resource(string name) => Assembly.GetExecutingAssembly().GetManifestResourceStream(name)!;
}

/// <summary>`Shoooot.exe --check vectors.json` proves this build agrees with the others.</summary>
static class Check
{
    public static int Run(string vectorsPath)
    {
        var vectors = Json.Read(File.ReadAllBytes(vectorsPath));
        var key = new PairKey(Enumerable.Range(0, 32).Select(i => (byte)i).ToArray());
        var failures = new List<string>();
        void Expect(string what, bool isRight) { if (!isRight) failures.Add(what); }

        var hosts = ((System.Collections.ArrayList)vectors["hosts"]).Cast<string>().ToList();
        Expect("pairing link", key.PairLink((string)vectors["macName"], hosts, Convert.ToInt32(vectors["port"])) == (string)vectors["pairLink"]);
        Expect("pairing link by the website", key.PairLink((string)vectors["macName"], hosts, Convert.ToInt32(vectors["port"]), "https://example.com/app/") == (string)vectors["siteLink"]);
        string Web(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        Expect("far secret", Web(key.FarSecret) == (string)vectors["farSecret"]);
        Expect("far pass", Web(key.FarPass) == (string)vectors["farPass"]);
        foreach (Dictionary<string, object> box in (System.Collections.ArrayList)vectors["boxes"])
        {
            var opened = key.Open(Convert.FromBase64String((string)box["sealed"]), (string)box["purpose"], (string)box["context"]);
            Expect("box " + box["purpose"], System.Text.Encoding.UTF8.GetString(opened) == (string)box["plaintext"]);
        }
        var mine = key.Seal(new byte[] { 1, 2, 3 }, "blob", "a");
        Expect("own box", key.Open(mine, "blob", "a").SequenceEqual(new byte[] { 1, 2, 3 }));
        try { key.Open(mine, "blob", "b"); failures.Add("a box opened for the wrong item"); }
        catch (System.Security.Cryptography.CryptographicException) { }

        Expect("safe name: path", Shelf.SafeName(@"..\..\evil.txt", "text/plain") == "evil.txt");
        Expect("safe name: device", Shelf.SafeName("CON.png", "image/png") == "_CON.png");
        Expect("safe name: characters", Shelf.SafeName("a:b?.png", "image/png") == "a-b-.png");
        Expect("safe name: nothing", Shelf.SafeName("", "image/png") == "File.png");
        string? Link(string text) => PrintCard.LinkIn(new Item { Meta = new Meta { kind = "text", text = text } });
        Expect("link in text", Link("see https://youtu.be/abc?t=4, so good") == "https://youtu.be/abc?t=4");
        Expect("no link in text", Link("at 4:30, v2.0") == null);

        File.WriteAllText("check.txt", failures.Count == 0 ? "all good" : "FAILED: " + string.Join(", ", failures));
        return failures.Count;
    }
}
