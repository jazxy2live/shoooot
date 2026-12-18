# Shoooot

Send photos and files from Android to a Mac, Windows or Linux computer. Tap Share on your phone, and a little red car brings
it to your computer in seconds, ready to drag wherever you need it. Links and text too, and it works
both ways.

**[jazxy2live.github.io/shoooot](https://jazxy2live.github.io/shoooot/)**

![The car with a photo, a file, a link and a note printed behind it](docs/example.png)

No accounts, no cables, no choosing devices, nothing to accept. It works on the same Wi-Fi, and when
your phone is on mobile data and your computer is somewhere else. Both just need to be online.

## Install

**On a Mac,** paste this into Terminal:

    npx jazxy2live/shoooot

Don't have Node? Use this instead:

    curl -fsSL https://jazxy2live.github.io/shoooot/get | sh

**On Windows,** paste this into PowerShell or Command Prompt:

    powershell -c "irm https://jazxy2live.github.io/shoooot/win | iex"

**On Linux,** paste this into a terminal:

    wget -qO- https://jazxy2live.github.io/shoooot/get | sh

or, if you have curl and not wget, `curl -fsSL https://jazxy2live.github.io/shoooot/get | sh`. Nothing
needs `sudo`: it goes in your home folder.

Then:

1. If your computer asks whether Shoooot may accept connections, choose **Allow**.
2. Point your phone's camera at the code on your screen.
3. Tap **Install Shoooot**, and open the download. Android asks you to allow installs from your
   browser the first time.

That's it. The phone app comes already paired. To update later, run the same command again, then scan
the code again to update the phone app.

You need macOS 14 or later, Windows 10 or 11, or a 64-bit Linux from the last few years (Ubuntu 22.04,
Debian 12, Fedora 36, Mint 21 or later, on Intel, AMD or ARM), and Android 10 or later.

## Use it

| From your phone | |
|---|---|
| Photos, files, links, text | **Share**, then **Shoot it** |
| Text in apps without that | Copy it, swipe down from the top, tap **Shoot copied**. The phone app has a button that adds it |
| Every screenshot, by itself | Turn on **Always on** in the phone app |

| From your computer | On a Mac | On Windows | On Linux |
|---|---|---|---|
| Files | Click them, press **⌥8** | Click them, press **Alt+8** | Copy them, press **Ctrl+Alt+8** |
| Text, links, images | Copy, press **⌥8** | Copy, press **Alt+8** | Copy, press **Ctrl+Alt+8** |
| Anything else | Press **⌥8** and drag it onto the car | Press **Alt+8** and drag it onto the car | Press **Ctrl+Alt+8** and drag it onto the car |

To get things from your computer, open the phone app, or turn on **Always on** and they arrive by
themselves. Photos go to your gallery, files to Downloads, and text is copied, ready to paste.

**⌥7**, **Alt+7** or **Ctrl+Alt+7** brings back everything from the last 24 hours. After that it's deleted, unless you
save it: point at a photo and press the arrow.

Each item can be up to 10 MB. Away from your Wi-Fi it uses your mobile data, and things from your
computer arrive while your phone's screen is on.

## Privacy

- Everything is encrypted with a key that only your phone and your computer have.
- On the same network, things go straight from one device to the other.
- On different networks, the two find each other with [iroh](https://github.com/n0-computer/iroh), using
  free public servers run by the people who make it. If the two can connect directly, things go straight
  across. If not, they pass through one of those servers, still encrypted. Nothing is stored there, but
  those servers can see both internet addresses, and when and how much is sent.
- There's no account, no tracking and no ads.
- The code on your computer's screen is that key, so don't share it. The page it opens is on our website,
  but browsers never send the key to a website: it stays on your phone.

## If something doesn't work

- **The phone can't find the computer:** check that Shoooot is open on the computer, and that it's awake
  and online. The phone app shows the reason under what is waiting.
- **It's slow away from your Wi-Fi:** some networks don't let the two connect directly, and the public
  servers in between are slow with big files.
- **Always on stops after a while:** some phones shut down background apps. In the phone app, under
  **Always on**, use **Keep it running**, and **Let it start by itself** if it's there.
- **Nothing happens on the shortcut:** another app may have it. Right-click the star in the menu bar,
  or next to the clock on Windows, to see. On Windows it then uses **Ctrl+Alt+8** by itself.
- **The phone can't reach a Windows PC:** open **Allow an app through Windows Firewall** and tick
  Shoooot for the kind of network you're on.
- **Linux shortcuts:** on Linux, browsers use Alt and a number for their tabs, so Shoooot adds Ctrl. GNOME
  lists them in Settings, Keyboard, Custom Shortcuts, where you can change them. On KDE Plasma with
  Wayland there are none yet: use the Shoooot icon in the panel, or open Shoooot from your apps.

This is an early version, tested on few devices. If it misbehaves on yours, please
[open an issue](https://github.com/jazxy2live/shoooot/issues).

## Remove it

Quit it from the menu bar, then:

    rm -rf /Applications/Shoooot.app ~/Library/Caches/Shoooot ~/Library/Application\ Support/Shoooot

On Windows, quit it from next to the clock, then in PowerShell:

    Remove-Item -Recurse "$env:LOCALAPPDATA\Programs\Shoooot", "$env:LOCALAPPDATA\Shoooot"

On Linux, quit it from the car's settings button, then:

    rm -rf ~/.local/lib/shoooot ~/.local/share/shoooot ~/.local/bin/shoooot ~/.local/share/applications/io.github.jazxy2live.Shoooot.desktop \
      ~/.local/share/icons/hicolor/256x256/apps/io.github.jazxy2live.Shoooot.png ~/.config/autostart/io.github.jazxy2live.Shoooot.desktop

On the phone, uninstall it like any app.

## Build it yourself

You need the Xcode Command Line Tools, JDK 17, the Android SDK with its NDK, and [Rust](https://rustup.rs) with
the targets `aarch64-linux-android`, `aarch64-apple-darwin` and `x86_64-apple-darwin`.

    make run     # builds both apps and opens the Mac one
    make test    # needs Node as well

| Folder | What |
|---|---|
| `mac/` | The Mac app, in Swift |
| `windows/` | The Windows app, in C#. Build it with `dotnet build windows` |
| `linux/` | The Linux app, in Rust with GTK 3. Build it with `cargo build --release` there, on Linux |
| `android/` | The phone app, in Kotlin |
| `far/` | The bridge between networks, in Rust, used by all of them |
| `docs/` | The website and the installers. `docs/app/` is what your phone sees when it scans the code |
| `relay/` | An earlier way to send between networks, through a relay of your own. Not used by the released apps |
| `protocol/` | Checks that all of them agree. [PROTOCOL.md](PROTOCOL.md) describes how they talk |

Shoooot is a personal project. It isn't connected to any car maker, or to Google, Apple or Microsoft. It uses the
open source libraries listed in [NOTICE](NOTICE), [far/THIRD-PARTY.txt](far/THIRD-PARTY.txt) and
[linux/THIRD-PARTY.txt](linux/THIRD-PARTY.txt).
