using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace Shoooot;

/// <summary>Takes in what phones send, and sends things to the phone that is listening.</summary>
sealed class Engine
{
    private const int UsualPort = 47240;
    private const int MaxBlob = 10 * 1024 * 1024 + 28;
    private const int MaxFrame = 2 * 1024 * 1024;
    /// <summary>How many seconds one item may take. From afar and through a relay, a big one needs minutes.</summary>
    public const int Patience = 600;

    public event Action? Incoming;
    public event Action<Item>? Arrived;
    public event Action<string>? PhonePaired;
    public event Action<Meta>? NotKept;
    public event Action? Changed;

    public int Port { get; private set; }
    public IReadOnlyList<string> Hosts { get; private set; } = Array.Empty<string>();
    /// <summary>Whether phones on other networks can get here too.</summary>
    public bool IsReachableFromAfar { get; private set; }
    /// <summary>The phone that is listening right now, if one is.</summary>
    public string? Phone { get; private set; }

    private readonly Shelf shelf, outgoing;
    private readonly PairKey key;
    private readonly string site;
    private readonly Dispatcher ui;
    private readonly DispatcherTimer tidy;
    private TcpListener? listener;
    private FarDoor? far;
    private PhoneLine? line;
    private TaskCompletionSource<bool> errand = new();
    private bool isStopped;

    /// <summary>Everything public is used from the thread that creates this.</summary>
    public Engine(Shelf shelf, Shelf outgoing, PairKey key, string site)
    {
        (this.shelf, this.outgoing, this.key, this.site) = (shelf, outgoing, key, site);
        ui = Dispatcher.CurrentDispatcher;
        tidy = new DispatcherTimer(TimeSpan.FromSeconds(30), DispatcherPriority.Background, (_, _) => { shelf.Prune(); outgoing.Prune(); }, ui);
    }

    public void Start()
    {
        try { listener = Listen(UsualPort); }
        catch (SocketException) { listener = Listen(0); }
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        FindHosts();
        NetworkChange.NetworkAddressChanged += NetworkChanged;
        Task.Run(AcceptAll);
        Task.Run(OpenFarDoor);
    }

    /// <summary>Lets phones in from other networks too. They arrive at the same port as the ones on this one.</summary>
    private async Task OpenFarDoor()
    {
        far = FarDoor.Open(key, Port);
        if (far == null) return;
        while (!isStopped)
        {
            var isReachable = far.IsReachable();
            if (isReachable != IsReachableFromAfar && !isStopped)
                await ui.InvokeAsync(() => { IsReachableFromAfar = isReachable; Changed?.Invoke(); });
            await Task.Delay(isReachable ? 30_000 : 3_000);
        }
        far.Close();
    }

    public void Stop()
    {
        isStopped = true;
        tidy.Stop();
        NetworkChange.NetworkAddressChanged -= NetworkChanged;
        listener?.Stop();
        line?.HangUp();
        if (far is { } door) Task.Run(door.Close);
    }

    /// <summary>Sends something to the phone now, or as soon as it's around.</summary>
    public async Task Send(Meta meta, byte[]? file)
    {
        var id = Guid.NewGuid().ToString("N");
        outgoing.Accept(id, meta);
        if (file != null) await outgoing.Store(id, file);
        errand.TrySetResult(true);
    }

    private static TcpListener Listen(int port)
    {
        var listener = new TcpListener(IPAddress.Any, port);
        listener.Server.ExclusiveAddressUse = true;
        listener.Start();
        return listener;
    }

    private void NetworkChanged(object sender, EventArgs e) => ui.InvokeAsync(FindHosts);

