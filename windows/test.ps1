# Runs the built app on a real Windows desktop, with a fake phone, and takes pictures of it.
param([string]$App, [string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Hands {
  [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr w, int x, int y, int width, int height, bool draw);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  public static void Alt(byte key) { keybd_event(0x12,0,0,UIntPtr.Zero); keybd_event(key,0,0,UIntPtr.Zero); keybd_event(key,0,2,UIntPtr.Zero); keybd_event(0x12,0,2,UIntPtr.Zero); }
  public static void Press(byte key) { keybd_event(key,0,0,UIntPtr.Zero); keybd_event(key,0,2,UIntPtr.Zero); }
  public static void Click(int x, int y) { SetCursorPos(x,y); System.Threading.Thread.Sleep(150); mouse_event(2,0,0,0,UIntPtr.Zero); System.Threading.Thread.Sleep(60); mouse_event(4,0,0,0,UIntPtr.Zero); }
  public static void Drag(int x1, int y1, int x2, int y2) { SetCursorPos(x1,y1); System.Threading.Thread.Sleep(200); mouse_event(2,0,0,0,UIntPtr.Zero);
    for (int i=1;i<=30;i++) { SetCursorPos(x1+(x2-x1)*i/30, y1+(y2-y1)*i/30); mouse_event(1,0,0,0,UIntPtr.Zero); System.Threading.Thread.Sleep(30); }
    System.Threading.Thread.Sleep(400); mouse_event(4,0,0,0,UIntPtr.Zero); System.Threading.Thread.Sleep(600); }
  public static void Away() { SetCursorPos(300, 600); }
}
'@
$script:failures = @()
function Check($what, $isRight) { if ($isRight) { Write-Host "  ok    $what" } else { Write-Host "  WRONG $what"; $script:failures += $what } }
function Picture($name) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $image = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($image); $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); $g.Dispose()
  $image.Save((Join-Path $Out "$name.png")); $image.Dispose()
}
function Find($text) {
  $condition = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), $text
  $process = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ProcessIdProperty), $script:run.Id
  $both = New-Object System.Windows.Automation.AndCondition $condition, $process
  $found = [System.Windows.Automation.AutomationElement]::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $both)
  if ($found -and -not $found.Current.IsOffscreen) { $r = $found.Current.BoundingRectangle; return @{ X = [int]($r.X + $r.Width / 2); Y = [int]($r.Y + $r.Height / 2) } }
}
function Phone { & node protocol/fake-phone.mjs "$env:LOCALAPPDATA\Shoooot\pair.key" $script:port @args 2>&1 | ForEach-Object { "$_" } }

New-Item -ItemType Directory -Force $Out | Out-Null
$samples = Join-Path $env:TEMP 'samples'; New-Item -ItemType Directory -Force $samples | Out-Null
Copy-Item docs/card.png (Join-Path $samples 'Card.png'); Copy-Item docs/touch-icon.png (Join-Path $samples 'Icon.png'); Copy-Item NOTICE (Join-Path $samples 'Notes.txt'); Copy-Item docs/card.png (Join-Path $samples 'Far.png')

$script:run = Start-Process $App -PassThru
# The very first start takes a while on a slow PC.
for ($i = 0; $i -lt 30 -and -not (Find 'Get it on your phone'); $i++) { Start-Sleep 1 }
Write-Host "        on screen after about $i s"
Start-Sleep 1
$script:port = (Get-NetTCPConnection -OwningProcess $run.Id -State Listen | Select-Object -First 1).LocalPort
Check "listens (port $port)" ($port -gt 0)
Check 'shows the pairing code' ([bool](Find 'Get it on your phone'))
Picture '1-pair'
Check 'serves the setup page' ((Invoke-WebRequest "http://127.0.0.1:$port/" -UseBasicParsing).Content -match 'Install Shoooot')
try { Invoke-WebRequest "http://127.0.0.1:$port/../pair.key" -UseBasicParsing | Out-Null; $leak = $true } catch { $leak = $false }
Check 'serves nothing else' (-not $leak)

