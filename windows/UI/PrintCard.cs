using System;
using System.Linq;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Shoooot;

/// <summary>One thing, on paper.</summary>
sealed class PrintCard : Grid
{
    public const double CardHeight = 124;
    public Item Item { get; }
    public double CardWidth { get; }
    public bool IsPicked { get; private set; }

    public event Action? PickedChanged;
    public event Action? CopyAsked, OpenAsked, SaveAsked, RemoveAsked, DragAsked;

    private readonly Border outline;
    private readonly Border tick;
    private readonly FrameworkElement hover;
    private readonly TextBlock? copyLabel;
    private readonly Border? copyButton;
    private Point? pressed;

    /// <summary>The first web address in a note. Many apps share a link with a few words around it.</summary>
    public static string? LinkIn(Item item) => item.Meta.kind switch
    {
        "link" => item.Meta.text,
        "text" => Regex.Match(item.Meta.text ?? "", @"https?://[^\s<>""]+").Value.TrimEnd('.', ',', ')', '!', '?') is { Length: > 0 } link ? link : null,
        _ => null,
    };

    public PrintCard(Item item, string path)
    {
        Item = item;
        var meta = item.Meta;
        var picture = meta.kind == "image" ? Pictures.Load(path, 300) : null;
        CardWidth = meta.kind switch
        {
            "image" => picture == null ? 76 : Math.Min(230, Math.Max(58, Math.Round(CardHeight * picture.PixelWidth / picture.PixelHeight))),
            "file" => 108,
            _ => 190,
        };
        Width = CardWidth;
        Height = meta.kind == "link" ? 112 : CardHeight;
        VerticalAlignment = VerticalAlignment.Bottom;
        Cursor = meta.HasFile() ? Cursors.Arrow : Cursors.Hand;
        ToolTip = meta.HasFile() ? meta.name : null;

        var paper = new Grid { Background = Looks.Paper, Effect = Looks.Shadow() };
        if (!meta.HasFile()) paper.Clip = Torn(CardWidth, Height);
        Children.Add(paper);
        paper.Children.Add(Face(meta, picture, path));

        outline = new Border { BorderBrush = new SolidColorBrush(Color.FromArgb(0x18, 0, 0, 0)), BorderThickness = new Thickness(1), IsHitTestVisible = false };
        if (meta.HasFile()) Children.Add(outline);

        tick = new Border
        {
            Width = 19, Height = 19, CornerRadius = new CornerRadius(10), BorderBrush = Brushes.White, BorderThickness = new Thickness(1.5), Margin = new Thickness(7),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false,
            Visibility = meta.HasFile() ? Visibility.Visible : Visibility.Collapsed,
            Child = new TextBlock { Text = "", FontFamily = Looks.Symbols, FontSize = 10, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
        };
        Children.Add(tick);

        if (meta.HasFile())
        {
            var top = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(4) };
            top.Children.Add(Looks.Round("", "Copy", () => CopyAsked?.Invoke()));
            top.Children.Add(Looks.Round("", "Remove", () => RemoveAsked?.Invoke()));
            var save = Looks.Round("", "Save to Downloads, so it isn't deleted after 24 hours", () => SaveAsked?.Invoke());
            save.HorizontalAlignment = HorizontalAlignment.Right;
            save.VerticalAlignment = VerticalAlignment.Bottom;
            save.Margin = new Thickness(5);
            hover = new Grid { Children = { top, save } };
        }
        else
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 14) };
            if (LinkIn(item) != null)
            {
                var open = Looks.Pill(meta.kind == "link" ? "Open" : "Open link", Looks.Ink, Brushes.White, () => OpenAsked?.Invoke(), 26, Looks.OpenSymbol);
                open.Margin = new Thickness(0, 0, 6, 0);
                row.Children.Add(open);
            }
            copyButton = Looks.Pill("Copy", Looks.Ink, Brushes.White, () => CopyAsked?.Invoke(), 26, Looks.CopySymbol);
            copyLabel = ((StackPanel)copyButton.Child).Children.OfType<TextBlock>().Last();
            row.Children.Add(copyButton);
            hover = row;
        }
        // A link always shows what it can do. Everything else waits for the mouse.
        hover.Visibility = meta.kind == "link" ? Visibility.Visible : Visibility.Hidden;
        Children.Add(hover);
        DrawTick();

        MouseEnter += (_, _) => hover.Visibility = Visibility.Visible;
        MouseLeave += (_, _) => { if (meta.kind != "link") hover.Visibility = Visibility.Hidden; };
        // A quick drag leaves before the first move is reported, unless the mouse is held on to.
        MouseLeftButtonDown += (_, e) => { pressed = e.GetPosition(this); CaptureMouse(); };
        MouseMove += (_, e) =>
        {
            if (pressed is not { } start || e.LeftButton != MouseButtonState.Pressed) return;
            var moved = e.GetPosition(this) - start;
            if (Math.Abs(moved.X) < 5 && Math.Abs(moved.Y) < 5) return;
            pressed = null;
            ReleaseMouseCapture();
            DragAsked?.Invoke();
        };
        MouseLeftButtonUp += (_, _) =>
        {
            ReleaseMouseCapture();
            if (pressed == null) return;
            pressed = null;
            // Links are for opening and words for copying. Pictures and files are for dragging, so a click picks them.
            if (meta.kind == "link") OpenAsked?.Invoke();
            else if (meta.kind == "text") CopyAsked?.Invoke();
            else { IsPicked = !IsPicked; DrawTick(); PickedChanged?.Invoke(); }
        };
    }

    public void Unpick()
    {
        IsPicked = false;
        DrawTick();
    }

    public async void ShowCopied()
    {
        if (copyLabel == null || copyButton == null) return;
        copyLabel.Text = "Copied";
        copyButton.Background = Looks.Signal;
        await System.Threading.Tasks.Task.Delay(1000);
        copyLabel.Text = "Copy";
        copyButton.Background = Looks.Ink;
    }

    private void DrawTick()
    {
        tick.Background = IsPicked ? Looks.Signal : new SolidColorBrush(Color.FromArgb(0x48, 0, 0, 0));
        tick.Child.Visibility = IsPicked ? Visibility.Visible : Visibility.Hidden;
        outline.BorderBrush = IsPicked ? Looks.Signal : new SolidColorBrush(Color.FromArgb(0x18, 0, 0, 0));
        outline.BorderThickness = new Thickness(IsPicked ? 3 : 1);
    }

    private static UIElement Face(Meta meta, System.Windows.Media.Imaging.BitmapSource? picture, string path)
    {
        if (picture != null)
        {
            var image = new Image { Source = picture, Stretch = Stretch.UniformToFill, VerticalAlignment = VerticalAlignment.Top, HorizontalAlignment = HorizontalAlignment.Center };
            RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
            return new Grid { Margin = new Thickness(3), ClipToBounds = true, Children = { image } };
        }
        if (meta.HasFile())
        {
            var size = meta.size < 1000 ? $"{meta.size} bytes" : meta.size < 1_000_000 ? $"{meta.size / 1000} KB" : $"{meta.size / 1e6:0.0} MB";
            var name = Looks.Words(meta.name, 11, Looks.Ink, true);
            name.TextAlignment = TextAlignment.Center;
            name.MaxHeight = 31;
            name.TextTrimming = TextTrimming.CharacterEllipsis;
            var weight = Looks.Words(size, 10, Looks.Faint);
            weight.TextAlignment = TextAlignment.Center;
            var icon = new Image { Source = Pictures.IconFor(path), Width = 36, Height = 36, Margin = new Thickness(0, 0, 0, 7) };
            return new StackPanel { Margin = new Thickness(8), VerticalAlignment = VerticalAlignment.Center, Children = { icon, name, weight } };
        }
        if (meta.kind == "link" && Uri.TryCreate(meta.text, UriKind.Absolute, out var link))
        {
            var rest = Looks.Words(link.PathAndQuery == "/" ? meta.text! : link.PathAndQuery, 11, Looks.Faint, false, Looks.Mono);
            rest.MaxHeight = 28;
            rest.TextTrimming = TextTrimming.CharacterEllipsis;
            return new StackPanel
            {
                Margin = new Thickness(11, 10, 11, 0),
                Children = { Looks.Words(Regex.Replace(link.Host, "^www\\.", ""), 13.5, Looks.Ink, true), rest },
            };
        }
        var words = Looks.Words((meta.text ?? "").Trim(), 11.5, Looks.Ink, false, Looks.Mono);
        words.Margin = new Thickness(11, 10, 11, 12);
        words.TextTrimming = TextTrimming.CharacterEllipsis;
        words.LineHeight = 16;
        return words;
    }

    /// <summary>Paper torn off along the bottom.</summary>
    private static Geometry Torn(double width, double height)
    {
        var figure = new PathFigure { StartPoint = new Point(0, 0), IsClosed = true };
        var teeth = (int)Math.Round(width / 8);
        var step = width / teeth;
        var points = new[] { new Point(width, 0), new Point(width, height) }
            .Concat(Enumerable.Range(0, teeth).SelectMany(i => new[] { new Point(width - (i + 0.5) * step, height - 4), new Point(width - (i + 1) * step, height) }));
        figure.Segments.Add(new PolyLineSegment(points, false));
        return new PathGeometry(new[] { figure });
    }
}
