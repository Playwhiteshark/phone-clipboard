# Troubleshooting

First look at the log on the PC: `%USERPROFILE%\.phone-clipboard\log.txt`. Every request that reaches the receiver is one line with the caller, the status and the size. If a Shortcut run leaves no line, the request never arrived, and the problem is on the phone or in Tailscale.

## "The Internet connection appears to be offline"

The Shortcut fails with this when the phone is away from Wi-Fi, even though Tailscale is connected and Safari can open the same URL.

iOS has a mobile data switch for each app, and it applies to the Shortcuts app even when the traffic goes through a VPN. Turn it on: **Settings > Cellular (Mobile Service) > Show All > Shortcuts**.

The same message appears if Tailscale is disconnected on the phone.

## What arrives on the PC is `{\rtf1\ansi...`

Fixed in the receiver. Text copied from apps that keep formatting reaches Shortcuts as RTF, and the receiver now unwraps it. If you still see it, you are running an old build: run `setup.ps1` again.

## 401 unauthorized

The token in the Shortcut does not match `config.txt`. Check the header key is exactly `Authorization` and the value is `Bearer`, a space, then the token with nothing after it.

## 403 this device is not allowed

`allow=` in `config.txt` is set and the caller's Tailscale address is not in it. The log line shows the address that called. Add it, or empty the list, then restart the receiver.

## 404 from the PC's address

You used the Tailscale IP address. Tailscale Serve only answers on the DNS name, the one `setup.ps1` prints. MagicDNS must be on for the tailnet.

## 415 could not read that image

Windows has no codec for that format. This is usual for HEIC photos, which need Microsoft's HEVC Video Extensions. Use the "Photo to laptop" shortcut in [SHORTCUTS.md](SHORTCUTS.md), which converts to JPEG first.

## 400 nothing was sent

The phone's clipboard was empty when the Shortcut ran.

## Get from laptop copies nothing

The PC answered `204`: its clipboard was empty, or held something that is never sent, such as copied files other than a single image.

## The receiver is not running

```powershell
Get-Process PhoneClipboard
```

Start it:

```powershell
Start-ScheduledTask -TaskName "Phone Clipboard receiver"
```

If it stops straight away, the last lines of the log say why. Exit code 2 is a config problem (a token shorter than 24 characters, or a port outside 1024 to 65535). Exit code 3 means the port is in use by something else: change `port=` and run `setup.ps1` again.

## Is the tailnet route there?

```powershell
tailscale serve status
```

You should see the port from `config.txt` pointing at `http://127.0.0.1:<port>`. Running `setup.ps1` again puts it back.

## Back Tap fires by accident

Use triple tap, not double tap. iOS has no sensitivity setting for Back Tap. The Action Button or a Control Centre control never misfires.
