using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;

namespace Shoooot;

static class Looks
{
    public static readonly Brush Ink = Solid(0x1C, 0x1C, 0x1F), Road = Solid(0x29, 0x2B, 0x30), Signal = Solid(0xFF, 0x54, 0x21),
        Paper = Brushes.White, Faint = Solid(0x6A, 0x6A, 0x70), Glass = Solid(0xD9, 0xED, 0xFA);
    public static readonly FontFamily Sans = new("Segoe UI"), Mono = new("Consolas"), Symbols = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    /// <summary>Little pictures in that font.</summary>
    public const string OpenSymbol = "\uE8A7", CopySymbol = "\uE8C8", HandSymbol = "\uE7C9";

    private static Brush Solid(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    public static TextBlock Words(string text, double size, Brush color, bool bold = false, FontFamily? font = null) => new()
    {
        Text = text, FontSize = size, Foreground = color, FontFamily = font ?? Sans, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
        TextWrapping = TextWrapping.Wrap,
    };

    /// <summary>A rounded button that works in a window that never takes the keyboard.</summary>
    public static Border Pill(string text, Brush back, Brush fore, Action action, double height = 24, string? symbol = null)
    {
        var words = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        if (symbol != null)
            words.Children.Add(new TextBlock { Text = symbol, FontFamily = Symbols, FontSize = 11, Foreground = fore, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 1, 5, 0) });
        words.Children.Add(new TextBlock { Text = text, FontFamily = Sans, FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = fore, VerticalAlignment = VerticalAlignment.Center });
        var pill = new Border
        {
            Background = back, CornerRadius = new CornerRadius(height / 2), Height = height, Padding = new Thickness(symbol == null ? 10 : 9, 0, 10, 0), Cursor = Cursors.Hand, Child = words,
        };
        Answers(pill);
        OnClick(pill, action);
        return pill;
    }

    public static Border Round(string symbol, string help, Action action)
    {
        var button = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(0xD8, 0x1C, 0x1C, 0x1F)), CornerRadius = new CornerRadius(11), Width = 22, Height = 22,
            Margin = new Thickness(1), Cursor = Cursors.Hand, ToolTip = help,
            Child = new TextBlock { Text = symbol, FontFamily = Symbols, FontSize = 10, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
        };
        Name(button, help);
        Answers(button);
        OnClick(button, action);
        return button;
    }

    /// <summary>What screen readers call a button that only has a symbol on it.</summary>
    public static void Name(Border button, string name) => System.Windows.Automation.AutomationProperties.SetName(button.Child, name);

    /// <summary>Shows that something can be pressed, and when it is.</summary>
    public static void Answers(Border button)
    {
        button.RenderTransformOrigin = new Point(0.5, 0.5);
        button.MouseEnter += (_, _) => button.Opacity = 0.84;
        button.MouseLeave += (_, _) => { button.Opacity = 1; button.RenderTransform = null; };
        button.PreviewMouseLeftButtonDown += (_, _) => button.RenderTransform = new ScaleTransform(0.95, 0.95);
        button.PreviewMouseLeftButtonUp += (_, _) => button.RenderTransform = null;
    }

    public static void OnClick(UIElement element, Action action)
    {
        element.MouseLeftButtonDown += (_, e) => e.Handled = true;
        element.MouseLeftButtonUp += (_, e) => { e.Handled = true; action(); };
    }

    public static System.Windows.Media.Effects.Effect Shadow(double blur = 8) => new System.Windows.Media.Effects.DropShadowEffect
    {
        BlurRadius = blur, ShadowDepth = 2, Direction = 270, Opacity = 0.28, Color = Colors.Black,
    };
}

