using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using QRCoder;

namespace Shoooot;

/// <summary>Shows the code for a phone to scan, and a welcome once one has.</summary>
sealed class PairWindow : Window
{
    private readonly Func<string?> link;
    private readonly Func<bool> isOnline;
    private readonly Func<string> sendKeys, showKeys;
    private readonly Brush ground, raised, line, ink, soft;

    public PairWindow(Func<string?> link, Func<bool> isOnline, Func<string> sendKeys, Func<string> showKeys)
    {
        (this.link, this.isOnline, this.sendKeys, this.showKeys) = (link, isOnline, sendKeys, showKeys);
        var theme = Theme.Now();
        (ground, raised, line, ink, soft) = (Theme.Brush(theme.Ground), Theme.Brush(theme.Raised), Theme.Brush(theme.Line), Theme.Brush(theme.Ink), Theme.Brush(theme.Soft));
        theme.Dress(this);
        Title = "Shoooot";
        Icon = BitmapFrame.Create(App.Resource("Shoooot.ico"));
        Width = 620;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.CanMinimize;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = ground;
        UseLayoutRounding = true;
        ShowCode();
    }

    public void ShowCode()
    {
        if (link() is not { } address)
        {
            Content = Column(Heading("No network"), Plain("Connect this PC to the internet to pair your phone."));
            return;
        }
        using var generator = new QRCodeGenerator();
        var code = new PngByteQRCode(generator.CreateQrCode(address, QRCodeGenerator.ECCLevel.M)).GetGraphic(8);
        var image = new Image { Source = BitmapFrame.Create(new MemoryStream(code)), Width = 224, Height = 224 };
        RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.NearestNeighbor);
        // Always on white, or phones can't read it.
        var card = new Border { Background = Brushes.White, BorderBrush = line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(14), Padding = new Thickness(4), Child = image, VerticalAlignment = VerticalAlignment.Top };

        Button copy = null!;
        copy = Press("Copy pairing link", false, () => Native.WithClipboard(() => { Clipboard.SetText(address); copy.Content = "Copied"; return true; }));
        copy.HorizontalAlignment = HorizontalAlignment.Left;
        copy.Margin = new Thickness(0, 16, 0, 0);
        var words = new StackPanel { Margin = new Thickness(26, 2, 0, 0) };
        foreach (var part in new UIElement[]
        {
            Heading("Get it on your phone"),
            Plain("Use your phone's camera, then install the app from the page that opens. It comes already paired."),
            Quiet((isOnline() ? "Works on any network, mobile data too." : "This PC is offline, so put both on the same Wi-Fi, or this PC on your phone's hotspot.")
                + " If Windows asks, let Shoooot through the firewall. Keep the code to yourself: it's the key to your PC's printer."),
            Waiting(), copy,
        }) words.Children.Add(part);

        var grid = new Grid { Margin = new Thickness(28, 22, 28, 28) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(words, 1);
        grid.Children.Add(card);
        grid.Children.Add(words);
        Content = grid;
    }

