# Security

A clipboard often holds passwords and private text, so this is worth reading before you run it.

## How a request reaches the clipboard

```
iPhone Shortcut
   |  HTTP inside the WireGuard tunnel (encrypted by Tailscale)
   v
Tailscale Serve on the PC      adds X-Forwarded-For: <caller's tailnet address>
   |  plain HTTP on loopback
   v
PhoneClipboard.exe             listening on 127.0.0.1:<port> only
   |  1. is the connection from loopback?          no  -> 403
   |  2. is the caller on the allow-list?          no  -> 403   (skipped when the list is empty)
   |  3. is the token right?                       no  -> 401, after a 300 ms delay
   v
Windows clipboard
```

The URL starts with `http://`, but nothing travels unencrypted between devices: the tunnel is WireGuard. The plain HTTP hop is between Tailscale and the receiver on the same PC.

## What protects it

- **Loopback only.** The program never listens on Wi-Fi, Ethernet or the Tailscale interface. No firewall rule exists or is needed.
- **Tailnet only.** Tailscale Serve is reachable from devices in your tailnet, subject to your ACLs. It is not Funnel and is not on the internet.
- **Token.** 32 random bytes from the system's cryptographic generator, compared in constant time.
- **Allow-list.** With `allow=` set, only the listed Tailscale addresses may call. The address comes from Tailscale Serve, not from the caller, so a tailnet device cannot fake it.
- **Windows parses HTTP.** The compiled program uses `HttpListener`, which sits on HTTP.sys. It has no HTTP parser of its own. The Python edition uses the `http.server` module from Python's standard library instead, still on loopback only.
- **Bounded input.** 40 MB per transfer and 120 megapixels per image. Images are decoded by Windows' own codecs (GDI+, then WIC).
- **No execution.** It sets and reads the clipboard and never runs what it receives. The compiled program writes only its log. The Python edition also saves a set of photos sent together in `%USERPROFILE%\.phone-clipboard\photos`, and deletes them on the next push, a minute after the clipboard is replaced, after 15 minutes, and at start. Anyone who can read your user profile can read those files while they exist.
- **Quiet log.** Times, callers, sizes and kinds. Never contents.

## What it does not protect against

- **Other programs on the PC.** Anything running as you can read `config.txt` and call `127.0.0.1` directly. The allow-list applies to tailnet callers only, because local callers have no forwarded address. Software running as you can already read your clipboard, so this adds no new exposure, but the token is not a defence against local malware.
- **A compromised allowed device.** If the phone is unlocked in someone else's hands, they can run the Shortcuts.
- **A shared tailnet without an allow-list.** With `allow=` empty, any device in the tailnet that learns the token can read and set your clipboard. Set the allow-list if you share your tailnet.
- **Token leaks.** The token sits in plain text in `config.txt` on the PC and inside the two Shortcuts on the phone. Shortcuts sync through iCloud if you have that on. Do not share the shortcuts.

## Changing the token

Edit the `token=` line in `%USERPROFILE%\.phone-clipboard\config.txt` (24 characters or more), restart the receiver, and update the header in both Shortcuts. Deleting `config.txt` and running `setup.ps1` creates a fresh one.

## Reporting a problem

Open an issue on the repository. For anything you would rather not post publicly, use GitHub's private vulnerability reporting on the repository's Security tab.
