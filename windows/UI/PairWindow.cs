using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using QRCoder;

namespace Shoooot;

/// <summary>Shows the code for a phone to scan, and a welcome once one has.</summary>
sealed class PairWindow : Window
{
    private readonly Func<string?> link;
    private readonly Func<bool> isOnline;
    private readonly Func<string> sendKeys, showKeys;

    public PairWindow(Func<string?> link, Func<bool> isOnline, Func<string> sendKeys, Func<string> showKeys)
    {
        (this.link, this.isOnline, this.sendKeys, this.showKeys) = (link, isOnline, sendKeys, showKeys);
        Title = "Shoooot";
        Icon = BitmapFrame.Create(App.Resource("Shoooot.ico"));
        Width = 580;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.CanMinimize;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Brushes.White;
        ShowCode();
    }

    public void ShowCode()
    {
        if (link() is not { } address)
        {
            Content = Column(Heading("No network"), Plain("Connect this PC to Wi-Fi to pair your phone."));
            return;
        }
        using var generator = new QRCodeGenerator();
        var code = new PngByteQRCode(generator.CreateQrCode(address, QRCodeGenerator.ECCLevel.M)).GetGraphic(8);
        var image = new Image { Source = BitmapFrame.Create(new MemoryStream(code)), Width = 236, Height = 236, VerticalAlignment = VerticalAlignment.Top };
        RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.NearestNeighbor);

        var copy = new Button { Content = "Copy pairing link", Padding = new Thickness(12, 5, 12, 5), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 14, 0, 0) };
        copy.Click += (_, _) => Native.WithClipboard(() => { Clipboard.SetText(address); copy.Content = "Copied"; return true; });
        var words = Column(
            Heading("Get it on your phone"),
            Plain("Use your phone's camera, then install the app from the page that opens. It comes already paired."),
            Quiet((isOnline() ? "Works on any network, mobile data too." : "This PC is offline, so put both on the same Wi-Fi, or this PC on your phone's hotspot.")
                + " If Windows asks, let Shoooot through the firewall. Keep the code to yourself: it's the key to your PC's printer."),
            copy);
        words.Margin = new Thickness(0, 22, 26, 22);
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        image.Margin = new Thickness(12, 8, 8, 12);
        Grid.SetColumn(words, 1);
        grid.Children.Add(image);
        grid.Children.Add(words);
        Content = grid;
    }

    public void ShowWelcome(string phone)
    {
        var done = new Button { Content = "Done", Padding = new Thickness(22, 5, 22, 5), IsDefault = true, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 18, 0, 0) };
        done.Click += (_, _) => Close();
        Content = Column(
            new Car { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 14) },
            Heading($"{phone} is paired"),
            Quiet("You won't need this window again. Here's all there is to it:"),
            Tip("From your phone", "Share anything and tap Shoot it. The car brings it to the top right of your screen."),
            Tip("To your phone", $"Click files in Explorer, or copy some text, and press {sendKeys()}."),
            Tip("The last 24 hours", $"Press {showKeys()}. After that things are deleted, unless you save them."),
            done);
    }

    private static StackPanel Column(params UIElement[] parts)
    {
        var column = new StackPanel { Margin = new Thickness(28, 26, 28, 26) };
        foreach (var part in parts) column.Children.Add(part);
        return column;
    }

    private static TextBlock Heading(string text) => Looks.Words(text, 20, Looks.Ink, true);

    private static TextBlock Plain(string text) => Spaced(Looks.Words(text, 14, Looks.Ink));
    private static TextBlock Quiet(string text) => Spaced(Looks.Words(text, 13, Looks.Faint));

    private static TextBlock Spaced(TextBlock words)
    {
        words.Margin = new Thickness(0, 8, 0, 0);
        return words;
    }

    private static Grid Tip(string title, string words)
    {
        var tip = new Grid { Margin = new Thickness(0, 12, 0, 0) };
        tip.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
        tip.ColumnDefinitions.Add(new ColumnDefinition());
        var right = Looks.Words(words, 14, Looks.Faint);
        Grid.SetColumn(right, 1);
        tip.Children.Add(Looks.Words(title, 14, Looks.Ink, true));
        tip.Children.Add(right);
        return tip;
    }
}