    public void ShowWelcome(string phone)
    {
        var done = Press("Done", true, Close);
        done.IsDefault = true;
        done.HorizontalAlignment = HorizontalAlignment.Right;
        done.Margin = new Thickness(0, 22, 0, 0);
        Content = Column(
            new Car { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 16) },
            Heading($"{phone} is paired"),
            Quiet("You won't need this window again. Here's all there is to it:"),
            Tip("From your phone", "Share anything and tap Shoot it. The car brings it to the top right of your screen."),
            Tip("To your phone", "Click files in Explorer, or copy some text, and press ", sendKeys()),
            Tip("The last 24 hours", "Things are kept for a day, or longer if you save them. To see them again, press ", showKeys()),
            done);
    }

    /// <summary>Three dots that take turns, so it's clear that something is still to happen.</summary>
    private UIElement Waiting()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 14, 0, 0) };
        for (var i = 0; i < 3; i++)
        {
            var dot = new Ellipse { Width = 7, Height = 7, Fill = Looks.Signal, Margin = new Thickness(0, 1, 4, 0), VerticalAlignment = VerticalAlignment.Center, Opacity = 0.25 };
            if (SystemParameters.ClientAreaAnimation)
                dot.BeginAnimation(OpacityProperty, new DoubleAnimation(0.25, 1, TimeSpan.FromSeconds(0.55))
                {
                    AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever, BeginTime = TimeSpan.FromSeconds(i * 0.18),
                });
            row.Children.Add(dot);
        }
        var words = Looks.Words("Waiting for your phone", 13, soft);
        words.Margin = new Thickness(5, 0, 0, 0);
        row.Children.Add(words);
        return row;
    }

    private static readonly ControlTemplate rounded = (ControlTemplate)XamlReader.Parse("""
        <ControlTemplate TargetType="Button" xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Border x:Name="face" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="9" Padding="{TemplateBinding Padding}">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" />
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="face" Property="Opacity" Value="0.85" /></Trigger>
            <Trigger Property="IsPressed" Value="True"><Setter TargetName="face" Property="Opacity" Value="0.65" /></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
        """);

    private Button Press(string text, bool isMain, Action action)
    {
        var button = new Button
        {
            Content = text, Template = rounded, FontFamily = Looks.Sans, FontSize = 13.5, FontWeight = FontWeights.SemiBold, Cursor = System.Windows.Input.Cursors.Hand,
            Background = isMain ? ink : raised, Foreground = isMain ? ground : ink, BorderBrush = isMain ? ink : line, BorderThickness = new Thickness(1),
            Padding = isMain ? new Thickness(28, 8, 28, 9) : new Thickness(15, 7, 15, 8),
        };
        button.Click += (_, _) => action();
        return button;
    }

    private static StackPanel Column(params UIElement[] parts)
    {
        var column = new StackPanel { Margin = new Thickness(30, 24, 30, 28) };
        foreach (var part in parts) column.Children.Add(part);
        return column;
    }

    private TextBlock Heading(string text) => Looks.Words(text, 22, ink, true);
    private TextBlock Plain(string text) => Spaced(Looks.Words(text, 14, ink));
    private TextBlock Quiet(string text) => Spaced(Looks.Words(text, 13, soft));

    private static TextBlock Spaced(TextBlock words)
    {
        words.Margin = new Thickness(0, 8, 0, 0);
        words.LineHeight = words.FontSize * 1.42;
        return words;
    }

    private Grid Tip(string title, string words, string? keys = null)
    {
        var tip = new Grid { Margin = new Thickness(0, 14, 0, 0) };
        tip.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(146) });
        tip.ColumnDefinitions.Add(new ColumnDefinition());
        var right = Looks.Words("", 14, soft);
        right.LineHeight = 22;
        right.Inlines.Add(new Run(words));
        foreach (var (key, i) in (keys?.Split('+') ?? Array.Empty<string>()).Select((key, i) => (key, i)))
        {
            if (i > 0) right.Inlines.Add(new Run(" "));
            right.Inlines.Add(new InlineUIContainer(Key(key)) { BaselineAlignment = BaselineAlignment.Center });
        }
        Grid.SetColumn(right, 1);
        tip.Children.Add(Looks.Words(title, 14, ink, true));
        tip.Children.Add(right);
        return tip;
    }

    /// <summary>A key on the keyboard.</summary>
    private Border Key(string name) => new()
    {
        Background = raised, BorderBrush = line, BorderThickness = new Thickness(1, 1, 1, 2), CornerRadius = new CornerRadius(5), Padding = new Thickness(7, 0, 7, 1), MinWidth = 22, Margin = new Thickness(0, 2, 0, 0),
        Child = new TextBlock { Text = name, FontFamily = Looks.Sans, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ink, HorizontalAlignment = HorizontalAlignment.Center, LineHeight = 17, LineStackingStrategy = LineStackingStrategy.BlockLineHeight },
    };
}
