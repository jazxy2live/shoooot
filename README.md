# Shoooot

Send photos and files from Android to Mac or PC. Tap Share on your phone, and a little red car brings
it to your computer in seconds, ready to drag wherever you need it. Links and text too, and it works
both ways.

**[jazxy2live.github.io/shoooot](https://jazxy2live.github.io/shoooot/)**

![The car with a photo, a file, a link and a note printed behind it](docs/example.png)

No accounts, no cables, no choosing devices, nothing to accept. Both just need to be on the same
Wi-Fi, or your computer on your phone's hotspot.

## Install

**On a Mac,** paste this into Terminal:

    npx jazxy2live/shoooot

Don't have Node? Use this instead:

    curl -fsSL https://jazxy2live.github.io/shoooot/get | sh

**On Windows,** paste this into PowerShell:

    irm https://jazxy2live.github.io/shoooot/win | iex

Then:

1. If your computer asks whether Shoooot may accept connections, choose **Allow**.
2. Point your phone's camera at the code on your screen.
3. Tap **Install Shoooot**, and open the download. Android asks you to allow installs from your
   browser the first time.

That's it. The phone app comes already paired. To update later, run the same command again.

You need macOS 14 or later, or Windows 10 or 11, and Android 10 or later.

## Use it

| From your phone | |
|---|---|
| Photos, files, links, text | **Share**, then **Shoot it** |
| Text in apps without that | Copy it, pull down the panel, tap **Shoot copied** |
| Every screenshot, by itself | Turn on **Always on** in the phone app |

| From your computer | On a Mac | On Windows |
|---|---|---|
| Files | Click them, press **⌥8** | Click them, press **Alt+8** |
| Text, links, images | Copy, press **⌥8** | Copy, press **Alt+8** |
| Anything else | Press **⌥8** and drag it onto the car | Press **Alt+8** and drag it onto the car |

To get things from your computer, open the phone app, or turn on **Always on** and they arrive by
themselves. Photos go to your gallery, files to Downloads, and text is copied, ready to paste.

**⌥7**, or **Alt+7**, brings back everything from the last 24 hours. After that it's deleted, unless you
save it: point at a photo and press the arrow.

Each item can be up to 10 MB.

## Privacy

- Things go straight from one device to the other over your own network. They don't pass through
  anyone's server.
- They're encrypted with a key that only your phone and your computer have.
- There's no account, no tracking and no ads.
- The code on your computer's screen is that key. Set up on Wi-Fi you trust, and don't share the code.

## If something doesn't work

- **The phone can't find the computer:** check that both are on the same Wi-Fi. Some guest and office
  networks keep devices apart. Your phone's hotspot gets around that.
- **Always on stops after a while:** some phones shut down background apps. In the phone app, tap
  **Keep it running in the background**, and **Let it start by itself** if it's there.
- **Nothing happens on the shortcut:** another app may have it. Right-click the star in the menu bar,
  or next to the clock on Windows, to see. On Windows it then uses **Ctrl+Alt+8** by itself.
- **The phone can't reach a Windows PC:** open **Allow an app through Windows Firewall** and tick
  Shoooot for the kind of network you're on.

This is an early version, tested on few devices. If it misbehaves on yours, please
[open an issue](https://github.com/jazxy2live/shoooot/issues).

## Remove it

Quit it from the menu bar, then:

    rm -rf /Applications/Shoooot.app ~/Library/Caches/Shoooot ~/Library/Application\ Support/Shoooot

On Windows, quit it from next to the clock, then in PowerShell:

    Remove-Item -Recurse "$env:LOCALAPPDATA\Programs\Shoooot", "$env:LOCALAPPDATA\Shoooot"

On the phone, uninstall it like any app.

## Build it yourself

You need the Xcode Command Line Tools, JDK 17 and the Android SDK.

    make run     # builds both apps and opens the Mac one
    make test    # needs Node as well

| Folder | What |
|---|---|
| `mac/` | The Mac app, in Swift |
| `windows/` | The Windows app, in C#. Build it with `dotnet build windows` |
| `android/` | The phone app, in Kotlin |
| `web/` | The page your phone sees when it scans the code |
| `docs/` | The website, and the installer |
| `relay/` | An optional relay for sending between networks. Not used by the released apps |
| `protocol/` | Checks that all of them agree. [PROTOCOL.md](PROTOCOL.md) describes how they talk |

Shoooot is a personal project. It isn't connected to any car maker, or to Google, Apple or Microsoft. It uses the
open source libraries listed in [NOTICE](NOTICE).