# As if from mobile data: nothing but the key, by way of the internet.
$call = (Resolve-Path far/target/release/examples/call.exe).Path
for ($i = 0; $i -lt 20 -and -not (Find 'Works on any network, mobile data too. If Windows asks, let Shoooot through the firewall. Keep the code to yourself: it''s the key to your PC''s printer.'); $i++) { Start-Sleep 1 }
Check "says it works on any network (after $i s)" ($i -lt 20); Picture '1b-pair-anywhere'

Check 'meets a phone' ((Phone hello 'Pixel 9') -contains 'ok')
Start-Sleep 1; Check 'welcomes it' ([bool](Find 'Pixel 9 is paired')); Picture '2-welcome'
$done = Find 'Done'; [Hands]::Click($done.X, $done.Y); [Hands]::Away()

$sent = Phone send (Join-Path $samples 'Card.png') (Join-Path $samples 'Icon.png') (Join-Path $samples 'Notes.txt') 'text:Gate code is 2290. Ring twice, the bell is shy.' 'link:https://www.openstreetmap.org/directions'
$sent | ForEach-Object { Write-Host "        $_" }
Check 'takes everything' (@($sent | Where-Object { $_ -match ': (ok|have)$' }).Count -eq 5)
Start-Sleep -Milliseconds 900; Picture '3-printing'
Start-Sleep 4; Picture '4-printed'
Check 'offers to drag all' ([bool](Find 'Drag all 5'))
$kept = Get-ChildItem "$env:LOCALAPPDATA\Shoooot\items" -Recurse -Filter 'Card.png'
Check 'keeps files byte for byte' ((Get-FileHash $kept.FullName).Hash -eq (Get-FileHash docs/card.png).Hash)

$away = & node protocol/fake-phone.mjs "$env:LOCALAPPDATA\Shoooot\pair.key" "far:$call" send (Join-Path $samples 'Far.png') 'text:Sent from far away' 2>&1 | ForEach-Object { "$_" }
$away | ForEach-Object { Write-Host "        $_" }
Check 'takes things from another network' (@($away | Where-Object { $_ -match ': (ok|have)$' }).Count -eq 2)
Check 'byte for byte as well' (@(Get-ChildItem "$env:LOCALAPPDATA\Shoooot\items" -Recurse -Filter 'Far.png' | Where-Object { (Get-FileHash $_.FullName).Hash -eq (Get-FileHash docs/card.png).Hash }).Count -eq 1)
$strange = [IO.Path]::GetTempFileName(); [IO.File]::WriteAllBytes($strange, [byte[]](1..32))
# Its complaint is expected, and PowerShell would stop at it.
& cmd /c "node protocol/fake-phone.mjs `"$strange`" `"far:$call`" hello Stranger >nul 2>&1"
Check 'and not from a stranger' ($LASTEXITCODE -ne 0)

$folder = 'C:\dropped'; New-Item -ItemType Directory -Force $folder | Out-Null
Start-Process explorer $folder; Start-Sleep 4
$window = (New-Object -ComObject Shell.Application).Windows() | Where-Object { $_.LocationURL -match 'dropped' } | Select-Object -First 1
[Hands]::MoveWindow([IntPtr]$window.HWND, 40, 260, 800, 460, $true) | Out-Null; Start-Sleep 1
$handle = Find 'Drag all 7'
[Hands]::Drag($handle.X, $handle.Y, 560, 560); Start-Sleep 2
Check 'drags into Explorer' (@(Get-ChildItem $folder).Count -ge 3); Picture '5-dragged'
[Hands]::Away()
# So that what follows doesn't depend on the drag.
Copy-Item (Join-Path $samples 'Icon.png'), (Join-Path $samples 'Notes.txt') $folder -Force

