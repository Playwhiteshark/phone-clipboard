# Phone Clipboard

Copy on your iPhone, paste on your Windows PC, and the other way round. Text and images, over [Tailscale](https://tailscale.com), with an 18 KB program on the PC and two Shortcuts on the phone.

- **Small.** One 18 KB executable with no window and no tray icon. Idle, it uses about 1 MB of working memory and no measurable CPU.
- **Nothing to install.** It builds in two seconds with the C# compiler that ships with Windows. No .NET download, no packages.
- **No administrator rights, no firewall rule.** The program listens on `127.0.0.1` only. [Tailscale Serve](https://tailscale.com/kb/1312/serve) carries requests from your other devices to it, encrypted, inside your tailnet.
- **No app on the phone.** Two iOS Shortcuts call it. You can run them from Back Tap, the Action Button, Control Centre or the Home Screen.
- **No cloud and no account** beyond the Tailscale you already use.

iOS does not let anything read the clipboard in the background, so this is one gesture per direction, not automatic sync. Every iOS clipboard tool has the same limit.

## What you need

- Windows 10 or 11 with .NET Framework 4.8 (part of Windows).
- Tailscale on the PC and the iPhone, signed in to the same tailnet, with MagicDNS on.
- The Shortcuts app on the iPhone.

## Set up

On the PC, in PowerShell, from this folder:

```powershell
.\setup.ps1
```

It builds the program, creates a random token, starts the program at sign-in through Task Scheduler, publishes it inside your tailnet, and prints the URL for the Shortcuts. Running it again is safe and keeps the token. The phone calls port 47800 on the tailnet, and the program itself listens on 127.0.0.1:47801.

Some antivirus products remove small unsigned programs like this one. If the program vanishes after setup, see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

To let only your phone call it, pass the phone's Tailscale address:

```powershell
.\setup.ps1 -Allow 100.64.0.2
```

To send the URL and token to the phone with Taildrop instead of typing them:

```powershell
.\setup.ps1 -TaildropTo my-iphone
```

Then build the two Shortcuts on the phone: [docs/SHORTCUTS.md](docs/SHORTCUTS.md). It takes about five minutes.

## What it does

| Request | Result |
| --- | --- |
| `POST /clip` with text | The PC clipboard is set to that text. Rich text is unwrapped to its words, and the formatting is kept as a second clipboard format for apps such as Word |
| `POST /clip` with an image | The PC clipboard holds the picture, turned the right way up. PNG, JPEG, GIF, TIFF and BMP always work. WebP and HEIC work if Windows has the codec |
| `GET /clip` | The PC clipboard: text, a picture as PNG, or one copied image file. `204` when there is nothing to send |
| `GET /health` | `ok` |

Every request needs the header `Authorization: Bearer <token>`.

Details that matter in daily use:

- **Rich text.** Text copied from Notes, Mail or Safari reaches Shortcuts as RTF markup. The receiver turns it back into plain words, so you never paste `{\rtf1\ansi...`.
- **Photo rotation.** iPhone photos store their rotation in EXIF. The receiver applies it, so pictures paste upright.
- **Files.** Files copied in Explorer are never sent to the phone, with one exception: a single image file.

## Two editions

| | Compiled program (default) | Python edition (`.\setup.ps1 -Python`) |
| --- | --- | --- |
| Needs | Nothing beyond Windows | Python 3.9 or later and Pillow (`python -m pip install pillow`) |
| Memory | About 1 MB working memory idle | About 25 to 30 MB |
| Several photos sent together | The last one replaces the others | All of them arrive, as a set of files |
| Antivirus | Some products remove small unsigned programs they have never seen | Runs under Python's own `pythonw.exe` |

Both read the same settings and answer the same requests, so you can switch with `setup.ps1` at any time and the Shortcuts stay as they are.

### Several photos together (Python edition)

Copy several photos on the iPhone and run Send to Laptop once. The first photo goes on the clipboard as a picture, as usual. When more follow straight after it, they are saved to `%USERPROFILE%\.phone-clipboard\photos` and the clipboard offers them as a set of files, with the latest photo also there as a picture. Pasting into Explorer or a chat app gives all of them. Pasting into Paint or Word gives the latest one.

Saved photos do not pile up. They are deleted when any of these happens:

- the next thing arrives from the phone
- the PC clipboard has held something else for a minute (`photos_grace_seconds=60`)
- 15 minutes pass (`photos_keep_minutes=15`); the clipboard is cleared too, so it does not point at missing files
- the receiver starts

A single photo is never written to disk. Windows clipboard history (Win+V) does not store copied files, so a set never appears there.

## Safety

- It listens on loopback only. The only way in from another device is Tailscale Serve, which is WireGuard encrypted and limited to your tailnet.
- A 32 byte random token, compared in constant time.
- An optional allow-list of Tailscale addresses. Tailscale Serve tells the receiver which device is calling, and anything not on the list gets `403` even with the right token.
- Requests are parsed by Windows' own HTTP stack (HTTP.sys), not by this program.
- Limits: 40 MB per transfer and 120 megapixels per image.
- The log holds times, sizes and kinds. It never holds clipboard contents.
- It runs nothing. The compiled program writes no files apart from its log. The Python edition also saves photo sets for a short time, as described above.

More in [docs/SECURITY.md](docs/SECURITY.md), including what this does not protect against.

## Where things live on the PC

| Path | What |
| --- | --- |
| `%USERPROFILE%\.phone-clipboard\config.txt` | Port, token and allowed addresses |
| `%USERPROFILE%\.phone-clipboard\log.txt` | Request log, trimmed at 256 KB |
| Task Scheduler, `Phone Clipboard receiver` | Starts the program at sign-in |

Restart it after editing the config:

```powershell
Stop-Process -Name PhoneClipboard; Start-ScheduledTask -TaskName "Phone Clipboard receiver"
```

Remove everything:

```powershell
.\uninstall.ps1 -RemoveConfig
```

## Build and test

```powershell
.\build.ps1
```

```powershell
powershell -NoProfile -STA -File tests\test.ps1
```

`tests\test-photo-sets.ps1` covers photo sets on the Python edition; its first lines say how to run it with short timers.

The test needs the receiver running. It makes 23 checks against it: access control, text, rich text, PNG, JPEG rotation, a 12 megapixel photo, copied files, junk input and the size limit. It overwrites the clipboard while it runs and puts the previous text back afterwards.

## Problems

[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) covers the ones met while building this, including the iOS setting that makes Shortcuts report "The Internet connection appears to be offline" away from Wi-Fi.

## Similar projects

If you want automatic sync, more platforms or a phone app, look at [SyncClipboard](https://github.com/Jeric-X/SyncClipboard), [PigeonPost](https://holgerimbery.github.io/PigeonPost/), [ClipCascade](https://github.com/Sathvik-Rao/ClipCascade) or [Telltail](https://guide-on.gitbook.io/telltail). This project is for people who already run Tailscale and want the smallest thing that works.

## Licence

[MIT](LICENSE)
