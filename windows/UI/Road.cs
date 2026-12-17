using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;
using Screen = System.Windows.Forms.Screen;

namespace Shoooot;

/// <summary>
/// The road at the top right of the screen, the car on it, and what it has printed. The car comes when
/// something arrives or when it's called, and goes home again when it's done.
/// </summary>
sealed class Road : Window
{
    private enum Mode { Hidden, Arrivals, Everything, Catching }

    private const double CarWidth = 240, CarHeight = 126, RoadHeight = 30, Gap = 8, Edge = 14;

    public event Action? PairAsked, MenuAsked;

    private readonly Shelf shelf;
    private readonly Func<Engine> engine;
    private readonly Func<string> phoneName;
    private readonly Func<bool> isPaired;

    private readonly Car car = new();
    private readonly TranslateTransform slide = new();
    private readonly StackPanel prints = new() { Orientation = Orientation.Horizontal };
    private readonly ScrollViewer scroller;
    private readonly Border road, bubble;
    private readonly TextBlock bubbleWords = Looks.Words("", 12.5, Looks.Ink, true);
    private readonly StackPanel label = new() { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(Gap, 0, 0, 0) };
    private readonly FrameworkElement controls, sendCopiedButton, dust;
    private readonly List<PrintCard> cards = new();
    private readonly Queue<string> queue = new();
    private readonly DispatcherTimer patience = new() { Interval = TimeSpan.FromSeconds(0.5) };

    private Mode mode = Mode.Hidden;
    private bool isPrinting, isWaiting, wasUsed, isSending, isDragging;
    private double quiet;
    private int carried, rolls;