[Hands]::Alt(0x37); Start-Sleep 1; $isAway = -not (Find 'Drag all 7')
[Hands]::Alt(0x37); Start-Sleep 1; Check 'Alt+7 sends it away and back' ($isAway -or [bool](Find 'Drag all 7'))
$one = Find 'openstreetmap.org'; Check 'shows a link by its site' ([bool]$one)
$listening = Start-Job { param($dir, $port) Set-Location $dir; & node protocol/fake-phone.mjs "$env:LOCALAPPDATA\Shoooot\pair.key" $port listen 34 2>&1 } -ArgumentList (Get-Location).Path, $port
Start-Sleep 4
(New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 1
Set-Clipboard 'Copied on Windows'; Start-Sleep 1
[Hands]::Alt(0x38); Start-Sleep 2; Picture '6-sent-copied'
[Hands]::Alt(0x38); Start-Sleep -Milliseconds 400; [Hands]::Alt(0x38); Start-Sleep 1; Picture '7-not-twice'

function FileNamed($name) {
  # Explorer hides the ending.
  $named = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), $name
  $row = [System.Windows.Automation.AutomationElement]::FromHandle($script:explorer).FindFirst([System.Windows.Automation.TreeScope]::Descendants, $named)
  if ($row) { $r = $row.Current.BoundingRectangle; return @{ X = [int]($r.X + 40); Y = [int]($r.Y + $r.Height / 2) } }
}
Start-Process explorer "/select,$folder\Card.png"; Start-Sleep 4
$script:explorer = [Hands]::GetForegroundWindow()
[Hands]::MoveWindow($explorer, 40, 260, 800, 460, $true) | Out-Null; Start-Sleep 1
$notes = FileNamed 'Notes'; $icon = FileNamed 'Icon'; $target = Find 'Send what I copied'
Check 'has files and the car to try with' ($notes -and $icon -and $target)
[Hands]::Click($notes.X, $notes.Y); Start-Sleep 1
[Hands]::Alt(0x38); Start-Sleep 2; Picture '8-sent-selected'
# Into the gap between the car and its trailer.
[Hands]::Drag($icon.X, $icon.Y, $target.X, ($target.Y - 40))
Start-Sleep 2; Picture '9-dropped-on-car'; [Hands]::Away()
Check 'leaves the dropped file where it was' (Test-Path "$folder\Icon.png")

$heard = Receive-Job $listening -Wait; $heard | ForEach-Object { Write-Host "        phone: $_" }
Check 'Alt+8 sends what was copied' (@($heard -match 'Copied on Windows').Count -ge 1)
Check '... but only once' (@($heard -match 'Copied on Windows').Count -eq 1)
Check 'Alt+8 sends what is picked in Explorer' (@($heard -match 'got file Notes.txt').Count -eq 1)
Check 'takes what is dropped on the car' (@($heard -match 'got image Icon.png').Count -eq 1)
if (Test-Path "$env:LOCALAPPDATA\Shoooot\errors.txt") { Get-Content "$env:LOCALAPPDATA\Shoooot\errors.txt" | Select-Object -First 40 | Write-Host; $failures += 'errors while running' }
Check 'still running' (-not $run.HasExited)

# Its menu, and everything again in dark mode.
if (-not (Find 'Settings')) { [Hands]::Alt(0x37); Start-Sleep 3 }
$gear = Find 'Settings'; Check 'has a settings button' ([bool]$gear)
if ($gear) { [Hands]::Click($gear.X, $gear.Y); Start-Sleep 1; Picture '10-menu'; [Hands]::Press(0x1B) }
Stop-Process $run; Start-Sleep 2
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' AppsUseLightTheme 0 -Type DWord
Remove-Item "$env:LOCALAPPDATA\Shoooot" -Recurse -Force
$script:run = Start-Process $App -PassThru; Start-Sleep 7
Check 'shows the code in the dark' ([bool](Find 'Get it on your phone')); Picture '11-dark-pair'
Check 'meets a phone in the dark' ((Phone hello 'Pixel 9') -contains 'ok'); Start-Sleep 1; Picture '12-dark-welcome'
$sent = Phone send (Join-Path $samples 'Card.png') 'link:https://www.openstreetmap.org/directions' 'text:Gate code is 2290. Ring twice, the bell is shy.'
Start-Sleep 4; $gear = Find 'Settings'; if ($gear) { [Hands]::Click($gear.X, $gear.Y); Start-Sleep 1 }; Picture '13-dark-menu'
Check 'still running in the dark' (-not $run.HasExited)
if (Test-Path "$env:LOCALAPPDATA\Shoooot\errors.txt") { Get-Content "$env:LOCALAPPDATA\Shoooot\errors.txt" | Select-Object -First 40 | Write-Host; $failures += 'errors in the dark' }
Stop-Process $run
if ($failures) { Write-Host "`n$($failures.Count) wrong: $($failures -join '; ')"; exit 1 }
Write-Host "`nAll good."
