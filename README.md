# Sticker Vault for iPhone

A sticker and GIF vault with its own full typing keyboard for iOS. Keep your stickers in folders, find them by tag, and send them into Snapchat, WhatsApp and other chats straight from the keyboard. Companion to [Sticker Vault for Android](https://github.com/Hellsbutt/sticker-vault-android); backups move between the two.

## Features
- **Vault app** (SwiftUI): folders, Favourites, Recent, search, import from Photos, Files, `.wastickers`/`.zip` packs, paste, and Share → Sticker Vault.
- **Custom keyboard**: full typing keyboard with a toolbar (Stickers · Recent · Favourites · Search · Clipboard · Emoji), ranked word suggestions, key previews, long-press accents and ₦ on the symbols page.
- **Send by hold, double-tap or tap**: the sticker is copied (animated ones as GIF), then you paste it into the chat.
- **On-device tagging**: Apple Vision labels and text, plus an optional detailed tagger (JoyTag and WD v3 as Core ML models). Optional Google Cloud Vision upgrade with your own API key.
- **Backups**: export Favourites, chosen folders or everything as a zip (ZIP64, streamed), and restore with merge rules. It uses the same format as the Android app.
- **Wi-Fi sharing**: send stickers to a nearby iPhone or Android phone with a 6-digit code or QR code.
- **Look**: Liquid Glass on iOS 26+, with material fallbacks on iOS 17–25 and 120 Hz animations.

## Build (Linux, no Mac or Xcode)
```
./setup-sdk26.sh    # once: prepares the iPhoneOS 26.5 SDK + Swift toolchain under ../theos
./build.sh          # builds StickerVault-ios-<version>.ipa (downloads the tagger models from release models-v1)
Tests/run-tests.sh  # pure-logic tests on Linux
```
The IPA is pseudo-signed. You install it with SideStore or iloader, which re-sign it with your Apple ID. Prebuilt IPAs are on the [Releases](https://github.com/Hellsbutt/sticker-vault-ios/releases) page. See `models/README.md` for the tagger models and `docs/DEVELOPMENT-NOTES.md` for detailed build and design notes.

## Credits
Made by Bright ([@brightishe](https://x.com/brightishe)). Built with Grok Bot. The word list comes from SCOWL (see `Resources/SCOWL-LICENSE.txt`).
