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

## Only the last of several photos arrives

The compiled program puts each photo on the clipboard as a picture, and the Windows clipboard holds one picture. The Python edition keeps them all: run `.\setup.ps1 -Python`.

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

The program's port (`port=` in the config, 47801 by default) is deliberately one above the port the phone calls (47800). With one number for both, the program and Tailscale compete for it after a reboot and the log shows "cannot listen ... being used by another process". Setups made before this was fixed are moved automatically the next time `setup.ps1` runs. The phone's URL does not change.

## The program file disappeared, or setup says the receiver did not answer

Look in your antivirus quarantine. `bin\PhoneClipboard.exe` is a new, unsigned program that no reputation service has seen, it answers web requests and it touches the clipboard. Antivirus products that judge by reputation and behaviour can take that for a clipboard stealer and remove both the file and its sign-in task. McAfee Real Protect did this to a development build of this project.

What you can do:

- Read the source (one file, `src\Program.cs`) and decide whether you trust it.
- If you do, restore the file from quarantine and add an exclusion for it in your antivirus. That is a change to your own security settings, so it is yours to make.
- Or run `.\setup.ps1 -Python` to use the Python edition, which is a script run by Python's own signed program and is not a new unknown executable.
- Run `setup.ps1` again afterwards. It puts the sign-in task back, and it only recompiles when the source has changed, because every new build is a new unknown file to the antivirus.

The same can happen to `tests\test.ps1`, a PowerShell script that reads and writes the clipboard and makes web requests.

## Is the tailnet route there?

```powershell
tailscale serve status
```

You should see port 47800 pointing at `http://127.0.0.1:47801` (the `port=` value in `config.txt`). Running `setup.ps1` again puts it back.

## Back Tap fires by accident

Use triple tap, not double tap. iOS has no sensitivity setting for Back Tap. The Action Button or a Control Centre control never misfires.
