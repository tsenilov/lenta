<p align="center"><a href="https://tsenilov.github.io/lenta/"><img src="Sources/Lenta/Resources/LentaRibbon.png" width="72" alt=""></a></p>
<h1 align="center">Lenta</h1>
<p align="center" dir="ltr"><strong>English</strong> · <a href="README.ru.md" lang="ru">Русский</a> · <a href="docs/i18n/zh-Hans.md" lang="zh-Hans">简体中文</a> · <a href="docs/i18n/hi.md" lang="hi">हिन्दी</a> · <a href="docs/i18n/es.md" lang="es">Español</a> · <a href="docs/i18n/ar.md" lang="ar">العربية</a> · <a href="docs/i18n/fr.md" lang="fr">Français</a> · <a href="docs/LANGUAGES.md">All languages</a></p>
<p align="center"><strong>Searchable clipboard history</strong><br>Find and paste text, links, images and PDFs you copied earlier. Works offline without an account.</p>

<p align="center"><a href="https://github.com/tsenilov/lenta/releases/latest"><strong>Download for Mac</strong></a> · <a href="#install">Install</a> · <a href="https://tsenilov.github.io/lenta/">Website</a> · <a href="docs/USER-GUIDE.md">User guide</a></p>

<p align="center">Free · macOS 14+ · Apple Silicon &amp; Intel · <a href="LICENSE">GPLv3</a></p>

[![Open history, find a train ticket and paste it into a note](docs/media/en/flow.webp)](https://tsenilov.github.io/lenta/#demo)

<p align="center"><a href="https://tsenilov.github.io/lenta/#demo">Watch the demo · 20s</a>　·　<a href="docs/media/en/lenta-screencast.mp4">Full tour · 67s</a>　·　<a href="docs/MEDIA.md">Screenshots</a></p>

## Install

1. Download the ZIP and `SHA256SUMS` from the [same release](https://github.com/tsenilov/lenta/releases/latest). In Terminal, run `shasum -a 256 -c SHA256SUMS` in the folder containing both. Only continue if the ZIP passes with `OK`.
2. Unzip the app, move `Lenta.app` to Applications, open it and choose **Start recording**.
3. Configure auto-paste under **Settings → General → Auto-paste**. On macOS 27.3 or later, choose individual destinations or use **Allow for All Apps** to open the macOS settings for a one-time grant. See [Apple’s explanation of these permissions](https://support.apple.com/en-us/149699). Earlier versions use Accessibility. Manual <kbd>⌘V</kbd> works without app-control permission.

Optional mouse controls use the same permissions. Choose a wheel profile under **Settings → Mouse**. **Precise** keeps native wheel steps for apps such as drawing and design tools.

> [!IMPORTANT]
> **First launch.** The app has no Apple Developer ID signature or notarization. If macOS cannot verify the developer, check the download and decide whether you trust its source. After trying to open Lenta, use **System Settings → Privacy &amp; Security → Open Anyway** for Lenta if offered. Stop if macOS reports malware or damage. [Apple’s guide](https://support.apple.com/en-us/102445).

Use **Settings → Updates** for subsequent releases. Sparkle verifies the update signature. No GitHub account is required.

## Quick start

Copied over a link you still need? Press <kbd>⌃⌘V</kbd>, type part of the address and press <kbd>Return</kbd>. If the link stays on the clipboard, press <kbd>⌘V</kbd> in the destination window.

| Action | Default shortcut |
| --- | --- |
| Open Lenta | <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>V</kbd> |
| Select a card | <kbd>←</kbd> <kbd>→</kbd> |
| Preview the whole item | <kbd>Space</kbd> |
| Paste the selection | <kbd>Return</kbd> |
| Paste one of the first nine cards | <kbd>⌘</kbd> <kbd>1–9</kbd> |

## Dictation

In **Settings → Shortcuts → Dictation**, choose a language, enable speech recognition and wait for the model to download. Place the cursor in a text field. Press the microphone key without Fn on a compatible Apple keyboard or press <kbd>F5</kbd>. Allow microphone access on first use. In supported editors, words appear at the cursor as you speak. Press the same key again or <kbd>Esc</kbd> to finish.

Audio stays on your Mac. Lenta inserts the final text in the original field when possible and leaves the system clipboard unchanged. If focus moves or insertion can’t be confirmed, find the result in Lenta history when recording and privacy settings allow it. [How dictation works](docs/USER-GUIDE.md#dictation).

## Smart collections

Create a smart collection called “Tickets” with the keyword “Ticket”. Lenta gathers matching clips from your history and adds new ones as you copy them. Search for “Porto” within the collection to find tickets for that city.

[![Three train tickets in a smart collection](docs/media/en/porto-tickets.png)](docs/media/en/porto-tickets.png)

To keep a clip beyond automatic cleanup, pin it, mark it as a favorite or move it to a regular collection.

[Light mode](docs/media/en/porto-history.png) · [Dark mode](docs/media/en/porto-dark.png) · [Themes](docs/media/en/themes.png) · [Settings](docs/media/en/settings.png) · [Sync](docs/media/en/sync.png)

## Privacy and sync

- **On this Mac.** Lenta encrypts your history and stores it locally. Pause recording from the menu bar at any time.
- **App exclusions.** No apps are excluded by default. Passwords copied as plain text can enter history. Choose apps to exclude in **Settings → Privacy**.
- **Spotlight.** Enable cards in macOS search results in Privacy settings. The index is local, with a scope set independently for each Mac.
- **Across Macs.** [Google Drive sync](docs/USER-GUIDE.md#10-connect-google-drive-and-another-mac) is optional. Standard sync stores encrypted records and their keys in Drive. To require approval from a trusted Mac, [enable protection](docs/USER-GUIDE.md#optional-protected-sync).

## Resources

[Privacy](PRIVACY.md) · [Build from source](CONTRIBUTING.md#build-and-test) · [Languages](docs/LOCALIZATION.md)

[Release notes](docs/RELEASE-NOTES.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE) · [Third-party notices](THIRD-PARTY.md)