static class Pictures
{
    /// <summary>Reads a picture at about the given height, or whole for 0, the right way up. Null if Windows can't.</summary>
    public static BitmapSource? Load(string path, int height)
    {
        try
        {
            var bytes = File.ReadAllBytes(path);
            var turn = 0;
            try
            {
                var frame = BitmapFrame.Create(new MemoryStream(bytes), BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
                if (frame.Metadata is BitmapMetadata facts && facts.ContainsQuery("System.Photo.Orientation"))
                    turn = Convert.ToInt32(facts.GetQuery("System.Photo.Orientation")) switch { 3 => 180, 6 => 90, 8 => 270, _ => 0 };
                height = Math.Min(height, frame.PixelHeight);
            }
            catch (Exception e) when (e is NotSupportedException or ArgumentException or InvalidOperationException) { }
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.StreamSource = new MemoryStream(bytes);
            if (height > 0) image.DecodePixelHeight = height;
            image.EndInit();
            image.Freeze();
            if (turn == 0) return image;
            var turned = new TransformedBitmap(image, new RotateTransform(turn));
            turned.Freeze();
            return turned;
        }
        catch (Exception e) when (e is IOException or NotSupportedException or ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException
            or OverflowException or FileFormatException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public static ImageSource? IconFor(string path)
    {
        try
        {
            using var icon = System.Drawing.Icon.ExtractAssociatedIcon(path);
            if (icon == null) return null;
            var source = System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(icon.Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
            source.Freeze();
            return source;
        }
        catch (Exception e) when (e is IOException or ArgumentException) { return null; }
    }
}

/// <summary>The 911 and its printer, 240 by 126. Faces left; prints come out at the back.</summary>
sealed class Car : Canvas
{
    private readonly RotateTransform[] wheels = { new(), new(), new() };
    private static readonly double[] sizes = { 27, 27, 22 };

    public Car()
    {
        Width = 240;
        Height = 126;
        Children.Add(new Image { Source = new BitmapImage(new Uri("pack://application:,,,/Assets/car.png")), Width = 240, Height = 126 });
        RenderOptions.SetBitmapScalingMode(Children[0], BitmapScalingMode.HighQuality);
        foreach (var (x, y, i) in new[] { (24.5, 99.0, 0), (114.5, 99.0, 1), (196.0, 104.0, 2) })
        {
            var wheel = Wheel(sizes[i]);
            wheel.RenderTransformOrigin = new Point(0.5, 0.5);
            wheel.RenderTransform = wheels[i];
            SetLeft(wheel, x);
            SetTop(wheel, y);
            Children.Add(wheel);
        }
        AddBlink();
    }

    /// <summary>Turns the wheels as far as the car rolls. Forward, to the left, is positive.</summary>
    public void Roll(double distance, Func<double, double, System.Windows.Media.Animation.DoubleAnimation> animate)
    {
        for (var i = 0; i < wheels.Length; i++)
        {
            var from = wheels[i].Angle;
            wheels[i].BeginAnimation(RotateTransform.AngleProperty, animate(from, from - distance / (Math.PI * sizes[i]) * 360));
        }
    }

    private static Canvas Wheel(double size)
    {
        var wheel = new Canvas { Width = size, Height = size };
        void Disc(double diameter, Brush? fill, Brush? stroke = null, double thickness = 0)
        {
            var disc = new Ellipse { Width = size * diameter, Height = size * diameter, Fill = fill, Stroke = stroke, StrokeThickness = size * thickness };
            SetLeft(disc, size * (1 - diameter) / 2);
            SetTop(disc, size * (1 - diameter) / 2);
            wheel.Children.Add(disc);
        }
        var silver = new SolidColorBrush(Color.FromRgb(0xDB, 0xDB, 0xDB));
        Disc(1, Looks.Ink);
        Disc(0.72, null, new SolidColorBrush(Color.FromRgb(0xD1, 0xD1, 0xD1)), 0.05);
        for (var petal = 0; petal < 5; petal++)
        {
            var shape = new Ellipse { Width = size * 0.17, Height = size * 0.3, Fill = silver, RenderTransform = new RotateTransform(petal * 72, size * 0.085, size * 0.34) };
            SetLeft(shape, size * 0.415);
            SetTop(shape, size * 0.16);
            wheel.Children.Add(shape);
        }
        Disc(0.2, silver);
        Disc(0.09, Looks.Ink);
        return wheel;
    }

    /// <summary>Every few seconds the window goes blank for a moment, with two thin lines for eyes.</summary>
    private void AddBlink()
    {
        var lids = new Canvas { Visibility = Visibility.Hidden };
        var glass = new Rectangle { Width = 14, Height = 9, Fill = Looks.Glass };
        SetLeft(glass, 77);
        SetTop(glass, 76);
        lids.Children.Add(glass);
        foreach (var x in new[] { 78.0, 86.0 })
        {
            var eye = new Rectangle { Width = 4, Height = 1.5, RadiusX = 0.75, RadiusY = 0.75, Fill = Looks.Ink };
            SetLeft(eye, x);
            SetTop(eye, 80);
            lids.Children.Add(eye);
        }
        Children.Add(lids);
        var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(3.6) };
        timer.Tick += (_, _) =>
        {
            var isShut = lids.Visibility == Visibility.Hidden && IsVisible;
            lids.Visibility = isShut ? Visibility.Visible : Visibility.Hidden;
            timer.Interval = TimeSpan.FromSeconds(isShut ? 0.14 : 3.6);
        };
        timer.Start();
    }
}
