# The two iPhone Shortcuts

You need two values from `setup.ps1`:

- the **URL**, which looks like `http://your-pc.your-tailnet.ts.net:47800/clip`
- the **token**, the `token=` line in `%USERPROFILE%\.phone-clipboard\config.txt` on the PC

`.\setup.ps1 -TaildropTo <phone name>` sends both to the phone as a text file, so you can copy and paste them. Delete that file afterwards.

Tailscale must be connected on the phone when a Shortcut runs.

## Send to laptop

Sends the phone's clipboard to the PC.

1. In Shortcuts, tap **+** and name the shortcut `Send to Laptop`.
2. Add **Get Clipboard**.
3. Add **Get Contents of URL** and open its options:
   - **URL:** the URL above
   - **Method:** POST
   - **Headers:** add one, with the key `Authorization` and the value `Bearer <token>`
   - **Request Body:** File, and set **File** to the **Clipboard** variable
4. Optional: add **Show Notification** with **Contents of URL**. The PC's reply says what arrived, for example "text on the laptop clipboard (42 characters)".

## Get from laptop

Puts the PC's clipboard on the phone.

1. New shortcut, named `Get from Laptop`.
2. Add **Get Contents of URL**:
   - **URL:** the same
   - **Method:** GET
   - **Headers:** the same `Authorization` header
3. Add **Copy to Clipboard** with **Contents of URL**.

## First run

The first time each shortcut runs, iOS asks whether it may connect to your PC's address. Choose **Allow**.

If it then fails with "The Internet connection appears to be offline" while you are away from Wi-Fi, see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#the-internet-connection-appears-to-be-offline).

## Photo to laptop (optional)

A Share sheet shortcut that converts to JPEG first, so a HEIC photo always works.

1. New shortcut. In its details, turn on **Show in Share Sheet** and accept **Images** only.
2. Add **Convert Image**, set to **JPEG**, on **Shortcut Input**.
3. Add **Get Contents of URL** as in "Send to laptop", with **File** set to **Converted Image**.

## Ways to run them

| Trigger | Where to set it | Notes |
| --- | --- | --- |
| Back Tap | Settings > Accessibility > Touch > Back Tap | Triple tap misfires much less than double tap. There is no sensitivity setting |
| Action Button | Settings > Action Button > Shortcut | iPhone 15 Pro and later |
| Control Centre | Open Control Centre, tap **+**, Add a Control, Shortcut | iOS 18 and later |
| Home Screen icon | In the shortcut's details, Add to Home Screen | |
| Siri | Say the shortcut's name | |

## Notes

- The space after `Bearer` is optional. The receiver accepts `Bearer<token>` too, which helps if the value was typed by a keyboard or tool that drops spaces.
- Use the DNS name in the URL, not the PC's Tailscale IP address. Tailscale Serve only answers on the name.
- The token is a password for your clipboard. Do not put it in a shortcut you share.