    public Road(Shelf shelf, Func<Engine> engine, Func<string> phoneName, Func<bool> isPaired)
    {
        (this.shelf, this.engine, this.phoneName, this.isPaired) = (shelf, engine, phoneName, isPaired);
        Title = "Shoooot";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        ResizeMode = ResizeMode.NoResize;
        Height = 12 + CarHeight + RoadHeight + 14;
        SourceInitialized += (_, _) => Native.NeverActivate(this);

        scroller = new ScrollViewer
        {
            Content = prints, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalAlignment = VerticalAlignment.Bottom, Focusable = false,
        };
        scroller.PreviewMouseWheel += (_, e) => { scroller.ScrollToHorizontalOffset(scroller.HorizontalOffset - e.Delta); e.Handled = true; };

        road = new Border { Background = Looks.Road, CornerRadius = new CornerRadius(8, 0, 0, 8), Height = RoadHeight, Margin = new Thickness(6, 0, 0, 0) };
        bubble = new Border
        {
            Background = Looks.Paper, CornerRadius = new CornerRadius(12), Padding = new Thickness(11, 6, 11, 7), MaxWidth = 176, Child = bubbleWords,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(2, 0, 0, 72),
            Effect = Looks.Shadow(), Visibility = Visibility.Hidden, IsHitTestVisible = false,
        };
        dust = new StackPanel { HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(CarWidth + 6, 0, -130, 34), Visibility = Visibility.Hidden };
        foreach (var length in new[] { 70.0, 110, 54 })
            ((StackPanel)dust).Children.Add(new Rectangle
            {
                Width = length, Height = 5, RadiusX = 2.5, RadiusY = 2.5, Margin = new Thickness(0, 6, 0, 7), HorizontalAlignment = HorizontalAlignment.Left,
                Fill = new LinearGradientBrush(Color.FromArgb(0xF0, 255, 255, 255), Color.FromArgb(0, 255, 255, 255), 0),
            });

        var left = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        left.Children.Add(RoadButton("", "Put away", Away));
        left.Children.Add(RoadButton("", "Settings", () => MenuAsked?.Invoke()));
        sendCopiedButton = Looks.Pill("Send what I copied", Looks.Paper, Looks.Ink, SendCopied, 21, Looks.CopySymbol);
        sendCopiedButton.HorizontalAlignment = HorizontalAlignment.Right;
        sendCopiedButton.VerticalAlignment = VerticalAlignment.Center;
        sendCopiedButton.Margin = new Thickness(0, 0, 8, 0);
        controls = new Grid { Margin = new Thickness(14, 0, 0, 0), Children = { left, sendCopiedButton } };

        var convoy = new Grid { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom, RenderTransform = slide, Margin = new Thickness(0, 12, 0, 14) };
        convoy.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(CarWidth) });
        convoy.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        convoy.RowDefinitions.Add(new RowDefinition { Height = new GridLength(CarHeight) });
        convoy.RowDefinitions.Add(new RowDefinition { Height = new GridLength(RoadHeight) });
        Place(convoy, road, 1, 0, 2);
        Place(convoy, scroller, 0, 1);
        Place(convoy, new Border { Background = Brushes.Transparent, Child = label }, 1, 1);
        Place(convoy, dust, 0, 0, 2);
        Place(convoy, car, 0, 0);
        Place(convoy, controls, 1, 0);
        Place(convoy, bubble, 0, 0);
        Content = convoy;

        SetWaiting(false);
        car.ToolTip = "Drag me to take everything";
        // All but invisible. Where nothing at all is drawn, Windows lets things fall through, and a file
        // dropped between the car and its trailer would land on the desktop behind.
        car.Background = new SolidColorBrush(Color.FromArgb(1, 255, 255, 255));
        DragFrom(car);
        patience.Tick += (_, _) => CountQuiet();
        shelf.Changed += ForgetMissing;

        AllowDrop = true;
        DragEnter += (_, e) => Hover(e, true);
        DragOver += (_, e) => Hover(e, true);
        DragLeave += (_, e) => Hover(e, false);
        Drop += (_, e) =>
        {
            e.Handled = true;
            if (isDragging) return;
            var data = e.Data;
            try { var parcels = Parcel.Unpack(data); Send(() => parcels); }
            catch (Parcel.Refusal refusal) { Send(() => throw refusal); }
        };
    }

    private static void Place(Grid grid, UIElement element, int row, int column, int span = 1)
    {
        Grid.SetRow(element, row);
        Grid.SetColumn(element, column);
        Grid.SetColumnSpan(element, span);
        grid.Children.Add(element);
    }

    private static Border RoadButton(string symbol, string help, Action action)
    {
        var button = new Border
        {
            Width = 28, Height = RoadHeight, Background = Brushes.Transparent, Cursor = Cursors.Hand, ToolTip = help,
            Child = new TextBlock { Text = symbol, FontFamily = Looks.Symbols, FontSize = 12, Foreground = Brushes.White, Opacity = 0.85, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
        };
        Looks.Name(button, help);
        Looks.Answers(button);
        Looks.OnClick(button, action);
        return button;
    }

    // Arrivals

    /// <summary>The car sets off while the bytes are still in the air.</summary>
    public void Expect() => Work();

    public void Print(Item item)
    {
        if (queue.Contains(item.Id) || cards.Any(card => card.Item.Id == item.Id)) return;
        queue.Enqueue(item.Id);
        Work();
    }

    private async void Work()
    {
        patience.Stop();
        if (isPrinting) return;
        isPrinting = true;
        // It can print while it waits. Otherwise let it finish its errand first.
        if (mode == Mode.Catching && isWaiting) mode = Mode.Arrivals;
        while (mode == Mode.Catching) await Task.Delay(100);
        if (mode == Mode.Hidden) await DriveIn(Mode.Arrivals, 0.5);
        while (queue.Count > 0)
        {
            if (shelf.Find(queue.Dequeue()) is not { } item) continue;
            var pace = Math.Min(0.5, Math.Max(0.16, 2.2 / (queue.Count + 1)));
            var slot = AddCard(item, 0);
            var width = slot.card.CardWidth + Gap;
            slot.frame.BeginAnimation(WidthProperty, Glide(0, width, pace, null));
            car.Roll(width, (from, to) => Glide(from, to, pace, null));
            await Task.Delay(TimeSpan.FromSeconds(pace));
        }
        isPrinting = false;
        wasUsed = false;
        LeaveLater();
    }

    /// <summary>
    /// The print stays still while the car drives away from it, so it appears from its far end: the frame
    /// widens towards the car, and the card hangs on to the frame's right side.
    /// </summary>
    private (PrintCard card, Grid frame) AddCard(Item item, double width)
    {
        var card = new PrintCard(item, shelf.PathOf(item)) { HorizontalAlignment = HorizontalAlignment.Right };
        var frame = new Grid { ClipToBounds = true, Width = width, Height = CarHeight, Children = { new Canvas { Children = { card } } } };
        Canvas.SetRight(card, 0);
        Canvas.SetBottom(card, 0);
        card.PickedChanged += DrawLabel;
        card.CopyAsked += () => Copy(card);
        card.OpenAsked += () => Open(card.Item);
        card.SaveAsked += () => Save(card.Item);
        card.RemoveAsked += () => shelf.Remove(new[] { card.Item.Id });
        card.DragAsked += () => DragOut(card.IsPicked ? Picked() : new List<PrintCard> { card });
        cards.Insert(0, card);
        prints.Children.Insert(0, frame);
        DrawLabel();
        return (card, frame);
    }

    private List<PrintCard> Picked() => cards.Where(card => card.IsPicked).ToList();

    private void ForgetMissing()
    {
        foreach (var card in cards.Where(card => shelf.Find(card.Item.Id) == null).ToList())
        {
            prints.Children.RemoveAt(cards.IndexOf(card));
            cards.Remove(card);
        }
        DrawLabel();
        if (mode == Mode.Arrivals && cards.Count == 0 && !isPrinting && !isWaiting) Away();
    }

    private void DrawLabel()
    {
        label.Children.Clear();
        if (cards.Count == 0) return;
        var picked = Picked();
        if (cards.Count > 1)
        {
            var handle = Looks.Pill(picked.Count > 0 ? $"Drag {picked.Count} picked" : $"Drag all {cards.Count}",
                picked.Count > 0 ? Looks.Signal : Looks.Paper, picked.Count > 0 ? Brushes.White : Looks.Ink, () => { }, 21, Looks.HandSymbol);
            handle.ToolTip = "Drag this to where you want them";
            DragFrom(handle);
            label.Children.Add(handle);
        }
        var minutes = (int)(DateTime.UtcNow - cards[0].Item.ArrivedAt.ToUniversalTime()).TotalMinutes;
        var age = minutes < 1 ? "now" : minutes < 60 ? $"{minutes}m ago" : $"{minutes / 60}h ago";
        var words = Looks.Words(age, 11, Brushes.White);
        words.Opacity = 0.6;
        words.Margin = new Thickness(cards.Count > 1 ? 6 : 2, 0, 0, 0);
        words.VerticalAlignment = VerticalAlignment.Center;
        label.Children.Add(words);
    }

    // Coming and going

    /// <summary>Alt+7: everything from the last 24 hours, or away with it.</summary>
    public void Toggle()
    {
        if (mode == Mode.Everything || (mode == Mode.Arrivals && cards.Count >= shelf.Items.Count(item => item.IsReady))) Away();
        else ShowEverything();
    }

    public async void ShowEverything()
    {
        if (mode == Mode.Everything) return;
        var wasHidden = mode == Mode.Hidden;
        mode = Mode.Everything;
        SetWaiting(false);
        Say(null);
        foreach (var item in shelf.Items.Where(item => item.IsReady && !queue.Contains(item.Id) && cards.All(card => card.Item.Id != item.Id)).Reverse().ToList())
        {
            var slot = AddCard(item, 0);
            slot.frame.Width = slot.card.CardWidth + Gap;
        }
        Sort();
        if (cards.Count == 0) Say(isPaired() ? "Nothing here yet." : "Pair your phone first.");
        wasUsed = false;
        if (wasHidden)
        {
            Arrange();
            await Roll(ActualConvoyWidth(), 0, 0.35, new QuadraticEase { EasingMode = EasingMode.EaseOut });
        }
        LeaveLater();
    }

    /// <summary>Newest next to the car.</summary>
    private void Sort()
    {
        var order = cards.Select((card, i) => (card, frame: prints.Children[i])).OrderByDescending(pair => pair.card.Item.ArrivedAt).ToList();
        prints.Children.Clear();
        cards.Clear();
        foreach (var (card, frame) in order) { cards.Add(card); prints.Children.Add(frame); }
        DrawLabel();
    }

    public async void Away()
    {
        if (mode != Mode.Hidden) await DriveOff(0.25);
    }

    private async Task DriveIn(Mode next, double seconds)
    {
        mode = next;
        prints.Children.Clear();
        cards.Clear();
        DrawLabel();
        Arrange();
        await Roll(CarWidth + Edge, 0, seconds, new QuadraticEase { EasingMode = EasingMode.EaseOut });
    }

    private async Task DriveOff(double seconds)
    {
        if (mode == Mode.Hidden) return;
        patience.Stop();
        mode = Mode.Hidden;
        SetWaiting(false);
        await Roll(0, ActualConvoyWidth(), seconds, new QuadraticEase { EasingMode = EasingMode.EaseIn });
        // Something may have called it back while it was leaving.
        if (mode != Mode.Hidden) return;
        Finish();
    }

    /// <summary>Away to the left, where the phone must be.</summary>
    private async Task SpeedAway()
    {
        SetWaiting(false);
        Say(null);
        road.Visibility = controls.Visibility = Visibility.Hidden;
        dust.Visibility = Visibility.Visible;
        await Roll(0, -Width, 0.65, new CubicEase { EasingMode = EasingMode.EaseIn });
        Finish();
        mode = Mode.Hidden;
    }

    private void Finish()
    {
        Hide();
        Say(null);
        prints.Children.Clear();
        cards.Clear();
        road.Visibility = controls.Visibility = Visibility.Visible;
        dust.Visibility = Visibility.Hidden;
    }

    /// <summary>Top right of the screen with the mouse on it. Clicks go through wherever nothing is drawn.</summary>
    private void Arrange()
    {
        var area = Screen.FromPoint(System.Windows.Forms.Cursor.Position).WorkingArea;
        var scale = System.Drawing.Graphics.FromHwnd(IntPtr.Zero).DpiX / 96.0;
        Width = Math.Max(CarWidth + 260, area.Width / scale * 0.72);
        Left = area.Right / scale - Width;
        Top = area.Top / scale;
        scroller.MaxWidth = Width - CarWidth - 20;
        prints.Margin = new Thickness(0, 0, Edge, 0);
        // Windows measures a window only once it's showing, so the car waits off to the side.
        slide.BeginAnimation(TranslateTransform.XProperty, null);
        slide.X = Width;
        Show();
        UpdateLayout();
    }

    private double ActualConvoyWidth() => ((FrameworkElement)Content).ActualWidth + Edge;

    /// <summary>Moves the car and everything behind it.</summary>
    private async Task Roll(double start, double end, double seconds, IEasingFunction easing)
    {
        var roll = ++rolls;
        slide.BeginAnimation(TranslateTransform.XProperty, Glide(start, end, seconds, easing));
        car.Roll(start - end, (from, to) => Glide(from, to, seconds, easing));
        await Task.Delay(TimeSpan.FromSeconds(seconds));
        if (roll == rolls) slide.BeginAnimation(TranslateTransform.XProperty, Glide(end, end, 0, null));
    }

    private static DoubleAnimation Glide(double from, double to, double seconds, IEasingFunction? easing) =>
        new(from, to, new Duration(TimeSpan.FromSeconds(seconds))) { EasingFunction = easing };

    // Leaving by itself

    private void Used()
    {
        wasUsed = true;
        LeaveLater();
    }

    private void LeaveLater()
    {
        quiet = 0;
        if ((mode is Mode.Arrivals or Mode.Everything || isWaiting) && !isPrinting) patience.Start();
    }

    /// <summary>
    /// Goes soon once it has been of use, and gives you time if it hasn't. Counts from the last moment the
    /// mouse was on it, so it never leaves from under your hand.
    /// </summary>
    private async void CountQuiet()
    {
        quiet = isDragging || isSending || ((FrameworkElement)Content).IsMouseOver ? 0 : quiet + 0.5;
        if (quiet < (wasUsed || (cards.Count == 0 && !isWaiting) ? 20 : 120)) return;
        patience.Stop();
        if (mode == Mode.Catching && carried > 0 && engine().Phone != null) await SpeedAway();
        else await DriveOff(0.5);
    }

    // To the phone

    private uint lastCopySent, ownCopy, seenCopy = Native.GetClipboardSequenceNumber();
    private DateTime copiedAt = DateTime.MinValue;
    private List<string> lastPicked = new();

    public void NoteCopy()
    {
        var copy = Native.GetClipboardSequenceNumber();
        if (copy == seenCopy) return;
        seenCopy = copy;
        copiedAt = DateTime.UtcNow;
    }

    /// <summary>
    /// Copied within the last minute and not sent yet. What was copied earlier has probably been forgotten
    /// about, and what a password manager copied is never sent without asking twice.
    /// </summary>
    private bool HasFreshCopy()
    {
        NoteCopy();
        var copy = Native.GetClipboardSequenceNumber();
        if (DateTime.UtcNow - copiedAt > TimeSpan.FromSeconds(60) || copy == lastCopySent || copy == ownCopy) return false;
        return Native.WithClipboard(() =>
        {
            var data = Clipboard.GetDataObject();
            return data != null && !data.GetDataPresent("ExcludeClipboardContentFromMonitorProcessing") && !data.GetDataPresent("Clipboard Viewer Ignore")
                && new[] { DataFormats.FileDrop, DataFormats.UnicodeText, DataFormats.Bitmap, "PNG" }.Any(data.GetDataPresent);
        });
    }

    /// <summary>
    /// Alt+8: calls the car. Files picked in Explorer go right away, and so does something just copied. With
    /// neither, the car waits for things to be dropped on it, and calling again sends whatever was copied.
    /// </summary>
    public async void Call()
    {
        if (!isPaired()) { PairAsked?.Invoke(); return; }
        var picked = ExplorerSelection.Files();
        var isFirstCall = !isWaiting;
        if (isFirstCall)
        {
            carried = 0;
            wasUsed = false;
            lastPicked = new List<string>();
            SetWaiting(true);
            Say(null);
            if (mode == Mode.Hidden) _ = DriveIn(Mode.Catching, 0.28);
        }
        await Task.Yield();
        if (picked != null)
        {
            if (picked.SequenceEqual(lastPicked)) { Say("I've sent those. Pick something new."); LeaveLater(); return; }
            lastPicked = picked;
            // Copying them as well shouldn't send them twice.
            if (HasFreshCopy()) lastCopySent = Native.GetClipboardSequenceNumber();
            Send(() => Parcel.Files(picked));
        }
        else if (!isFirstCall || HasFreshCopy()) SendCopied();
        else { Say("Drop things on me"); LeaveLater(); }
    }

    /// <summary>Sends what was copied, once, however often it's asked to.</summary>
    private void SendCopied()
    {
        var copy = Native.GetClipboardSequenceNumber();
        if (copy == lastCopySent) { Say("I've sent that one. Copy something new."); LeaveLater(); return; }
        lastCopySent = copy;
        Send(() => Native.WithClipboard(() => Clipboard.GetDataObject() is { } data ? Parcel.Unpack(data) : null) ?? throw new Parcel.Refusal("Copy something first."), isCopy: true);
    }

    private void Hover(DragEventArgs e, bool isOver)
    {
        // Our own prints are on their way out, not in.
        e.Effects = isDragging ? DragDropEffects.None : DragDropEffects.Copy;
        e.Handled = true;
        if (!isWaiting && !isDragging && !isSending) Say(isOver ? "Drop it on me" : null);
        quiet = 0;
    }

    private async void Send(Func<List<Func<(Meta meta, byte[]? file)>>> unpack, bool isCopy = false)
    {
        if (!isPaired()) { PairAsked?.Invoke(); return; }
        while (isSending) await Task.Delay(50);
        isSending = true;
        var sent = 0;
        var refusals = new List<string>();
        try
        {
            foreach (var load in unpack())
            {
                try
                {
                    var (meta, file) = await Task.Run(load);
                    await engine().Send(meta, file);
                    sent++;
                }
                catch (Parcel.Refusal refusal) { refusals.Add(refusal.Message); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { refusals.Add("I couldn't read that."); }
            }
        }
        catch (Parcel.Refusal refusal) { refusals.Add(refusal.Message); }
        isSending = false;
        // Nothing went, so it may be tried again.
        if (isCopy && sent == 0) lastCopySent = 0;
        carried += sent;

        var isOnItsWay = sent > 0 && engine().Phone != null;
        if (mode == Mode.Hidden) await DriveIn(Mode.Catching, 0.28);
        Say(sent == 0 ? refusals.FirstOrDefault() ?? "Copy something first."
            : !isOnItsWay ? "Saved. Open Shoooot on your phone to get it."
            : refusals.Count > 0 ? $"Took {sent}. Left {refusals.Count}."
            : isWaiting ? (carried == 1 ? "Got it! Any more?" : $"That's {carried} sent! Any more?")
            : $"Off to {phoneName()}!");
        if (sent > 0) wasUsed = true;
        if (mode != Mode.Catching || isWaiting) { LeaveLater(); return; }
        await Task.Delay(TimeSpan.FromSeconds(isOnItsWay ? 0.8 : 3));
        if (isOnItsWay) await SpeedAway();
        else await DriveOff(0.4);
    }

    public async void SayNotKept(Meta meta)
    {
        if (mode == Mode.Hidden) await DriveIn(Mode.Catching, 0.28);
        Say($"Your phone couldn't save {(meta.name == "" ? "that" : meta.name)}.");
        await Task.Delay(3500);
        if (mode == Mode.Catching && !isWaiting) await DriveOff(0.4);
    }

    private void SetWaiting(bool isOn)
    {
        isWaiting = isOn;
        sendCopiedButton.Visibility = isOn ? Visibility.Visible : Visibility.Hidden;
    }

    private void Say(string? words)
    {
        bubbleWords.Text = words ?? "";
        bubble.Visibility = words == null ? Visibility.Hidden : Visibility.Visible;
    }

    // What prints do

    private void DragFrom(UIElement element)
    {
        Point? start = null;
        element.PreviewMouseLeftButtonDown += (_, e) =>
        {
            start = e.GetPosition(this);
            // A quick drag leaves before the first move is reported, unless the mouse is held on to.
            element.CaptureMouse();
        };
        element.PreviewMouseLeftButtonUp += (_, _) => { start = null; element.ReleaseMouseCapture(); };
        element.MouseMove += (_, e) =>
        {
            if (start is not { } from || e.LeftButton != MouseButtonState.Pressed) return;
            var moved = e.GetPosition(this) - from;
            if (Math.Abs(moved.X) < 5 && Math.Abs(moved.Y) < 5) return;
            start = null;
            element.ReleaseMouseCapture();
            var picked = Picked();
            DragOut(picked.Count > 0 ? picked : cards);
        };
    }

    private void DragOut(List<PrintCard> taken)
    {
        if (taken.Count == 0) return;
        isDragging = true;
        var effect = DragDrop.DoDragDrop(this, Parcel.Wrap(taken.Select(card => card.Item), shelf.PathOf), DragDropEffects.Copy);
        isDragging = false;
        if (effect == DragDropEffects.None) return;
        foreach (var card in cards) card.Unpick();
        DrawLabel();
        Used();
    }

    private void Copy(PrintCard card)
    {
        Native.WithClipboard(() =>
        {
            Clipboard.SetDataObject(Parcel.Wrap(new[] { card.Item }, shelf.PathOf, withPicture: true), true);
            return true;
        });
        ownCopy = Native.GetClipboardSequenceNumber();
        card.ShowCopied();
        if (card.Item.Meta.HasFile()) Say("Copied.");
        Used();
    }

    private void Open(Item item)
    {
        // Only web links, and only through the browser.
        if (PrintCard.LinkIn(item) is { } link && Uri.TryCreate(link, UriKind.Absolute, out var address) && address.Scheme is "http" or "https")
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(address.AbsoluteUri) { UseShellExecute = true });
        Used();
    }

    /// <summary>Copies it to Downloads, where nothing cleans it up.</summary>
    private async void Save(Item item)
    {
        var downloads = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        var source = shelf.PathOf(item);
        var target = System.IO.Path.Combine(downloads, System.IO.Path.GetFileName(source));
        for (var copy = 2; File.Exists(target); copy++)
            target = System.IO.Path.Combine(downloads, $"{System.IO.Path.GetFileNameWithoutExtension(source)} {copy}{System.IO.Path.GetExtension(source)}");
        try
        {
            Directory.CreateDirectory(downloads);
            File.Copy(source, target);
            Say("Saved to Downloads.");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Say("Couldn't save it: " + e.Message); }
        Used();
        await Task.Delay(2500);
        if (bubbleWords.Text == "Saved to Downloads.") Say(null);
    }
}
