using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using Microsoft.Win32;
using Forms = System.Windows.Forms;
using Media = System.Windows.Media;

namespace Shoooot;

/// <summary>Light or dark, whichever this PC is set to, for windows and menus. The car looks the same in both.</summary>
sealed class Theme
{
    public bool IsDark { get; }
    public Color Ground { get; }
    public Color Raised { get; }
    public Color Line { get; }
    public Color Ink { get; }
    public Color Soft { get; }
    public static readonly Color Signal = Color.FromArgb(0xFF, 0x54, 0x21);

    private Theme(bool isDark)
    {
        IsDark = isDark;
        (Ground, Raised, Line, Ink, Soft) = isDark
            ? (Hex(0x1F1F23), Hex(0x2E2E34), Hex(0x3D3D45), Hex(0xF4F4F5), Hex(0xA6A6AE))
            : (Hex(0xFFFFFF), Hex(0xF3F2F0), Hex(0xDEDCD8), Hex(0x1C1C1F), Hex(0x62626A));
    }

    public static Theme Now()
    {
        using var settings = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        return new Theme(settings?.GetValue("AppsUseLightTheme") is 0);
    }

    private static Color Hex(int rgb) => Color.FromArgb(255, rgb >> 16, rgb >> 8 & 255, rgb & 255);

    public static Media.Brush Brush(Color color) => new Media.SolidColorBrush(Media.Color.FromRgb(color.R, color.G, color.B));

    /// <summary>Makes the title bar the same colour as what's under it.</summary>
    public void Dress(System.Windows.Window window) =>
        window.SourceInitialized += (_, _) =>
        {
            var handle = new WindowInteropHelper(window).Handle;
            Set(handle, DarkTitle, IsDark ? 1 : 0);
            Set(handle, TitleColor, Ground.R | Ground.G << 8 | Ground.B << 16);
        };

    private const int DarkTitle = 20, Corners = 33, TitleColor = 35;

    /// <summary>Windows 10 doesn't know some of these, and ignores them.</summary>
    private static void Set(IntPtr window, int attribute, int value) => DwmSetWindowAttribute(window, attribute, ref value, 4);

    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    public Forms.ContextMenuStrip Menu()
    {
        var menu = new Forms.ContextMenuStrip
        {
            Renderer = new MenuLook(this), Font = new Font("Segoe UI", 9.75f), BackColor = Ground, ForeColor = Ink, ShowImageMargin = false, ShowCheckMargin = true,
            Padding = new Forms.Padding(4, 6, 4, 6),
        };
        menu.HandleCreated += (_, _) => Set(menu.Handle, Corners, 2);
        return menu;
    }

    /// <summary>A flat menu with room around its words, like the ones in Windows 11.</summary>
    private sealed class MenuLook : Forms.ToolStripProfessionalRenderer
    {
        private readonly Theme theme;
        public MenuLook(Theme theme) { this.theme = theme; RoundedEdges = false; }

        protected override void OnRenderToolStripBackground(Forms.ToolStripRenderEventArgs e) => e.Graphics.Clear(theme.Ground);
        protected override void OnRenderImageMargin(Forms.ToolStripRenderEventArgs e) { }

        protected override void OnRenderToolStripBorder(Forms.ToolStripRenderEventArgs e)
        {
            using var pen = new Pen(theme.Line);
            e.Graphics.DrawRectangle(pen, 0, 0, e.ToolStrip.Width - 1, e.ToolStrip.Height - 1);
        }

        protected override void OnRenderMenuItemBackground(Forms.ToolStripItemRenderEventArgs e)
        {
            if (!e.Item.Selected || !e.Item.Enabled) return;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using var brush = new SolidBrush(theme.Raised);
            using var shape = Rounded(new Rectangle(3, 1, e.Item.Width - 7, e.Item.Height - 3), 5);
            e.Graphics.FillPath(brush, shape);
        }

        protected override void OnRenderItemText(Forms.ToolStripItemTextRenderEventArgs e)
        {
            var isShortcut = e.Item is Forms.ToolStripMenuItem item && item.ShortcutKeyDisplayString is { } keys && e.Text == keys;
            e.TextColor = isShortcut || !e.Item.Enabled ? theme.Soft : theme.Ink;
            if (e.Item.Enabled) base.OnRenderItemText(e);
            // Windows would draw this one in a grey of its own.
            else Forms.TextRenderer.DrawText(e.Graphics, e.Text, e.TextFont, e.TextRectangle, e.TextColor, e.TextFormat);
        }

        protected override void OnRenderItemCheck(Forms.ToolStripItemImageRenderEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using var pen = new Pen(Signal, 2) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
            var (x, y) = (e.ImageRectangle.Left + e.ImageRectangle.Width / 2f, e.ImageRectangle.Top + e.ImageRectangle.Height / 2f);
            e.Graphics.DrawLines(pen, new[] { new PointF(x - 4.5f, y), new PointF(x - 1, y + 3.5f), new PointF(x + 5, y - 4) });
        }

        protected override void OnRenderSeparator(Forms.ToolStripSeparatorRenderEventArgs e)
        {
            using var pen = new Pen(theme.Line);
            e.Graphics.DrawLine(pen, 10, e.Item.Height / 2, e.Item.Width - 12, e.Item.Height / 2);
        }

        private static GraphicsPath Rounded(Rectangle box, int radius)
        {
            var path = new GraphicsPath();
            var size = radius * 2;
            path.AddArc(box.Left, box.Top, size, size, 180, 90);
            path.AddArc(box.Right - size, box.Top, size, size, 270, 90);
            path.AddArc(box.Right - size, box.Bottom - size, size, size, 0, 90);
            path.AddArc(box.Left, box.Bottom - size, size, size, 90, 90);
            path.CloseFigure();
            return path;
        }
    }
}