    private void FindHosts()
    {
        var networks = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up
                && n.NetworkInterfaceType is not (NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel or NetworkInterfaceType.Ppp)
                && !Regex.IsMatch(n.Description + n.Name, @"tap-|wireguard|tailscale|\bvpn\b", RegexOptions.IgnoreCase)).ToList();
        // A network with a router is one a phone can be on. Those between this PC and its own virtual
        // machines have none. A phone's hotspot counts as a router too.
        var real = networks.Where(n => n.GetIPProperties().GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any))).ToList();
        var addresses = (real.Count > 0 ? real : networks)
            .OrderByDescending(n => n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211)
            .SelectMany(n => n.GetIPProperties().UnicastAddresses)
            .Select(a => a.Address)
            .Where(a => a.AddressFamily == AddressFamily.InterNetwork && !a.ToString().StartsWith("169.254."))
            .Select(a => a.ToString()).Take(4).ToList();
        // The name keeps working when the router hands out a new address.
        if (addresses.Count > 0) addresses.Add(Dns.GetHostName() + ".local");
        Hosts = addresses;
        Changed?.Invoke();
    }

    private async Task AcceptAll()
    {
        while (!isStopped)
        {
            try
            {
                var client = await listener!.AcceptTcpClientAsync();
                _ = Task.Run(() => Serve(client));
            }
            catch (Exception e) when (e is ObjectDisposedException or SocketException or InvalidOperationException)
            {
                if (!isStopped) await Task.Delay(500);
            }
        }
    }

    private async Task Serve(TcpClient client)
    {
        using (client)
        {
            try
            {
                client.NoDelay = true;
                var stream = client.GetStream();
                var greeting = Encoding.ASCII.GetString(await Within(5, client, Wire.Read(stream, 4)));
                if (greeting == "GET ") { await Within(120, client, AnswerBrowser(stream)); return; }
                if (greeting != "SHT1") return;

                var opening = Json.Read(key.Open(await Within(5, client, Wire.ReadFrame(stream, MaxFrame)), "offer", "direct"));
                if (opening.TryGetValue("device", out var device))
                {
                    await Reply(stream, "ok", "hello");
                    await ui.InvokeAsync(() => PhonePaired?.Invoke(Short(device)));
                }
                else if (opening.TryGetValue("listen", out var name))
                {
                    var nonce = (string)opening["nonce"];
                    await Reply(stream, "ok", nonce);
                    await await ui.InvokeAsync(() => Keep(new PhoneLine(Short(name), nonce, key, client)));
                }
                else
                {
                    await TakeItem(client, stream, opening);
                }
            }
            catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or CryptographicException
                or ArgumentException or InvalidOperationException or KeyNotFoundException or InvalidCastException or FormatException)
            {
                // A stranger, or a phone that dropped out. A real phone will try again.
            }
        }
    }

    private static string Short(object name) => ((string)name).Length > 80 ? ((string)name).Substring(0, 80) : (string)name;

    private async Task TakeItem(TcpClient client, NetworkStream stream, Dictionary<string, object> offer)
    {
        var id = (string)offer["id"];
        var size = Convert.ToInt32(offer["size"]);
        if (!Regex.IsMatch(id, "^[0-9a-f]{32}$") || size < 0 || size > MaxBlob) return;
        var meta = Json.Read<Meta>(Encoding.UTF8.GetString(key.Open(Convert.FromBase64String((string)offer["meta"]), "meta", id)));

        var answer = await ui.InvokeAsync(() =>
        {
            // Removed here already: say we have it, so the phone stops sending.
            if (shelf.WasRemoved(id) || shelf.Find(id)?.IsReady == true) return "have";
            Incoming?.Invoke();
            if (meta.HasFile()) return "go";
            if (shelf.Accept(id, meta) is { } item) Arrived?.Invoke(item);
            return "have";
        });
        await Reply(stream, answer, id);
        if (answer != "go") return;

        var box = await Within(Patience, client, Wire.Read(stream, size));
        byte[] file;
        try { file = key.Open(box, "blob", id); }
        catch (CryptographicException) { await Reply(stream, "no", id); return; }
        var isKept = await await ui.InvokeAsync(async () =>
        {
            if (shelf.Accept(id, meta) == null) return true;
            try
            {
                if (!await shelf.Store(id, file)) return shelf.WasRemoved(id);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                shelf.Drop(new[] { id });
                return false;
            }
            Arrived?.Invoke(shelf.Find(id)!);
            return true;
        });
        await Reply(stream, isKept ? "ok" : "no", id);
    }

    private Task Reply(Stream stream, string status, string context) =>
        Wire.WriteFrame(stream, key.Seal(Encoding.UTF8.GetBytes(Json.Write(new { status })), "reply", context));

    private async Task<bool> AnswerBrowser(Stream stream)
    {
        var line = new StringBuilder();
        while (line.Length < 2048)
        {
            var c = (char)(await Wire.Read(stream, 1))[0];
            if (c is '\r' or '\n') break;
            line.Append(c);
        }
        // Only these, by name: nothing a stranger types reaches the disk.
        var pages = new Dictionary<string, (string file, string type)>
        {
            ["/"] = ("index.html", "text/html; charset=utf-8"),
            ["/car.png"] = ("car.png", "image/png"),
            ["/personalize.js"] = ("personalize.js", "text/javascript"),
            ["/shoooot.apk"] = ("shoooot.apk", "application/vnd.android.package-archive"),
        };
        var (status, type, body) = ("404 Not Found", "text/plain", Encoding.ASCII.GetBytes("Nothing here"));
        if (pages.TryGetValue(line.ToString().Split(' ')[0], out var page) && File.Exists(Path.Combine(site, page.file)))
            (status, type, body) = ("200 OK", page.type, File.ReadAllBytes(Path.Combine(site, page.file)));
        var head = $"HTTP/1.1 {status}\r\nContent-Type: {type}\r\nContent-Length: {body.Length}\r\n"
            + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n";
        await Wire.Write(stream, Encoding.ASCII.GetBytes(head).Concat(body).ToArray());
        // Closing with the rest of the request unread would cut the answer short.
        var rest = new byte[4096];
        while (await stream.ReadAsync(rest, 0, rest.Length) > 0) { }
        return true;
    }

    /// <summary>Closes the connection if the work takes too long, which ends its pending read.</summary>
    private static async Task<T> Within<T>(double seconds, TcpClient client, Task<T> work)
    {
        using var timer = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        using (timer.Token.Register(client.Close)) return await work;
    }

    /// <summary>Runs for as long as a phone stays on the line.</summary>
    private async Task Keep(PhoneLine call)
    {
        // The same phone calling again, usually after changing networks.
        line?.HangUp();
        line = call;
        Phone = call.Name;
        Changed?.Invoke();
        _ = Task.Run(async () =>
        {
            await call.Listen();
            await ui.InvokeAsync(() => errand.TrySetResult(true));
        });
        try
        {
            while (line == call && !isStopped)
            {
                errand = new TaskCompletionSource<bool>();
                if (outgoing.Items.LastOrDefault(item => item.IsReady) is { } item)
                {
                    var file = item.Meta.HasFile() ? File.ReadAllBytes(outgoing.PathOf(item)) : null;
                    var isKept = await call.Send(item.Id, item.Meta, file);
                    outgoing.Drop(new[] { item.Id });
                    if (!isKept) NotKept?.Invoke(item.Meta);
                }
                else if (call.IsOver)
                {
                    break;
                }
                else if (await Task.WhenAny(errand.Task, Task.Delay(45_000)) != errand.Task)
                {
                    // A line that isn't used looks the same as one that is dead.
                    await call.Ping();
                }
            }
        }
        catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or CryptographicException or TimeoutException)
        {
            // Hung up. What's left waits for the next call.
        }
        finally
        {
            call.HangUp();
            if (line == call) { line = null; Phone = null; Changed?.Invoke(); }
        }
    }
}

