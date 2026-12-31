# ClipBridge

Copy on one Mac, paste on the other. A small menu bar app that replaces Universal Clipboard on a local network.

[简体中文](README.zh-CN.md)

Universal Clipboard fetches the content when you paste, so a bad connection leaves you with a progress bar. ClipBridge sends the content when you copy. By the time you paste, it is already there.

## Install

You need macOS 14 or later and the Xcode command line tools. There is no prebuilt download.

1. On the first Mac, build the app and create the pairing key:

   ```sh
   ./build.sh
   ditto build/ClipBridge.app /Applications/ClipBridge.app
   D="$HOME/Library/Application Support/ClipBridge"
   mkdir -p "$D" && chmod 700 "$D"
   (umask 077; openssl rand -base64 32 > "$D/key")
   open /Applications/ClipBridge.app
   ```

2. Install the app on the other Mac, and copy the **same** `key` file to the same place there. Use a private channel such as `scp` or AirDrop. Then open the app.
3. Allow **Local Network** on both Macs, and allow reading the clipboard if macOS asks.
4. Turn off Handoff on both Macs (System Settings → General → AirDrop & Handoff), so that Universal Clipboard does not interfere.

The first line of the menu says **Connected** when the Macs have found each other.

## What it syncs

- Plain text, HTML, RTF and images, up to 64 MB. TIFF images are sent as PNG.
- Not files. Use AirDrop.
- Not content that an app marks as concealed or transient, as many password managers do. An app that does not mark its content gets synced.

## How it works

- **Notice a copy.** macOS has no clipboard notification, so the app compares `NSPasteboard.changeCount` four times a second.
- **Find the other Mac.** Each Mac advertises `_clipbridge._tcp` over Bonjour. The name contains a short tag derived from the key, so only Macs with the same key pair up. No IP address is configured.
- **Send.** The content is encrypted with ChaCha20-Poly1305 and sent over TCP. The receiver confirms, and a failed send is tried three times.
- **Avoid loops.** Received content carries a marker and is not sent back. If both Macs copy at about the same time, the newer copy wins.

## Security

Nothing leaves the local network, and there is no server. Data that was altered, is older than 60 seconds, or arrives twice is not applied, so the clocks of both Macs must be roughly right.

The key is a plain file that only your user can read. Anyone who has it can read and write your clipboard on the same network, including traffic recorded earlier. If it leaks, replace it on both Macs. The code has not had an independent security review.

## Troubleshooting

`dns-sd -B _clipbridge._tcp` should list two names with the same first part. If there is only one, check the Local Network permission. If the first parts differ, the keys differ.

## License

[MIT](LICENSE)
