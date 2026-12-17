using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace Shoooot;

static class Json
{
    private static readonly JavaScriptSerializer serializer = new() { MaxJsonLength = int.MaxValue };
    public static string Write(object value) => serializer.Serialize(value);
    public static Dictionary<string, object> Read(byte[] bytes) =>
        serializer.Deserialize<Dictionary<string, object>>(Encoding.UTF8.GetString(bytes));
    public static T Read<T>(string text) => serializer.Deserialize<T>(text);
}

/// <summary>What something is, as both sides describe it.</summary>
public sealed class Meta
{
    public string kind { get; set; } = "file";
    public string name { get; set; } = "";
    public string mime { get; set; } = "";
    public long size { get; set; }
    public string? text { get; set; }
    public string from { get; set; } = "";
    public long sentAt { get; set; }

    public bool HasFile() => kind is "image" or "file";
}

public sealed class Item
{
    public string Id { get; set; } = "";
    public Meta Meta { get; set; } = new();
    public DateTime ArrivedAt { get; set; }
    public DateTime ExpiresAt { get; set; }
    public bool IsReady { get; set; }
}

/// <summary>Things and their files on disk, for 24 hours. Used from one thread only.</summary>
sealed class Shelf
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromHours(24);

    /// <summary>Newest first.</summary>
    public List<Item> Items { get; private set; } = new();
    public event Action? Changed;

    /// <summary>Ids removed by hand, kept until they would have expired so they can't come back.</summary>
    private Dictionary<string, DateTime> removed = new();
    private readonly string root;

    public sealed class Index
    {
        public List<Item> Items { get; set; } = new();
        public Dictionary<string, DateTime> Removed { get; set; } = new();
    }

    public Shelf(string root)
    {
        this.root = root;
        Directory.CreateDirectory(root);
        try
        {
            var index = Json.Read<Index>(File.ReadAllText(IndexPath));
            removed = index.Removed;
            Items = index.Items.Where(item => !item.Meta.HasFile() || (item.IsReady && File.Exists(PathOf(item)))).ToList();
        }
        catch (Exception e) when (e is IOException or ArgumentException or InvalidOperationException)
        {
            // Nothing saved yet, or not readable. Start empty.
        }
        Prune();
    }

    public Item? Find(string id) => Items.FirstOrDefault(item => item.Id == id);
    public bool WasRemoved(string id) => removed.ContainsKey(id);
    public string PathOf(Item item) => Path.Combine(root, item.Id, SafeName(item.Meta.name, item.Meta.mime));

    /// <summary>Puts something on the shelf. Null if it was removed before.</summary>
    public Item? Accept(string id, Meta meta)
    {
        if (WasRemoved(id)) return null;
        if (Find(id) is { } existing) return existing;
        var item = new Item
        {
            Id = id, Meta = meta, ArrivedAt = DateTime.UtcNow, ExpiresAt = DateTime.UtcNow + Lifetime, IsReady = !meta.HasFile(),
        };
        Items.Insert(0, item);
        Save();
        return item;
    }

    /// <summary>Stores a file. False if it left the shelf in the meantime.</summary>
    public async Task<bool> Store(string id, byte[] bytes)
    {
        if (Find(id) is not { } item) return false;
        var path = PathOf(item);
        await Task.Run(() =>
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path + ".part", bytes);
            if (File.Exists(path)) File.Delete(path);
            File.Move(path + ".part", path);
        });
        if (Find(id) == null) { DeleteFolder(id); return false; }
        item.IsReady = true;
        Save();
        return true;
    }

    /// <summary>Takes things off the shelf for good.</summary>
    public void Remove(IEnumerable<string> ids)
    {
        var list = ids.ToList();
        foreach (var item in Items.Where(item => list.Contains(item.Id))) removed[item.Id] = item.ExpiresAt;
        Drop(list);
    }

    public void Drop(IEnumerable<string> ids)
    {
        var list = ids.ToList();
        if (Items.RemoveAll(item => list.Contains(item.Id)) == 0) return;
        foreach (var id in list) DeleteFolder(id);
        Save();
    }

    public void Clear()
    {
        Drop(Items.Select(item => item.Id));
        removed.Clear();
        Save();
    }

    public void Prune()
    {
        var now = DateTime.UtcNow;
        removed = removed.Where(entry => entry.Value.ToUniversalTime() > now).ToDictionary(entry => entry.Key, entry => entry.Value);
        Drop(Items.Where(item => item.ExpiresAt.ToUniversalTime() <= now).Select(item => item.Id));
        var known = new HashSet<string>(Items.Select(item => item.Id));
        foreach (var folder in Directory.GetDirectories(root).Where(f => Path.GetFileName(f).Length == 32 && !known.Contains(Path.GetFileName(f))))
            DeleteFolder(Path.GetFileName(folder));
    }

    private string IndexPath => Path.Combine(root, "index.json");

    private void Save()
    {
        File.WriteAllText(IndexPath, Json.Write(new Index { Items = Items, Removed = removed }));
        Changed?.Invoke();
    }

    private void DeleteFolder(string id)
    {
        try { Directory.Delete(Path.Combine(root, id), true); }
        catch (DirectoryNotFoundException) { }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Open in another program. Prune tries again.
        }
    }

    private static readonly HashSet<string> reserved = new(
        new[] { "CON", "PRN", "AUX", "NUL" }.Concat(Enumerable.Range(1, 9).SelectMany(n => new[] { "COM" + n, "LPT" + n })),
        StringComparer.OrdinalIgnoreCase);

    /// <summary>A name from another device, made safe to use as a file name on Windows.</summary>
    public static string SafeName(string name, string mime)
    {
        var last = name.Split('/', '\\').Last();
        var clean = new string(last.Select(c => Path.GetInvalidFileNameChars().Contains(c) || char.IsControl(c) ? '-' : c).ToArray())
            .Trim().TrimStart('.').TrimEnd('.', ' ');
        var extension = Path.GetExtension(clean);
        var stem = Path.GetFileNameWithoutExtension(clean);
        if (extension == "") extension = mime switch
        {
            "image/png" => ".png", "image/jpeg" => ".jpg", "image/webp" => ".webp", "image/gif" => ".gif",
            "text/plain" => ".txt", "application/pdf" => ".pdf", _ => "",
        };
        if (stem == "") stem = "File";
        // Windows keeps these for devices, whatever comes after the dot.
        if (reserved.Contains(stem.Split('.')[0])) stem = "_" + stem;
        if (stem.Length > 100) stem = stem.Substring(0, 100);
        return stem + (extension.Length > 16 ? extension.Substring(0, 16) : extension);
    }
}