/// <summary>A phone that is listening. One thing at a time goes down it, and each is answered.</summary>
sealed class PhoneLine
{
    public string Name { get; }
    public bool IsOver { get; private set; }
    private readonly string nonce;
    private readonly PairKey key;
    private readonly TcpClient client;
    private readonly System.Collections.Concurrent.ConcurrentQueue<byte[]> mail = new();
    private readonly SemaphoreSlim hasMail = new(0);

    public PhoneLine(string name, string nonce, PairKey key, TcpClient client)
    {
        (Name, this.nonce, this.key, this.client) = (name, nonce, key, client);
    }

    /// <summary>Reads everything the phone says, so that its hanging up is noticed at once.</summary>
    public async Task Listen()
    {
        try
        {
            while (true)
            {
                mail.Enqueue(await Wire.ReadFrame(client.GetStream(), 4096));
                hasMail.Release();
            }
        }
        catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or InvalidOperationException) { }
        IsOver = true;
        hasMail.Release();
    }

    public async Task<bool> Send(string id, Meta meta, byte[]? file)
    {
        var blob = file == null ? Array.Empty<byte>() : key.Seal(file, "blob", id);
        await Push(new { id, meta, size = blob.Length });
        if (blob.Length > 0) await Wire.Write(client.GetStream(), blob);
        return await Answer(id, Engine.Patience);
    }

    public async Task Ping()
    {
        await Push(new { ping = true });
        await Answer(nonce, 10);
    }

    public void HangUp() => client.Close();

    private Task Push(object push)
    {
        if (IsOver) throw new IOException("The phone hung up");
        return Wire.WriteFrame(client.GetStream(), key.Seal(Encoding.UTF8.GetBytes(Json.Write(push)), "push", nonce));
    }

    private async Task<bool> Answer(string context, int seconds)
    {
        if (!await hasMail.WaitAsync(TimeSpan.FromSeconds(seconds)) || !mail.TryDequeue(out var box)) throw new IOException("No answer");
        return (string)Json.Read(key.Open(box, "reply", context))["status"] == "ok";
    }
}

static class Wire
{
    public static async Task<byte[]> Read(Stream stream, int count)
    {
        var bytes = new byte[count];
        for (var read = 0; read < count;)
        {
            var got = await stream.ReadAsync(bytes, read, count - read).ConfigureAwait(false);
            if (got == 0) throw new IOException("The connection ended early");
            read += got;
        }
        return bytes;
    }

    public static async Task<byte[]> ReadFrame(Stream stream, int limit)
    {
        var size = await Read(stream, 4).ConfigureAwait(false);
        var length = size[0] << 24 | size[1] << 16 | size[2] << 8 | size[3];
        if (length < 28 || length > limit) throw new IOException("Not a frame");
        return await Read(stream, length).ConfigureAwait(false);
    }

    public static Task Write(Stream stream, byte[] bytes) => stream.WriteAsync(bytes, 0, bytes.Length);

    public static Task WriteFrame(Stream stream, byte[] box) =>
        Write(stream, new[] { (byte)(box.Length >> 24), (byte)(box.Length >> 16), (byte)(box.Length >> 8), (byte)box.Length }.Concat(box).ToArray());
}
